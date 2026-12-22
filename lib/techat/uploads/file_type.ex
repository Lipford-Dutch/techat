defmodule Techat.Uploads.FileType do
  @moduledoc """
  Decides what a file is from its first bytes, never from its name or what
  the browser claimed. Knows the four image types techat shows (PNG, JPEG,
  GIF and WebP) and reads their width and height from the header. An HEIC
  or HEIF photo is `image/heic`, so it can be refused (`Techat.Uploads`);
  anything else is `application/octet-stream`.

  Only the first #{div(65_536, 1024)} KB are read. Every parser here matches
  on the rest of the binary it was given (a sub-binary, never a copy) and
  moves forward at least one byte per step, so its work is bounded by the
  length of its input whatever the bytes say. An image whose size is not
  found in what was read is that image with an unknown size.

  The size is the one the picture is shown at: a JPEG or WebP whose EXIF
  orientation is 5 to 8 is turned a quarter, so its width and height trade
  places. A WebP keeps EXIF after the image data, so for one whose `VP8X`
  header says it has EXIF, the file's chunk headers are walked (at most
  1,000 of them, 8 bytes each) to find it.
  """

  @images ~w(image/png image/jpeg image/gif image/webp)

  # JPEG keeps its size in a frame header that can follow metadata blocks.
  # Most photos put it well inside this; one that does not keeps its type.
  @read_bytes 65_536

  # The most WebP chunk headers walked to find one chunk.
  @webp_max_chunks 1_000

  @doc "The content types served inline as images."
  def image_types, do: @images

  @doc "How many bytes of a file are read to decide its type."
  def read_bytes, do: @read_bytes

  @doc """
  The type and size of the file at `path`, as `{content_type, width, height}`.
  Width and height are nil when not found.
  """
  def detect(path) do
    case File.open(path, [:read, :binary], &detect_open/1) do
      {:ok, found} -> found
      _ -> {"application/octet-stream", nil, nil}
    end
  end

  defp detect_open(io) do
    case IO.binread(io, @read_bytes) do
      <<"RIFF", _::little-32, "WEBP", rest::binary>> ->
        # A WebP keeps its EXIF chunk after the image data, often past the
        # bytes read here: walk the chunk headers of the file itself.
        {w, h} = webp_size(rest)
        displayed("image/webp", w, h, webp_orientation(&pread(io, &1, &2)))

      data when is_binary(data) ->
        detect_binary(data)

      _ ->
        other()
    end
  end

  @doc """
  What a decoder needs to know about the image at `path` before it reads
  the pixels, from the same first bytes `detect/1` reads, or nil when they
  are not found:

  - PNG: `%{format: :png, interlaced: boolean, channels: n, sample_bytes: 1 | 2}`,
    channels as a decoder hands them out (a palette counts as four);
  - JPEG: `%{format: :jpeg, sequential: boolean, width: w, height: h,
    components: [{h_sampling, v_sampling}]}`, the coded size, and
    `sequential` true only for a baseline or extended sequential frame
    (SOF0, SOF1), which a decoder reads a strip at a time;
  - GIF: `%{format: :gif}`;
  - WebP: `%{format: :webp, coding: :lossy | :lossless | :alpha | :animated}`,
    from the first image chunk and, in an extended WebP, its flags.
  """
  def decoding(path) do
    case File.open(path, [:read, :binary], &decoding_open/1) do
      {:ok, facts} -> facts
      _ -> nil
    end
  end

  defp decoding_open(io) do
    case IO.binread(io, @read_bytes) do
      <<0x89, "PNG\r\n", 0x1A, "\n", _len::32, "IHDR", _w::32, _h::32, depth, color, _compression,
        _filter, interlace, _::binary>> ->
        png_facts(depth, color, interlace)

      <<"GIF8", v, "a", _::binary>> when v in [?7, ?9] ->
        %{format: :gif}

      <<"RIFF", _::little-32, "WEBP", _::binary>> ->
        webp_facts(&pread(io, &1, &2))

      <<0xFF, 0xD8, 0xFF, _::binary>> = data ->
        jpeg_facts(jpeg_frame(binary_part(data, 2, byte_size(data) - 2)))

      _ ->
        nil
    end
  end

  # Colour types 0 (grey), 2 (RGB), 3 (palette), 4 (grey and alpha) and 6
  # (RGBA); a palette is expanded to RGB or RGBA when decoded.
  @png_channels %{0 => 1, 2 => 3, 3 => 4, 4 => 2, 6 => 4}

  defp png_facts(depth, color, interlace) when is_map_key(@png_channels, color) do
    %{
      format: :png,
      interlaced: interlace == 1,
      channels: Map.fetch!(@png_channels, color),
      sample_bytes: if(depth == 16, do: 2, else: 1)
    }
  end

  defp png_facts(_depth, _color, _interlace), do: nil

  defp jpeg_facts({marker, <<_precision, h::16, w::16, n, rest::binary>>})
       when n in 1..4 and byte_size(rest) >= n * 3 and w > 0 and h > 0 do
    components =
      for <<_id, hs::4, vs::4, _table <- binary_part(rest, 0, n * 3)>>,
        do: {max(hs, 1), max(vs, 1)}

    %{
      format: :jpeg,
      sequential: marker in [0xC0, 0xC1],
      width: w,
      height: h,
      components: components
    }
  end

  defp jpeg_facts(_), do: nil

  # The frame header's marker and payload, walking the segments as
  # `jpeg_segments/2` does (each step consumes at least one byte).
  defp jpeg_frame(<<0xFF, rest::binary>>), do: jpeg_frame_marker(rest)
  defp jpeg_frame(_), do: nil

  defp jpeg_frame_marker(<<0xFF, rest::binary>>), do: jpeg_frame_marker(rest)

  defp jpeg_frame_marker(<<marker, len::16, rest::binary>>)
       when marker in 0xC0..0xCF and marker not in [0xC4, 0xC8, 0xCC] and len >= 2 and
              byte_size(rest) >= len - 2,
       do: {marker, binary_part(rest, 0, len - 2)}

  defp jpeg_frame_marker(<<marker, rest::binary>>) when marker in 0xD0..0xD8 or marker == 0x01,
    do: jpeg_frame(rest)

  defp jpeg_frame_marker(<<_marker, len::16, rest::binary>>)
       when len >= 2 and byte_size(rest) >= len - 2,
       do: jpeg_frame(binary_part(rest, len - 2, byte_size(rest) - (len - 2)))

  defp jpeg_frame_marker(_), do: nil

  # A simple WebP is one image chunk; an extended one (VP8X) says in its
  # flags whether it is animated or has alpha, and its image chunk follows
  # other chunks (ICCP), found by the same bounded walk as the EXIF.
  defp webp_facts(read) do
    coding =
      case read.(12, 9) do
        <<"VP8 ", _::binary>> ->
          :lossy

        <<"VP8L", _::binary>> ->
          :lossless

        <<"VP8X", _len::little-32, flags>> ->
          cond do
            Bitwise.band(flags, 0x02) != 0 -> :animated
            webp_find_chunk(read, 12, ["VP8L"], @webp_max_chunks) -> :lossless
            Bitwise.band(flags, 0x10) != 0 -> :alpha
            true -> :lossy
          end

        _ ->
          nil
      end

    if coding, do: %{format: :webp, coding: coding}
  end

  # True when a chunk named one of `names` comes before the first image
  # chunk (VP8 or VP8L), walking at most `left` chunk headers.
  defp webp_find_chunk(_read, _at, _names, 0), do: false

  defp webp_find_chunk(read, at, names, left) do
    case read.(at, 8) do
      <<fourcc::binary-size(4), len::little-32>> ->
        cond do
          fourcc in names -> true
          fourcc in ["VP8 ", "VP8L"] -> false
          true -> webp_find_chunk(read, at + 8 + len + rem(len, 2), names, left - 1)
        end

      _ ->
        false
    end
  end

  defp pread(io, at, length) do
    case :file.pread(io, at, length) do
      {:ok, data} -> data
      _ -> <<>>
    end
  end

  @doc "Like `detect/1`, for bytes already in memory. Reads at most the first #{@read_bytes}."
  def detect_binary(data) when is_binary(data) do
    data = if byte_size(data) > @read_bytes, do: binary_part(data, 0, @read_bytes), else: data

    case data do
      <<0x89, "PNG\r\n", 0x1A, "\n", _len::32, "IHDR", w::32, h::32, _::binary>> ->
        {"image/png", positive(w), positive(h)}

      <<0x89, "PNG\r\n", 0x1A, "\n", _::binary>> ->
        {"image/png", nil, nil}

      <<"GIF8", v, "a", w::little-16, h::little-16, _::binary>> when v in [?7, ?9] ->
        {"image/gif", positive(w), positive(h)}

      <<"GIF8", v, "a", _::binary>> when v in [?7, ?9] ->
        {"image/gif", nil, nil}

      <<"RIFF", _size::little-32, "WEBP", rest::binary>> ->
        {w, h} = webp_size(rest)
        displayed("image/webp", w, h, webp_orientation(&slice(data, &1, &2)))

      <<0xFF, 0xD8, 0xFF, _::binary>> ->
        {w, h} = jpeg_segments(binary_part(data, 2, byte_size(data) - 2), nil)
        {"image/jpeg", w, h}

      <<size::32, "ftyp", major::binary-size(4), _minor::32, rest::binary>>
      when size >= 16 and size <= 4096 ->
        compatible = binary_part(rest, 0, min(byte_size(rest), size - 16))
        if heic?(major, compatible), do: {"image/heic", nil, nil}, else: other()

      _ ->
        other()
    end
  end

  defp other, do: {"application/octet-stream", nil, nil}

  # HEIC and HEIF (what an iPhone takes): an ISO media file whose brand is
  # one of HEIF's. `mif1` and `msf1` are generic image brands that AVIF uses
  # too, so they count only beside an HEVC brand.
  @heic_brands ~w(heic heix hevc hevx heim heis hevm hevs heif)
  @generic_brands ~w(mif1 msf1)

  defp heic?(major, compatible) do
    brands = for <<brand::binary-size(4) <- compatible>>, do: brand

    major in @heic_brands or
      (major in @generic_brands and Enum.any?(brands, &(&1 in @heic_brands)))
  end

  # Lossy, lossless and extended WebP keep the size in different places.
  defp webp_size(
         <<"VP8 ", _len::32, _frame::24, 0x9D, 0x01, 0x2A, w::little-16, h::little-16, _::binary>>
       ),
       do: {positive(Bitwise.band(w, 0x3FFF)), positive(Bitwise.band(h, 0x3FFF))}

  defp webp_size(<<"VP8L", _len::32, 0x2F, bits::little-32, _::binary>>) do
    w = Bitwise.band(bits, 0x3FFF) + 1
    h = Bitwise.band(Bitwise.bsr(bits, 14), 0x3FFF) + 1
    {w, h}
  end

  defp webp_size(<<"VP8X", _len::32, _flags::32, w::little-24, h::little-24, _::binary>>),
    do: {w + 1, h + 1}

  defp webp_size(_), do: {nil, nil}

  # Orientations 5..8 turn the picture a quarter, so width and height trade.
  defp displayed(type, w, h, orientation) when orientation in 5..8, do: {type, h, w}
  defp displayed(type, w, h, _orientation), do: {type, w, h}

  # The EXIF orientation of an extended WebP (one with VP8X whose EXIF flag
  # is set), from its first EXIF chunk. `read.(at, length)` gives the bytes
  # at an offset, fewer at the end. Each step moves past a whole chunk, at
  # most @webp_max_chunks of them, so the walk is bounded whatever the
  # sizes say (@webp_max_chunks, at the top).
  @webp_exif_read 4_096

  defp webp_orientation(read) do
    case read.(12, 9) do
      <<"VP8X", _len::little-32, flags>> when Bitwise.band(flags, 0x08) != 0 ->
        webp_find_exif(read, 12, @webp_max_chunks)

      _ ->
        nil
    end
  end

  defp webp_find_exif(_read, _at, 0), do: nil

  defp webp_find_exif(read, at, left) do
    case read.(at, 8) do
      <<"EXIF", len::little-32>> ->
        read.(at + 8, min(len, @webp_exif_read))
        |> Techat.Uploads.Metadata.webp_exif_orientation()

      <<_fourcc::binary-size(4), len::little-32>> ->
        webp_find_exif(read, at + 8 + len + rem(len, 2), left - 1)

      _ ->
        nil
    end
  end

  defp slice(data, at, _length) when at >= byte_size(data), do: <<>>

  defp slice(data, at, length),
    do: binary_part(data, at, min(length, byte_size(data) - at))

  # The JPEG segments after the start marker. Each is 0xFF, then any number
  # of 0xFF fill bytes, then a marker byte; most markers carry a two-byte
  # length. Every clause consumes at least one byte of what it was given.
  defp jpeg_segments(<<0xFF, rest::binary>>, orientation), do: jpeg_marker(rest, orientation)
  defp jpeg_segments(_, _orientation), do: {nil, nil}

  # Fill bytes before a marker.
  defp jpeg_marker(<<0xFF, rest::binary>>, orientation), do: jpeg_marker(rest, orientation)

  # A frame header (SOF0 to SOF15, less the three that are not frames)
  # holds the coded height and width; orientations 5..8 transpose them.
  defp jpeg_marker(<<marker, _len::16, _precision, h::16, w::16, _::binary>>, orientation)
       when marker in 0xC0..0xCF and marker not in [0xC4, 0xC8, 0xCC] do
    if orientation in 5..8,
      do: {positive(h), positive(w)},
      else: {positive(w), positive(h)}
  end

  # Markers that stand alone, without a length.
  defp jpeg_marker(<<marker, rest::binary>>, orientation)
       when marker in 0xD0..0xD8 or marker == 0x01,
       do: jpeg_segments(rest, orientation)

  # APP1 may hold an EXIF orientation tag before the frame header.
  defp jpeg_marker(<<0xE1, len::16, rest::binary>>, orientation)
       when len >= 2 and byte_size(rest) >= len - 2 do
    payload_len = len - 2

    orientation =
      orientation || Techat.Uploads.Metadata.exif_orientation(binary_part(rest, 0, payload_len))

    jpeg_segments(binary_part(rest, payload_len, byte_size(rest) - payload_len), orientation)
  end

  # Any other segment: skip its length. `binary_part/3` makes a sub-binary,
  # not a copy.
  defp jpeg_marker(<<_marker, len::16, rest::binary>>, orientation)
       when len >= 2 and byte_size(rest) >= len - 2,
       do: jpeg_segments(binary_part(rest, len - 2, byte_size(rest) - (len - 2)), orientation)

  defp jpeg_marker(_, _orientation), do: {nil, nil}

  defp positive(n) when is_integer(n) and n > 0, do: n
  defp positive(_), do: nil
end
