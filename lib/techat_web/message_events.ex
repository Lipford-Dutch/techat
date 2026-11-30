defmodule TechatWeb.MessageEvents do
  @moduledoc """
  The one way an event's message id becomes a message, for the room page and
  its thread panel: it must be the acting member's own (`own_message/4`),
  or for an action on anyone's message any member's (`message_here/4`), in
  the room on screen, not removed, and shown where the event came from (the
  room's list, or the open thread). Anything else is `{:error, :not_found}`
  and the event is ignored. The context checks access again when it acts.
  """

  alias Techat.Chat

  @doc """
  The acting member's own message with id `id` in `room`. `place` is `:room`
  for the room's list or `{:thread, parent_id}` for a thread's replies.
  """
  def own_message(scope, room, id, place \\ :room) do
    with {:ok, message} <- Chat.get_message(scope, id),
         true <- message.room_id == room.id,
         true <- message.author_id == scope.member.id,
         true <- is_nil(message.deleted_at),
         true <- shown_in?(message, place) do
      {:ok, message}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Any member's message with id `id` in `room`, not removed and shown where
  the event came from: for actions on someone else's message (asking an
  agent to start work on it).
  """
  def message_here(scope, room, id, place \\ :room) do
    with {:ok, message} <- Chat.get_message(scope, id),
         true <- message.room_id == room.id,
         true <- is_nil(message.deleted_at),
         true <- shown_in?(message, place) do
      {:ok, message}
    else
      _ -> {:error, :not_found}
    end
  end

  defp shown_in?(message, :room), do: is_nil(message.parent_id) or message.also_in_room
  defp shown_in?(message, {:thread, parent_id}), do: message.parent_id == parent_id
end
