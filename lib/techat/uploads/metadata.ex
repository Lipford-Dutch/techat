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
    after the RIFF data, then writes the RIFF size again and clears the EXIF
    and XMP flags of the `VP8X` header. Every other chunk (`VP8 `, `VP8L`,
    `VP8X`, `ALPH`, `ANIM`, `ANMF`, `ICCP`, unknown ones) is kept verbatim.

  Malformed or truncated images, and any other content type, return
  `:unchanged` so a valid file is never corrupted.

  A file is read into memory whole to strip it, so `strip_file/3` leaves a
  file over #{div(64_000_000, 1_000_000)} MB as it is (`:too_large`); the default upload limit is
  far below that.
  """

  @png_signature <<0x89, "PNG\r\n", 0x1A, "\n">>
  @png_strip_chunks MapSet.new(~w(eXIf tEXt zTXt iTXt tIME))
  @jpeg_strip_markers [0xED, 0xFE]
  @max_ifd_entries 256
  @max_strip_bytes 64_000_000
  # VP8X flags: EXIF 0x08 and XMP 0x04, in the first byte of its data.
  @webp_metadata_flags 0x0C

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
  def exif_orientation(<<"Exif", 0, 0, tiff::binary>>) do
    case tiff do
      <<"II", 42::little-16, offset::little-32, _::binary>> ->
        read_ifd_orientation(tiff, offset, :little)

      <<"MM", 42::big-16, offset::big-32, _::binary>> ->
        read_ifd_orientation(tiff, offset, :big)

      _ ->
        nil
    end
  end

  def exif_orientation(_payload), do: nil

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

  defp minimal_exif_app1(orientation) when orientation in 2..8 do
    payload = <<
      "Exif",
      0,
      0,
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

    <<0xFF, 0xE1, byte_size(payload) + 2::big-16, payload::binary>>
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

    case webp_loop(body, [], false) do
      {:ok, chunks, stripped?} when stripped? or trailing? ->
        chunks = Enum.reverse(chunks)
        chunks = if stripped?, do: Enum.map(chunks, &clear_vp8x_flags/1), else: chunks
        new_size = 4 + IO.iodata_length(chunks)
        {:stripped, [<<"RIFF", new_size::little-32, "WEBP">> | chunks]}

      _ ->
        :unchanged
    end
  end

  defp strip_webp(_), do: :unchanged

  defp webp_loop(<<>>, acc, stripped?), do: {:ok, acc, stripped?}

  defp webp_loop(<<fourcc::binary-size(4), len::little-32, rest::binary>>, acc, stripped?)
       when byte_size(rest) >= len do
    padded = min(len + rem(len, 2), byte_size(rest))
    chunk = <<fourcc::binary, len::little-32, binary_part(rest, 0, padded)::binary>>
    next = binary_part(rest, padded, byte_size(rest) - padded)

    if fourcc in ["EXIF", "XMP "],
      do: webp_loop(next, acc, true),
      else: webp_loop(next, [chunk | acc], stripped?)
  end

  defp webp_loop(_, _acc, _stripped?), do: :error

  defp clear_vp8x_flags(<<"VP8X", len::little-32, flags, rest::binary>>),
    do:
      <<"VP8X", len::little-32, Bitwise.band(flags, Bitwise.bnot(@webp_metadata_flags))::8,
        rest::binary>>

  defp clear_vp8x_flags(chunk), do: chunk
end
