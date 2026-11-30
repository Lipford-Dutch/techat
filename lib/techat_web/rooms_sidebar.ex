defmodule TechatWeb.RoomsSidebar do
  @moduledoc """
  A LiveView hook that keeps the sidebar's room list. On mount it assigns
  `sidebar_rooms`; once connected it listens on the member's own topic and
  reloads the list when they join or leave a room, or a room of theirs is
  renamed or archived. Every signed-in page passes `@sidebar_rooms` to
  `Layouts.app`.
  """
  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1]

  alias Techat.Chat

  def on_mount(:default, _params, _session, socket) do
    scope = socket.assigns.current_scope
    if connected?(socket), do: Chat.subscribe_my_rooms(scope)

    {:cont,
     socket
     |> assign(:sidebar_rooms, Chat.list_my_rooms(scope))
     |> attach_hook(:rooms_sidebar, :handle_info, &handle_info/2)}
  end

  # `:halt` stops the message here, so the LiveView itself never sees it.
  defp handle_info(:rooms_changed, socket) do
    {:halt, assign(socket, :sidebar_rooms, Chat.list_my_rooms(socket.assigns.current_scope))}
  end

  defp handle_info(_message, socket), do: {:cont, socket}
end
