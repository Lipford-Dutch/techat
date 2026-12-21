defmodule Techat.UploadsTest do
  use Techat.DataCase

  alias Techat.{Chat, Uploads}
  alias Techat.Accounts.{Admin, Scope}
  alias Techat.Uploads.{FileType, Storage, Upload}

  setup do
    owner = owner_fixture()
    sam = member_fixture(%{"name" => "Sam Taylor"})
    rae = member_fixture(%{"name" => "Rae Lee"})
    {:ok, general} = Chat.get_room(Scope.for_member(sam), "general")
    %{owner: owner, sam: sam, rae: rae, general: general}
  end

  defp scope(member), do: Scope.for_member(member)

  describe "stripping files stored before stripping existed" do
    # A file stored as uploaded, as before stripping: a row and its file.
    defp stored_as_uploaded(member, content, type, kind \\ "attachment") do
      {:ok, name} = Storage.put_binary(content)
      now = DateTime.utc_now(:second)

      Repo.insert!(%Upload{
        stored_name: name,
        original_name: "old",
        content_type: type,
        size: byte_size(content),
        kind: kind,
        uploader_id: member.id,
        inserted_at: now,
        updated_at: now
      })
    end

    test "strips each image in place, updates its size and says how many it changed",
         %{sam: sam} do
      tagged = png() |> String.replace_suffix(<<0::32, "IEND", 0xAE, 0x42, 0x60, 0x82>>, "")

      text = "GPS 51.5N"
      chunk = <<byte_size(text)::32, "tEXt", text::binary, :erlang.crc32(["tEXt", text])::32>>
      with_gps = tagged <> chunk <> <<0::32, "IEND", 0xAE, 0x42, 0x60, 0x82>>

      dirty = stored_as_uploaded(sam, with_gps, "image/png")
      clean = stored_as_uploaded(sam, png(), "image/png")
      other = stored_as_uploaded(sam, "GPS in a text file", "application/octet-stream")

      assert {:ok, %{changed: 1, too_large: 0}} = Uploads.strip_stored()

      dirty = Repo.get!(Upload, dirty.id)
      bytes = File.read!(Uploads.path(dirty))
      refute bytes =~ "GPS"
      assert dirty.size == byte_size(bytes)
      assert File.read!(Uploads.path(clean)) == png()
      assert File.read!(Uploads.path(other)) == "GPS in a text file"

      # Running it again changes nothing.
      assert {:ok, %{changed: 0}} = Uploads.strip_stored()

      assert {0, :stdio, text} = Techat.Release.outcome(["uploads", "strip"])
      assert text == "Removed metadata from 0 stored images."
    end
  end

  describe "the size an old photo is shown at" do
    # A photo stored whole before stripping, with the coded size on its row.
    defp stored_sideways(member, content, type) do
      {:ok, name} = Storage.put_binary(content)
      now = DateTime.utc_now(:second)

      Repo.insert!(%Upload{
        stored_name: name,
        original_name: "old",
        content_type: type,
        size: byte_size(content),
        width: 300,
        height: 200,
        kind: "attachment",
        uploader_id: member.id,
        inserted_at: now,
        updated_at: now
      })
    end

    defp seg(marker, payload), do: <<0xFF, marker, byte_size(payload) + 2::16, payload::binary>>

    defp tiff(orientation) do
      IO.iodata_to_binary([
        <<"II", 42::little-16, 8::little-32, 2::little-16>>,
        <<0x0112::little-16, 3::little-16, 1::little-32, orientation::little-16, 0::16>>,
        <<0x8825::little-16, 4::little-16, 1::little-32, 40::little-32>>,
        <<0::little-32, "GPS 51.5N">>
      ])
    end

    defp portrait_jpeg(orientation) do
      IO.iodata_to_binary([
        <<0xFF, 0xD8>>,
        seg(0xE1, "Exif\0\0" <> tiff(orientation)),
        seg(0xC0, <<8, 200::16, 300::16, 1, 1, 0x11, 0>>),
        seg(0xDA, <<1, 1, 0, 0, 63, 0>>),
        <<0x12, 0x34, 0xFF, 0xD9>>
      ])
    end

    defp portrait_webp(orientation) do
      chunk = fn fourcc, data ->
        pad = if rem(byte_size(data), 2) == 1, do: <<0>>, else: <<>>
        <<fourcc::binary, byte_size(data)::little-32, data::binary, pad::binary>>
      end

      body =
        chunk.("VP8X", <<0x08, 0, 0, 0, 299::little-24, 199::little-24>>) <>
          chunk.("VP8L", <<0x2F, 1, 2, 3>>) <> chunk.("EXIF", tiff(orientation))

      <<"RIFF", byte_size(body) + 4::little-32, "WEBP", body::binary>>
    end

    test "uploads strip stores the displayed size of a photo turned a quarter", %{sam: sam} do
      jpeg = stored_sideways(sam, portrait_jpeg(6), "image/jpeg")
      webp = stored_sideways(sam, portrait_webp(8), "image/webp")
      # Orientation 3 is upside down: the same width and height.
      flipped = stored_sideways(sam, portrait_jpeg(3), "image/jpeg")

      assert {:ok, %{changed: 3}} = Uploads.strip_stored()

      for upload <- [jpeg, webp] do
        upload = Repo.get!(Upload, upload.id)
        assert {upload.width, upload.height} == {200, 300}
        refute File.read!(Uploads.path(upload)) =~ "GPS"
      end

      assert %{width: 300, height: 200} = Repo.get!(Upload, flipped.id)
      assert {:ok, %{changed: 0}} = Uploads.strip_stored()
    end

    test "a new WebP photo keeps its orientation and stores its displayed size",
         %{sam: sam, general: general} do
      file = temp_file(portrait_webp(6), "portrait.webp")
      {:ok, message} = Chat.create_message(scope(sam), general, %{"body" => "photo"}, [file])
      [upload] = Repo.all(from(u in Upload, where: u.message_id == ^message.id))

      assert {upload.content_type, upload.width, upload.height} == {"image/webp", 200, 300}
      stored = File.read!(Uploads.path(upload))
      refute stored =~ "GPS"
      assert FileType.detect_binary(stored) == {"image/webp", 200, 300}
    end
  end

  describe "posting with files" do
    test "an HEIC or HEIF photo is refused, whatever its name, and nothing is stored",
         %{sam: sam, general: general} do
      for name <- ["IMG_0001.HEIC", "photo.jpg"] do
        file = temp_file(heic(), name)

        assert {:error, :heic} =
                 Chat.create_message(scope(sam), general, %{"body" => "Look"}, [file])
      end

      assert stored_files() == []
      assert Repo.all(Upload) == []
    end

    test "a WebP has its EXIF and XMP removed before it is stored",
         %{sam: sam, general: general} do
      chunk = fn fourcc, data ->
        pad = if rem(byte_size(data), 2) == 1, do: <<0>>, else: <<>>
        <<fourcc::binary, byte_size(data)::little-32, data::binary, pad::binary>>
      end

      body =
        chunk.("VP8X", <<0x0C, 0, 0, 0, 9::little-24, 9::little-24>>) <>
          chunk.("VP8L", <<0x2F, 1, 2>>) <>
          chunk.("EXIF", "GPS 51.5N") <> chunk.("XMP ", "<x>Sam</x>")

      webp = <<"RIFF", byte_size(body) + 4::little-32, "WEBP", body::binary>>

      {:ok, message} =
        Chat.create_message(scope(sam), general, %{"body" => "Here"}, [
          temp_file(webp, "a.webp")
        ])

      [upload] = Repo.all(from(u in Upload, where: u.message_id == ^message.id))
      stored = File.read!(Uploads.path(upload))
      refute stored =~ "GPS"
      refute stored =~ "Sam"
      assert upload.size == byte_size(stored)
    end

    test "stores each file under a random name and keeps the original name for display",
         %{sam: sam, general: general} do
      file = temp_file(png(64, 32), "../../evil/../shot.png")

      {:ok, message} = Chat.create_message(scope(sam), general, %{"body" => "Look"}, [file])

      [upload] = message.uploads
      assert upload.original_name == ".._.._evil_.._shot.png"
      assert upload.content_type == "image/png"
      assert {upload.width, upload.height} == {64, 32}
      assert upload.size == byte_size(png(64, 32))
      assert upload.uploader_id == sam.id
      assert Storage.valid_name?(upload.stored_name)
      refute upload.stored_name =~ "shot"
      assert File.read!(Uploads.path(upload)) == png(64, 32)
      assert [_] = stored_files()
    end

    test "a message may be files only", %{sam: sam, general: general} do
      file = temp_file("notes", "notes.txt")
      {:ok, message} = Chat.create_message(scope(sam), general, %{"body" => "  "}, [file])
      assert message.body == ""
      assert [%Upload{content_type: "application/octet-stream"}] = message.uploads

      assert {:error, %Ecto.Changeset{}} =
               Chat.create_message(scope(sam), general, %{"body" => "  "}, [])
    end

    test "the type comes from the bytes, not the name", %{sam: sam, general: general} do
      file = temp_file("<html><script>alert(1)</script></html>", "cat.png")
      {:ok, %{uploads: [upload]}} = Chat.create_message(scope(sam), general, %{}, [file])
      assert upload.content_type == "application/octet-stream"
      refute Upload.image?(upload)
    end

    test "an oversize file and an eleventh file are refused, measured on the server",
         %{sam: sam, general: general} do
      put_upload_config(max_upload_mb: 1)
      big = temp_file(:binary.copy("x", 1_000_001), "big.bin")

      assert {:error, :upload_too_large} = Chat.create_message(scope(sam), general, %{}, [big])

      eleven = for n <- 1..11, do: temp_file("f#{n}", "f#{n}.txt")
      assert {:error, :too_many_files} = Chat.create_message(scope(sam), general, %{}, eleven)

      ten = Enum.take(eleven, 10)
      assert {:ok, %{uploads: uploads}} = Chat.create_message(scope(sam), general, %{}, ten)
      assert length(uploads) == 10
    end

    test "a refused message leaves no file behind", %{sam: sam, owner: owner} do
      private = room_fixture(owner, %{"kind" => "private"})
      file = temp_file(png(), "a.png")

      assert {:error, :not_found} = Chat.create_message(scope(sam), private, %{}, [file])

      {:ok, general} = Chat.get_room(scope(sam), "general")
      long = String.duplicate("x", 10_001)

      assert {:error, %Ecto.Changeset{}} =
               Chat.create_message(scope(sam), general, %{"body" => long}, [file])

      assert stored_files() == []
      assert Repo.aggregate(Upload, :count) == 0
    end

    test "a failed write removes the files it stored" do
      {:ok, files} = Uploads.check_attachments([temp_file(png(), "a.png")])
      {:ok, files} = Uploads.describe_all(files)

      result =
        Uploads.with_stored(files, fn [stored] ->
          assert File.exists?(Storage.path!(stored.stored_name))
          {:error, :database_said_no}
        end)

      assert result == {:error, :database_said_no}
      assert stored_files() == []
    end

    test "storing is limited per member", %{sam: sam, general: general} do
      Application.put_env(:techat, Uploads.UploadLimiter, per_member: 3)
      on_exit(fn -> Application.delete_env(:techat, Uploads.UploadLimiter) end)
      files = fn n -> for i <- 1..n, do: temp_file("x", "#{i}.txt") end

      assert {:ok, _} = Chat.create_message(scope(sam), general, %{}, files.(2))

      assert {:error, :uploads_too_fast} =
               Chat.create_message(scope(sam), general, %{}, files.(2))

      assert {:ok, _} = Chat.create_message(scope(sam), general, %{}, files.(1))
    end
  end

  describe "limits run before any file is read" do
    setup do
      on_exit(fn ->
        Application.delete_env(:techat, Uploads.UploadLimiter)
        Application.put_env(:techat, Techat.Chat.PostLimiter, per_member: 1_000_000)
      end)
    end

    test "bytes per member per hour are bounded, and a refusal counts nothing",
         %{sam: sam, general: general} do
      put_upload_config(max_upload_mb_per_hour: 1)
      half = fn -> temp_file(:binary.copy("x", 600_000), "half.bin") end

      assert {:ok, _} = Chat.create_message(scope(sam), general, %{}, [half.()])

      assert {:error, :upload_bytes_exceeded} =
               Chat.create_message(scope(sam), general, %{}, [half.()])

      # The refused 600 KB were not counted: 400 KB still fit.
      small = temp_file(:binary.copy("x", 399_000), "small.bin")
      assert {:ok, _} = Chat.create_message(scope(sam), general, %{}, [small])
    end

    test "bytes counted when the upload started are not counted again",
         %{sam: sam, general: general} do
      put_upload_config(max_upload_mb_per_hour: 1)
      file = temp_file(:binary.copy("x", 600_000), "a.bin")
      :ok = Uploads.ByteLimiter.reserve(sam.id, 600_000)

      assert {:ok, _} =
               Chat.create_message(scope(sam), general, %{}, [Map.put(file, :reserved, 600_000)])
    end

    test "a send refused by the upload limits does not count as a post",
         %{sam: sam, general: general} do
      Application.put_env(:techat, Techat.Chat.PostLimiter, per_member: 1)
      put_upload_config(max_upload_mb_per_hour: 1)
      big = temp_file(:binary.copy("x", 1_000_001), "big.bin")

      assert {:error, :upload_bytes_exceeded} =
               Chat.create_message(scope(sam), general, %{}, [big])

      assert {:ok, _} = Chat.create_message(scope(sam), general, %{"body" => "still mine"})
    end

    test "a send refused as too fast gives back the files it counted",
         %{sam: sam, general: general} do
      Application.put_env(:techat, Techat.Chat.PostLimiter, per_member: 1)
      Application.put_env(:techat, Uploads.UploadLimiter, per_member: 1)

      assert {:ok, _} = Chat.create_message(scope(sam), general, %{"body" => "one"})

      assert {:error, :too_fast} =
               Chat.create_message(scope(sam), general, %{}, [temp_file("a", "a.txt")])

      Techat.Chat.PostLimiter.reset()

      assert {:ok, _} =
               Chat.create_message(scope(sam), general, %{}, [temp_file("b", "b.txt")])
    end
  end

  describe "removing" do
    test "removing a message removes its files and rows", %{sam: sam, general: general} do
      files = [temp_file(png(), "a.png"), temp_file("b", "b.txt")]
      {:ok, message} = Chat.create_message(scope(sam), general, %{"body" => "two"}, files)
      assert length(stored_files()) == 2

      {:ok, removed} = Chat.delete_message(scope(sam), message.id)

      assert removed.uploads == []
      assert stored_files() == []
      assert Repo.aggregate(Upload, :count) == 0
    end

    test "a file already missing from disk does not stop the removal",
         %{sam: sam, general: general} do
      {:ok, message} = Chat.create_message(scope(sam), general, %{}, [temp_file("a", "a.txt")])
      [upload] = message.uploads
      File.rm!(Uploads.path(upload))

      assert {:ok, _} = Chat.delete_message(scope(sam), message.id)
      assert Repo.aggregate(Upload, :count) == 0
    end

    test "the sweep removes leftovers and keeps files in use", %{sam: sam, general: general} do
      {:ok, %{uploads: [kept]}} =
        Chat.create_message(scope(sam), general, %{}, [temp_file("a", "a.txt")])

      {:ok, orphan} = Storage.put(temp_file("orphan", "x").path)
      tmp = Storage.path!(orphan) <> "-0000.tmp"
      File.write!(tmp, "half")

      Uploads.sweep(60)
      # Files younger than the age are kept.
      assert File.exists?(tmp)

      old = System.os_time(:second) - 7200
      for path <- stored_files(), do: File.touch!(path, old)
      Uploads.sweep(3600)

      assert stored_files() == [Uploads.path(kept)]
    end
  end

  describe "who may fetch an attachment" do
    setup %{owner: owner, sam: sam} do
      private = room_fixture(owner, %{"kind" => "private"})
      {:ok, _} = Chat.add_member(scope(owner), private.id, sam.id)
      file = temp_file(png(), "secret.png")
      {:ok, %{uploads: [upload]}} = Chat.create_message(scope(owner), private, %{}, [file])
      %{upload: upload}
    end

    test "a member of the room may", %{sam: sam, upload: upload} do
      assert {:ok, %Upload{}} = Uploads.get_attachment(scope(sam), upload.id)
      assert {:ok, %Upload{}} = Uploads.get_attachment(scope(sam), to_string(upload.id))
    end

    test "a non-member, a deactivated member and nobody may not",
         %{rae: rae, sam: sam, owner: owner, upload: upload} do
      assert {:error, :not_found} = Uploads.get_attachment(scope(rae), upload.id)
      assert {:error, :not_found} = Uploads.get_attachment(nil, upload.id)
      {:ok, _} = Admin.deactivate_member(scope(owner), sam.id)
      assert {:error, :not_found} = Uploads.get_attachment(scope(sam), upload.id)
    end

    test "an id that is not a number, or names no attachment, is not found",
         %{sam: sam, upload: upload} do
      for id <- ["abc", "1.5", "-1", "", nil, %{"a" => 1}, upload.id + 1000] do
        assert {:error, :not_found} = Uploads.get_attachment(scope(sam), id)
      end
    end
  end

  describe "photos" do
    test "set, replace (the old file goes) and remove", %{sam: sam, rae: rae} do
      {:ok, sam} = Uploads.set_photo(scope(sam), sam.id, temp_file(png(), "me.png"))
      first = Repo.get!(Upload, sam.photo_id)
      assert first.kind == "photo"
      assert {:ok, _} = Uploads.get_photo(scope(rae), first.id)

      {:ok, sam} = Uploads.set_photo(scope(sam), sam.id, temp_file(jpeg(), "me.jpg"))
      assert sam.photo_id != first.id
      refute File.exists?(Uploads.path(first))
      assert Repo.get(Upload, first.id) == nil
      assert {:error, :not_found} = Uploads.get_photo(scope(rae), first.id)
      assert [_] = stored_files()

      {:ok, sam} = Uploads.remove_photo(scope(sam), sam.id)
      assert sam.photo_id == nil
      assert stored_files() == []
      assert Repo.aggregate(Upload, :count) == 0
    end

    test "two photos set at once leave one photo and one file", %{sam: sam} do
      files = for n <- 1..2, do: temp_file(png(n, n), "me#{n}.png")

      files
      |> Enum.map(fn file ->
        Task.async(fn -> Uploads.set_photo(scope(sam), sam.id, file) end)
      end)
      |> Enum.each(fn task -> assert {:ok, _} = Task.await(task) end)

      photo_id = Repo.get!(Techat.Accounts.Member, sam.id).photo_id
      assert [%Upload{id: ^photo_id}] = Repo.all(Upload)
      assert [_] = stored_files()
    end

    test "WebP is accepted; GIF, HEIC, SVG, a non-image and an oversize image are refused",
         %{sam: sam} do
      put_upload_config(max_photo_mb: 1)

      assert {:error, :heic} =
               Uploads.set_photo(scope(sam), sam.id, temp_file(heic(), "IMG_0001.HEIC"))

      assert {:ok, _} = Uploads.set_photo(scope(sam), sam.id, temp_file(webp(), "a.webp"))

      assert {:error, :photo_gif} =
               Uploads.set_photo(scope(sam), sam.id, temp_file(gif(), "a.gif"))

      assert {:error, :photo_not_image} =
               Uploads.set_photo(scope(sam), sam.id, temp_file(svg_with_script(), "a.svg"))

      assert {:error, :photo_not_image} =
               Uploads.set_photo(scope(sam), sam.id, temp_file("<html>", "a.png"))

      big = png() <> :binary.copy(<<0>>, 1_000_001)

      assert {:error, :photo_too_large} =
               Uploads.set_photo(scope(sam), sam.id, temp_file(big, "big.png"))

      assert [_] = stored_files()
    end

    test "only the member's own photo can be changed", %{sam: sam, rae: rae, owner: owner} do
      file = temp_file(png(), "a.png")
      assert {:error, :not_found} = Uploads.set_photo(scope(rae), sam.id, file)
      assert {:error, :not_found} = Uploads.set_photo(scope(owner), sam.id, file)
      assert {:error, :not_found} = Uploads.remove_photo(scope(rae), sam.id)
      assert {:error, :not_found} = Uploads.set_photo(nil, sam.id, file)
      assert stored_files() == []
    end

    test "a photo is not served to a deactivated member or as an attachment",
         %{sam: sam, rae: rae, owner: owner, general: general} do
      {:ok, sam} = Uploads.set_photo(scope(sam), sam.id, temp_file(png(), "me.png"))
      assert {:error, :not_found} = Uploads.get_attachment(scope(rae), sam.photo_id)

      {:ok, %{uploads: [attachment]}} =
        Chat.create_message(scope(rae), general, %{}, [temp_file(png(), "a.png")])

      assert {:error, :not_found} = Uploads.get_photo(scope(rae), attachment.id)

      {:ok, _} = Admin.deactivate_member(scope(owner), rae.id)
      assert {:error, :not_found} = Uploads.get_photo(scope(rae), sam.photo_id)
    end
  end

  describe "metadata stripping" do
    test "strips EXIF and comment segments from uploaded JPEG attachments and updates stored size",
         %{sam: sam, general: general} do
      exif_payload = <<"Exif", 0, 0, "GPS 37.7749N CameraModel TestCam">>
      com_payload = <<"Private author comment">>
      sof0_payload = <<8, 12::16, 16::16, 1, 1, 0x11, 0>>
      sos_payload = <<1, 1, 0, 0, 63, 0>>

      jpeg_with_exif =
        IO.iodata_to_binary([
          <<0xFF, 0xD8>>,
          <<0xFF, 0xE1, byte_size(exif_payload) + 2::16, exif_payload::binary>>,
          <<0xFF, 0xFE, byte_size(com_payload) + 2::16, com_payload::binary>>,
          <<0xFF, 0xC0, byte_size(sof0_payload) + 2::16, sof0_payload::binary>>,
          <<0xFF, 0xDA, byte_size(sos_payload) + 2::16, sos_payload::binary, 0x12, 0x34>>,
          <<0xFF, 0xD9>>
        ])

      file = temp_file(jpeg_with_exif, "photo.jpg")
      {:ok, %{uploads: [upload]}} = Chat.create_message(scope(sam), general, %{}, [file])

      stored = File.read!(Uploads.path(upload))
      assert upload.content_type == "image/jpeg"
      assert {upload.width, upload.height} == {16, 12}
      assert upload.size == byte_size(stored)
      assert upload.size < byte_size(jpeg_with_exif)
      refute stored =~ "GPS"
      refute stored =~ "TestCam"
      refute stored =~ "Private author comment"
      assert Techat.Uploads.FileType.detect_binary(stored) == {"image/jpeg", 16, 12}
    end

    test "preserves EXIF orientation and stores displayed dimensions for JPEG attachments, member photos and agent photos",
         %{sam: sam, general: general} do
      exif_payload =
        IO.iodata_to_binary([
          <<"Exif", 0, 0>>,
          <<"II", 42::little-16, 8::little-32>>,
          <<2::little-16>>,
          <<0x0112::little-16, 3::little-16, 1::little-32, 6::little-16, 0::16>>,
          <<0x8825::little-16, 4::little-16, 1::little-32, 38::little-32>>,
          <<0::little-32>>,
          <<"GPS 37.7749N 122.4194W">>
        ])

      sof0_payload = <<8, 600::16, 800::16, 1, 1, 0x11, 0>>
      sos_payload = <<1, 1, 0, 0, 63, 0>>

      portrait_jpeg =
        IO.iodata_to_binary([
          <<0xFF, 0xD8>>,
          <<0xFF, 0xE1, byte_size(exif_payload) + 2::16, exif_payload::binary>>,
          <<0xFF, 0xC0, byte_size(sof0_payload) + 2::16, sof0_payload::binary>>,
          <<0xFF, 0xDA, byte_size(sos_payload) + 2::16, sos_payload::binary, 0x12, 0x34>>,
          <<0xFF, 0xD9>>
        ])

      # Attachment
      {:ok, %{uploads: [upload]}} =
        Chat.create_message(scope(sam), general, %{}, [temp_file(portrait_jpeg, "portrait.jpg")])

      assert {upload.width, upload.height} == {600, 800}
      stored = File.read!(Uploads.path(upload))
      refute stored =~ "GPS"
      assert Techat.Uploads.Metadata.jpeg_orientation(stored) == 6
      assert Techat.Uploads.FileType.detect_binary(stored) == {"image/jpeg", 600, 800}

      # Member photo
      {:ok, sam} = Uploads.set_photo(scope(sam), sam.id, temp_file(portrait_jpeg, "me.jpg"))
      {:ok, photo} = Uploads.get_photo(scope(sam), sam.photo_id)
      assert {photo.width, photo.height} == {600, 800}
      stored_photo = File.read!(Uploads.path(photo))
      refute stored_photo =~ "GPS"
      assert Techat.Uploads.Metadata.jpeg_orientation(stored_photo) == 6

      # Agent photo
      {agent, _token} = agent_fixture(sam, %{"name" => "Claude"})
      {:ok, agent} = Uploads.set_photo(scope(sam), agent.id, temp_file(portrait_jpeg, "bot.jpg"))
      {:ok, agent_photo} = Uploads.get_photo(scope(sam), agent.photo_id)
      assert {agent_photo.width, agent_photo.height} == {600, 800}
      stored_agent_photo = File.read!(Uploads.path(agent_photo))
      refute stored_agent_photo =~ "GPS"
      assert Techat.Uploads.Metadata.jpeg_orientation(stored_agent_photo) == 6
    end

    test "strips eXIf and tEXt chunks from uploaded PNG profile photos and updates stored size",
         %{sam: sam} do
      png_chunk = fn type, data ->
        crc = :erlang.crc32([type, data])
        <<byte_size(data)::32, type::binary, data::binary, crc::32>>
      end

      png_with_meta =
        IO.iodata_to_binary([
          <<0x89, "PNG\r\n", 0x1A, "\n">>,
          png_chunk.("IHDR", <<10::32, 10::32, 8, 2, 0, 0, 0>>),
          png_chunk.("eXIf", <<"MM", 0, 42, "GPS 51.5N">>),
          png_chunk.("tEXt", <<"Author", 0, "Secret">>),
          png_chunk.("IDAT", <<0x78, 0x9C, 0x63, 0, 0, 0, 2, 0, 1>>),
          png_chunk.("IEND", <<>>)
        ])

      {:ok, sam} = Uploads.set_photo(scope(sam), sam.id, temp_file(png_with_meta, "me.png"))
      {:ok, photo} = Uploads.get_photo(scope(sam), sam.photo_id)

      stored = File.read!(Uploads.path(photo))
      assert photo.content_type == "image/png"
      assert photo.size == byte_size(stored)
      assert photo.size < byte_size(png_with_meta)
      refute stored =~ "GPS"
      refute stored =~ "Secret"
      assert Techat.Uploads.FileType.detect_binary(stored) == {"image/png", 10, 10}
    end
  end
end
