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

  defp attach(token, args) do
    token
    |> call_tool("attach_file", Map.merge(%{"room" => "general", "name" => "a.txt"}, args))
  end

  defp b64(bytes), do: Base.encode64(bytes)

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

    refute match?(%{"result" => %{"isError" => false}}, Jason.decode!(conn.resp_body))
  end
end
