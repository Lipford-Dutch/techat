defmodule TechatWeb.Api.WorkController do
  @moduledoc """
  `POST /api/messages/:id/work`: a person asks an agent to start work on a
  message (`Techat.Work.ask_to_start/3`), as "Ask to start" does in the
  browser and under the same rules. Only a person may ask, never an agent,
  and a personal access token needs the `start_agents` scope on top of
  `write`.
  """
  use TechatWeb, :controller

  alias Techat.Work
  alias TechatWeb.Api.{AgentAuth, Errors, JSON, Params}

  import TechatWeb.Api.MessageController, only: [param: 1]

  action_fallback TechatWeb.Api.FallbackController

  @doc "`agent_id`: the agent to start, one in the message's room."
  def create(conn, %{"id" => message_id} = params) do
    scope = conn.assigns.current_scope

    with %Plug.Conn{halted: false} <- people_only(conn, scope),
         %Plug.Conn{halted: false} <- AgentAuth.check_token_scope(conn, scope, "start_agents"),
         {:ok, agent_id} when not is_nil(agent_id) <- param(Params.id(params, "agent_id")),
         {:ok, request} <- Work.ask_to_start(scope, message_id, agent_id) do
      conn
      |> put_status(:created)
      |> json(JSON.work_request(request))
    else
      %Plug.Conn{} = halted -> halted
      {:ok, nil} -> {:error, {:bad_param, "agent_id"}}
      {:error, {:not_allowed, _agent}} -> refuse(conn, :not_allowed)
      error -> error
    end
  end

  @doc "`GET /api/work/:id`: follow a work request for whoever asked, the agent, or the agent's owner."
  def show(conn, %{"id" => id}) do
    with {:ok, request} <- Work.get_request(conn.assigns.current_scope, id) do
      json(conn, JSON.work_request(request))
    end
  end

  @doc "`POST /api/work/:id/cancel`: cancel a work request for whoever may cancel it on the page."
  def cancel(conn, %{"id" => id}) do
    case Work.cancel(conn.assigns.current_scope, id) do
      {:ok, request} ->
        json(conn, JSON.work_request(request))

      {:error, :closed} ->
        Errors.send_error(conn, 422, "closed", "This work request has already ended.")

      error ->
        error
    end
  end

  defp people_only(conn, %{member: %{kind: "person"}}), do: conn

  defp people_only(conn, _scope),
    do:
      Errors.send_error(
        conn,
        403,
        "people_only",
        "Only a person can ask an agent to start work. Ask in the room instead."
      )

  defp refuse(conn, :not_allowed),
    do:
      Errors.send_error(
        conn,
        403,
        "not_allowed",
        "Only the agent's owner, or someone they allowed, can ask it to start."
      )
end
