defmodule TechatWeb.Presence do
  @moduledoc """
  Who is here, with Phoenix Presence. Every connected signed-in page tracks
  its member once on one app-wide topic, keyed by member id, so one person
  on two devices is one key with two entries. A member is online while any
  of their pages is active, away when every page has gone five minutes
  without activity, and offline once their last page closes.

  A room page also says which room and thread it shows and whether its
  window has focus (`set_viewing/4`), so a notification is not sent to
  someone already looking at what it is about (`viewing?/3`).
  """
  use Phoenix.Presence, otp_app: :techat, pubsub_server: Techat.PubSub

  @topic "presence:members"

  @doc false
  def topic, do: @topic

  @doc "Starts tracking the calling page for this member, as active."
  def track_member(member_id) do
    track(self(), @topic, Integer.to_string(member_id), %{away: false})
  end

  @doc "Marks the calling page away or active again."
  def set_away(member_id, away?) when is_boolean(away?) do
    update(self(), @topic, Integer.to_string(member_id), &Map.put(&1, :away, away?))
  end

  @doc """
  Says what the calling page shows: a room, the thread open in it (or nil)
  and whether its window has focus.
  """
  def set_viewing(member_id, room_id, thread_id, focused?) when is_boolean(focused?) do
    update(self(), @topic, Integer.to_string(member_id), fn meta ->
      Map.merge(meta, %{room_id: room_id, thread_id: thread_id, focused: focused?})
    end)
  end

  @doc """
  True when one of the member's pages shows the room in a focused window
  and is not away; with a `thread_id`, the page must have that thread open.
  """
  def viewing?(member_id, room_id, thread_id) do
    @topic
    |> get_by_key(Integer.to_string(member_id))
    |> case do
      %{metas: metas} -> Enum.any?(metas, &looking?(&1, room_id, thread_id))
      _ -> false
    end
  end

  defp looking?(%{focused: true, away: false, room_id: room_id} = meta, room_id, thread_id),
    do: is_nil(thread_id) or meta.thread_id == thread_id

  defp looking?(_meta, _room_id, _thread_id), do: false

  @doc "Subscribes the calling process to changes in who is here."
  def subscribe, do: Phoenix.PubSub.subscribe(Techat.PubSub, @topic)

  @doc """
  Everyone here now, as `%{member_id => :online | :away}`: online when any
  of their pages is active.
  """
  def statuses do
    for {key, %{metas: metas}} <- list(@topic), into: %{} do
      status = if Enum.any?(metas, &(&1.away == false)), do: :online, else: :away
      {String.to_integer(key), status}
    end
  end
end
