defmodule Techat.Uploads.FileTypeTest do
  use ExUnit.Case, async: true

  import Techat.UploadsFixtures
  alias Techat.Uploads.FileType

  test "knows the four image types and their size from the header" do
    assert FileType.detect_binary(png(640, 480)) == {"image/png", 640, 480}
    assert FileType.detect_binary(jpeg(800, 600)) == {"image/jpeg", 800, 600}
    assert FileType.detect_binary(gif(10, 20)) == {"image/gif", 10, 20}
    assert FileType.detect_binary(webp(300, 200)) == {"image/webp", 300, 200}
  end

  test "reads lossy and lossless WebP sizes" do
    lossy =
      <<"RIFF", 0::32, "WEBP", "VP8 ", 0::32, 0::24, 0x9D, 0x01, 0x2A, 400::little-16,
        250::little-16>>

    assert FileType.detect_binary(lossy) == {"image/webp", 400, 250}

    # Lossless packs width - 1 and height - 1 in 14 bits each.
    bits = 99 + Bitwise.bsl(49, 14)
    lossless = <<"RIFF", 0::32, "WEBP", "VP8L", 0::32, 0x2F, bits::little-32>>
    assert FileType.detect_binary(lossless) == {"image/webp", 100, 50}
  end

  test "knows an HEIC or HEIF photo, so it can be refused, and not an AVIF" do
    assert {"image/heic", nil, nil} = FileType.detect_binary(heic())
    assert {"image/heic", nil, nil} = FileType.detect_binary(heic("heix", ["mif1"]))
    assert {"image/heic", nil, nil} = FileType.detect_binary(heic("mif1", ["mif1", "heic"]))
    assert {"image/heic", nil, nil} = FileType.detect_binary(heic("heif", []))

    assert {"application/octet-stream", nil, nil} =
             FileType.detect_binary(heic("avif", ["mif1", "avif"]))

    assert {"application/octet-stream", nil, nil} =
             FileType.detect_binary(heic("mif1", ["mif1", "avif"]))

    assert {"application/octet-stream", nil, nil} = FileType.detect_binary(heic("isom", ["mp41"]))
  end

  test "an image whose size cannot be read is still that image" do
    assert FileType.detect_binary(<<0xFF, 0xD8, 0xFF, 0xE0, 0, 200>>) == {"image/jpeg", nil, nil}
    assert FileType.detect_binary(<<0x89, "PNG\r\n", 0x1A, "\n">>) == {"image/png", nil, nil}
  end

  test "anything else is application/octet-stream, whatever it claims to be" do
    for data <- [
          "<!doctype html><script>alert(1)</script>",
          svg_with_script(),
          ~s(<?xml version="1.0"?><x/>),
          "",
          "PNG but not really",
          <<0, 1, 2, 3>>
        ] do
      assert {"application/octet-stream", nil, nil} = FileType.detect_binary(data)
    end
  end

  test "reads from a file" do
    path = Path.join(System.tmp_dir!(), "techat-file-type-#{System.unique_integer([:positive])}")
    File.write!(path, png(3, 4))
    on_exit(fn -> File.rm(path) end)
    assert FileType.detect(path) == {"image/png", 3, 4}
    assert FileType.detect("/no/such/file") == {"application/octet-stream", nil, nil}
  end
end

defmodule Techat.Uploads.FileTypeBoundsTest do
  # Timing on a busy machine is noisy, so each check takes the fastest of a
  # few runs: a quadratic parse is slow on every run, a busy scheduler only
  # on some.
  use ExUnit.Case, async: true

  import Techat.UploadsFixtures
  alias Techat.Uploads.FileType

  defp fastest_ms(fun, runs \\ 3) do
    1..runs
    |> Enum.map(fn _ -> fun |> :timer.tc() |> elem(0) end)
    |> Enum.min()
    |> Kernel./(1000)
  end

  test "a JPEG of fill bytes up to the read cap is classified in under 50 ms" do
    fill = <<0xFF, 0xD8, 0xFF>> <> :binary.copy(<<0xFF>>, FileType.read_bytes() - 3)
    assert byte_size(fill) == FileType.read_bytes()
    assert FileType.detect_binary(fill) == {"image/jpeg", nil, nil}
    assert fastest_ms(fn -> FileType.detect_binary(fill) end) < 50

    # Past the cap only the first 64 KB are looked at, whatever the length.
    huge = fill <> :binary.copy(<<0xFF>>, 1_048_576)
    assert fastest_ms(fn -> FileType.detect_binary(huge) end) < 50
  end

  test "a file is read only up to the cap", %{} do
    path = Path.join(System.tmp_dir!(), "techat-fill-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm(path) end)
    File.write!(path, <<0xFF, 0xD8, 0xFF>> <> :binary.copy(<<0xFF>>, 1_048_576))
    assert FileType.detect(path) == {"image/jpeg", nil, nil}
    assert fastest_ms(fn -> FileType.detect(path) end) < 50
  end

  test "a JPEG whose frame header lies past the cap is a JPEG of unknown size" do
    big_segment = <<0xFF, 0xE1, 0xFF, 0xFF>> <> :binary.copy(<<0>>, 65_533)

    data =
      <<0xFF, 0xD8>> <>
        big_segment <> big_segment <> binary_part(jpeg(), 2, byte_size(jpeg()) - 2)

    assert FileType.detect_binary(data) == {"image/jpeg", nil, nil}
  end

  test "2,000 random and hostile headers never raise and each takes a few milliseconds" do
    :rand.seed(:exsss, {1, 2, 3})

    prefixes = [png(), jpeg(), gif(), webp(), <<"RIFF", 0::32, "WEBP", "VP8L", 0::32, 0x2F>>]

    truncated = for p <- prefixes, n <- 0..min(64, byte_size(p)), do: binary_part(p, 0, n)

    huge_sizes = [
      <<0x89, "PNG\r\n", 0x1A, "\n", 0xFFFFFFFF::32, "IHDR", 0xFFFFFFFF::32, 0xFFFFFFFF::32>>,
      <<0xFF, 0xD8, 0xFF, 0xE0, 0xFFFF::16, 0, 0>>,
      <<0xFF, 0xD8, 0xFF, 0xE0, 1::16>>,
      <<0xFF, 0xD8, 0xFF, 0xC0, 0xFFFF::16, 8, 0xFFFF::16, 0xFFFF::16>>,
      <<"RIFF", 0xFFFFFFFF::little-32, "WEBP", "VP8X", 0xFFFFFFFF::32, 0::32, 0xFFFFFF::24,
        0xFFFFFF::24>>,
      <<"GIF89a", 0xFFFF::little-16, 0xFFFF::little-16>>
    ]

    markers =
      for _ <- 1..300 do
        segs =
          for _ <- 1..:rand.uniform(40), into: <<>> do
            marker = Enum.random([0xD0, 0xD8, 0x01, 0xE0, 0xC4, 0xFE, 0xFF, :rand.uniform(255)])
            <<0xFF, marker, :rand.uniform(70_000)::16>>
          end

        <<0xFF, 0xD8>> <> segs
      end

    random =
      for _ <- 1..(2_000 - length(truncated) - length(huge_sizes) - length(markers)) do
        prefix = Enum.random(prefixes ++ [<<>>])
        prefix <> :crypto.strong_rand_bytes(:rand.uniform(200))
      end

    inputs = truncated ++ huge_sizes ++ markers ++ random
    assert length(inputs) == 2_000

    for data <- inputs do
      {type, w, h} = FileType.detect_binary(data)
      assert is_binary(type)
      assert is_nil(w) or (is_integer(w) and w > 0)
      assert is_nil(h) or (is_integer(h) and h > 0)
    end

    slowest =
      inputs
      |> Enum.map(fn data -> fastest_ms(fn -> FileType.detect_binary(data) end, 2) end)
      |> Enum.max()

    assert slowest < 5
  end
end
