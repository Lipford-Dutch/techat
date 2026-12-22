defmodule TechatWeb.Api.AgentAuth do
  @moduledoc """
  Plugs for `/api` (and `authenticate_agent/2` for `/mcp` too):
  `authenticate_agent/2` finds who is acting from `Authorization: Bearer
  ...` (the only place a token is accepted), an agent's token (`tca_`) or
  a person's personal access token (`tcp_`), and assigns `current_scope`,
  or answers 401; `require_token_scope/2` answers 403 when a personal
  access token lacks the scope the request needs (`read` for GET, `write`
  for anything else); `rate_limit/2` counts the request against the
  member's limits (`Techat.Accounts.AgentLimiter`) and answers 429 with
  `Retry-After` past them. The header is in the filtered values
  (`config/config.exs`), so it is never logged.
  """
  import Plug.Conn

  alias Techat.Accounts.{Agents, PersonalTokens, Scope}
  alias TechatWeb.Api.Errors

  # A token is 47 characters; anything much longer is not looked at.
  @header_max 100

  @doc "Plug: the agent or person from the bearer token, or a 401."
  def authenticate_agent(conn, _opts) do
    with [header] <- get_req_header(conn, "authorization"),
         true <- byte_size(header) <= @header_max,
         {:ok, token} <- Techat.Bearer.token(header),
         {:ok, scope} <- authenticate_token(token) do
      assign(conn, :current_scope, %{scope | credential: credential(token)})
    else
      _ ->
        conn
        |> put_resp_header("www-authenticate", ~s(Bearer realm="techat"))
        |> Errors.send_error(
          401,
          "unauthorized",
          "Send a valid agent token (tca_...) or personal access token (tcp_...) as Authorization: Bearer."
        )
    end
  end

  @doc """
  The scope a bearer token acts as: an agent's for `tca_`, a person's with
  the token's scopes for `tcp_`. `:error` for anything else.
  """
  def authenticate_token("tcp_" <> _ = token), do: PersonalTokens.authenticate(token)

  def authenticate_token(token) do
    case Agents.authenticate(token) do
      {:ok, %{agent: agent}} -> {:ok, Scope.for_member(agent)}
      :error -> :error
    end
  end

  @doc """
  Which token a request came with, as its stored hash: `{:personal, hash}`
  for `tcp_`, `{:agent, hash}` for `tca_`. Signed file addresses carry it
  (`TechatWeb.Api.FileAddress`), so revoking the token ends them.
  """
  def credential("tcp_" <> _ = token) do
    case Techat.Accounts.PersonalToken.hash_token(token) do
      {:ok, hash} -> {:personal, hash}
      _ -> nil
    end
  end

  def credential(token) do
    case Techat.Accounts.AgentToken.hash_token(token) do
      {:ok, hash} -> {:agent, hash}
      _ -> nil
    end
  end

  @doc """
  Plug: a personal access token needs `read` for GET and HEAD and `write`
  for anything else, or the request answers 403 `insufficient_scope`. A
  session or agent token passes.
  """
  def require_token_scope(%{assigns: %{current_scope: scope}} = conn, _opts) do
    needed = if conn.method in ["GET", "HEAD"], do: "read", else: "write"
    check_token_scope(conn, scope, needed)
  end

  def require_token_scope(conn, _opts), do: conn

  @doc "The conn as it is when the scope allows `needed`, else a halted 403."
  def check_token_scope(conn, scope, needed) do
    if Scope.allows?(scope, needed) do
      conn
    else
      conn
      |> put_resp_header(
        "www-authenticate",
        ~s(Bearer realm="techat", error="insufficient_scope", scope="#{needed}")
      )
      |> Errors.send_error(
        403,
        "insufficient_scope",
        "This token does not have the #{needed} scope. Make one that does under Connectors and tokens."
      )
    end
  end

  @doc """
  Plug: counts the request; a 429 with `Retry-After` past the member's
  limit. Keyed by the member, so a new token does not start a new minute.
  """
  def rate_limit(%{assigns: %{current_scope: %{member: member}}} = conn, _opts) do
    kind = if conn.method in ["GET", "HEAD"], do: :read, else: :post

    case Techat.Accounts.AgentLimiter.hit(kind, member.id) do
      :ok ->
        conn

      {:error, seconds} ->
        conn
        |> put_resp_header("retry-after", Integer.to_string(seconds))
        |> Errors.send_error(
          429,
          "rate_limited",
          "#{who(member)} is over its limit. Try again in #{seconds} seconds."
        )
    end
  end

  def rate_limit(conn, _opts), do: conn

  @doc "How a rate-limit message names who is over the limit."
  def who(%{kind: "agent"}), do: "This agent"
  def who(_member), do: "This token"
end
