defmodule Techat.Uploads.MetadataTest do
  use ExUnit.Case, async: true

  import Bitwise

  alias Techat.Uploads.{FileType, Metadata}

  @png_sig <<0x89, "PNG\r\n", 0x1A, "\n">>

  defp jpeg_segment(marker, payload) do
    len = byte_size(payload) + 2
    <<0xFF, marker, len::16, payload::binary>>
  end

  defp sof0(w, h), do: jpeg_segment(0xC0, <<8, h::16, w::16, 1, 1, 0x11, 0>>)

  defp png_chunk(type, data) when byte_size(type) == 4 do
    crc = :erlang.crc32([type, data])
    <<byte_size(data)::32, type::binary, data::binary, crc::32>>
  end

  defp png_ihdr(w, h), do: png_chunk("IHDR", <<w::32, h::32, 8, 2, 0, 0, 0>>)

  defp parse_png_chunks(<<@png_sig, rest::binary>>), do: do_parse_png(rest, [])

  defp do_parse_png(<<>>, acc), do: Enum.reverse(acc)

  defp do_parse_png(
         <<len::32, type::binary-size(4), data::binary-size(len), crc::32, rest::binary>>,
         acc
       ) do
    assert crc == :erlang.crc32([type, data]), "CRC mismatch for PNG chunk #{type}"
    do_parse_png(rest, [{type, data} | acc])
  end

  describe "JPEG stripping" do
    test "strips APP1 (EXIF/XMP), APP13 (IPTC), and COM while preserving JFIF, ICC, frames, and scan data" do
      app0 = jpeg_segment(0xE0, <<"JFIF", 0, 1, 1, 0, 1::16, 1::16, 0, 0>>)
      app1 = jpeg_segment(0xE1, <<"Exif", 0, 0, "GPS 37.7749N 122.4194W CameraModel Canon">>)
      app2 = jpeg_segment(0xE2, <<"ICC_PROFILE", 0, 1, 1, 1, 2, 3>>)
      app13 = jpeg_segment(0xED, <<"Photoshop 3.0 Author Secret">>)
      com = jpeg_segment(0xFE, <<"Shot by secret author">>)
      dqt = jpeg_segment(0xDB, <<0, 16, 11, 10, 16>>)
      dht = jpeg_segment(0xC4, <<0, 0, 1, 5, 1>>)
      dri = jpeg_segment(0xDD, <<0, 4>>)
      # Entropy scan with byte-stuffed 0xFF 0x00 and restart marker 0xFF 0xD0
      scan_data = <<0x12, 0x34, 0xFF, 0x00, 0x56, 0xFF, 0xD0, 0x78, 0x9A>>
      sos = jpeg_segment(0xDA, <<1, 1, 0, 0, 63, 0>>) <> scan_data

      jpeg =
        IO.iodata_to_binary([
          <<0xFF, 0xD8>>,
          app0,
          app1,
          app2,
          app13,
          com,
          dqt,
          sof0(16, 12),
          dht,
          dri,
          sos,
          <<0xFF, 0xD9>>
        ])

      assert {:stripped, iodata} = Metadata.strip(jpeg, "image/jpeg")
      stripped = IO.iodata_to_binary(iodata)

      assert byte_size(stripped) < byte_size(jpeg)
      assert binary_part(stripped, 0, 2) == <<0xFF, 0xD8>>
      assert binary_part(stripped, byte_size(stripped) - 2, 2) == <<0xFF, 0xD9>>
      assert FileType.detect_binary(stripped) == {"image/jpeg", 16, 12}

      refute stripped =~ "Exif"
      refute stripped =~ "GPS"
      refute stripped =~ "Canon"
      refute stripped =~ "Photoshop"
      refute stripped =~ "secret author"

      assert stripped =~ "JFIF"
      assert stripped =~ "ICC_PROFILE"
      assert :binary.match(stripped, scan_data) != :nomatch

      # Stripping an already-clean JPEG is a no-op.
      assert Metadata.strip(stripped, "image/jpeg") == :unchanged
    end

    test "preserves EXIF orientation other than 1 in a minimal APP1, strips GPS, and reports displayed size" do
      exif_payload =
        IO.iodata_to_binary([
          <<"Exif", 0, 0>>,
          <<"II", 42::little-16, 8::little-32>>,
          <<3::little-16>>,
          <<0x010F::little-16, 2::little-16, 10::little-32, 50::little-32>>,
          <<0x0112::little-16, 3::little-16, 1::little-32, 6::little-16, 0::16>>,
          <<0x8825::little-16, 4::little-16, 1::little-32, 60::little-32>>,
          <<0::little-32>>,
          <<"TestPhone", 0>>,
          <<"GPS 37.7749N 122.4194W">>
        ])

      app1 = jpeg_segment(0xE1, exif_payload)
      scan = jpeg_segment(0xDA, <<1, 1, 0, 0, 63, 0>>) <> <<0x12, 0x34>>

      # Coded 800x600 with Orientation=6 displays as 600x800.
      jpeg = IO.iodata_to_binary([<<0xFF, 0xD8>>, app1, sof0(800, 600), scan, <<0xFF, 0xD9>>])

      assert FileType.detect_binary(jpeg) == {"image/jpeg", 600, 800}

      assert {:stripped, iodata} = Metadata.strip(jpeg, "image/jpeg")
      stripped = IO.iodata_to_binary(iodata)

      refute stripped =~ "GPS"
      refute stripped =~ "TestPhone"
      assert FileType.detect_binary(stripped) == {"image/jpeg", 600, 800}
      assert Techat.UploadsFixtures.jpeg_orientation(stripped) == 6

      # Stripping again is a no-op when only the minimal orientation APP1 remains.
      assert Metadata.strip(stripped, "image/jpeg") == :unchanged
    end

    test "drops APP1 completely when EXIF orientation is 1" do
      exif_payload =
        IO.iodata_to_binary([
          <<"Exif", 0, 0>>,
          <<"MM", 42::big-16, 8::big-32>>,
          <<1::big-16>>,
          <<0x0112::big-16, 3::big-16, 1::big-32, 1::big-16, 0::16>>,
          <<0::big-32>>,
          <<"GPS 37.7749N">>
        ])

      app1 = jpeg_segment(0xE1, exif_payload)
      scan = jpeg_segment(0xDA, <<1, 1, 0, 0, 63, 0>>) <> <<0x12, 0x34>>
      jpeg = IO.iodata_to_binary([<<0xFF, 0xD8>>, app1, sof0(800, 600), scan, <<0xFF, 0xD9>>])

      assert FileType.detect_binary(jpeg) == {"image/jpeg", 800, 600}
      assert {:stripped, iodata} = Metadata.strip(jpeg, "image/jpeg")
      stripped = IO.iodata_to_binary(iodata)

      refute stripped =~ "Exif"
      refute stripped =~ "GPS"
      assert Techat.UploadsFixtures.jpeg_orientation(stripped) == nil
      assert FileType.detect_binary(stripped) == {"image/jpeg", 800, 600}
    end

    test "handles progressive multi-scan JPEGs and strips trailing data after EOI" do
      scan1 = jpeg_segment(0xDA, <<1, 1, 0, 0, 0, 0>>) <> <<0xAA, 0xFF, 0x00, 0xBB>>
      com = jpeg_segment(0xFE, <<"mid-scan comment">>)
      scan2 = jpeg_segment(0xDA, <<1, 1, 0, 1, 63, 0>>) <> <<0xCC, 0xDD>>

      jpeg =
        IO.iodata_to_binary([
          <<0xFF, 0xD8>>,
          sof0(32, 24),
          scan1,
          com,
          scan2,
          <<0xFF, 0xD9>>,
          "trailing thumbnail secret"
        ])

      assert {:stripped, iodata} = Metadata.strip(jpeg, "image/jpeg")
      stripped = IO.iodata_to_binary(iodata)

      assert FileType.detect_binary(stripped) == {"image/jpeg", 32, 24}
      refute stripped =~ "mid-scan comment"
      refute stripped =~ "trailing thumbnail secret"
      assert :binary.match(stripped, <<0xAA, 0xFF, 0x00, 0xBB>>) != :nomatch
      assert :binary.match(stripped, <<0xCC, 0xDD>>) != :nomatch
    end

    test "returns :unchanged for truncated or malformed JPEG" do
      assert Metadata.strip(<<0xFF, 0xD8, 0xFF, 0xE1, 0, 50, "short">>, "image/jpeg") ==
               :unchanged

      assert Metadata.strip(<<0xFF, 0xD8, 0xFF, 0xDA, 0, 4, 1, 2, 0x12, 0x34>>, "image/jpeg") ==
               :unchanged

      assert Metadata.strip("not a jpeg", "image/jpeg") == :unchanged
    end
  end

  describe "PNG stripping" do
    test "strips eXIf, tEXt, zTXt, iTXt, and tIME while preserving image/color chunks and valid CRCs" do
      png =
        IO.iodata_to_binary([
          @png_sig,
          png_ihdr(8, 8),
          png_chunk("gAMA", <<45455::32>>),
          png_chunk("cHRM", :binary.copy(<<0>>, 32)),
          png_chunk("sRGB", <<0>>),
          png_chunk("iCCP", <<"sRGB", 0, 0, 1, 2>>),
          png_chunk("pHYs", <<2835::32, 2835::32, 1>>),
          png_chunk("tRNS", <<0, 0, 0, 0, 0, 0>>),
          png_chunk("eXIf", <<"MM", 0, 42, "GPS 51.5074N CameraModel Nikon">>),
          png_chunk("tEXt", <<"Author", 0, "Secret Photographer">>),
          png_chunk("zTXt", <<"Comment", 0, 0, 0x78, 0x9C, 0x03, 0x00>>),
          png_chunk("iTXt", <<"Description", 0, 0, 0, 0, 0, "Private note">>),
          png_chunk("tIME", <<2026::16, 12, 19, 8, 30, 0>>),
          png_chunk("IDAT", <<0x78, 0x9C, 0x63, 0x00, 0x00, 0x00, 0x02, 0x00, 0x01>>),
          png_chunk("IEND", <<>>)
        ])

      assert {:stripped, iodata} = Metadata.strip(png, "image/png")
      stripped = IO.iodata_to_binary(iodata)

      assert byte_size(stripped) < byte_size(png)
      assert FileType.detect_binary(stripped) == {"image/png", 8, 8}

      chunks = parse_png_chunks(stripped)
      types = Enum.map(chunks, &elem(&1, 0))

      assert types == ["IHDR", "gAMA", "cHRM", "sRGB", "iCCP", "pHYs", "tRNS", "IDAT", "IEND"]

      refute stripped =~ "GPS"
      refute stripped =~ "Nikon"
      refute stripped =~ "Secret Photographer"
      refute stripped =~ "Private note"

      assert Metadata.strip(stripped, "image/png") == :unchanged
    end

    test "returns :unchanged for truncated or malformed PNG" do
      assert Metadata.strip(<<@png_sig, 0, 0, 0, 20, "IHDR", "short">>, "image/png") == :unchanged
      assert Metadata.strip("not a png", "image/png") == :unchanged
    end
  end

  describe "WebP stripping" do
    defp webp_chunk(fourcc, data) do
      pad = if rem(byte_size(data), 2) == 1, do: <<0>>, else: <<>>
      <<fourcc::binary-size(4), byte_size(data)::little-32, data::binary, pad::binary>>
    end

    defp riff(chunks) do
      body = IO.iodata_to_binary(chunks)
      <<"RIFF", byte_size(body) + 4::little-32, "WEBP", body::binary>>
    end

    defp parse_webp(<<"RIFF", size::little-32, "WEBP", rest::binary>> = whole) do
      assert size == byte_size(whole) - 8, "RIFF size does not match the file"
      do_parse_webp(rest, [])
    end

    defp do_parse_webp(<<>>, acc), do: Enum.reverse(acc)

    defp do_parse_webp(<<fourcc::binary-size(4), len::little-32, rest::binary>>, acc) do
      pad = rem(len, 2)
      <<data::binary-size(^len), _pad::binary-size(^pad), rest::binary>> = rest
      do_parse_webp(rest, [{fourcc, data} | acc])
    end

    # VP8X flags: ICC 0x20, alpha 0x10, EXIF 0x08, XMP 0x04, animation 0x02.
    defp vp8x(flags, w, h),
      do: webp_chunk("VP8X", <<flags, 0, 0, 0, w - 1::little-24, h - 1::little-24>>)

    test "strips EXIF and XMP chunks, fixes the RIFF size and clears their VP8X flags" do
      exif = "Exif\0\0MM\0*GPS 51.5N 0.1W Canon"
      xmp = "<x:xmpmeta>Author: Sam, GPS</x:xmpmeta>!"
      image = <<0x2F, 1, 2, 3, 4, 5, 6>>

      original =
        riff([
          vp8x(0x20 ||| 0x10 ||| 0x08 ||| 0x04, 300, 200),
          webp_chunk("ICCP", "an icc profile"),
          webp_chunk("VP8L", image),
          webp_chunk("EXIF", exif),
          webp_chunk("XMP ", xmp)
        ])

      assert {:stripped, out} = Metadata.strip(original, "image/webp")
      out = IO.iodata_to_binary(out)
      chunks = parse_webp(out)

      assert Enum.map(chunks, &elem(&1, 0)) == ["VP8X", "ICCP", "VP8L"]
      {"VP8X", <<flags, _::binary>>} = hd(chunks)
      assert flags == (0x20 ||| 0x10)
      assert {"VP8L", ^image} = List.keyfind(chunks, "VP8L", 0)
      refute out =~ "GPS"
      refute out =~ "Sam"
      assert FileType.detect_binary(out) == {"image/webp", 300, 200}

      # Stripping again changes nothing.
      assert Metadata.strip(out, "image/webp") == :unchanged
    end

    # Raw TIFF, as the WebP format puts EXIF: orientation, a camera and GPS.
    defp webp_exif(orientation) do
      IO.iodata_to_binary([
        <<"II", 42::little-16, 8::little-32>>,
        <<3::little-16>>,
        <<0x010F::little-16, 2::little-16, 10::little-32, 50::little-32>>,
        <<0x0112::little-16, 3::little-16, 1::little-32, orientation::little-16, 0::16>>,
        <<0x8825::little-16, 4::little-16, 1::little-32, 60::little-32>>,
        <<0::little-32>>,
        <<"TestPhone", 0>>,
        <<"GPS 37.7749N 122.4194W">>
      ])
    end

    test "keeps an orientation other than 1 in a minimal EXIF chunk, strips GPS, and reports displayed size" do
      image = <<0x2F, 1, 2, 3, 4, 5, 6>>

      for exif <- [webp_exif(6), "Exif\0\0" <> webp_exif(6)] do
        original =
          riff([
            vp8x(0x10 ||| 0x08 ||| 0x04, 300, 200),
            webp_chunk("VP8L", image),
            webp_chunk("EXIF", exif),
            webp_chunk("XMP ", "<x:xmpmeta>GPS</x:xmpmeta>")
          ])

        # Coded 300x200 with Orientation=6 displays as 200x300.
        assert FileType.detect_binary(original) == {"image/webp", 200, 300}

        assert {:stripped, out} = Metadata.strip(original, "image/webp")
        out = IO.iodata_to_binary(out)
        chunks = parse_webp(out)

        assert Enum.map(chunks, &elem(&1, 0)) == ["VP8X", "VP8L", "EXIF"]
        {"VP8X", <<flags, _::binary>>} = hd(chunks)
        assert flags == (0x10 ||| 0x08)
        {"EXIF", minimal} = List.keyfind(chunks, "EXIF", 0)
        assert byte_size(minimal) == 26
        assert Metadata.webp_exif_orientation(minimal) == 6
        refute out =~ "GPS"
        refute out =~ "TestPhone"
        assert FileType.detect_binary(out) == {"image/webp", 200, 300}

        # Stripping again is a no-op when only the minimal chunk remains.
        assert Metadata.strip(out, "image/webp") == :unchanged
      end
    end

    @tag :tmp_dir
    test "keeps the turn only when the VP8X EXIF flag showed it", %{tmp_dir: dir} do
      image = <<0x2F, 1, 2, 3, 4, 5, 6>>

      # {VP8X flags, chunks after stripping, EXIF flag after, size shown before and after}
      for {flags, kept, exif_flag, size} <- [
            {0x10 ||| 0x08 ||| 0x04, ["VP8X", "VP8L", "EXIF"], 0x08, {200, 300}},
            {0x10 ||| 0x04, ["VP8X", "VP8L"], 0, {300, 200}}
          ] do
        original =
          riff([
            vp8x(flags, 300, 200),
            webp_chunk("VP8L", image),
            webp_chunk("EXIF", webp_exif(6)),
            webp_chunk("XMP ", "<x:xmpmeta>GPS</x:xmpmeta>")
          ])

        before = Path.join(dir, "before-#{flags}.webp")
        File.write!(before, original)
        assert {"image/webp", w, h} = FileType.detect(before)
        assert {w, h} == size

        assert {:stripped, out} = Metadata.strip(original, "image/webp")
        out = IO.iodata_to_binary(out)
        chunks = parse_webp(out)
        assert Enum.map(chunks, &elem(&1, 0)) == kept
        {"VP8X", <<after_flags, _::binary>>} = hd(chunks)
        assert Bitwise.band(after_flags, 0x08) == exif_flag
        refute out =~ "GPS"

        stripped = Path.join(dir, "after-#{flags}.webp")
        File.write!(stripped, out)
        assert {"image/webp", w, h} = FileType.detect(stripped)
        assert {w, h} == size
        assert Metadata.strip(out, "image/webp") == :unchanged
      end
    end

    test "drops EXIF whole when its orientation is 1, or there is no VP8X to declare it" do
      image = <<0x2F, 1, 2, 3, 4, 5, 6>>

      upright =
        riff([vp8x(0x08, 300, 200), webp_chunk("VP8L", image), webp_chunk("EXIF", webp_exif(1))])

      assert {:stripped, out} = Metadata.strip(upright, "image/webp")
      chunks = out |> IO.iodata_to_binary() |> parse_webp()
      assert Enum.map(chunks, &elem(&1, 0)) == ["VP8X", "VP8L"]
      assert {"VP8X", <<0, _::binary>>} = hd(chunks)

      simple = riff([webp_chunk("VP8L", image), webp_chunk("EXIF", webp_exif(6))])
      assert {:stripped, out} = Metadata.strip(simple, "image/webp")
      assert out |> IO.iodata_to_binary() |> parse_webp() |> Enum.map(&elem(&1, 0)) == ["VP8L"]
    end

    @tag :tmp_dir
    test "finds the orientation of a WebP whose EXIF lies past the first 64 KB", %{tmp_dir: dir} do
      image = <<0x2F>> <> :binary.copy(<<7>>, 100_000)

      big =
        riff([vp8x(0x08, 300, 200), webp_chunk("VP8L", image), webp_chunk("EXIF", webp_exif(8))])

      path = Path.join(dir, "big.webp")
      File.write!(path, big)

      assert FileType.detect(path) == {"image/webp", 200, 300}
    end

    test "drops bytes after the RIFF data, and keeps a WebP with no metadata as it is" do
      plain = riff([webp_chunk("VP8L", <<0x2F, 1, 2, 3, 4>>)])
      assert Metadata.strip(plain, "image/webp") == :unchanged

      assert {:stripped, out} = Metadata.strip(plain <> "trailing GPS", "image/webp")
      assert IO.iodata_to_binary(out) == plain
    end

    test "returns :unchanged for a truncated or malformed WebP" do
      good = riff([vp8x(0x08, 4, 4), webp_chunk("VP8L", <<0x2F, 1>>), webp_chunk("EXIF", "GPS")])

      assert Metadata.strip(binary_part(good, 0, byte_size(good) - 2), "image/webp") ==
               :unchanged

      assert Metadata.strip("RIFF....WEBP", "image/webp") == :unchanged
      assert Metadata.strip(<<"RIFF", 4::little-32, "WEBP">>, "image/webp") == :unchanged
    end
  end

  describe "a file on disk" do
    test "is stripped from the file, and one over the size limit is kept as it is" do
      dir = Path.join(System.tmp_dir!(), "metadata-#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)

      path = Path.join(dir, "photo.png")

      File.write!(
        path,
        IO.iodata_to_binary([
          @png_sig,
          png_ihdr(1, 1),
          png_chunk("tEXt", "GPS"),
          png_chunk("IEND", "")
        ])
      )

      assert {:stripped, out} = Metadata.strip_file(path, "image/png")
      refute IO.iodata_to_binary(out) =~ "GPS"

      assert Metadata.strip_file(path, "image/png", max_bytes: 10) == :too_large
    end
  end

  describe "non-JPEG/PNG/WebP passthrough" do
    test "returns :unchanged for other content types" do
      assert Metadata.strip("plain text", "application/octet-stream") == :unchanged
      assert Metadata.strip("GIF89a...", "image/gif") == :unchanged
      assert Metadata.strip("RIFF....WEBP", "image/webp") == :unchanged
    end
  end
end
