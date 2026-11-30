defmodule Techat.Chat.Events do
  @moduledoc """
  The PubSub topics of the chat and what is sent on them. A room's topic
  carries its saved messages, thread replies and changes to the room; a
  member's topic says their room list or their followed threads changed. Subscribing to a room goes through
  `Techat.Chat.subscribe_room/2`, which checks access first.
  """

  @pubsub Techat.PubSub

  @doc false
  def room_topic(room_id), do: "room:#{room_id}"

  @doc false
  def member_topic(member_id), do: "member:#{member_id}"

  @doc false
  def subscribe(topic), do: Phoenix.PubSub.subscribe(@pubsub, topic)

  @doc false
  def unsubscribe(topic), do: Phoenix.PubSub.unsubscribe(@pubsub, topic)

  @doc false
  # Sends a saved record (or a small signal) to everyone with the room open.
  def to_room(room_id, event), do: Phoenix.PubSub.broadcast(@pubsub, room_topic(room_id), event)

  @doc false
  # Sends a saved message's creation, edit or removal. A thread reply goes as
  # `:reply_created` (and so on) for open thread panels, and also under the
  # message name when it was sent to the room as well.
  def message(event, %Techat.Chat.Message{parent_id: nil} = message),
    do: to_room(message.room_id, {event, message})

  def message(event, %Techat.Chat.Message{} = reply) do
    to_room(reply.room_id, {reply_event(event), reply})
    if reply.also_in_room, do: to_room(reply.room_id, {event, reply})
    :ok
  end

  defp reply_event(:message_created), do: :reply_created
  defp reply_event(:message_updated), do: :reply_updated
  defp reply_event(:message_deleted), do: :reply_deleted

  @doc false
  # Tells each member that their followed threads or unread replies changed.
  def threads_changed(member_ids) do
    for id <- List.wrap(member_ids) do
      Phoenix.PubSub.broadcast(@pubsub, member_topic(id), :threads_changed)
    end

    :ok
  end

  @doc false
  # Tells each member that their room list changed.
  def rooms_changed(member_ids) do
    for id <- List.wrap(member_ids) do
      Phoenix.PubSub.broadcast(@pubsub, member_topic(id), :rooms_changed)
    end

    :ok
  end
end
