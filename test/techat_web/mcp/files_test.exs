defmodule TechatWeb.Mcp.FilesTest do
  @moduledoc """
  Files over MCP (#100): `get_file` answers a file with a fresh address,
  and `attach_file` posts one file in base64 through the page's path, with
  the page's refusals.
  """
  use TechatWeb.ApiCase

  import TechatWeb.McpCase
  alias Techat.{Chat, Repo}
  alias Techat.Uploads.{Storage, Upload}

  defp fetch(url) do
    %URI{path: path, query: query} = URI.parse(url)
    get(build_conn(), path <> "?" <> query)
  end

  # Calls attach_file as a client should: with `Mcp-Name: attach_file`.
  defp attach(token, args) do
    conn = attach_raw(token, Map.merge(%{"room" => "general", "name" => "a.txt"}, args))
    %{"result" => result} = rpc!(conn, 200)
    result
  end

  defp attach_raw(token, args, headers \\ [{"mcp-name", "attach_file"}], name \\ "attach_file") do
    body =
      Jason.encode!(%{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "tools/call",
        "params" => %{"name" => name, "arguments" => args}
      })

    mcp_raw(token, body, [{"mcp-protocol-version", "2025-11-25"} | headers])
  end

  defp b64(bytes), do: Base.encode64(bytes)

  # Base64 in lines of `n` characters, CRLF between them.
  defp wrap(text, n),
    do: text |> lines(n, []) |> Enum.intersperse("\r\n") |> IO.iodata_to_binary()

  defp lines(text, n, acc) when byte_size(text) <= n, do: Enum.reverse([text | acc])

  defp lines(text, n, acc) do
    <<line::binary-size(^n), rest::binary>> = text
    lines(rest, n, [line | acc])
  end

  test "tools/list has get_file and attach_file; attach_file needs write", ctx do
    %{"result" => %{"tools" => tools}} = rpc!(legacy(ctx.token, 1, "tools/list"), 200)
    names = Enum.map(tools, & &1["name"])
    assert "get_file" in names and "attach_file" in names
    attach = Enum.find(tools, &(&1["name"] == "attach_file"))
    assert attach["description"] =~ "5 MB"
    assert attach["description"] =~ "POST /api/rooms/:room/files"
    assert TechatWeb.Mcp.Tools.token_scope("attach_file") == "write"
    assert TechatWeb.Mcp.Tools.token_scope("get_file") == "read"
  end

  test "get_file answers the file and a fresh url; another room's file is refused", ctx do
    file = temp_file("hello", "hello.txt")
    {:ok, message} = Chat.create_message(Scope.for_member(ctx.sam), ctx.general, %{}, [file])
    [upload] = Repo.preload(message, :uploads).uploads

    {text, file} =
      ctx.token |> call_tool("get_file", %{"file_id" => upload.id}) |> tool_ok!()

    assert text =~ "File ##{upload.id} on message ##{message.id} in general"
    assert file["room"] == "general" and file["message_id"] == message.id
    assert fetch(file["url"]).resp_body == "hello"

    private = room_fixture(ctx.sam, %{"kind" => "private", "name" => "Hidden"})
    file = temp_file("no", "no.txt")
    {:ok, other} = Chat.create_message(Scope.for_member(ctx.sam), private, %{}, [file])
    [hidden] = Repo.preload(other, :uploads).uploads

    assert ctx.token |> call_tool("get_file", %{"file_id" => hidden.id}) |> tool_error!() =~
             "Nothing is there"
  end

  test "attach_file posts one file, in a thread, and the url downloads it", ctx do
    parent = message_fixture(ctx.sam, ctx.general, "parent")

    {text, message} =
      ctx.token
      |> attach(%{
        "name" => "report.txt",
        "content_base64" => b64("the report"),
        "body" => "Done",
        "thread" => parent.id
      })
      |> tool_ok!()

    assert text =~ "in the thread of ##{parent.id}"
    assert message["body"] == "Done"
    assert [%{"name" => "report.txt", "url" => url}] = message["files"]
    assert fetch(url).resp_body == "the report"
    assert Path.wildcard(Path.join(Storage.pending_dir(), "mcp-*")) == []
  end

  test "the type comes from the bytes; EXIF is removed", ctx do
    {_, message} =
      ctx.token
      |> attach(%{"name" => "photo.jpg", "content_base64" => b64("<html>")})
      |> tool_ok!()

    assert [%{"content_type" => "application/octet-stream"}] = message["files"]

    segment = fn marker, payload ->
      <<0xFF, marker, byte_size(payload) + 2::16, payload::binary>>
    end

    jpeg =
      <<0xFF, 0xD8>> <>
        segment.(0xE1, <<"Exif", 0, 0, "GPS 51.5074N CameraModel Nikon">>) <>
        segment.(0xC0, <<8, 6::16, 8::16, 1, 1, 0x11, 0>>) <>
        segment.(0xDA, <<1, 1, 0, 0, 63, 0>>) <> <<0x12, 0x34, 0xFF, 0xD9>>

    {_, message} =
      ctx.token |> attach(%{"name" => "geo.jpg", "content_base64" => b64(jpeg)}) |> tool_ok!()

    [%{"id" => id, "content_type" => "image/jpeg"}] = message["files"]
    stored = File.read!(Storage.path!(Repo.get!(Upload, id).stored_name))
    refute stored =~ "GPS"
  end

  test "the page's refusals: too large, HEIC, quota", ctx do
    put_upload_config(max_upload_mb: 1)

    text =
      ctx.token
      |> attach(%{"content_base64" => b64(:binary.copy("x", 1_000_001))})
      |> tool_error!()

    assert text =~ "Upload is over 1 MB"

    text =
      ctx.token |> attach(%{"name" => "x.jpg", "content_base64" => b64(heic())}) |> tool_error!()

    assert text =~ "HEIC"

    put_upload_config(max_upload_mb: 25, max_upload_mb_per_hour: 1)
    half = b64(:binary.copy("x", 600_000))
    assert ctx.token |> attach(%{"content_base64" => half}) |> tool_ok!()
    assert ctx.token |> attach(%{"content_base64" => half}) |> tool_error!() =~ "MB an hour"
  end

  test "not base64, and over 5 MB decoded", ctx do
    assert ctx.token |> attach(%{"content_base64" => "not base64!!"}) |> tool_error!() =~
             "not valid base64"

    over = b64(:binary.copy("x", 5_000_001))
    text = ctx.token |> attach(%{"content_base64" => over}) |> tool_error!()
    assert text =~ "over 5 MB"
    assert text =~ "POST /api/rooms/:room/files"

    # Exactly 5 MB is taken.
    put_upload_config(max_upload_mb_per_hour: 100)
    exact = b64(:binary.copy("x", 5_000_000))
    assert ctx.token |> attach(%{"content_base64" => exact}) |> tool_ok!()
  end

  test "a body too large for any attach_file is refused before it is read", ctx do
    huge = String.duplicate("A", TechatWeb.Mcp.Controller.attach_body_max() + 10)

    body =
      Jason.encode!(%{
        jsonrpc: "2.0",
        id: 1,
        method: "tools/call",
        params: %{name: "attach_file", arguments: %{content_base64: huge}}
      })

    message = rpc_error!(mcp_raw(ctx.token, body), 413, -32_600)
    assert message =~ "POST /api/rooms/:room/files"

    # A large body for any other tool is refused as before.
    body =
      Jason.encode!(%{
        jsonrpc: "2.0",
        id: 1,
        method: "tools/call",
        params: %{name: "post_message", arguments: %{body: String.duplicate("a", 70_000)}}
      })

    assert mcp_raw(ctx.token, body).status == 413
  end

  test "an idempotent retry makes one message", ctx do
    args = %{"content_base64" => b64("once"), "idempotency_key" => "attach-1"}
    {_, first} = ctx.token |> attach(args) |> tool_ok!()
    {_, second} = ctx.token |> attach(args) |> tool_ok!()
    assert first["id"] == second["id"]
  end

  test "only in rooms the agent is in; a read-only token cannot attach", ctx do
    private = room_fixture(ctx.sam, %{"kind" => "private", "name" => "Away"})

    assert ctx.token
           |> attach(%{"room" => private.slug, "content_base64" => b64("x")})
           |> tool_error!() =~ "Nothing is there"

    {_, read_only} = pat_fixture(ctx.sam, ["read"])

    conn =
      legacy(read_only, 1, "tools/call", %{
        "name" => "attach_file",
        "arguments" => %{"room" => "general", "name" => "a.txt", "content_base64" => b64("x")}
      })

    assert %{"id" => 1, "result" => result} = rpc!(conn, 200)
    assert tool_error!(result) =~ "write scope"
    refute Repo.exists?(Upload)
  end

  describe "large bodies (review round 1)" do
    setup do
      old = Application.get_env(:techat, Techat.Accounts.AgentLimiter)

      on_exit(fn ->
        if old,
          do: Application.put_env(:techat, Techat.Accounts.AgentLimiter, old),
          else: Application.delete_env(:techat, Techat.Accounts.AgentLimiter)
      end)

      :ok
    end

    test "without Mcp-Name: attach_file, a large body is refused before it is read", ctx do
      args = %{
        "room" => "general",
        "name" => "a.txt",
        "content_base64" => b64(:binary.copy("x", 100_000))
      }

      conn = attach_raw(ctx.token, args, [])
      assert rpc_error!(conn, 413, -32_600) =~ "Mcp-Name: attach_file"
    end

    test "a read-only token cannot send a large body, header or not", ctx do
      {_, read_only} = pat_fixture(ctx.sam, ["read"])
      big = String.duplicate("A", 6_000_000)

      conn =
        attach_raw(
          read_only,
          %{"room" => "general", "pad" => big},
          [{"mcp-name", "attach_file"}],
          "list_rooms"
        )

      # It sent the header: the answer says the token lacks write.
      message = rpc_error!(conn, 413, -32_600)
      assert message =~ "write scope"
      refute message =~ "sent with the header"
    end

    test "the header must match the call in the body", ctx do
      big = String.duplicate("A", 100_000)
      conn = attach_raw(ctx.token, %{"pad" => big}, [{"mcp-name", "attach_file"}], "list_rooms")
      assert rpc_error!(conn, 400, -32_600) =~ "not a call to attach_file"
    end

    test "the agent's limit is charged before a large body is read", ctx do
      Application.put_env(:techat, Techat.Accounts.AgentLimiter, posts_per_minute: 1)
      assert ctx.token |> attach(%{"content_base64" => b64("one")}) |> tool_ok!()

      big = %{
        "room" => "general",
        "name" => "b.txt",
        "content_base64" => b64(:binary.copy("x", 3_000_000))
      }

      conn = attach_raw(ctx.token, big)
      assert conn.status == 429
      assert get_resp_header(conn, "retry-after") != []
    end

    test "5 MB of base64 wrapped at 76 characters with CRLF is taken", ctx do
      put_upload_config(max_upload_mb_per_hour: 100)

      wrapped =
        :binary.copy("x", 5_000_000)
        |> Base.encode64()
        |> wrap(76)

      assert byte_size(wrapped) > 6_736_666
      {_, message} = ctx.token |> attach(%{"content_base64" => wrapped}) |> tool_ok!()
      assert [%{"size" => 5_000_000}] = message["files"]

      over =
        :binary.copy("x", 5_000_001)
        |> Base.encode64()
        |> wrap(64)

      assert ctx.token |> attach(%{"content_base64" => over}) |> tool_error!() =~ "over 5 MB"
    end
  end
end
