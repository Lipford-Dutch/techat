# Spike for #102 (not for merge). Run inside a built release:
#
#   PROBE_DIR=spike/102-images bin/techat eval 'Code.eval_file(Path.join(System.fetch_env!("PROBE_DIR"), "probe.exs"))'
#
# Prints one line per check. Every check is wrapped, so one failure does not
# hide the others. Writes its generated images to PROBE_TMP (or the system
# temp folder).
alias Vix.Vips
alias Vix.Vips.{Image, Operation}

dir = System.fetch_env!("PROBE_DIR")
fixtures = Path.join(dir, "fixtures")
tmp = System.get_env("PROBE_TMP") || System.tmp_dir!()
File.mkdir_p!(tmp)

say = fn label, value -> IO.puts("PROBE #{label}: #{inspect(value, limit: :infinity, printable_limit: 600)}") end

check = fn label, fun ->
  t0 = System.monotonic_time(:millisecond)

  result =
    try do
      fun.()
    rescue
      e -> {:raised, Exception.message(e)}
    catch
      kind, reason -> {kind, reason}
    end

  ms = System.monotonic_time(:millisecond) - t0
  hw = Float.round(Vips.tracked_get_mem_highwater() / 1_048_576, 1)
  say.("#{label} (#{ms} ms, libvips highwater #{hw} MB)", result)
  result
end

thumb = fn path, opts ->
  with {:ok, t} <- Operation.thumbnail(path, 512, [height: 512, size: :VIPS_SIZE_DOWN] ++ opts),
       {:ok, bin} <- Image.write_to_buffer(t, ".jpg[Q=80,keep=none]") do
    {:ok, Image.width(t), Image.height(t), byte_size(bin)}
  end
end

say.("os", {:os.type(), :erlang.system_info(:system_architecture) |> to_string()})
say.("libvips", Vips.version())
say.("loaders", Vips.loader_formats() |> Map.keys() |> Enum.sort())

untrusted =
  for {n, f} <- Vix.Nif.nif_vips_operation_list(), :untrusted in f, String.contains?(n, "load"),
      do: n

say.("untrusted loaders", Enum.sort(untrusted))

# Photo-like JPEGs (gradient + noise), EXIF orientation 6, made here so the
# repository carries no large files.
make = fn name, w, h ->
  path = Path.join(tmp, "#{name}.jpg")

  {:ok, noise} = Operation.gaussnoise(w, h, sigma: 40.0, mean: 128.0)
  {:ok, xy} = Operation.xyz(w, h)
  {:ok, g} = Operation.linear(xy, [255 / w, 255 / h], [0.0, 0.0])
  {:ok, g1} = Operation.extract_band(g, 0)
  {:ok, g2} = Operation.extract_band(g, 1)
  {:ok, mixed} = Operation.bandjoin([g1, g2, noise])
  {:ok, img} = Operation.cast(mixed, :VIPS_FORMAT_UCHAR)
  {:ok, img} = Operation.copy(img, interpretation: :VIPS_INTERPRETATION_sRGB)
  {:ok, img} = Image.mutate(img, fn m -> Vix.Vips.MutableImage.set(m, "orientation", :gint, 6) end)
  :ok = Image.write_to_file(img, path <> "[Q=90]")
  {path, File.stat!(path).size}
end

{p12, s12} = make.("12mp", 4000, 3000)
{p48, s48} = make.("48mp", 8000, 6000)
say.("made", %{"12mp.jpg" => s12, "48mp.jpg" => s48})

check.("thumbnail 12 MP JPEG, orientation 6 (expect 384x512)", fn -> thumb.(p12, []) end)
check.("thumbnail 48 MP JPEG, orientation 6 (expect 384x512)", fn -> thumb.(p48, []) end)

# Truncated JPEG: the first half of the 12 MP file.
trunc = Path.join(tmp, "truncated.jpg")
File.write!(trunc, binary_part(File.read!(p12), 0, div(s12, 2)))
check.("thumbnail truncated JPEG", fn -> thumb.(trunc, []) end)

# AVIF written by this libvips, then read back.
avif = Path.join(tmp, "photo.avif")

check.("write AVIF", fn ->
  {:ok, t} = Operation.thumbnail(p12, 1024)
  Image.write_to_file(t, avif <> "[Q=50,compression=av1,effort=0]")
end)

check.("thumbnail AVIF", fn -> thumb.(avif, []) end)

# A real HEIC (HEVC in HEIF) made by macOS `sips -s format heic`.
heic = Path.join(fixtures, "photo.heic")

check.("HEIC header", fn ->
  with {:ok, i} <- Image.new_from_file(heic),
       do: {Image.header_value(i, "vips-loader"), Image.width(i), Image.height(i)}
end)

check.("thumbnail HEIC", fn -> thumb.(heic, []) end)

check.("decode HEIC pixels", fn ->
  with {:ok, i} <- Image.new_from_file(heic), do: Operation.avg(i)
end)

# A 1.5 kB PNG whose header claims 50,000 x 50,000 RGB.
check.("thumbnail PNG claiming 50000x50000", fn ->
  thumb.(Path.join(fixtures, "bomb-lie.png"), [])
end)

# An SVG named .jpg: libvips picks the loader by content.
svg = Path.join(fixtures, "svg-as.jpg")
check.("thumbnail SVG named .jpg, nothing blocked", fn -> thumb.(svg, []) end)

check.("block_untrusted_set(true)", fn -> Vips.block_untrusted_set(true) end)
check.("thumbnail SVG named .jpg, untrusted blocked", fn -> thumb.(svg, []) end)
check.("allow_loaders jpeg,png,gif,webp,heif", fn -> Vips.allow_loaders([:jpeg, :png, :gif, :webp, :heif]) end)
check.("thumbnail 12 MP JPEG after allow_loaders", fn -> thumb.(p12, []) end)

IO.puts("PROBE done")
