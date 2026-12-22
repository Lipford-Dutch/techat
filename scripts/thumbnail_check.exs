# Checks that a built release can make a thumbnail (#102): libvips loads
# from the release's own files, the four loaders are the only ones allowed,
# a portrait JPEG becomes an upright WebP with no metadata, on Linux and
# macOS the memory a large decode took goes back to the system when it is
# done (the malloc settings in rel/env.sh.eex), and the worker makes ten
# large thumbnails without growing with each (#168). Run inside a release, from
# any folder:
#
#   CHECK_FILE=/path/to/scripts/thumbnail_check.exs \
#     bin/techat eval 'Code.eval_file(System.get_env(Atom.to_string(:CHECK_FILE)))'
#
# (No "!" in the expression: techat.bat on Windows eats it.) Prints one
# line starting "THUMBNAIL CHECK ok" and exits 0, or says what failed and
# exits 1.
import Ecto.Query, only: [from: 2]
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

# A progressive CMYK JPEG keeps every coefficient while it is decoded, 92
# MB for this one; once its job process has gone, the VM must be back near
# where it was. Measured as the resident size the system reports.
rss_mb = fn ->
  case :os.type() do
    {:unix, :linux} ->
      [_, kb] = Regex.run(~r/VmRSS:\s+(\d+)/, File.read!("/proc/self/status"))
      String.to_integer(kb) / 1024

    {:unix, _} ->
      {out, 0} = System.cmd("ps", ["-o", "rss=", "-p", System.pid()])
      String.to_integer(String.trim(out)) / 1024

    _ ->
      nil
  end
end

# Measured after the small JPEG above, so what stays for good (code,
# threads) is counted before, and before the large one is written: its
# encoder holds the coefficients too, and memory a cache kept from that
# is what the decoder would reuse.
before = rss_mb.()

{:ok, plates} = Operation.gaussnoise(4000, 3000, sigma: 30.0, mean: 128.0)
{:ok, plates} = Operation.bandjoin([plates, plates, plates, plates])
{:ok, plates} = Operation.cast(plates, :VIPS_FORMAT_UCHAR)
{:ok, plates} = Operation.copy(plates, interpretation: :VIPS_INTERPRETATION_CMYK)
cmyk = Path.join(dir, "cmyk.jpg")
:ok = Image.write_to_file(plates, cmyk <> "[Q=85,interlace]")

render_in_job = fn ->
  {job, ref} =
    spawn_monitor(fn ->
      {:ok, _} = Vips.render(cmyk, {4000, 3000}, {400, 300}, Thumbnails.budget_pixels())
    end)

  receive do
    {:DOWN, ^ref, :process, ^job, :normal} -> :ok
    {:DOWN, ^ref, :process, ^job, reason} -> fail.("the CMYK JPEG gave #{inspect(reason)}")
  end

  :erlang.garbage_collect()
  Process.sleep(500)
end

render_in_job.()
grew = if before, do: rss_mb.() - before

if grew && grew > 32,
  do: fail.("the VM kept #{round(grew)} MB after a 92 MB progressive JPEG")

kept =
  if grew,
    do: "#{round(grew)} MB kept after a 92 MB progressive JPEG",
    else: "memory not measured"

# Ten of the worst image the default decode budget accepts (a 16
# megapixel progressive JPEG, 48 MB to decode) posted through the worker,
# as a message would be: the VM must not grow with each (#168: v1.4.0's
# worker kept every image until it next collected, about 50 MB each, on
# macOS and Linux alike). Measured on macOS 26.6 (arm64): 117 MB after the
# first, at most 127 MB through ten; v1.4.0 climbed to 375 MB by the fifth.
# The highest reading counts, not the last, as a collection could happen
# to come just before it.
Techat.Release.migrate()
Techat.Release.start()

{:ok, owner} =
  Techat.Accounts.create_first_owner(
    %{"name" => "Check", "email" => "check@example.com", "password" => "check-password-123"},
    :local
  )

scope = Techat.Accounts.Scope.for_member(owner)
{:ok, room} = Techat.Chat.get_room(scope, "general")
{:ok, noise} = Operation.gaussnoise(4000, 4000, mean: 128.0, sigma: 20.0)
{:ok, rgb} = Operation.bandjoin([noise, noise, noise])
{:ok, rgb} = Operation.cast(rgb, :VIPS_FORMAT_UCHAR)
progressive = Path.join(dir, "progressive.jpg")
:ok = Image.write_to_file(rgb, progressive <> "[Q=75,interlace]")

post = fn i ->
  path = Path.join(dir, "p#{i}.jpg")
  File.cp(progressive, path)

  {:ok, message} =
    Techat.Chat.create_message(scope, room, %{"body" => ""}, [%{path: path, name: "p#{i}.jpg"}])

  status = fn status ->
    case Techat.Repo.one(
           from(u in Techat.Uploads.Upload,
             where: u.message_id == ^message.id,
             select: u.thumbnail_status
           )
         ) do
      "pending" ->
        Process.sleep(50)
        status.(status)

      done ->
        done
    end
  end

  if status.(status) != "made", do: fail.("progressive JPEG #{i} got no thumbnail")
  Process.sleep(300)
  rss_mb.()
end

[first | rest] = Enum.map(1..10, post)

series =
  if first do
    highest = Enum.max(rest)

    if highest - first > 32,
      do:
        fail.(
          "the VM grew #{round(highest - first)} MB over ten progressive JPEGs after the first"
        )

    "ten 16 MP progressive JPEGs through the worker grew it #{round(highest - first)} MB after the first"
  else
    "ten 16 MP progressive JPEGs through the worker, memory not measured"
  end

File.rm_rf(dir)

IO.puts(
  "THUMBNAIL CHECK ok: libvips #{Vix.Vips.version()}, 2000x3000 JPEG to a 480x720 WebP " <>
    "in #{ms} ms, libvips peak #{Float.round(Vix.Vips.tracked_get_mem_highwater() / 1_048_576, 1)} MB, " <>
    "SVG refused, #{kept}, #{series}, on #{:erlang.system_info(:system_architecture)}"
)
