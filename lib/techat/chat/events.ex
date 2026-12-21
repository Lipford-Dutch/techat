defmodule Techat.Chat.Events do
  @moduledoc """
  The PubSub topics of the chat and what is sent on them. A room's topic
  carries its saved messages, thread replies and changes to the room; its
  activity topic a small signal per new or changed message, for unread
  counts; its typing topic who is typing. A member's topic says their room
  list, their read state or their followed threads changed. Subscribing
  goes through `Techat.Chat`, which checks access first.
  """

  @pubsub Techat.PubSub

  @doc false
  def room_topic(room_id), do: "room:#{room_id}"

  @doc false
  def activity_topic(room_id), do: "activity:#{room_id}"

  @doc false
  def typing_topic(room_id), do: "typing:#{room_id}"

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
  # Tells every sidebar following the room that a message arrived or changed:
  # ids only, never text, so each client adjusts its own counts.
  def activity(room_id, kind, message) do
    signal = %{
      room_id: room_id,
      message_id: message.id,
      author_id: message.author_id,
      mention_ids: message.mention_ids || [],
      # False for a thread reply not also sent to the room.
      in_room: is_nil(message.parent_id) or message.also_in_room
    }

    Phoenix.PubSub.broadcast(@pubsub, activity_topic(room_id), {:room_activity, kind, signal})
  end

  @doc false
  # Tells everyone else with the room open that this member is typing: in
  # the room, or a reply in the thread of `parent_id`.
  def typing(room_id, member, parent_id \\ nil) do
    event =
      if parent_id,
        do: {:thread_typing, parent_id, member.id, member.name},
        else: {:typing, member.id, member.name}

    Phoenix.PubSub.broadcast_from(@pubsub, self(), typing_topic(room_id), event)
  end

  @doc false
  # Tells each member that their room list changed.
  def rooms_changed(member_ids) do
    for id <- List.wrap(member_ids) do
      Phoenix.PubSub.broadcast(@pubsub, member_topic(id), :rooms_changed)
    end

    :ok
  end

  @doc false
  # Tells a member's own pages that they have read a room up to a message.
  def read(member_id, room_id, message_id),
    do: Phoenix.PubSub.broadcast(@pubsub, member_topic(member_id), {:read, room_id, message_id})
end
