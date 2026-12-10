defmodule TechatWeb.UploadControllerTest do
  use TechatWeb.ConnCase

  alias Techat.{Chat, Uploads}
  alias Techat.Accounts.{Admin, Scope}

  setup %{conn: conn} do
    owner = owner_fixture()
    sam = member_fixture(%{"name" => "Sam Taylor"})
    rae = member_fixture(%{"name" => "Rae Lee"})
    {:ok, general} = Chat.get_room(Scope.for_member(sam), "general")

    %{
      owner: owner,
      sam: sam,
      rae: rae,
      general: general,
      sam_conn: sign_in_member(conn, sam),
      rae_conn: sign_in_member(build_conn(), rae)
    }
  end

  defp attach(member, room, content, name) do
    {:ok, %{uploads: [upload]}} =
      Chat.create_message(Scope.for_member(member), room, %{}, [temp_file(content, name)])

    upload
  end

  defp header(conn, name), do: conn |> get_resp_header(name) |> List.first()

  defp assert_safe_headers(conn) do
    assert header(conn, "x-content-type-options") == "nosniff"
    assert header(conn, "cache-control") == "private, no-store"
    assert header(conn, "content-security-policy") == "sandbox; default-src 'none'"
  end

  defp assert_download(conn) do
    assert conn.status == 200
    assert header(conn, "content-type") == "application/octet-stream"
    assert header(conn, "content-disposition") =~ ~r/^attachment; /
    assert_safe_headers(conn)
  end

  test "an image is served inline with its own type and the same bytes",
       %{sam_conn: conn, rae: rae, general: general} do
    upload = attach(rae, general, png(), "shot.png")
    conn = get(conn, ~p"/uploads/#{upload.id}")

    assert conn.status == 200
    assert response(conn, 200) == png()
    assert header(conn, "content-type") == "image/png"
    assert header(conn, "content-disposition") =~ ~r/^inline; filename="shot.png"/
    assert_safe_headers(conn)
  end

  test "each of the four image types keeps exactly its type",
       %{sam_conn: conn, rae: rae, general: general} do
    for {bytes, type} <- [
          {png(), "image/png"},
          {jpeg(), "image/jpeg"},
          {gif(), "image/gif"},
          {webp(), "image/webp"}
        ] do
      upload = attach(rae, general, bytes, "picture")
      assert header(get(conn, ~p"/uploads/#{upload.id}"), "content-type") == type
    end
  end

  test "HTML, an SVG with a script and HTML named .png are downloads that cannot run",
       %{sam_conn: conn, rae: rae, general: general} do
    for {content, name} <- [
          {"<!doctype html><script>alert(document.cookie)</script>", "page.html"},
          {svg_with_script(), "drawing.svg"},
          {"<html><script>alert(1)</script></html>", "cat.png"},
          {~s(<?xml version="1.0"?><x/>), "data.xml"}
        ] do
      upload = attach(rae, general, content, name)
      conn = get(conn, ~p"/uploads/#{upload.id}")
      assert_download(conn)
      assert response(conn, 200) == content
    end
  end

  test "a file a browser called image/png whose bytes are not PNG is not inline",
       %{sam_conn: conn, rae: rae, general: general} do
    # The browser's claim never reaches the server's decision: only the bytes do.
    upload = attach(rae, general, "GIF? no. PNG? no. Just text.", "claims.png")
    assert upload.content_type == "application/octet-stream"
    assert_download(get(conn, ~p"/uploads/#{upload.id}"))
  end

  test "odd names are offered for download safely",
       %{sam_conn: conn, rae: rae, general: general} do
    long = String.duplicate("n", 300) <> ".txt"

    for name <- [
          "../../etc/passwd",
          "..\\..\\boot.ini",
          "a\0b.txt",
          "bell\a\r\nSet-Cookie: x=1.txt",
          ~s{quote" and 'single'.txt},
          long,
          "отчёт 日本語.txt"
        ] do
      upload = attach(rae, general, "content", name)
      conn = get(conn, ~p"/uploads/#{upload.id}")
      assert_download(conn)
      disposition = header(conn, "content-disposition")

      # One line, the plain fallback quoted with nothing that ends the quote,
      # and the full name percent-encoded.
      refute disposition =~ ~r/[\r\n\0]/
      assert [_, fallback] = Regex.run(~r/filename="([^"]*)";/, disposition)
      assert fallback =~ ~r/^[A-Za-z0-9 ._()+-]+$/

      assert disposition =~
               "filename*=UTF-8''" <> URI.encode(upload.original_name, &URI.char_unreserved?/1)

      assert Uploads.path(upload) =~ ~r"/uploads/[0-9a-f]{2}/[0-9a-f]{2}/[0-9a-f]{32}$"
    end
  end

  describe "refused with 404" do
    setup %{owner: owner, sam: sam} do
      private = room_fixture(owner, %{"kind" => "private"})
      {:ok, _} = Chat.add_member(Scope.for_member(owner), private.id, sam.id)
      %{upload: attach(owner, private, png(), "secret.png")}
    end

    test "a member of the private room gets it", %{sam_conn: conn, upload: upload} do
      assert get(conn, ~p"/uploads/#{upload.id}").status == 200
    end

    test "a non-member of the private room", %{rae_conn: conn, upload: upload} do
      assert get(conn, ~p"/uploads/#{upload.id}").status == 404
    end

    test "a signed-out visitor", %{upload: upload} do
      conn = get(build_conn(), ~p"/uploads/#{upload.id}")
      assert conn.status == 404
      refute response(conn, 404) =~ "PNG"
    end

    test "a deactivated member", %{sam_conn: conn, sam: sam, owner: owner, upload: upload} do
      {:ok, _} = Admin.deactivate_member(Scope.for_member(owner), sam.id)
      assert get(conn, ~p"/uploads/#{upload.id}").status == 404
    end

    test "a missing id, an id that is not a number and a removed message",
         %{sam_conn: conn, owner: owner, upload: upload} do
      for id <- ["999999", "abc", "1%00", "9999999999999999999999"] do
        assert get(conn, "/uploads/#{id}").status == 404
      end

      {:ok, _} = Chat.delete_message(Scope.for_member(owner), upload.message_id)
      assert get(conn, ~p"/uploads/#{upload.id}").status == 404
    end
  end

  test "an id is digits only: a sign, a space, a leading zero or a decimal is 404",
       %{sam_conn: conn, rae: rae, general: general} do
    # Make sure an upload with id 1 exists, so a lax parser would find it.
    upload = attach(rae, general, png(), "one.png")
    id = upload.id
    assert get(conn, "/uploads/#{id}").status == 200

    for bad <- ["+#{id}", "#{id}.0", "0#{id}", "%20#{id}", "#{id}%20", "-#{id}", "#{id}e0"] do
      assert get(conn, "/uploads/" <> bad).status == 404, "/uploads/#{bad} was served"
      assert get(conn, "/photos/" <> bad).status == 404
    end
  end

  describe "photos" do
    setup %{rae: rae} do
      {:ok, rae} = Uploads.set_photo(Scope.for_member(rae), rae.id, temp_file(png(), "me.png"))
      %{rae: rae}
    end

    test "any signed-in member gets a photo, with the same headers",
         %{sam_conn: conn, rae: rae} do
      conn = get(conn, ~p"/photos/#{rae.photo_id}")
      assert response(conn, 200) == png()
      assert header(conn, "content-type") == "image/png"
      assert_safe_headers(conn)
    end

    test "a signed-out visitor is refused a photo", %{rae: rae} do
      assert get(build_conn(), ~p"/photos/#{rae.photo_id}").status == 404
    end

    test "an attachment is not a photo, nor a photo an attachment",
         %{sam_conn: conn, rae: rae, general: general} do
      upload = attach(rae, general, png(), "a.png")
      assert get(conn, ~p"/photos/#{upload.id}").status == 404
      assert get(conn, ~p"/uploads/#{rae.photo_id}").status == 404
      assert get(conn, "/photos/abc").status == 404
    end
  end
end
