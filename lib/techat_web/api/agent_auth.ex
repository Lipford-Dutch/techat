defmodule TechatWeb.Api.AgentAuth do
  @moduledoc """
  Plugs for `/api` (and `authenticate_agent/2` for `/mcp` too): `authenticate_agent/2` finds the agent from
  `Authorization: Bearer tca_...` (the only place a token is accepted) and
  assigns `current_scope` and `token_id`, or answers 401; `rate_limit/2`
  counts the request against the agent's limits
  (`Techat.Accounts.AgentLimiter`) and answers 429 with `Retry-After` past
  them. The header is in the filtered values (`config/config.exs`), so it is
  never logged.
  """
  import Plug.Conn

  alias Techat.Accounts.{Agents, Scope}
  alias TechatWeb.Api.Errors

  # A token is 47 characters; anything much longer is not looked at.
  @header_max 100

  @doc "Plug: the agent from the bearer token, or a 401."
  def authenticate_agent(conn, _opts) do
    with [header] <- get_req_header(conn, "authorization"),
         true <- byte_size(header) <= @header_max,
         [scheme, token] <- String.split(header, " ", parts: 2),
         "bearer" <- String.downcase(scheme),
         {:ok, %{agent: agent, token_id: token_id}} <- Agents.authenticate(token) do
      conn
      |> assign(:current_scope, Scope.for_member(agent))
      |> assign(:token_id, token_id)
    else
      _ ->
        conn
        |> put_resp_header("www-authenticate", ~s(Bearer realm="techat"))
        |> Errors.send_error(
          401,
          "unauthorized",
          "Send a valid agent token as Authorization: Bearer tca_..."
        )
    end
  end

  @doc """
  Plug: counts the request; a 429 with `Retry-After` past the agent's
  limit. Keyed by the agent, so a new token does not start a new minute.
  """
  def rate_limit(%{assigns: %{current_scope: %{member: agent}}} = conn, _opts) do
    kind = if conn.method in ["GET", "HEAD"], do: :read, else: :post

    case Techat.Accounts.AgentLimiter.hit(kind, agent.id) do
      :ok ->
        conn

      {:error, seconds} ->
        conn
        |> put_resp_header("retry-after", Integer.to_string(seconds))
        |> Errors.send_error(
          429,
          "rate_limited",
          "This agent is over its limit. Try again in #{seconds} seconds."
        )
    end
  end

  def rate_limit(conn, _opts), do: conn
end
