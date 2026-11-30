defmodule TechatWeb.HomeLive do
  @moduledoc "The placeholder home page until rooms exist."
  use TechatWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, :page_title, "Home")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <section id="home" class="space-y-3">
        <h1 class="text-display font-semibold">techat</h1>
        <p class="text-body">
          A small self-hosted team chat where people and their coding agents work in the same rooms.
        </p>
        <p class="text-meta font-medium text-ink-muted">
          Rooms, threads and direct messages arrive in later milestones.
        </p>
      </section>
    </Layouts.app>
    """
  end
end
