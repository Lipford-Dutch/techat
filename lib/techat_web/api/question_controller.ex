defmodule TechatWeb.Api.QuestionController do
  @moduledoc """
  Ask and answer as the agent (`Techat.Questions`): ask a person, check for
  the answer (waiting a bounded time if asked to), withdraw.
  """
  use TechatWeb, :controller

  alias Techat.{Chat, Idempotency, Questions}
  alias TechatWeb.Api.{Errors, JSON, Params}

  import TechatWeb.Api.MessageController, only: [param: 1, idempotency_key: 1]

  action_fallback TechatWeb.Api.FallbackController

  @doc "`POST /api/rooms/:room/questions`: `body`, and optional `choices`, `to` and `work_label`."
  def create(conn, %{"room" => slug} = params) do
    scope = conn.assigns.current_scope

    with %Plug.Conn{halted: false} <- agents_only(conn, scope),
         {:ok, room} <- Chat.get_room(scope, slug),
         {:ok, body} <- param(Params.text(params, "body", true)),
         {:ok, to} <- param(Params.id(params, "to")),
         {:ok, label} <- param(Params.text(params, "work_label")),
         attrs = %{
           "body" => body,
           "choices" => params["choices"],
           "to" => to,
           "work_label" => label
         },
         {:ok, question} <-
           Idempotency.run(scope, idempotency_key(conn), "question", fn ->
             Questions.ask(scope, room, attrs)
           end)
           |> loaded(scope) do
      conn
      |> put_status(:created)
      |> json(JSON.question(question))
    else
      %Plug.Conn{} = halted -> halted
      error -> error
    end
  end

  defp agents_only(conn, %{member: %{kind: "agent"}}), do: conn

  defp agents_only(conn, _scope),
    do:
      Errors.send_error(
        conn,
        403,
        "agents_only",
        "Only an agent can ask a question. Post a message in the room instead."
      )

  @doc "`GET /api/questions/:id`, with `wait` up to #{Questions.max_wait_seconds()} seconds."
  def show(conn, %{"id" => id} = params) do
    scope = conn.assigns.current_scope

    with {:ok, wait} <- param(Params.wait(params, Questions.max_wait_seconds())),
         {:ok, question} <- Questions.await_question(scope, id, wait) do
      json(conn, with_hint(JSON.question(question)))
    end
  end

  @doc "`POST /api/questions/:id/withdraw`."
  def withdraw(conn, %{"id" => id}) do
    with {:ok, question} <- Questions.withdraw(conn.assigns.current_scope, id) do
      json(conn, JSON.question(question))
    end
  end

  defp loaded({:replay, id}, scope), do: Questions.get_question(scope, id)
  defp loaded({:ok, question}, scope), do: Questions.get_question(scope, question.id)
  defp loaded(error, _scope), do: error

  defp with_hint(%{status: "waiting"} = json),
    do:
      Map.put(
        json,
        :hint,
        "Still waiting. Ask again with ?wait=#{Questions.max_wait_seconds()} to wait for the answer."
      )

  defp with_hint(json), do: json
end
