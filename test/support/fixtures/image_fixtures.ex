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

  @doc "A picture in `format` (`:jpeg`, `:png`, `:gif`, `:webp`), as bytes."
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

  defp suffix(:jpeg, opts),
    do: if(opts[:orientation], do: ".jpg[Q=95,keep=exif]", else: ".jpg[Q=95]")

  defp suffix(:png, _opts), do: ".png"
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
