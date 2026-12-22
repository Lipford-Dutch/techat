defmodule Techat.Uploads.Thumbnails.Vips do
  @moduledoc """
  The only module that calls libvips (through `vix`). Everything techat asks
  of the library is here, so the work can move to another OS process later
  without touching anything else (`docs/PLAN.md` section 4: a decoder crash
  is in the server's own process for now, a known risk).

  `setup/0` runs once, when `Techat.Uploads.Thumbnailer` starts: only the
  JPEG, PNG, GIF and WebP loaders may run, every loader libvips marks as
  untrusted is blocked (so an SVG named `.jpg` reaches no loader), the
  operation cache is off and libvips uses one thread.

  `render/4` is called only by the thumbnailer's job process. It reads the
  file's header through libvips first, which decodes no pixels, and refuses
  before any decode when libvips's own reading of the size disagrees with
  the size techat read (`Techat.Uploads.FileType`) or passes the pixel
  budget. Then `thumbnail` shrinks it, applies its EXIF orientation to the
  pixels and loads only the first frame of an animation, and the result is
  written as WebP with no metadata at all (`keep=none`).
  """

  alias Vix.Vips.{Image, Operation}

  @loaders ~w(jpegload pngload gifload webpload)

  @doc "Restricts libvips to the four loaders and keeps its memory low. Safe to run again."
  def setup do
    :ok = Vix.Vips.block_untrusted_set(true)
    :ok = Vix.Vips.allow_loaders([:jpeg, :png, :gif, :webp])
    # One thumbnail at a time, never kept: no operation cache, one thread.
    :ok = Vix.Vips.cache_set_max(0)
    :ok = Vix.Vips.cache_set_max_mem(0)
    :ok = Vix.Vips.cache_set_max_files(0)
    :ok = Vix.Vips.concurrency_set(1)
    :ok
  end

  @doc """
  A thumbnail of the image at `path` no larger than `{width, height}`, as
  `{:ok, %{data: webp, width: w, height: h, animated: boolean}}`, or
  `{:error, reason}`. `expected` is the size techat read from the header
  (as shown, after orientation); `budget` the most pixels a frame may have.
  `notify` is sent `{:thumbnail_evaluating, self(), image}` before the
  pixels are computed, so a timeout can stop the work (`Vix.Vips.Image.kill/1`).
  """
  def render(path, {ew, eh} = _expected, {width, height}, budget, notify \\ nil) do
    with {:ok, header} <- header(path),
         :ok <- same_size(header, {ew, eh}),
         :ok <- within(header, budget),
         {:ok, thumb} <-
           Operation.thumbnail(path, width, height: height, size: :VIPS_SIZE_DOWN),
         _ = notify && send(notify, {:thumbnail_evaluating, self(), thumb}),
         {:ok, data} <- Image.write_to_buffer(thumb, ".webp[Q=80,keep=none]") do
      {:ok,
       %{
         data: data,
         width: Image.width(thumb),
         height: Image.height(thumb),
         animated: header.pages > 1
       }}
    else
      {:error, reason} when is_atom(reason) -> {:error, reason}
      {:error, _message} -> {:error, :decode_error}
    end
  end

  # The header only: libvips opens the file lazily, so this decodes no
  # pixels. A loader outside the four (blocked anyway) is not an image.
  defp header(path) do
    with {:ok, image} <- Image.new_from_file(path),
         {:ok, loader} when loader in @loaders <- Image.header_value(image, "vips-loader") do
      pages =
        case Image.header_value(image, "n-pages") do
          {:ok, n} when is_integer(n) and n > 0 -> n
          _ -> 1
        end

      {:ok, %{width: Image.width(image), height: Image.height(image), pages: pages}}
    else
      {:ok, _other_loader} -> {:error, :not_image}
      {:error, _} -> {:error, :not_image}
    end
  end

  # libvips reports the size as stored; techat's is as shown, so a quarter
  # turn trades the two.
  defp same_size(%{width: w, height: h}, {ew, eh}) do
    if {w, h} == {ew, eh} or {w, h} == {eh, ew}, do: :ok, else: {:error, :size_mismatch}
  end

  defp within(%{width: w, height: h}, budget) do
    if w * h <= budget, do: :ok, else: {:error, :too_large}
  end

  @doc "Stops the evaluation of an image another process is computing."
  def kill(image), do: Image.kill(image)

  @doc "The loader names `render/5` accepts."
  def loaders, do: @loaders
end
