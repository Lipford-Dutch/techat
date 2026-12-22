defmodule Techat.ImageFixtures do
  @moduledoc """
  Real images for thumbnail tests, drawn with libvips so the repository
  carries no picture files. Each is a `width` by `height` picture whose four
  quarters are red (top left), green (top right), blue (bottom left) and
  white (bottom right) as stored, so a corner pixel shows which way up it
  is. Test code only: the app calls libvips in `Techat.Uploads.Thumbnails.Vips`.
  """
  alias Vix.Vips.{Image, MutableImage, Operation}

  @red [255, 0, 0]
  @green [0, 255, 0]
  @blue [0, 0, 255]
  @white [255, 255, 255]

  @doc "The color of each quarter as stored."
  def quarters, do: %{tl: @red, tr: @green, bl: @blue, br: @white}

  @doc """
  A picture in `format` (`:jpeg`, `:png`, `:gif`, `:webp`), as bytes.
  Options: `orientation` (EXIF, JPEG and WebP), `progressive: true` (JPEG)
  and `interlaced: true` (PNG, Adam7).
  """
  def image(format, width \\ 64, height \\ 32, opts \\ []) do
    image = quartered(width, height)

    image =
      case opts[:orientation] do
        nil -> image
        o -> set(image, "orientation", :gint, o)
      end

    {:ok, bytes} = Image.write_to_buffer(image, suffix(format, opts))
    bytes
  end

  @doc "An animated GIF of `frames` frames."
  def animated_gif(width \\ 32, height \\ 16, frames \\ 3) do
    frame = quartered(width, height)
    # Frames that differ, so the encoder keeps every one.
    {:ok, inverted} = Operation.invert(frame)
    {:ok, inverted} = Operation.cast(inverted, :VIPS_FORMAT_UCHAR)
    images = for i <- 1..frames, do: if(rem(i, 2) == 1, do: frame, else: inverted)
    {:ok, tall} = Operation.arrayjoin(images, across: 1)
    tall = set(tall, "page-height", :gint, height)
    tall = set(tall, "n-pages", :gint, frames)
    {:ok, bytes} = Image.write_to_buffer(tall, ".gif")
    bytes
  end

  # A progressive one as photos usually are: 4:2:0, which libvips leaves
  # off at Q=90 and above unless asked.
  defp suffix(:jpeg, opts) do
    exif = if opts[:orientation], do: ",keep=exif", else: ""
    progressive = if opts[:progressive], do: ",interlace,subsample_mode=on", else: ""
    ".jpg[Q=95#{exif}#{progressive}]"
  end

  defp suffix(:png, opts), do: if(opts[:interlaced], do: ".png[interlace]", else: ".png")
  defp suffix(:gif, _opts), do: ".gif"

  defp suffix(:webp, opts),
    do: if(opts[:orientation], do: ".webp[lossless,keep=exif]", else: ".webp[lossless]")

  defp quartered(width, height) do
    hw = div(width, 2)
    hh = div(height, 2)
    top = join(block(hw, hh, @red), block(width - hw, hh, @green))
    bottom = join(block(hw, height - hh, @blue), block(width - hw, height - hh, @white))
    {:ok, image} = Operation.join(top, bottom, :VIPS_DIRECTION_VERTICAL)
    {:ok, image} = Operation.copy(image, interpretation: :VIPS_INTERPRETATION_sRGB)
    image
  end

  defp block(w, h, [r, g, b]) do
    {:ok, black} = Operation.black(w, h, bands: 3)
    {:ok, colored} = Operation.linear(black, [1.0, 1.0, 1.0], [r * 1.0, g * 1.0, b * 1.0])
    {:ok, colored} = Operation.cast(colored, :VIPS_FORMAT_UCHAR)
    colored
  end

  defp join(a, b) do
    {:ok, joined} = Operation.join(a, b, :VIPS_DIRECTION_HORIZONTAL)
    joined
  end

  defp set(image, name, type, value) do
    {:ok, image} = Image.mutate(image, fn m -> MutableImage.set(m, name, type, value) end)
    image
  end

  @doc """
  A 16-bit RGBA PNG, Adam7 interlaced, of `width` by `height` transparent
  black pixels: valid to the last byte, and small, since zeros compress
  well (7071 by 7071 is about 400 KB). Decoding it whole takes width times
  height times 8 bytes. Written here a pass at a time, so making it holds
  little memory.
  """
  def interlaced_png16(width, height) do
    z = :zlib.open()
    :ok = :zlib.deflateInit(z, 9)

    # Each Adam7 pass: its rows, each a filter byte and 8 bytes a pixel,
    # all zero.
    idat =
      for {x0, y0, dx, dy} <- [
            {0, 0, 8, 8},
            {4, 0, 8, 8},
            {0, 4, 4, 8},
            {2, 0, 4, 4},
            {0, 2, 2, 4},
            {1, 0, 2, 2},
            {0, 1, 1, 2}
          ],
          columns = pass_length(width, x0, dx),
          rows = pass_length(height, y0, dy),
          columns > 0 and rows > 0 do
        deflate_zeros(z, rows * (1 + columns * 8))
      end

    last = :zlib.deflate(z, <<>>, :finish)
    :zlib.deflateEnd(z)
    :zlib.close(z)

    ihdr = <<width::32, height::32, 16, 6, 0, 0, 1>>

    IO.iodata_to_binary([
      <<0x89, "PNG\r\n", 0x1A, "\n">>,
      png_chunk("IHDR", ihdr),
      png_chunk("IDAT", IO.iodata_to_binary([idat, last])),
      png_chunk("IEND", <<>>)
    ])
  end

  defp pass_length(size, start, step) when size > start, do: div(size - start + step - 1, step)
  defp pass_length(_size, _start, _step), do: 0

  @zeros :binary.copy(<<0>>, 1_048_576)

  defp deflate_zeros(z, n) when n > byte_size(@zeros),
    do: [:zlib.deflate(z, @zeros) | deflate_zeros(z, n - byte_size(@zeros))]

  defp deflate_zeros(z, n), do: :zlib.deflate(z, binary_part(@zeros, 0, n))

  defp png_chunk(type, data),
    do: [<<byte_size(data)::32>>, type, data, <<:erlang.crc32(type <> data)::32>>]

  @doc """
  A progressive CMYK JPEG whose frame header says `width` by `height`. Its
  scans are those of a 64 by 64 picture, so the file is small, but a
  decoder sets aside every coefficient for the size the header gives
  before it reads a scan: for 7071 by 7071, 8 bytes a pixel, 400 MB.
  """
  def progressive_cmyk_jpeg(width, height) do
    {:ok, black} = Operation.black(64, 64, bands: 4)
    {:ok, plates} = Operation.linear(black, [1.0], [40.0, 80.0, 120.0, 160.0])
    {:ok, plates} = Operation.cast(plates, :VIPS_FORMAT_UCHAR)
    {:ok, plates} = Operation.copy(plates, interpretation: :VIPS_INTERPRETATION_CMYK)
    {:ok, bytes} = Image.write_to_buffer(plates, ".jpg[Q=90,interlace]")
    # The progressive frame header: FF C2, length, precision, height, width.
    {at, 2} = :binary.match(bytes, <<0xFF, 0xC2>>)
    <<64::16, 64::16>> = binary_part(bytes, at + 5, 4)
    rest = binary_part(bytes, at + 9, byte_size(bytes) - at - 9)
    <<binary_part(bytes, 0, at + 5)::binary, height::16, width::16, rest::binary>>
  end

  @doc "Decodes image bytes: `{width, height, top_left_rgb}`."
  def decode(bytes) do
    {:ok, image} = Image.new_from_buffer(bytes)
    {:ok, pixel} = Operation.getpoint(image, 2, 2)
    {Image.width(image), Image.height(image), pixel |> Enum.take(3) |> Enum.map(&round/1)}
  end

  @doc "True when two colors are within `slack` on every channel (JPEG is lossy)."
  def close?(a, b, slack \\ 40),
    do: Enum.zip(a, b) |> Enum.all?(fn {x, y} -> abs(x - y) <= slack end)
end
