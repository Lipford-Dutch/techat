defmodule Techat.Uploads.Metadata do
  @moduledoc """
  Pure-Elixir, zero-dependency metadata stripping for uploaded JPEG and PNG
  images. Removes metadata segments and chunks that commonly carry GPS
  coordinates, camera details, author names, comments or timestamps while
  keeping image data and color profiles intact without re-encoding pixels.

  * **JPEG:** strips `APP1` (EXIF/XMP, marker `0xE1`), `APP13` (IPTC/Photoshop,
    marker `0xED`), and `COM` (comment, marker `0xFE`), plus any trailing bytes
    after `EOI`. Preserves `SOI`, `APP0` (JFIF), `APP2` (ICC color profile),
    `DQT`, `DHT`, `SOF*`, `DRI`, `SOS` scan data (including progressive
    multi-scan JPEGs) and `EOI`. Because this is pure segment stripping without
    pixel re-encoding, EXIF orientation tags in `APP1` are removed along with
    the rest of `APP1`.
  * **PNG:** strips `eXIf`, `tEXt`, `zTXt`, `iTXt` and `tIME` ancillary chunks,
    plus any trailing bytes after `IEND`. Preserves `IHDR`, `PLTE`, `IDAT`,
    `IEND`, `tRNS`, `gAMA`, `cHRM`, `sRGB`, `iCCP`, `pHYs` and other chunks
    verbatim (so their CRCs remain exact).

  Malformed or truncated images, and any other content type, return
  `:unchanged` so a valid file is never corrupted.
  """

  @png_signature <<0x89, "PNG\r\n", 0x1A, "\n">>
  @png_strip_chunks MapSet.new(~w(eXIf tEXt zTXt iTXt tIME))
  @jpeg_strip_markers [0xE1, 0xED, 0xFE]

  @doc """
  Strips metadata from `data` for `"image/jpeg"` or `"image/png"`.

  Returns `{:stripped, iodata}` when metadata was removed, or `:unchanged`
  when there was nothing to remove, the content type is not JPEG/PNG, or the
  input is not a structurally valid JPEG/PNG.
  """
  def strip(data, "image/jpeg") when is_binary(data), do: strip_jpeg(data)
  def strip(data, "image/png") when is_binary(data), do: strip_png(data)
  def strip(_data, _content_type), do: :unchanged

  @doc """
  Reads `path` and strips metadata if `content_type` is `"image/jpeg"` or
  `"image/png"`. Returns `{:stripped, iodata}`, `:unchanged`, or
  `{:error, reason}` if the file cannot be read.
  """
  def strip_file(path, content_type) when content_type in ["image/jpeg", "image/png"] do
    case File.read(path) do
      {:ok, data} -> strip(data, content_type)
      {:error, reason} -> {:error, reason}
    end
  end

  def strip_file(_path, _content_type), do: :unchanged

  ## JPEG

  defp strip_jpeg(<<0xFF, 0xD8, rest::binary>>) do
    case jpeg_loop(rest, [<<0xFF, 0xD8>>], false) do
      {:ok, chunks, true} -> {:stripped, Enum.reverse(chunks)}
      _ -> :unchanged
    end
  end

  defp strip_jpeg(_), do: :unchanged

  # Skip leading 0xFF fill bytes before a marker.
  defp jpeg_loop(<<0xFF, 0xFF, rest::binary>>, acc, stripped?),
    do: jpeg_loop(<<0xFF, rest::binary>>, acc, stripped?)

  # EOI: end of image. Discard any trailing bytes after EOI.
  defp jpeg_loop(<<0xFF, 0xD9, trailing::binary>>, acc, stripped?) do
    {:ok, [<<0xFF, 0xD9>> | acc], stripped? or byte_size(trailing) > 0}
  end

  # Standalone markers without a length field (TEM, RST0..RST7, nested SOI).
  defp jpeg_loop(<<0xFF, marker, rest::binary>>, acc, stripped?)
       when marker in 0xD0..0xD8 or marker == 0x01 do
    jpeg_loop(rest, [<<0xFF, marker>> | acc], stripped?)
  end

  # SOS (Start of Scan): header with length, followed by entropy-coded data
  # until the next non-stuffed, non-restart 0xFF marker.
  defp jpeg_loop(<<0xFF, 0xDA, len::16, rest::binary>>, acc, stripped?)
       when len >= 2 and byte_size(rest) >= len - 2 do
    payload_len = len - 2
    header = <<0xFF, 0xDA, len::16, binary_part(rest, 0, payload_len)::binary>>

    case scan_entropy(rest, payload_len, payload_len) do
      {:ok, scan_data, next_rest} ->
        jpeg_loop(next_rest, [scan_data, header | acc], stripped?)

      :error ->
        :error
    end
  end

  # Metadata segments to strip: APP1 (EXIF/XMP), APP13 (IPTC), COM (comment).
  defp jpeg_loop(<<0xFF, marker, len::16, rest::binary>>, acc, _stripped?)
       when marker in @jpeg_strip_markers and len >= 2 and byte_size(rest) >= len - 2 do
    payload_len = len - 2
    next_rest = binary_part(rest, payload_len, byte_size(rest) - payload_len)
    jpeg_loop(next_rest, acc, true)
  end

  # Any other marker with a 2-byte length (APP0, APP2 ICC, DQT, DHT, SOF*, DRI, ...):
  # preserve verbatim.
  defp jpeg_loop(<<0xFF, marker, len::16, rest::binary>>, acc, stripped?)
       when marker not in [0x00, 0xFF] and len >= 2 and byte_size(rest) >= len - 2 do
    payload_len = len - 2
    segment = <<0xFF, marker, len::16, binary_part(rest, 0, payload_len)::binary>>
    next_rest = binary_part(rest, payload_len, byte_size(rest) - payload_len)
    jpeg_loop(next_rest, [segment | acc], stripped?)
  end

  defp jpeg_loop(_, _acc, _stripped?), do: :error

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
end
