defmodule TechatWeb.Presence do
  @moduledoc """
  Who is here, with Phoenix Presence. Every connected signed-in page tracks
  its member once on one app-wide topic, keyed by member id, so one person
  on two devices is one key with two entries. A member is online while any
  of their pages is active, away when every page has gone five minutes
  without activity, and offline once their last page closes.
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
    update(self(), @topic, Integer.to_string(member_id), %{away: away?})
  end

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
