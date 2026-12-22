defmodule TechatWeb.Mcp.Controller do
  @moduledoc """
  `POST /mcp`: MCP over streamable HTTP for an agent, or a person with a
  personal access token. The router has already found who is acting from
  the bearer token (`TechatWeb.Api.AgentAuth`)
  and checked any `Origin`. This reads the body (at most 64 KB, which the
  endpoint left unread, or a few MB for a call to `attach_file` that
  says so in its `Mcp-Name` header), counts the request against the agent's limits, and
  hands the one JSON-RPC message to `TechatWeb.Mcp.Protocol`. Every answer
  is `application/json`, or 202 with no body for a notification. Anything
  but POST is 405.
  """
  use TechatWeb, :controller

  alias Techat.Accounts.AgentLimiter
  alias TechatWeb.Api.Parsers
  alias TechatWeb.Mcp.Protocol

  @headers ["mcp-protocol-version", "mcp-method", "mcp-name"]

  @doc "One JSON-RPC message in, its response out."
  def create(conn, _params) do
    attach? = attach_request?(conn)

    with {:ok, conn} <- if(attach?, do: limit(conn, :post), else: {:ok, conn}),
         {:ok, body, conn} <- read(conn, attach?),
         message = decode(body),
         {:ok, conn} <- if(attach?, do: attach_call(conn, message), else: limit(conn, message)) do
      response =
        case message do
          {:ok, message} -> Protocol.handle(conn.assigns.current_scope, message, headers(conn))
          :error -> Protocol.parse_error()
        end

      reply(conn, response)
    else
      {:reply, conn, response} -> reply(conn, response)
    end
  end

  @doc "Anything but POST: 405, as the MCP specification asks."
  def not_allowed(conn, _params) do
    conn
    |> put_resp_header("allow", "POST")
    |> reply(Protocol.refusal(405, "Send MCP messages with POST."))
  end

  # The body, refused past 64 KB by its length or while it is read. Only a
  # request that says before it is read that it calls attach_file
  # (`Mcp-Name: attach_file`), from a token that may write, may send up to
  # `attach_body_max/0`; it was counted against the agent's limit before
  # any of it was read.
  defp read(conn, attach?) do
    max = if attach?, do: attach_body_max(), else: Parsers.max_body()

    with false <- too_long?(conn, max),
         {:ok, body, conn} <- Plug.Conn.read_body(conn, length: max, read_length: 1_000_000) do
      {:ok, body, conn}
    else
      _ -> {:reply, conn, Protocol.refusal(413, too_large(conn, attach?))}
    end
  end

  @doc "The request header that lets a call to attach_file send a large body."
  def attach_header, do: "mcp-name"

  defp attach_request?(conn),
    do:
      attach_header?(conn) and Techat.Accounts.Scope.allows?(conn.assigns.current_scope, "write")

  defp attach_header?(conn), do: get_req_header(conn, attach_header()) == ["attach_file"]

  # The body must be the call its header named.
  defp attach_call(
         conn,
         {:ok, %{"method" => "tools/call", "params" => %{"name" => "attach_file"}}}
       ),
       do: {:ok, conn}

  defp attach_call(conn, _message) do
    {:reply, conn,
     Protocol.refusal(
       400,
       "Mcp-Name says attach_file, but the body is not a call to attach_file."
     )}
  end

  @doc """
  The largest body `/mcp` reads for attach_file: a file of
  #{div(TechatWeb.Mcp.Tools.attach_max_bytes(), 1_000_000)} MB in base64, wrapped in lines with CRLF and escaped
  in JSON, and room for its other arguments.
  """
  def attach_body_max do
    encoded = TechatWeb.Mcp.Tools.attach_max_encoded()
    # Each line break is `\\r\\n` in JSON: four bytes. Lines of 64 (PEM) are
    # the shortest common wrapping.
    encoded + (div(encoded, 64) + 1) * 4 + 70_000
  end

  # Says what to change: the file (too large even for attach_file), the
  # token (it sent the header but may not write), or the request.
  defp too_large(_conn, true = _attach?),
    do:
      "The body is over what attach_file reads for a file of #{attach_mb()} MB. " <>
        "Send a larger file with POST /api/rooms/:room/files."

  defp too_large(conn, false) do
    if attach_header?(conn) do
      "The body is over 64 KB. Mcp-Name: attach_file lets a larger body through only " <>
        "from a token with the write scope, and this token does not have it."
    else
      "The body is over 64 KB. Send less. A file up to #{attach_mb()} MB goes with attach_file, " <>
        "sent with the header Mcp-Name: attach_file; a larger one with POST /api/rooms/:room/files."
    end
  end

  defp attach_mb, do: div(TechatWeb.Mcp.Tools.attach_max_bytes(), 1_000_000)

  defp too_long?(conn, max) do
    case get_req_header(conn, "content-length") do
      [value | _] ->
        case Integer.parse(value) do
          {n, ""} -> n > max
          _ -> true
        end

      [] ->
        false
    end
  end

  defp decode(body) do
    case Jason.decode(body) do
      {:ok, message} -> {:ok, message}
      {:error, _} -> :error
    end
  end

  # Tool calls that post or ask count as writes; everything else, a body
  # that is not JSON included, as a read.
  defp limit(conn, {:ok, message}),
    do: limit(conn, if(Protocol.write?(message), do: :post, else: :read))

  defp limit(conn, :error), do: limit(conn, :read)

  defp limit(conn, kind) when kind in [:post, :read] do
    case AgentLimiter.hit(kind, conn.assigns.current_scope.member.id) do
      :ok ->
        {:ok, conn}

      {:error, seconds} ->
        conn = put_resp_header(conn, "retry-after", Integer.to_string(seconds))

        {:reply, conn,
         Protocol.refusal(
           429,
           "#{TechatWeb.Api.AgentAuth.who(conn.assigns.current_scope.member)} is over its limit. " <>
             "Try again in #{seconds} seconds."
         )}
    end
  end

  defp headers(conn) do
    for name <- @headers, into: %{} do
      case get_req_header(conn, name) do
        [value | _] -> {name, value}
        [] -> {name, nil}
      end
    end
  end

  defp reply(conn, {202, nil}), do: send_resp(conn, 202, "")

  defp reply(conn, {status, response}) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(response))
  end
end
