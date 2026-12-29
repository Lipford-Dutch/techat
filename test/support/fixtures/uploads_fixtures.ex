defmodule Techat.UploadsFixtures do
  @moduledoc "File contents and files on disk for upload tests."

  @doc "The bytes of a PNG header that says `width` by `height`."
  def png(width \\ 640, height \\ 480) do
    <<0x89, "PNG\r\n", 0x1A, "\n", 13::32, "IHDR", width::32, height::32, 8, 6, 0, 0, 0, 0::32,
      0::32, "IEND", 0xAE, 0x42, 0x60, 0x82>>
  end

  @doc "The bytes of a JPEG with a metadata segment before its frame header."
  def jpeg(width \\ 800, height \\ 600) do
    <<0xFF, 0xD8, 0xFF, 0xE0, 16::16, "JFIF", 0, 1, 1, 0, 0, 1, 0, 1, 0, 0, 0xFF, 0xC0, 17::16, 8,
      height::16, width::16, 3, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1, 0xFF, 0xD9>>
  end

  # Stripping leaves a single orientation-only APP1 immediately after the JPEG header.
  def jpeg_orientation(<<0xFF, 0xD8, 0xFF, 0xE1, 34::16, exif::binary-size(32), _::binary>>),
    do: Techat.Uploads.Metadata.exif_orientation(exif)

  def jpeg_orientation(_), do: nil

  @doc "The bytes of a GIF header."
  def gif(width \\ 10, height \\ 20),
    do: <<"GIF89a", width::little-16, height::little-16, 0, 0, 0, ";">>

  @doc "The bytes of an extended WebP header."
  def webp(width \\ 300, height \\ 200) do
    <<"RIFF", 30::little-32, "WEBP", "VP8X", 10::32, 0::32, width - 1::little-24,
      height - 1::little-24>>
  end

  @doc "The first box of an HEIC (or HEIF) file: `ftyp` with its brands."
  def heic(major \\ "heic", compatible \\ ["mif1", "heic"]) do
    brands = Enum.join(compatible)
    size = 16 + byte_size(brands)
    <<size::32, "ftyp", major::binary-size(4), 0::32, brands::binary, 0::32, "meta">>
  end

  @doc "An SVG that would run a script if a browser rendered it as a page."
  def svg_with_script do
    ~s{<svg xmlns="http://www.w3.org/2000/svg"><script>alert(document.cookie)</script></svg>}
  end

  @doc "The folder test files are written to; emptied before each test."
  def test_files_dir, do: Path.join(Techat.Data.dir!(), "test-files")

  @doc "Writes `content` to a new file and returns `%{path:, name:}`, as a finished upload would."
  def temp_file(content, name) do
    dir = test_files_dir()
    File.mkdir_p!(dir)
    path = Path.join(dir, "#{System.unique_integer([:positive])}")
    File.write!(path, content)
    %{path: path, name: name}
  end

  @doc "Every file under the uploads folder."
  def stored_files do
    Path.wildcard(Path.join(Techat.Uploads.Storage.root(), "**/*"), match_dot: true)
    |> Enum.filter(&File.regular?/1)
  end

  @doc "Sets upload config for one test; the old value comes back when it ends."
  def put_upload_config(opts) do
    old = Application.get_env(:techat, Techat.Uploads, [])
    Application.put_env(:techat, Techat.Uploads, Keyword.merge(old, opts))
    ExUnit.Callbacks.on_exit(fn -> Application.put_env(:techat, Techat.Uploads, old) end)
  end
end
