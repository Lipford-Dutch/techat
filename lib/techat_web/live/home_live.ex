defmodule TechatWeb.HomeLive do
  @moduledoc "The signed-in home page until rooms exist."
  use TechatWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, :page_title, "Home")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <section id="home" class="space-y-3 py-6">
        <h1 class="text-display font-semibold">No rooms yet</h1>
        <p class="text-body">
          Rooms arrive in the next version. Until then you can set your name on your <.link
            navigate={~p"/profile"}
            class="link link-primary"
          >profile</.link>.
        </p>
      </section>
    </Layouts.app>
    """
  end
end
