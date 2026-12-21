defmodule Techat.Uploads.Metadata do
  @moduledoc """
  Pure-Elixir, zero-dependency metadata stripping for uploaded JPEG, PNG
  and WebP images. Removes metadata segments and chunks that commonly carry GPS
  coordinates, camera details, author names, comments or timestamps while
  keeping image data and color profiles intact without re-encoding pixels.

  * **JPEG:** strips `APP1` (EXIF/XMP, marker `0xE1`), `APP13` (IPTC/Photoshop,
    marker `0xED`), and `COM` (comment, marker `0xFE`), plus any trailing bytes
    after `EOI`. Preserves `SOI`, `APP0` (JFIF), `APP2` (ICC color profile),
    `DQT`, `DHT`, `SOF*`, `DRI`, `SOS` scan data (including progressive
    multi-scan JPEGs) and `EOI`. When the original EXIF `APP1` carried an
    orientation tag (`0x0112`) other than `1` (`2..8`), writes back a minimal
    36-byte `APP1` segment holding only that tag so portrait phone photos stay
    upright without keeping any other EXIF data.
  * **PNG:** strips `eXIf`, `tEXt`, `zTXt`, `iTXt` and `tIME` ancillary chunks,
    plus any trailing bytes after `IEND`. Preserves `IHDR`, `PLTE`, `IDAT`,
    `IEND`, `tRNS`, `gAMA`, `cHRM`, `sRGB`, `iCCP`, `pHYs` and other chunks
    verbatim (so their CRCs remain exact).

  * **WebP:** strips the `EXIF` and `XMP ` chunks, plus any trailing bytes
    after the RIFF data, then writes the RIFF size again and clears the XMP
    flag of the `VP8X` header. As for JPEG, when the `EXIF` chunk carried an
    orientation other than `1` (`2..8`), a minimal 26-byte `EXIF` chunk
    holding only that tag is written back at the end and the `VP8X` EXIF
    flag stays set; otherwise the flag is cleared. Every other chunk (`VP8 `,
    `VP8L`, `VP8X`, `ALPH`, `ANIM`, `ANMF`, `ICCP`, unknown ones) is kept
    verbatim.

  Malformed or truncated images, and any other content type, return
  `:unchanged` so a valid file is never corrupted.

  A file is read into memory whole to strip it, so `strip_file/3` leaves a
  file over #{div(64_000_000, 1_000_000)} MB as it is (`:too_large`); the default upload limit is
  far below that.
  """

  import Bitwise, only: [|||: 2]

  @png_signature <<0x89, "PNG\r\n", 0x1A, "\n">>
  @png_strip_chunks MapSet.new(~w(eXIf tEXt zTXt iTXt tIME))
  @jpeg_strip_markers [0xED, 0xFE]
  @max_ifd_entries 256
  @max_strip_bytes 64_000_000
  # VP8X flags, in the first byte of its data: EXIF 0x08 and XMP 0x04.
  @webp_exif_flag 0x08
  @webp_xmp_flag 0x04

  @doc """
  Strips metadata from `data` for `"image/jpeg"`, `"image/png"` or
  `"image/webp"`.

  Returns `{:stripped, iodata}` when metadata was removed, or `:unchanged`
  when there was nothing to remove, the content type is not one of those, or
  the input is not a structurally valid image of its type.
  """
  def strip(data, "image/jpeg") when is_binary(data), do: strip_jpeg(data)
  def strip(data, "image/png") when is_binary(data), do: strip_png(data)
  def strip(data, "image/webp") when is_binary(data), do: strip_webp(data)
  def strip(_data, _content_type), do: :unchanged

  @doc "The content types `strip/2` strips."
  def stripped_types, do: ~w(image/jpeg image/png image/webp)

  @doc "The largest file `strip_file/3` reads, in bytes."
  def max_strip_bytes, do: @max_strip_bytes

  @doc """
  Reads `path` and strips metadata if `content_type` is JPEG, PNG or WebP.
  Returns `{:stripped, iodata}`, `:unchanged`, `:too_large` for a file over
  `max_bytes` (#{@max_strip_bytes} by default), which is left as it is
  rather than read into memory, or `{:error, reason}` if the file cannot be
  read.
  """
  def strip_file(path, content_type, opts \\ [])

  def strip_file(path, content_type, opts)
      when content_type in ["image/jpeg", "image/png", "image/webp"] do
    max = Keyword.get(opts, :max_bytes, @max_strip_bytes)

    with {:ok, %File.Stat{size: size}} <- File.stat(path),
         true <- size <= max || :too_large,
         {:ok, data} <- File.read(path) do
      strip(data, content_type)
    end
  end

  def strip_file(_path, _content_type, _opts), do: :unchanged

  ## EXIF orientation

  @doc """
  Reads the EXIF Orientation tag (`0x0112`, values `1..8`) from an `APP1`
  segment payload, or returns `nil` when absent or malformed.
  """
  def exif_orientation(<<"Exif", 0, 0, tiff::binary>>), do: tiff_orientation(tiff)
  def exif_orientation(_payload), do: nil

  # The TIFF structure EXIF is: a byte order, 42, and the first IFD's offset.
  defp tiff_orientation(<<"II", 42::little-16, offset::little-32, _::binary>> = tiff),
    do: read_ifd_orientation(tiff, offset, :little)

  defp tiff_orientation(<<"MM", 42::big-16, offset::big-32, _::binary>> = tiff),
    do: read_ifd_orientation(tiff, offset, :big)

  defp tiff_orientation(_), do: nil

  @doc """
  Reads the Orientation tag from the data of a WebP `EXIF` chunk: the TIFF
  structure as the WebP format has it, or behind an `Exif\\0\\0` header as
  some writers put it. `nil` when absent or malformed.
  """
  def webp_exif_orientation(<<"Exif", 0, 0, _::binary>> = payload),
    do: exif_orientation(payload)

  def webp_exif_orientation(tiff) when is_binary(tiff), do: tiff_orientation(tiff)

  @doc """
  Returns the first EXIF Orientation tag (`1..8`) found in a JPEG's `APP1`
  segments before the first scan, or `nil` when absent or not a JPEG.
  """
  def jpeg_orientation(<<0xFF, 0xD8, rest::binary>>), do: scan_jpeg_orientation(rest)
  def jpeg_orientation(_), do: nil

  defp scan_jpeg_orientation(<<0xFF, 0xFF, rest::binary>>),
    do: scan_jpeg_orientation(<<0xFF, rest::binary>>)

  defp scan_jpeg_orientation(<<0xFF, marker, _::binary>>) when marker in [0xDA, 0xD9], do: nil

  defp scan_jpeg_orientation(<<0xFF, marker, rest::binary>>)
       when marker in 0xD0..0xD8 or marker == 0x01,
       do: scan_jpeg_orientation(rest)

  defp scan_jpeg_orientation(<<0xFF, 0xE1, len::16, rest::binary>>)
       when len >= 2 and byte_size(rest) >= len - 2 do
    payload_len = len - 2
    payload = binary_part(rest, 0, payload_len)

    case exif_orientation(payload) do
      nil -> scan_jpeg_orientation(binary_part(rest, payload_len, byte_size(rest) - payload_len))
      orientation -> orientation
    end
  end

  defp scan_jpeg_orientation(<<0xFF, marker, len::16, rest::binary>>)
       when marker not in [0x00, 0xFF] and len >= 2 and byte_size(rest) >= len - 2 do
    payload_len = len - 2
    scan_jpeg_orientation(binary_part(rest, payload_len, byte_size(rest) - payload_len))
  end

  defp scan_jpeg_orientation(_), do: nil

  defp read_ifd_orientation(tiff, offset, endian)
       when offset >= 8 and offset + 2 <= byte_size(tiff) do
    count =
      case {endian, binary_part(tiff, offset, 2)} do
        {:little, <<n::little-16>>} -> n
        {:big, <<n::big-16>>} -> n
      end

    avail = div(byte_size(tiff) - (offset + 2), 12)
    entries = min(count, min(avail, @max_ifd_entries))
    find_orientation_entry(tiff, offset + 2, entries, endian)
  end

  defp read_ifd_orientation(_tiff, _offset, _endian), do: nil

  defp find_orientation_entry(_tiff, _pos, 0, _endian), do: nil

  defp find_orientation_entry(tiff, pos, remaining, :little) do
    case binary_part(tiff, pos, 12) do
      <<0x0112::little-16, 3::little-16, 1::little-32, val::little-16, _::16>>
      when val in 1..8 ->
        val

      _ ->
        find_orientation_entry(tiff, pos + 12, remaining - 1, :little)
    end
  end

  defp find_orientation_entry(tiff, pos, remaining, :big) do
    case binary_part(tiff, pos, 12) do
      <<0x0112::big-16, 3::big-16, 1::big-32, val::big-16, _::16>>
      when val in 1..8 ->
        val

      _ ->
        find_orientation_entry(tiff, pos + 12, remaining - 1, :big)
    end
  end

  # A TIFF structure with one IFD holding only the Orientation tag.
  defp minimal_tiff(orientation) when orientation in 2..8 do
    <<
      "MM",
      42::big-16,
      8::big-32,
      1::big-16,
      0x0112::big-16,
      3::big-16,
      1::big-32,
      orientation::big-16,
      0::16,
      0::big-32
    >>
  end

  defp minimal_exif_app1(orientation) when orientation in 2..8 do
    payload = <<"Exif", 0, 0, minimal_tiff(orientation)::binary>>
    <<0xFF, 0xE1, byte_size(payload) + 2::big-16, payload::binary>>
  end

  # The WebP form: the TIFF structure alone, 26 bytes, so no pad byte.
  defp minimal_webp_exif(orientation) when orientation in 2..8 do
    tiff = minimal_tiff(orientation)
    <<"EXIF", byte_size(tiff)::little-32, tiff::binary>>
  end

  ## JPEG

  defp strip_jpeg(<<0xFF, 0xD8, rest::binary>>) do
    case jpeg_loop(rest, [<<0xFF, 0xD8>>], false, nil, false) do
      {:ok, chunks, true, orientation, kept_minimal?} ->
        [soi | body] = Enum.reverse(chunks)

        out =
          if orientation in 2..8 and not kept_minimal?,
            do: [soi, minimal_exif_app1(orientation) | body],
            else: [soi | body]

        {:stripped, out}

      _ ->
        :unchanged
    end
  end

  defp strip_jpeg(_), do: :unchanged

  # Skip leading 0xFF fill bytes before a marker.
  defp jpeg_loop(<<0xFF, 0xFF, rest::binary>>, acc, stripped?, orientation, kept_minimal?),
    do: jpeg_loop(<<0xFF, rest::binary>>, acc, stripped?, orientation, kept_minimal?)

  # EOI: end of image. Discard any trailing bytes after EOI.
  defp jpeg_loop(<<0xFF, 0xD9, trailing::binary>>, acc, stripped?, orientation, kept_minimal?) do
    {:ok, [<<0xFF, 0xD9>> | acc], stripped? or byte_size(trailing) > 0, orientation,
     kept_minimal?}
  end

  # Standalone markers without a length field (TEM, RST0..RST7, nested SOI).
  defp jpeg_loop(<<0xFF, marker, rest::binary>>, acc, stripped?, orientation, kept_minimal?)
       when marker in 0xD0..0xD8 or marker == 0x01 do
    jpeg_loop(rest, [<<0xFF, marker>> | acc], stripped?, orientation, kept_minimal?)
  end

  # SOS (Start of Scan): header with length, followed by entropy-coded data
  # until the next non-stuffed, non-restart 0xFF marker.
  defp jpeg_loop(
         <<0xFF, 0xDA, len::16, rest::binary>>,
         acc,
         stripped?,
         orientation,
         kept_minimal?
       )
       when len >= 2 and byte_size(rest) >= len - 2 do
    payload_len = len - 2
    header = <<0xFF, 0xDA, len::16, binary_part(rest, 0, payload_len)::binary>>

    case scan_entropy(rest, payload_len, payload_len) do
      {:ok, scan_data, next_rest} ->
        jpeg_loop(next_rest, [scan_data, header | acc], stripped?, orientation, kept_minimal?)

      :error ->
        :error
    end
  end

  # APP1 (EXIF/XMP): drop it, keeping note of any EXIF orientation tag so a
  # minimal orientation-only APP1 can be written back if orientation is 2..8.
  # An already-minimal orientation APP1 is preserved verbatim so stripping is
  # idempotent.
  defp jpeg_loop(
         <<0xFF, 0xE1, len::16, rest::binary>>,
         acc,
         stripped?,
         orientation,
         kept_minimal?
       )
       when len >= 2 and byte_size(rest) >= len - 2 do
    payload_len = len - 2
    payload = binary_part(rest, 0, payload_len)
    next_rest = binary_part(rest, payload_len, byte_size(rest) - payload_len)
    found = exif_orientation(payload)

    cond do
      is_nil(orientation) and not kept_minimal? and found in 2..8 and
          <<0xFF, 0xE1, len::16, payload::binary>> == minimal_exif_app1(found) ->
        segment = <<0xFF, 0xE1, len::16, payload::binary>>
        jpeg_loop(next_rest, [segment | acc], stripped?, found, true)

      true ->
        next_orientation = orientation || found
        jpeg_loop(next_rest, acc, true, next_orientation, kept_minimal?)
    end
  end

  # Metadata segments to strip: APP13 (IPTC), COM (comment).
  defp jpeg_loop(
         <<0xFF, marker, len::16, rest::binary>>,
         acc,
         _stripped?,
         orientation,
         kept_minimal?
       )
       when marker in @jpeg_strip_markers and len >= 2 and byte_size(rest) >= len - 2 do
    payload_len = len - 2
    next_rest = binary_part(rest, payload_len, byte_size(rest) - payload_len)
    jpeg_loop(next_rest, acc, true, orientation, kept_minimal?)
  end

  # Any other marker with a 2-byte length (APP0, APP2 ICC, DQT, DHT, SOF*, DRI, ...):
  # preserve verbatim.
  defp jpeg_loop(
         <<0xFF, marker, len::16, rest::binary>>,
         acc,
         stripped?,
         orientation,
         kept_minimal?
       )
       when marker not in [0x00, 0xFF] and len >= 2 and byte_size(rest) >= len - 2 do
    payload_len = len - 2
    segment = <<0xFF, marker, len::16, binary_part(rest, 0, payload_len)::binary>>
    next_rest = binary_part(rest, payload_len, byte_size(rest) - payload_len)
    jpeg_loop(next_rest, [segment | acc], stripped?, orientation, kept_minimal?)
  end

  defp jpeg_loop(_, _acc, _stripped?, _orientation, _kept_minimal?), do: :error

  # Uses native :binary.match/3 to jump between 0xFF bytes in entropy-coded scan
  # data. Stuffed 0xFF 0x00 bytes and restart markers (0xFF 0xD0..0xD7) stay
  # inside the scan; any other marker terminates the scan.
  defp scan_entropy(data, start, pos) do
    size = byte_size(data)

    case :binary.match(data, <<0xFF>>, scope: {pos, size - pos}) do
      :nomatch ->
        :error

      {ff_pos, 1} ->
        skip_fill_and_check(data, start, ff_pos, ff_pos + 1, size)
    end
  end

  defp skip_fill_and_check(_data, _start, _first_ff, pos, size) when pos >= size, do: :error

  defp skip_fill_and_check(data, start, first_ff, pos, size) do
    case :binary.at(data, pos) do
      0xFF ->
        skip_fill_and_check(data, start, first_ff, pos + 1, size)

      0x00 ->
        scan_entropy(data, start, pos + 1)

      m when m in 0xD0..0xD7 ->
        scan_entropy(data, start, pos + 1)

      _marker ->
        scan_chunk = binary_part(data, start, first_ff - start)
        marker_start = pos - 1
        rest = binary_part(data, marker_start, size - marker_start)
        {:ok, scan_chunk, rest}
    end
  end

  ## PNG

  defp strip_png(<<@png_signature, rest::binary>>) do
    case png_loop(rest, [@png_signature], false) do
      {:ok, chunks, true} -> {:stripped, Enum.reverse(chunks)}
      _ -> :unchanged
    end
  end

  defp strip_png(_), do: :unchanged

  defp png_loop(<<len::32, type::binary-size(4), rest::binary>>, acc, stripped?)
       when byte_size(rest) >= len + 4 do
    total_body = len + 4
    next_rest = binary_part(rest, total_body, byte_size(rest) - total_body)

    cond do
      type == "IEND" ->
        chunk = <<len::32, type::binary, binary_part(rest, 0, total_body)::binary>>
        {:ok, [chunk | acc], stripped? or byte_size(next_rest) > 0}

      MapSet.member?(@png_strip_chunks, type) ->
        png_loop(next_rest, acc, true)

      true ->
        chunk = <<len::32, type::binary, binary_part(rest, 0, total_body)::binary>>
        png_loop(next_rest, [chunk | acc], stripped?)
    end
  end

  defp png_loop(_, _acc, _stripped?), do: :error

  ## WebP

  # RIFF, its size (everything after these eight bytes), "WEBP", chunks.
  # Each chunk: a FourCC, a little-endian size, the data, and a pad byte
  # when the size is odd.
  defp strip_webp(<<"RIFF", size::little-32, "WEBP", _::binary>> = data)
       when size >= 4 and byte_size(data) >= size + 8 do
    body = binary_part(data, 12, size - 4)
    trailing? = byte_size(data) > size + 8

    case webp_loop(body, %{chunks: [], stripped?: false, orientation: nil, kept: nil}) do
      {:ok, %{stripped?: stripped?} = found} when stripped? or trailing? ->
        # A viewer reads the EXIF chunk only when the VP8X EXIF flag says it
        # is there. With the flag set, orientation 2..8 survives as a
        # minimal chunk (one already in the file is kept). With it clear the
        # picture was shown unturned, so no EXIF chunk is left and the flag
        # stays clear: turning it on would rotate the picture.
        shown? = Enum.any?(found.chunks, &webp_exif_flag?/1)

        chunks =
          found.chunks
          |> Enum.reverse()
          |> Enum.reject(&(not shown? and &1 == found.kept))

        exif =
          cond do
            found.kept -> []
            shown? and found.orientation in 2..8 -> [minimal_webp_exif(found.orientation)]
            true -> []
          end

        exif? = shown? and (found.kept != nil or exif != [])
        chunks = Enum.map(chunks, &set_vp8x_flags(&1, exif?)) ++ exif
        new_size = 4 + IO.iodata_length(chunks)
        {:stripped, [<<"RIFF", new_size::little-32, "WEBP">> | chunks]}

      _ ->
        :unchanged
    end
  end

  defp strip_webp(_), do: :unchanged

  defp webp_loop(<<>>, found), do: {:ok, found}

  defp webp_loop(<<fourcc::binary-size(4), len::little-32, rest::binary>>, found)
       when byte_size(rest) >= len do
    padded = min(len + rem(len, 2), byte_size(rest))
    chunk = <<fourcc::binary, len::little-32, binary_part(rest, 0, padded)::binary>>
    next = binary_part(rest, padded, byte_size(rest) - padded)

    case fourcc do
      "EXIF" ->
        orientation = webp_exif_orientation(binary_part(rest, 0, len))

        # The first EXIF chunk, when it is already the minimal one, stays as
        # it is, so stripping twice changes nothing.
        if is_nil(found.orientation) and is_nil(found.kept) and orientation in 2..8 and
             chunk == minimal_webp_exif(orientation) do
          webp_loop(next, %{found | chunks: [chunk | found.chunks], kept: chunk})
        else
          webp_loop(next, %{
            found
            | stripped?: true,
              orientation: found.orientation || orientation
          })
        end

      "XMP " ->
        webp_loop(next, %{found | stripped?: true})

      _ ->
        webp_loop(next, %{found | chunks: [chunk | found.chunks]})
    end
  end

  defp webp_loop(_, _found), do: :error

  # The XMP flag is always cleared; the EXIF flag says whether an EXIF
  # chunk is left.
  defp set_vp8x_flags(<<"VP8X", len::little-32, flags, rest::binary>>, exif?) do
    flags = Bitwise.band(flags, Bitwise.bnot(@webp_xmp_flag ||| @webp_exif_flag))
    flags = if exif?, do: flags ||| @webp_exif_flag, else: flags
    <<"VP8X", len::little-32, flags::8, rest::binary>>
  end

  defp set_vp8x_flags(chunk, _exif?), do: chunk

  defp webp_exif_flag?(<<"VP8X", _len::little-32, flags, _::binary>>),
    do: Bitwise.band(flags, @webp_exif_flag) != 0

  defp webp_exif_flag?(_chunk), do: false
end
