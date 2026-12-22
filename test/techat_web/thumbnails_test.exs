defmodule TechatWeb.ThumbnailsTest do
  @moduledoc """
  Thumbnails (#102) through every door: the page's composer, the API and
  MCP all get one for each of the four image types; the room swaps it in
  live; it is served only to whoever may fetch the original, with fixed
  headers; agents get a signed `thumbnail_url`; and the photo picker asks
  for the four types only.
  """
  # The thumbnail worker is outside each test: the sandbox is shared.
  use TechatWeb.ApiCase, async: false

  import Phoenix.LiveViewTest
  import Ecto.Query, only: [from: 2]
  import Techat.ImageFixtures

  alias Techat.{Chat, Repo}
  alias Techat.Uploads.{Thumbnailer, Thumbnails, Upload}
  alias TechatWeb.Api.{AgentAuth, FileAddress}

  @types [
    {:jpeg, "photo.jpg", "image/jpeg"},
    {:png, "chart.png", "image/png"},
    {:gif, "loop.gif", "image/gif"},
    {:webp, "pic.webp", "image/webp"}
  ]

  setup do
    old = Application.get_env(:techat, Thumbnails, [])
    Application.put_env(:techat, Thumbnails, Keyword.put(old, :auto, true))
    on_exit(fn -> Application.put_env(:techat, Thumbnails, old) end)
    :ok
  end

  defp settled(message_id, ms \\ 10_000) do
    uploads = Repo.all(from(u in Upload, where: u.message_id == ^message_id, order_by: u.id))

    cond do
      uploads != [] and Enum.all?(uploads, &(&1.thumbnail_status != "pending")) -> uploads
      ms <= 0 -> flunk("thumbnails still pending: #{inspect(uploads)}")
      true -> Process.sleep(20) && settled(message_id, ms - 20)
    end
  end

  defp post_image(member, room, format, name) do
    file = temp_file(image(format, 400, 300), name)
    {:ok, message} = Chat.create_message(Scope.for_member(member), room, %{"body" => ""}, [file])
    [upload] = settled(message.id)
    {message, upload}
  end

  defp fetch(url) do
    %URI{path: path, query: query} = URI.parse(url)
    Phoenix.ConnTest.dispatch(build_conn(), TechatWeb.Endpoint, :get, path <> "?" <> query)
  end

  defp multipart(filename, content) do
    boundary = "techat-thumb-#{System.unique_integer([:positive])}"

    body =
      "--#{boundary}\r\ncontent-disposition: form-data; name=\"file\"; filename=\"#{filename}\"\r\n" <>
        "content-type: application/octet-stream\r\n\r\n" <> content <> "\r\n--#{boundary}--\r\n"

    {boundary, body}
  end

  defp assert_webp_thumbnail(conn) do
    assert conn.status == 200
    assert <<"RIFF", _::32, "WEBP", _::binary>> = conn.resp_body
    assert get_resp_header(conn, "content-type") == ["image/webp"]
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    assert get_resp_header(conn, "content-security-policy") == ["sandbox; default-src 'none'"]
  end

  describe "every door" do
    test "the page's composer, and the room swaps the thumbnail in live", %{sam: sam} do
      conn = sign_in_member(build_conn(), sam)
      {:ok, view, _} = live(conn, ~p"/rooms/general")

      for {format, name, type} <- @types do
        input =
          file_input(view, "#attach-form", :files, [
            %{name: name, content: image(format, 400, 300), type: type}
          ])

        render_upload(input, name)
        view |> form("#composer", message: %{body: ""}) |> render_submit()

        id =
          Repo.one(from(m in Techat.Chat.Message, order_by: [desc: m.id], limit: 1, select: m.id))

        [upload] = settled(id)
        assert upload.thumbnail_status == "made", "#{name}: #{inspect(upload)}"

        # The page that sent it shows the thumbnail without a reload.
        assert eventually(fn ->
                 has_element?(
                   view,
                   ~s(#room-upload-open-#{upload.id}[data-preview="thumbnail"] img[src="/uploads/#{upload.id}/thumbnail"][alt="#{name}"])
                 )
               end)

        refute has_element?(view, ~s(#message-#{id} img[src="/uploads/#{upload.id}"]))
        assert_webp_thumbnail(get(conn, ~p"/uploads/#{upload.id}/thumbnail"))
      end
    end

    test "the API, with thumbnail_url", %{token: token} do
      for {format, name, _type} <- @types do
        {boundary, body} = multipart(name, image(format, 400, 300))

        sent =
          token
          |> api_conn([{"content-type", "multipart/form-data; boundary=#{boundary}"}])
          |> Phoenix.ConnTest.dispatch(
            TechatWeb.Endpoint,
            :post,
            "/api/rooms/general/files",
            body
          )
          |> json!(201)

        [%{"id" => file_id}] = sent["files"]
        [upload] = settled(sent["id"])
        assert upload.thumbnail_status == "made"

        file = json!(get_api(token, "/api/files/#{file_id}"), 200)
        assert file["thumbnail_url"] =~ "/api/files/#{file_id}/thumbnail?token="
        assert_webp_thumbnail(fetch(file["thumbnail_url"]))
        # The same shape in the room's messages.
        %{"messages" => messages} = json!(get_api(token, "/api/rooms/general/messages"), 200)
        found = Enum.find(messages, &(&1["id"] == sent["id"]))
        assert [%{"thumbnail_url" => "http" <> _}] = found["files"]
      end
    end

    test "MCP attach_file and get_file", %{token: token} do
      for {format, name, _type} <- @types do
        {_text, attached} =
          token
          |> TechatWeb.McpCase.call_tool("attach_file", %{
            "room" => "general",
            "name" => name,
            "content_base64" => Base.encode64(image(format, 400, 300))
          })
          |> TechatWeb.McpCase.tool_ok!()

        [upload] = settled(attached["id"])
        assert upload.thumbnail_status == "made"

        {_text, file} =
          token
          |> TechatWeb.McpCase.call_tool("get_file", %{"file_id" => upload.id})
          |> TechatWeb.McpCase.tool_ok!()

        assert_webp_thumbnail(fetch(file["thumbnail_url"]))
      end
    end

    test "a file with no thumbnail yet has a null thumbnail_url", %{
      sam: sam,
      general: general,
      token: token
    } do
      Application.put_env(:techat, Thumbnails, auto: false)
      file = temp_file(image(:png, 40, 30), "later.png")

      {:ok, message} =
        Chat.create_message(Scope.for_member(sam), general, %{"body" => ""}, [file])

      [upload] = Repo.all(from(u in Upload, where: u.message_id == ^message.id))
      assert upload.thumbnail_status == "pending"
      file = json!(get_api(token, "/api/files/#{upload.id}"), 200)
      assert Map.has_key?(file, "thumbnail_url")
      assert file["thumbnail_url"] == nil
    end
  end

  describe "an open page when no thumbnail can be made" do
    setup %{sam: sam} do
      {:ok, view, _} = live(sign_in_member(build_conn(), sam), ~p"/rooms/general")
      %{view: view}
    end

    test "too large to decode", ctx do
      upload = send_image(ctx, progressive_cmyk_jpeg(7071, 7071), "plates.jpg")
      assert_no_preview(ctx, upload, "too_large")
    end

    test "too slow, and stopped", ctx do
      thumbnail_config(timeout_ms: 1)
      upload = send_image(ctx, image(:png, 3000, 3000), "slow.png")
      assert_no_preview(ctx, upload, "timeout")
    end

    test "its job crashed", ctx do
      test = self()
      id = "crash-#{System.unique_integer()}"

      :telemetry.attach(
        id,
        [:techat, :thumbnail, :render],
        fn _, _, _, _ -> send(test, :rendering) end,
        nil
      )

      on_exit(fn -> :telemetry.detach(id) end)

      # A large PNG has no shrink-on-load: time enough to catch it.
      upload = send_image(ctx, image(:png, 6000, 6000), "slow.png")
      assert_receive :rendering, 5_000
      %{running: %{pid: job}} = :sys.get_state(Thumbnailer)
      Process.exit(job, :kill)
      assert_no_preview(ctx, upload, "crashed")
    end

    test "the queue was full", ctx do
      thumbnail_config(max_queue: 0)
      upload = send_image(ctx, image(:png, 64, 32), "later.png")
      assert_no_preview(ctx, upload, "queue_full")
    end

    test "the server stopped with it queued", ctx do
      # A server's next start marks what it left queued interrupted: a new
      # serving lock, then a new worker under it (#169).
      start_supervised!({Techat.ServingLock, name: Techat.ServingLock})
      :sys.suspend(Thumbnailer)
      upload = send_image(ctx, image(:png, 64, 32), "queued.png")
      :ok = Supervisor.terminate_child(Techat.Supervisor, Thumbnailer)
      {:ok, _} = Supervisor.restart_child(Techat.Supervisor, Thumbnailer)
      assert_no_preview(ctx, upload, "interrupted")
    end

    test "its file is missing from the disk", ctx do
      thumbnail_config(auto: false)
      upload = send_image(ctx, image(:png, 64, 32), "lost.png")
      assert has_element?(ctx.view, ~s(#room-upload-open-#{upload.id}[data-preview="pending"]))
      File.rm!(Techat.Uploads.path(upload))
      assert Thumbnailer.run(upload.id) == {:none, :missing}
      assert_no_preview(ctx, upload, "missing")
    end
  end

  describe "who may fetch a thumbnail" do
    setup %{sam: sam, general: general} do
      {message, upload} = post_image(sam, general, :jpeg, "plan.jpg")
      %{message: message, upload: upload}
    end

    test "a member who may read the room, asked again each time; a missing one is 404", ctx do
      conn = get(sign_in_member(build_conn(), ctx.sam), ~p"/uploads/#{ctx.upload.id}/thumbnail")
      assert_webp_thumbnail(conn)
      assert get_resp_header(conn, "cache-control") == ["private, no-cache"]
      assert get_resp_header(conn, "etag") == [~s("#{ctx.upload.thumbnail_name}")]
      assert get_resp_header(conn, "content-disposition") == ["inline"]

      none = get(sign_in_member(build_conn(), ctx.sam), ~p"/uploads/999999/thumbnail")
      assert none.status == 404
      assert get_resp_header(none, "cache-control") == ["no-store"]
    end

    test "the copy a browser kept: 304 while the member may read the room, 404 once they left",
         ctx do
      private = room_fixture(ctx.sam, %{name: "Secret", kind: "private"})
      rae = member_fixture(%{name: "Rae"})
      {:ok, _} = Chat.add_member(Scope.for_member(ctx.sam), private.id, rae.id)
      {_m, upload} = post_image(ctx.sam, private, :png, "kept.png")
      path = ~p"/uploads/#{upload.id}/thumbnail"
      rae_conn = fn -> sign_in_member(build_conn(), rae) end

      first = get(rae_conn.(), path)
      assert_webp_thumbnail(first)
      assert [etag] = get_resp_header(first, "etag")
      assert etag == ~s("#{upload.thumbnail_name}")

      kept = rae_conn.() |> put_req_header("if-none-match", etag) |> get(path)
      assert kept.status == 304
      assert kept.resp_body == ""
      assert get_resp_header(kept, "etag") == [etag]
      assert get_resp_header(kept, "cache-control") == ["private, no-cache"]

      # Another copy's tag gets the thumbnail itself.
      other = rae_conn.() |> put_req_header("if-none-match", ~s("other")) |> get(path)
      assert_webp_thumbnail(other)

      {:ok, _} = Chat.leave_room(Scope.for_member(rae), private.id)
      left = rae_conn.() |> put_req_header("if-none-match", etag) |> get(path)
      assert left.status == 404
      assert get_resp_header(left, "etag") == []
    end

    test "nobody signed out, and no one outside a private room", ctx do
      assert get(build_conn(), ~p"/uploads/#{ctx.upload.id}/thumbnail").status == 404

      private = room_fixture(ctx.sam, %{name: "Secret", kind: "private"})
      {_m, hidden} = post_image(ctx.sam, private, :png, "hidden.png")
      rae = member_fixture(%{name: "Rae"})
      rae_conn = sign_in_member(build_conn(), rae)
      assert get(rae_conn, ~p"/uploads/#{hidden.id}/thumbnail").status == 404
      assert get(rae_conn, ~p"/uploads/#{ctx.upload.id}/thumbnail").status == 200
    end

    test "a guest only in the rooms they are in", ctx do
      other = room_fixture(ctx.sam, %{name: "Other"})
      {_m, elsewhere} = post_image(ctx.sam, other, :png, "elsewhere.png")
      guest = guest_fixture([ctx.general])
      conn = sign_in_member(build_conn(), guest)
      assert get(conn, ~p"/uploads/#{ctx.upload.id}/thumbnail").status == 200

      assert get(build_conn() |> sign_in_member(guest), ~p"/uploads/#{elsewhere.id}/thumbnail").status ==
               404
    end

    test "nobody once the message is removed, and the file is gone", ctx do
      path = Techat.Uploads.thumbnail_path(ctx.upload)
      {:ok, _} = Chat.delete_message(Scope.for_member(ctx.sam), ctx.message.id)
      conn = sign_in_member(build_conn(), ctx.sam)
      assert get(conn, ~p"/uploads/#{ctx.upload.id}/thumbnail").status == 404
      refute File.exists?(path)
    end

    test "an agent with a signed address, and not without one", ctx do
      {:ok, scope} = AgentAuth.authenticate_token(ctx.token)
      scope = %{scope | credential: AgentAuth.credential(ctx.token)}
      url = FileAddress.thumbnail_url(ctx.upload.id, scope)
      assert_webp_thumbnail(fetch(url))

      # No token, a bad one, and the file's own address all fail.
      assert fetch(String.replace(url, ~r/token=.*/, "token=nope")).status == 404
      file_url = FileAddress.url(ctx.upload.id, scope)
      [_, token] = String.split(file_url, "token=")
      thumb_with_file_token = "/api/files/#{ctx.upload.id}/thumbnail?token=" <> token
      assert fetch("http://localhost" <> thumb_with_file_token).status == 404

      # A bearer token alone does not open the page's route.
      assert get_api(ctx.token, "/uploads/#{ctx.upload.id}/thumbnail").status == 404

      # Revoked, its addresses end with it.
      {:ok, _} = Techat.Accounts.Agents.revoke_agent(Scope.for_member(ctx.sam), ctx.agent.id)
      assert fetch(url).status == 404
    end
  end

  describe "the photo picker" do
    test "asks for the four image types, JPEG first, beside Attach files", %{sam: sam} do
      {:ok, view, _} = live(sign_in_member(build_conn(), sam), ~p"/rooms/general")
      assert has_element?(view, ~s(button#attach-button[aria-label="Attach files"]))
      assert has_element?(view, ~s(button#attach-button-photos[aria-label="Attach photos"]))

      assert has_element?(
               view,
               ~s(input#attach-button-photo-input[type="file"][accept="image/jpeg,image/png,image/gif,image/webp"][multiple])
             )

      # The general picker still takes any file.
      refute has_element?(view, ~s(#attach-form input[accept]))
    end
  end

  defp thumbnail_config(opts) do
    old = Application.get_env(:techat, Thumbnails, [])
    Application.put_env(:techat, Thumbnails, Keyword.merge(old, opts))
    on_exit(fn -> Application.put_env(:techat, Thumbnails, old) end)
  end

  defp send_image(ctx, content, name) do
    {:ok, message} =
      Chat.create_message(Scope.for_member(ctx.sam), ctx.general, %{"body" => ""}, [
        temp_file(content, name)
      ])

    Repo.one!(from(u in Upload, where: u.message_id == ^message.id))
  end

  # The page that was open all along says "No preview", and the row why.
  defp assert_no_preview(ctx, upload, reason) do
    assert eventually(fn ->
             has_element?(
               ctx.view,
               ~s(#room-upload-open-#{upload.id}[data-preview="none"]),
               "No preview"
             )
           end),
           "no \"No preview\" for #{reason}: #{inspect(Repo.get(Upload, upload.id))}"

    assert Repo.get!(Upload, upload.id).thumbnail_reason == reason
  end

  defp eventually(fun, ms \\ 5_000) do
    cond do
      fun.() -> true
      ms <= 0 -> false
      true -> Process.sleep(25) && eventually(fun, ms - 25)
    end
  end
end
