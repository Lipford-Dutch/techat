defmodule TechatWeb.Api.FilesTest do
  @moduledoc """
  Files for agents (#100): every message the API returns carries its files
  with a signed address, the address works with no header for five minutes
  and only while access holds, `GET /api/files/:id` answers a fresh one,
  and `POST /api/rooms/:room/files` attaches files under the page's rules.
  """
  use TechatWeb.ApiCase

  import Ecto.Query, only: [from: 2]

  alias Techat.{Chat, Repo}
  alias Techat.Accounts.{Admin, Agents, PersonalTokens}
  alias Techat.Uploads.{Storage, Upload}
  alias TechatWeb.Api.{AgentAuth, FileAddress}

  setup do
    limits = Application.get_env(:techat, Techat.Chat.ActionLimiter)
    on_exit(fn -> Application.put_env(:techat, Techat.Chat.ActionLimiter, limits) end)
    :ok
  end

  ## Helpers

  # A message by `member` in `room` with files, through the page's path.
  defp message_with_files(member, room, files, body \\ "") do
    files = for {content, name} <- files, do: temp_file(content, name)
    {:ok, message} = Chat.create_message(Scope.for_member(member), room, %{"body" => body}, files)
    Repo.preload(message, :uploads, force: true)
  end

  # The scope a request with `token` acts as, as the API makes it.
  defp token_scope(token) do
    {:ok, scope} = AgentAuth.authenticate_token(token)
    %{scope | credential: AgentAuth.credential(token)}
  end

  # Fetches an address with no Authorization header.
  defp fetch(url, method \\ :get) do
    %URI{path: path, query: query} = URI.parse(url)

    build_conn()
    |> Phoenix.ConnTest.dispatch(TechatWeb.Endpoint, method, path <> "?" <> query)
  end

  defp multipart(parts) do
    boundary = "techat-test-#{System.unique_integer([:positive])}"

    body =
      Enum.map_join(parts, fn
        {:file, filename, content} ->
          "--#{boundary}\r\ncontent-disposition: form-data; name=\"file\"; filename=\"#{filename}\"\r\n" <>
            "content-type: application/octet-stream\r\n\r\n" <> content <> "\r\n"

        {:raw_file, disposition, content} ->
          "--#{boundary}\r\ncontent-disposition: #{disposition}\r\n\r\n" <> content <> "\r\n"

        {:field, name, value} ->
          "--#{boundary}\r\ncontent-disposition: form-data; name=\"#{name}\"\r\n\r\n#{value}\r\n"
      end) <> "--#{boundary}--\r\n"

    {boundary, body}
  end

  defp post_files(token, room, parts, headers \\ []) do
    {boundary, body} = multipart(parts)

    token
    |> api_conn([{"content-type", "multipart/form-data; boundary=#{boundary}"} | headers])
    |> Phoenix.ConnTest.dispatch(TechatWeb.Endpoint, :post, "/api/rooms/#{room}/files", body)
  end

  defp stored_bytes(file_id) do
    upload = Repo.get!(Upload, file_id)
    File.read!(Storage.path!(upload.stored_name))
  end

  ## The message shape

  describe "files in the message shape" do
    test "every endpoint that returns a message carries files with a working url", ctx do
      %{sam: sam, general: general, token: token, agent: agent} = ctx

      message =
        message_with_files(
          sam,
          general,
          [{png(4, 3), "chart.png"}, {"notes", "notes.txt"}],
          "zebrafile for @Claude"
        )

      reply = message_with_files(sam, general, [{"r", "reply.txt"}])
      {:ok, _} = Chat.pin_message(Scope.for_member(sam), message.id)

      {:ok, threaded} =
        Chat.create_message(Scope.for_member(sam), general, %{
          "body" => "in thread",
          "parent_id" => message.id
        })

      _ = {reply, threaded, agent}

      shapes = [
        fn -> json!(get_api(token, "/api/rooms/general/messages"), 200)["messages"] end,
        fn -> [json!(get_api(token, "/api/messages/#{message.id}/thread"), 200)["parent"]] end,
        fn -> json!(get_api(token, "/api/rooms/general/pins"), 200)["pins"] end,
        fn -> json!(get_api(token, "/api/search?q=zebrafile"), 200)["results"] end,
        fn -> json!(get_api(token, "/api/mentions"), 200)["mentions"] end,
        fn ->
          conn =
            token
            |> api_conn()
            |> Phoenix.ConnTest.dispatch(
              TechatWeb.Endpoint,
              :put,
              "/api/messages/#{message.id}/reactions/thumbs_up"
            )

          [json!(conn, 200)]
        end
      ]

      for shape <- shapes do
        found = Enum.find(shape.(), &(&1["id"] == message.id))
        assert found, "message ##{message.id} missing"
        assert [png_file, txt_file] = Enum.sort_by(found["files"], & &1["id"])

        assert %{
                 "name" => "chart.png",
                 "content_type" => "image/png",
                 "type" => "image/png",
                 "width" => 4,
                 "height" => 3
               } = png_file

        assert %{"name" => "notes.txt", "content_type" => "application/octet-stream"} = txt_file
        assert txt_file["width"] == nil and txt_file["height"] == nil
        assert txt_file["size"] == 5
        assert fetch(txt_file["url"]).resp_body == "notes"
      end
    end

    test "the MCP read tools carry the same files", %{sam: sam, general: general, token: token} do
      message = message_with_files(sam, general, [{"hello", "a.txt"}])
      result = TechatWeb.McpCase.call_tool(token, "read_room", %{"room" => "general"})
      {text, structured} = TechatWeb.McpCase.tool_ok!(result)
      found = Enum.find(structured["messages"], &(&1["id"] == message.id))
      assert [%{"name" => "a.txt", "url" => url, "id" => file_id}] = found["files"]
      assert text =~ "1 file ##{file_id}"
      assert fetch(url).resp_body == "hello"
    end

    test "a removed message carries no files", %{sam: sam, general: general, token: token} do
      message = message_with_files(sam, general, [{"x", "x.txt"}])
      {:ok, _} = Chat.delete_message(Scope.for_member(sam), message.id)

      %{"messages" => messages} = json!(get_api(token, "/api/rooms/general/messages"), 200)
      found = Enum.find(messages, &(&1["id"] == message.id))
      assert found["deleted"] == true
      assert found["files"] == []
    end

    test "an attachment-only message has an empty body", ctx do
      message = message_with_files(ctx.sam, ctx.general, [{"x", "x.txt"}])
      %{"messages" => messages} = json!(get_api(ctx.token, "/api/rooms/general/messages"), 200)
      found = Enum.find(messages, &(&1["id"] == message.id))
      assert found["body"] == ""
      assert [_] = found["files"]
    end
  end

  ## The signed address

  describe "the signed address" do
    setup %{sam: sam, general: general, token: token} do
      message = message_with_files(sam, general, [{"secret plan", "plan.txt"}])
      [upload] = message.uploads
      %{message: message, upload: upload, scope: token_scope(token)}
    end

    test "works with no header, as a download, and with HEAD", %{upload: upload, scope: scope} do
      url = FileAddress.url(upload.id, scope)
      assert url =~ "/api/files/#{upload.id}/download?token="

      conn = fetch(url)
      assert conn.status == 200
      assert conn.resp_body == "secret plan"
      assert get_resp_header(conn, "content-type") == ["application/octet-stream"]
      assert [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ ~s(attachment; filename="plan.txt")
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
      assert get_resp_header(conn, "cache-control") == ["private, no-store"]
      assert get_resp_header(conn, "content-security-policy") == ["sandbox; default-src 'none'"]

      head = fetch(url, :head)
      assert head.status == 200
      assert head.resp_body == ""
    end

    test "an image is still a download with its stored type", ctx do
      message = message_with_files(ctx.sam, ctx.general, [{png(), "pic.png"}])
      [upload] = message.uploads
      conn = fetch(FileAddress.url(upload.id, ctx.scope))
      assert conn.status == 200
      assert get_resp_header(conn, "content-type") == ["image/png"]
      assert [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ "attachment;"
    end

    test "lasts five minutes and not a second more", %{upload: upload, scope: scope} do
      now = System.os_time(:second)
      assert fetch(FileAddress.url(upload.id, scope, signed_at: now - 299)).status == 200

      conn = fetch(FileAddress.url(upload.id, scope, signed_at: now - 301))
      assert error!(conn, 404) == "not_found"
    end

    test "after the agent left the room: 404", ctx do
      url = FileAddress.url(ctx.upload.id, ctx.scope)
      {:ok, _} = Agents.remove_from_room(Scope.for_member(ctx.sam), ctx.agent.id, ctx.general.id)
      assert error!(fetch(url), 404) == "not_found"
    end

    test "after the agent was revoked: 404", ctx do
      url = FileAddress.url(ctx.upload.id, ctx.scope)
      assert fetch(url).status == 200
      {:ok, _} = Agents.revoke_agent(Scope.for_member(ctx.sam), ctx.agent.id)
      assert error!(fetch(url), 404) == "not_found"
    end

    test "after its owner was deactivated: 404", ctx do
      url = FileAddress.url(ctx.upload.id, ctx.scope)
      {:ok, _} = Admin.deactivate_member(Scope.for_member(ctx.owner), ctx.sam.id)
      assert error!(fetch(url), 404) == "not_found"
    end

    test "a person's address ends when they are deactivated", ctx do
      {_, pat} = pat_fixture(ctx.sam, ["read"])
      url = FileAddress.url(ctx.upload.id, token_scope(pat))
      assert fetch(url).status == 200
      {:ok, _} = Admin.deactivate_member(Scope.for_member(ctx.owner), ctx.sam.id)
      assert error!(fetch(url), 404) == "not_found"
    end

    test "after the token that asked for it was revoked: 404, though the agent still may read",
         ctx do
      %{sam: sam, agent: agent} = ctx
      # A second token keeps the agent itself working.
      {:ok, _second} = Agents.add_token(Scope.for_member(sam), agent.id, "second")
      url = FileAddress.url(ctx.upload.id, ctx.scope)
      {:ok, [first | _]} = Agents.list_tokens(Scope.for_member(sam), agent.id)
      assert :ok = Agents.revoke_token(Scope.for_member(sam), agent.id, first.id)
      assert error!(fetch(url), 404) == "not_found"
    end

    test "a personal access token's address ends when it is revoked", ctx do
      {record, pat} = pat_fixture(ctx.sam, ["read"])
      url = FileAddress.url(ctx.upload.id, token_scope(pat))
      assert fetch(url).status == 200
      assert :ok = PersonalTokens.revoke_token(Scope.for_member(ctx.sam), record.id)
      assert error!(fetch(url), 404) == "not_found"
    end

    test "after the message was removed: 404", ctx do
      url = FileAddress.url(ctx.upload.id, ctx.scope)
      {:ok, _} = Chat.delete_message(Scope.for_member(ctx.sam), ctx.message.id)
      assert error!(fetch(url), 404) == "not_found"
    end

    test "a tampered token, another file's id, or another member's address: 404", ctx do
      url = FileAddress.url(ctx.upload.id, ctx.scope)
      %URI{query: query} = URI.parse(url)
      %{"token" => signed} = URI.decode_query(query)

      # One character changed.
      {head, <<c, tail::binary>>} = String.split_at(signed, div(byte_size(signed), 2))
      tampered = head <> <<if(c == ?A, do: ?B, else: ?A)>> <> tail
      path = "/api/files/#{ctx.upload.id}/download?"
      assert error!(get(build_conn(), path <> URI.encode_query(token: tampered)), 404)
      assert error!(get(build_conn(), path), 404)

      # A valid token under another file's id.
      other = message_with_files(ctx.sam, ctx.general, [{"other", "other.txt"}])
      [other_upload] = other.uploads

      assert error!(
               get(
                 build_conn(),
                 "/api/files/#{other_upload.id}/download?" <> URI.encode_query(token: signed)
               ),
               404
             )

      # Signed for Sam with the agent's token: the token does not act as Sam.
      forged = %{ctx.scope | member: ctx.sam}
      assert error!(fetch(FileAddress.url(ctx.upload.id, forged)), 404)
    end

    test "a malformed query is a 400, not a 401", ctx do
      conn = get(build_conn(), "/api/files/#{ctx.upload.id}/download?token=%FF")
      assert error!(conn, 400) == "bad_request"
    end

    test "fetches are limited per member", ctx do
      limits = Application.get_env(:techat, Techat.Chat.ActionLimiter, [])[:limits] || []

      Application.put_env(:techat, Techat.Chat.ActionLimiter,
        limits: Keyword.put(limits, :file, {2, 60})
      )

      url = FileAddress.url(ctx.upload.id, ctx.scope)
      assert fetch(url).status == 200
      assert fetch(url).status == 200
      conn = fetch(url)
      assert error!(conn, 429) == "rate_limited"
      assert get_resp_header(conn, "retry-after") == ["10"]
    end
  end

  describe "GET /api/files/:id" do
    test "answers the file, its message and room, and a fresh url", ctx do
      message = message_with_files(ctx.sam, ctx.general, [{jpeg(8, 6), "p.jpg"}])
      [upload] = message.uploads
      body = json!(get_api(ctx.token, "/api/files/#{upload.id}"), 200)

      assert %{
               "id" => id,
               "name" => "p.jpg",
               "content_type" => "image/jpeg",
               "width" => 8,
               "height" => 6,
               "message_id" => message_id,
               "room" => "general",
               "url" => url
             } = body

      assert id == upload.id and message_id == message.id
      assert fetch(url).status == 200
    end

    test "a file in a room the agent is not in is 404", ctx do
      private = room_fixture(ctx.sam, %{"kind" => "private", "name" => "Secret"})
      message = message_with_files(ctx.sam, private, [{"x", "x.txt"}])
      [upload] = message.uploads
      assert error!(get_api(ctx.token, "/api/files/#{upload.id}"), 404) == "not_found"
      assert error!(get_api(ctx.token, "/api/files/999999999"), 404) == "not_found"
      assert error!(get_api(ctx.token, "/api/files/abc"), 404) == "not_found"
      assert get_api(nil, "/api/files/#{upload.id}").status == 401
    end
  end

  describe "guests" do
    test "an address made before its person became a guest and left the room: 404", ctx do
      pat_owner = member_fixture(%{name: "Pat"})
      private = room_fixture(ctx.sam, %{"kind" => "private", "name" => "Plans"})
      :ok = Techat.Chat.Memberships.join_rooms(pat_owner, [private.id]) |> then(fn _ -> :ok end)
      message = message_with_files(ctx.sam, private, [{"plan", "plan.txt"}])
      [upload] = message.uploads

      {_, pat} = pat_fixture(pat_owner, ["read"])
      url = FileAddress.url(upload.id, token_scope(pat))
      assert fetch(url).status == 200

      {:ok, _} = Admin.make_guest(Scope.for_member(ctx.owner), pat_owner.id, [private.id])
      assert error!(fetch(url), 404) == "not_found"
      assert get_api(pat, "/api/files/#{upload.id}").status == 401
    end

    test "an address for a guest is refused, whatever it is signed with", ctx do
      guest = guest_fixture([ctx.general])
      message = message_with_files(ctx.sam, ctx.general, [{"x", "x.txt"}])
      [upload] = message.uploads
      forged = %{token_scope(ctx.token) | member: guest}
      assert error!(fetch(FileAddress.url(upload.id, forged)), 404)
    end
  end

  ## Attaching

  describe "POST /api/rooms/:room/files" do
    test "posts one message with the files, body, and a thread reply", ctx do
      parent = message_fixture(ctx.sam, ctx.general, "parent")

      conn =
        post_files(ctx.token, "general", [
          {:file, "a.txt", "alpha"},
          {:file, "b.png", png(2, 2)},
          {:field, "body", "Here you go"},
          {:field, "thread", "#{parent.id}"},
          {:field, "also_send_to_room", "true"},
          {:field, "work_label", "reports"}
        ])

      body = json!(conn, 201)
      assert body["body"] == "Here you go"
      assert body["thread"] == parent.id
      assert body["also_in_room"] == true
      assert body["work_label"] == "reports"
      assert body["author"]["id"] == ctx.agent.id
      assert [a, b] = body["files"]
      assert a["name"] == "a.txt" and a["content_type"] == "application/octet-stream"
      assert b["name"] == "b.png" and b["content_type"] == "image/png"
      assert fetch(a["url"]).resp_body == "alpha"

      # Nothing left waiting in the pending folder.
      assert Path.wildcard(Path.join(Storage.pending_dir(), "api-*")) == []
    end

    test "an attachment alone has an empty body", ctx do
      body = json!(post_files(ctx.token, "general", [{:file, "only.txt", "x"}]), 201)
      assert body["body"] == ""
    end

    test "too large: 413 with the page's sentence", ctx do
      put_upload_config(max_upload_mb: 1)
      big = :binary.copy("x", 1_000_001)
      conn = post_files(ctx.token, "general", [{:file, "big.bin", big}])
      assert error!(conn, 413) == "upload_too_large"
      assert Jason.decode!(conn.resp_body)["error"]["message"] =~ "Upload is over 1 MB"
      assert Path.wildcard(Path.join(Storage.pending_dir(), "api-*")) == []
    end

    test "the type comes from the bytes, not the name", ctx do
      body = json!(post_files(ctx.token, "general", [{:file, "photo.jpg", "<html>"}]), 201)

      assert [%{"name" => "photo.jpg", "content_type" => "application/octet-stream"}] =
               body["files"]
    end

    test "HEIC, whatever its name: 415 with the page's sentence", ctx do
      conn = post_files(ctx.token, "general", [{:file, "photo.jpg", heic()}])
      assert error!(conn, 415) == "heic"
      assert conn.resp_body =~ "HEIC"
    end

    test "over the hourly quota: 429", ctx do
      put_upload_config(max_upload_mb_per_hour: 1)
      half = :binary.copy("x", 600_000)
      assert json!(post_files(ctx.token, "general", [{:file, "a.bin", half}]), 201)
      conn = post_files(ctx.token, "general", [{:file, "b.bin", half}])
      assert error!(conn, 429) == "upload_bytes_exceeded"
      assert get_resp_header(conn, "retry-after") == ["60"]
    end

    test "too many files per message: 422", ctx do
      files = for i <- 1..11, do: {:file, "#{i}.txt", "x"}
      conn = post_files(ctx.token, "general", files)
      assert error!(conn, 422) == "too_many_files"
      assert conn.resp_body =~ "up to 10 files"
      assert Path.wildcard(Path.join(Storage.pending_dir(), "api-*")) == []
    end

    test "EXIF is removed from a JPEG before it is stored", ctx do
      segment = fn marker, payload ->
        <<0xFF, marker, byte_size(payload) + 2::16, payload::binary>>
      end

      jpeg =
        <<0xFF, 0xD8>> <>
          segment.(0xE1, <<"Exif", 0, 0, "GPS 37.7749N 122.4194W CameraModel Canon">>) <>
          segment.(0xC0, <<8, 6::16, 8::16, 1, 1, 0x11, 0>>) <>
          segment.(0xDA, <<1, 1, 0, 0, 63, 0>>) <> <<0x12, 0x34>> <> <<0xFF, 0xD9>>

      body = json!(post_files(ctx.token, "general", [{:file, "geo.jpg", jpeg}]), 201)
      [%{"id" => id, "content_type" => "image/jpeg"}] = body["files"]
      stored = stored_bytes(id)
      refute stored =~ "GPS"
      refute stored =~ "Canon"
    end

    test "an idempotent retry makes one message", ctx do
      headers = [{"idempotency-key", "upload-1"}]
      first = json!(post_files(ctx.token, "general", [{:file, "a.txt", "a"}], headers), 201)
      second = json!(post_files(ctx.token, "general", [{:file, "a.txt", "a"}], headers), 201)
      assert first["id"] == second["id"]

      count =
        Repo.aggregate(
          from(u in Upload, where: u.uploader_id == ^ctx.agent.id),
          :count
        )

      assert count == 1
    end

    test "a hand-made body: no file, a field twice, unknown parts, a path in the name", ctx do
      assert error!(post_files(ctx.token, "general", [{:field, "body", "hi"}]), 422) == "no_file"

      conn =
        post_files(ctx.token, "general", [
          {:file, "a.txt", "a"},
          {:field, "body", "one"},
          {:field, "body", "two"}
        ])

      assert error!(conn, 400) == "bad_request"

      assert error!(post_files(ctx.token, "general", [{:field, "other", "x"}]), 400) ==
               "bad_request"

      # Two file parts are two files.
      body =
        json!(
          post_files(ctx.token, "general", [{:file, "a.txt", "a"}, {:file, "a.txt", "b"}]),
          201
        )

      assert length(body["files"]) == 2

      body = json!(post_files(ctx.token, "general", [{:file, "../../etc/passwd", "x"}]), 201)
      [%{"name" => name}] = body["files"]
      refute name =~ "/"

      # A file part with no filename still gets a name.
      body =
        json!(
          post_files(ctx.token, "general", [{:raw_file, ~s(form-data; name="file"), "x"}]),
          201
        )

      [%{"name" => name}] = body["files"]
      assert is_binary(name) and name != ""
    end

    test "a 1 MB file name is refused before anything is stored", ctx do
      long = String.duplicate("a", 1_000_000)
      conn = post_files(ctx.token, "general", [{:file, long, "x"}])
      assert error!(conn, 400) == "bad_request"
      assert conn.resp_body =~ "16 KB"
    end

    test "not multipart, a bad thread, or an empty body", ctx do
      conn = post_json(ctx.token, "/api/rooms/general/files", %{"body" => "x"})
      assert error!(conn, 415) == "unsupported_media_type"

      conn = post_files(ctx.token, "general", [{:file, "a.txt", "a"}, {:field, "thread", "x"}])
      assert error!(conn, 400) == "bad_request"

      conn =
        ctx.token
        |> api_conn([{"content-type", "multipart/form-data; boundary=zzz"}])
        |> Phoenix.ConnTest.dispatch(TechatWeb.Endpoint, :post, "/api/rooms/general/files", "")

      assert error!(conn, 400) == "bad_request"
    end

    test "only where the agent may post, and only with write", ctx do
      private = room_fixture(ctx.sam, %{"kind" => "private", "name" => "Elsewhere"})
      conn = post_files(ctx.token, private.slug, [{:file, "a.txt", "a"}])
      assert error!(conn, 404) == "not_found"

      {_, read_only} = pat_fixture(ctx.sam, ["read"])
      conn = post_files(read_only, "general", [{:file, "a.txt", "a"}])
      assert error!(conn, 403) == "insufficient_scope"

      {_, writer} = pat_fixture(ctx.sam, ["read", "write"], "Writer")
      assert json!(post_files(writer, "general", [{:file, "a.txt", "a"}]), 201)
    end

    test "a guest's former token cannot attach", ctx do
      pat_owner = member_fixture(%{name: "Quinn"})
      {_, pat} = pat_fixture(pat_owner, ["read", "write"])
      {:ok, _} = Admin.make_guest(Scope.for_member(ctx.owner), pat_owner.id, [])
      assert post_files(pat, "general", [{:file, "a.txt", "a"}]).status == 401
    end
  end

  describe "webhooks" do
    test "a message made with files sends message.created, over the API and MCP", ctx do
      service = Techat.FakePush.start()

      {:ok, _webhook, _secret} =
        Techat.Webhooks.add_webhook(Scope.for_member(ctx.owner), %{
          "name" => "files",
          "url" => service.url <> "/in",
          "allow_private" => true,
          "events" => ["message.created"]
        })

      sent = json!(post_files(ctx.token, "general", [{:file, "a.txt", "a"}]), 201)
      assert_receive {:push_request, req}
      body = Jason.decode!(req.body)
      assert body["type"] == "message.created"
      assert body["data"]["message"]["id"] == sent["id"]

      {_, attached} =
        ctx.token
        |> TechatWeb.McpCase.call_tool("attach_file", %{
          "room" => "general",
          "name" => "b.txt",
          "content_base64" => Base.encode64("b")
        })
        |> TechatWeb.McpCase.tool_ok!()

      assert_receive {:push_request, req}
      body = Jason.decode!(req.body)
      assert body["type"] == "message.created"
      assert body["data"]["message"]["id"] == attached["id"]
    end
  end
end
