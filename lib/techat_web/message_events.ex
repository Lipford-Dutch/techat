defmodule TechatWeb.MessageEvents do
  @moduledoc """
  The one way an event's message id becomes a message, for the room page and
  its thread panel: it must be the acting member's own (`own_message/4`),
  or for an action on anyone's message any member's (`message_here/4`), in
  the room on screen, not removed, and shown where the event came from (the
  room's list, or the open thread). Anything else is `{:error, :not_found}`
  and the event is ignored. The context checks access again when it acts.

  It also holds what both say and do the same way when someone types or a
  message is refused.
  """

  alias Techat.Chat
  alias TechatWeb.{CoreComponents, MessageFiles, UploadComponents, WorkComponents}

  @typing_ms Application.compile_env(:techat, :typing_ms, 5_000)
  @typing_every_ms Application.compile_env(:techat, :typing_every_ms, 2_000)

  @doc "Someone who stops typing is shown as typing for this long (shorter in tests)."
  def typing_ms, do: @typing_ms

  @doc """
  A page says someone is typing at most this often (longer in tests, so a
  slow machine cannot let a second signal through).
  """
  def typing_every_ms, do: @typing_every_ms

  @doc "A changeset's first error as a sentence, or `fallback` when it has none."
  def first_error(changeset, fallback) do
    case changeset.errors do
      [{_field, error} | _] -> CoreComponents.translate_error(error)
      [] -> fallback
    end
  end

  @doc """
  A refusal as a sentence; `plain` answers for a reason that is about the
  room or thread itself.
  """
  def refusal(reason, plain) do
    cond do
      MessageFiles.refusal?(reason) -> UploadComponents.refusal(reason)
      work_refusal?(reason) -> WorkComponents.refusal(reason)
      reason == :too_fast -> "You are posting too fast. Wait a few seconds and send again."
      reason == :archived -> "This room is archived, so it is read-only."
      true -> plain.(reason)
    end
  end

  defp work_refusal?({:not_allowed, _agent}), do: true
  defp work_refusal?(reason), do: reason in [:one_agent, :agent_not_in_room, :already_asked]

  @doc """
  The acting member's own message with id `id` in `room`. `place` is `:room`
  for the room's list or `{:thread, parent_id}` for a thread's replies.
  """
  def own_message(scope, room, id, place \\ :room) do
    with {:ok, message} <- message_here(scope, room, id, place) do
      if message.author_id == scope.member.id, do: {:ok, message}, else: {:error, :not_found}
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
