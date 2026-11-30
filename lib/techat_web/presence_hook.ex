defmodule TechatWeb.PresenceHook do
  @moduledoc """
  A LiveView hook for who is here. Once connected, each signed-in page
  tracks its member (`TechatWeb.Presence`) and keeps `@presence`, a map of
  member id to `:online` or `:away`, current as people come and go. The
  page's activity script sends `presence` with `away` true after five
  minutes without activity and false when it resumes.
  """
  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1]

  alias TechatWeb.Presence

  def on_mount(:default, _params, _session, socket) do
    member_id = socket.assigns.current_scope.member.id

    if connected?(socket) do
      Presence.subscribe()
      {:ok, _} = Presence.track_member(member_id)
    end

    {:cont,
     socket
     |> assign(:presence, if(connected?(socket), do: Presence.statuses(), else: %{}))
     |> attach_hook(:presence, :handle_info, &handle_info/2)
     |> attach_hook(:presence, :handle_event, &handle_event/3)}
  end

  defp handle_info(%Phoenix.Socket.Broadcast{event: "presence_diff"}, socket) do
    {:halt, assign(socket, :presence, Presence.statuses())}
  end

  defp handle_info(_message, socket), do: {:cont, socket}

  defp handle_event("presence", %{"away" => away}, socket) when is_boolean(away) do
    if connected?(socket), do: Presence.set_away(socket.assigns.current_scope.member.id, away)
    {:halt, socket}
  end

  defp handle_event("presence", _params, socket), do: {:halt, socket}
  defp handle_event(_event, _params, socket), do: {:cont, socket}

  @doc "A member's status in a presence map: `:online`, `:away` or `:offline`."
  def status(presence, member_id), do: Map.get(presence, member_id, :offline)
end
