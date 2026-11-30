defmodule TechatWeb.RoomsSidebar do
  @moduledoc """
  A LiveView hook that keeps the sidebar's room list and its count of
  threads with unread replies. On mount it assigns `sidebar_rooms` and
  `sidebar_threads_unread`; once connected it listens on the member's own
  topic and reloads them when they join or leave a room, a room of theirs is
  renamed or archived, or a thread they follow changes. Every signed-in page
  passes both to `Layouts.app`. A page that also needs `:threads_changed`
  (`/threads`) assigns `threads_listener: true` and gets it too.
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
     |> assign(:sidebar_threads_unread, Chat.unread_thread_count(scope))
     |> attach_hook(:rooms_sidebar, :handle_info, &handle_info/2)}
  end

  # `:halt` stops the message here, so the LiveView itself never sees it.
  defp handle_info(:rooms_changed, socket) do
    scope = socket.assigns.current_scope

    {:halt,
     socket
     |> assign(:sidebar_rooms, Chat.list_my_rooms(scope))
     |> assign(:sidebar_threads_unread, Chat.unread_thread_count(scope))}
  end

  defp handle_info(:threads_changed, socket) do
    socket =
      assign(
        socket,
        :sidebar_threads_unread,
        Chat.unread_thread_count(socket.assigns.current_scope)
      )

    if socket.assigns[:threads_listener], do: {:cont, socket}, else: {:halt, socket}
  end

  defp handle_info(_message, socket), do: {:cont, socket}
end
