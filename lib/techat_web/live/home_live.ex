defmodule TechatWeb.HomeLive do
  @moduledoc """
  Where a signed-in member lands: sent on to the room they last had open, or
  `general`. With no room to go to, it points to "Browse rooms" and "New room",
  or for a guest, to the person who invited them.
  """
  use TechatWeb, :live_view

  alias Techat.Chat

  @impl true
  def mount(_params, _session, socket) do
    case Chat.landing_room(socket.assigns.current_scope) do
      nil -> {:ok, assign(socket, :page_title, "Home")}
      room -> {:ok, push_navigate(socket, to: ~p"/rooms/#{room.slug}")}
    end
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  @impl true
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rooms={@sidebar_rooms}
      threads_unread={@sidebar_threads_unread}
      sidebar={@sidebar}
      presence={@presence}
      update_ready={@update_ready?}
    >
      <section id="home" class="space-y-3 py-6">
        <h1 class="text-display font-semibold">No rooms yet</h1>
        <p :if={Techat.Accounts.Member.guest?(@current_scope.member)} class="text-body">
          You are not in any room. Ask the person who invited you to add you to one.
        </p>
        <p :if={not Techat.Accounts.Member.guest?(@current_scope.member)} class="text-body">
          You are not in any room.
          <.link navigate={~p"/rooms"} class="link link-primary">Browse rooms</.link>
          to join one, or <.link navigate={~p"/rooms/new"} class="link link-primary">make a new room</.link>.
        </p>
      </section>
    </Layouts.app>
    """
  end
end
