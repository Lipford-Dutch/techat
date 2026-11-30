defmodule Techat.Chat.Events do
  @moduledoc """
  The PubSub topics of the chat and what is sent on them. A room's topic
  carries its saved messages and changes to the room; a member's topic says
  their room list changed. Subscribing to a room goes through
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
  # Tells each member that their room list changed.
  def rooms_changed(member_ids) do
    for id <- List.wrap(member_ids) do
      Phoenix.PubSub.broadcast(@pubsub, member_topic(id), :rooms_changed)
    end

    :ok
  end
end
