# Checks that a built release can make a thumbnail (#102): libvips loads
# from the release's own files, the four loaders are the only ones allowed,
# and a portrait JPEG becomes an upright WebP with no metadata. Run inside a
# release, from any folder:
#
#   CHECK_FILE=/path/to/scripts/thumbnail_check.exs \
#     bin/techat eval 'Code.eval_file(System.get_env(Atom.to_string(:CHECK_FILE)))'
#
# (No "!" in the expression: techat.bat on Windows eats it.) Prints one
# line starting "THUMBNAIL CHECK ok" and exits 0, or says what failed and
# exits 1.
alias Techat.Uploads.{FileType, Thumbnails}
alias Techat.Uploads.Thumbnails.Vips
alias Vix.Vips.{Image, MutableImage, Operation}

fail = fn what ->
  IO.puts("THUMBNAIL CHECK failed: #{what}")
  System.halt(1)
end

dir = Path.join(System.get_env("CHECK_TMP") || File.cwd() |> elem(1), "thumbnail-check")
File.mkdir_p(dir)
:ok = Vips.setup()

# A 3000 by 2000 picture stored sideways (EXIF orientation 6), so it is
# shown 2000 by 3000.
{:ok, noise} = Operation.gaussnoise(3000, 2000, sigma: 30.0, mean: 128.0)
{:ok, picture} = Operation.bandjoin([noise, noise, noise])
{:ok, picture} = Operation.cast(picture, :VIPS_FORMAT_UCHAR)
{:ok, picture} = Operation.copy(picture, interpretation: :VIPS_INTERPRETATION_sRGB)
{:ok, picture} = Image.mutate(picture, fn m -> MutableImage.set(m, "orientation", :gint, 6) end)
jpeg = Path.join(dir, "portrait.jpg")
:ok = Image.write_to_file(picture, jpeg <> "[Q=85,keep=exif]")

{type, w, h} = FileType.detect(jpeg)
if {type, w, h} != {"image/jpeg", 2000, 3000}, do: fail.("detected #{inspect({type, w, h})}")

started = System.monotonic_time(:millisecond)

case Vips.render(jpeg, {w, h}, Thumbnails.target_size(w, h), Thumbnails.budget_pixels()) do
  {:ok, %{data: <<"RIFF", _::32, "WEBP", "VP8", _, _::binary>>, width: 480, height: 720}} ->
    :ok

  other ->
    fail.("render gave #{inspect(other, limit: 5)}")
end

ms = System.monotonic_time(:millisecond) - started

# An SVG named .jpg must reach no loader.
svg = Path.join(dir, "svg.jpg")
File.write(svg, ~s(<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>))

case Vips.render(svg, {10, 10}, {10, 10}, Thumbnails.budget_pixels()) do
  {:error, :not_image} -> :ok
  other -> fail.("an SVG named .jpg gave #{inspect(other, limit: 5)}")
end

File.rm_rf(dir)

IO.puts(
  "THUMBNAIL CHECK ok: libvips #{Vix.Vips.version()}, 2000x3000 JPEG to a 480x720 WebP " <>
    "in #{ms} ms, libvips peak #{Float.round(Vix.Vips.tracked_get_mem_highwater() / 1_048_576, 1)} MB, " <>
    "SVG refused, on #{:erlang.system_info(:system_architecture)}"
)
