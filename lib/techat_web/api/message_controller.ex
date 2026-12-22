defmodule TechatWeb.Api.MessageController do
  @moduledoc """
  Reading and posting messages as the agent: a room's messages newest first
  in pages, a thread, and a post or thread reply. Each action calls
  `Techat.Chat` with the agent's scope, as the LiveViews do.
  """
  use TechatWeb, :controller

  alias Techat.{Chat, Idempotency}
  alias TechatWeb.Api.{JSON, Params}

  action_fallback TechatWeb.Api.FallbackController

  @doc "`GET /api/rooms/:room/messages`, with `before`, `after` and `limit`."
  def index(conn, %{"room" => slug} = params) do
    scope = conn.assigns.current_scope

    with {:ok, room} <- Chat.get_room(scope, slug),
         {:ok, limit} <- param(Params.limit(params)),
         {:ok, before} <- param(Params.id(params, "before")),
         {:ok, after_id} <- param(Params.id(params, "after")),
         {:ok, messages, more?} <- page(scope, room, before, after_id, limit) do
      json(conn, %{
        messages: Enum.map(messages, &JSON.message(&1, room.slug, scope.member.id)),
        more: more?
      })
    end
  end

  def update(conn, %{"id" => id} = params) do
    scope = conn.assigns.current_scope

    with {:ok, body} <- param(Params.text(params, "body", true)),
         {:ok, message} <- Chat.update_message(scope, id, %{"body" => body}) do
      json(conn, JSON.message(message, message.room.slug, scope.member.id))
    end
  end

  @doc "`DELETE /api/messages/:id`: removes the caller's own message (idempotent)."
  def delete(conn, %{"id" => id}) do
    with {:ok, _status, _message} <-
           Chat.delete_message_idempotent(conn.assigns.current_scope, id) do
      send_resp(conn, :no_content, "")
    end
  end

  @doc "`PUT /api/messages/:id/reactions/:key`: adds a reaction (idempotent)."
  def put_reaction(conn, %{"id" => id, "key" => key}) do
    scope = conn.assigns.current_scope

    with {:ok, message} <- Chat.set_reaction(scope, id, key, true) do
      json(conn, JSON.message(message, message.room.slug, scope.member.id))
    end
  end

  @doc "`DELETE /api/messages/:id/reactions/:key`: removes a reaction (idempotent)."
  def delete_reaction(conn, %{"id" => id, "key" => key}) do
    scope = conn.assigns.current_scope

    with {:ok, message} <- Chat.set_reaction(scope, id, key, false) do
      json(conn, JSON.message(message, message.room.slug, scope.member.id))
    end
  end

  @doc "`PUT /api/messages/:id/pin`: pins a top-level message (idempotent)."
  def pin(conn, %{"id" => id}) do
    scope = conn.assigns.current_scope

    with {:ok, message} <- Chat.pin_message(scope, id) do
      json(conn, JSON.message(message, message.room.slug, scope.member.id))
    end
  end

  @doc "`DELETE /api/messages/:id/pin`: unpins a message (idempotent)."
  def unpin(conn, %{"id" => id}) do
    scope = conn.assigns.current_scope

    with {:ok, message} <- Chat.unpin_message(scope, id) do
      json(conn, JSON.message(message, message.room.slug, scope.member.id))
    end
  end

  # Newest first. Without a cursor the newest page; with `before` the page
  # just older; with `after` the `limit` messages just newer than it.
  defp page(_scope, _room, before, after_id, _limit) when before != nil and after_id != nil,
    do: {:error, {:bad_param, "before and after together"}}

  defp page(scope, room, nil, after_id, limit) when after_id != nil do
    with {:ok, messages, more?} <- Chat.list_messages_after(scope, room, after_id, limit: limit),
         do: {:ok, Enum.reverse(messages), more?}
  end

  defp page(scope, room, before, nil, limit) do
    opts = if before, do: [before: before, limit: limit], else: [limit: limit]

    with {:ok, messages, more?} <- Chat.list_messages(scope, room, opts),
         do: {:ok, Enum.reverse(messages), more?}
  end

  @doc "`POST /api/rooms/:room/messages`: `body`, and optional `thread` and `work_label`."
  def create(conn, %{"room" => slug} = params) do
    scope = conn.assigns.current_scope

    with {:ok, room} <- Chat.get_room(scope, slug),
         {:ok, body} <- param(Params.text(params, "body", true)),
         {:ok, thread} <- param(Params.id(params, "thread")),
         {:ok, label} <- param(Params.text(params, "work_label")),
         attrs = %{"body" => body, "parent_id" => thread, "work_label" => label},
         {:ok, message} <-
           Idempotency.run(scope, idempotency_key(conn), "message", fn ->
             Chat.create_message(scope, room, attrs)
           end)
           |> replayed(scope) do
      conn
      |> put_status(:created)
      |> json(JSON.message(message, room.slug, scope.member.id))
    end
  end

  @doc "`GET /api/messages/:id/thread`: the parent and its replies, oldest first, paged with `before`."
  def thread(conn, %{"id" => id} = params) do
    scope = conn.assigns.current_scope

    with {:ok, message} <- Chat.get_message(scope, id),
         {:ok, before} <- param(Params.id(params, "before")),
         {:ok, parent} <- Chat.get_thread(scope, message.room, message.id),
         {:ok, replies, more?} <- Chat.list_replies(scope, parent, before: before) do
      json(conn, %{
        parent: JSON.message(parent, parent.room.slug, scope.member.id),
        replies: Enum.map(replies, &JSON.message(&1, parent.room.slug, scope.member.id)),
        more: more?
      })
    end
  end

  defp replayed({:replay, id}, scope), do: Chat.get_message(scope, id)
  defp replayed(result, _scope), do: result

  @doc false
  def idempotency_key(conn) do
    case get_req_header(conn, "idempotency-key") do
      [key | _] -> key
      [] -> nil
    end
  end

  @doc false
  def param({:error, field}) when is_binary(field), do: {:error, {:bad_param, field}}
  def param(ok), do: ok
end
