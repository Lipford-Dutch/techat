defmodule TechatWeb.QuestionsLive do
  @moduledoc """
  The questions page: every question an agent asked you that is still
  waiting, oldest first, each opening its thread to answer. It updates live
  as questions arrive, are answered or are withdrawn.
  """
  use TechatWeb, :live_view

  alias Techat.Questions
  alias TechatWeb.{FormParams, Times}

  @impl true
  def mount(_params, _session, socket) do
    zone = if connected?(socket), do: Times.zone(get_connect_params(socket)["time_zone"])

    {:ok,
     socket
     |> assign(page_title: "Questions", zone: zone || "Etc/UTC", questions_listener: true)
     |> assign(page: 1, questions: [], more?: false)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, socket |> assign(page: FormParams.page(params)) |> load()}
  end

  defp load(socket) do
    {questions, more?} =
      Questions.list_waiting_on_me(socket.assigns.current_scope, socket.assigns.page)

    assign(socket, questions: questions, more?: more?)
  end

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
      current_page={:questions}
    >
      <h1 class="text-title font-semibold">Questions</h1>
      <p :if={@questions == [] and @page == 1} id="no-questions" class="text-body text-ink-muted">
        Nothing is waiting on you. When an agent asks you a question, it shows here until you
        answer it in its thread.
      </p>
      <ol id="questions" class="space-y-2" aria-label="Questions waiting on you">
        <li
          :for={q <- @questions}
          id={"question-#{q.id}"}
          class="grid grid-cols-1 gap-2 rounded-md border border-warning/30 bg-waiting-tint p-3"
        >
          <p class="inline-flex items-center gap-1 text-meta font-semibold text-warning">
            <.icon name="hero-question-mark-circle" class="size-3.5" /> Waiting on you
          </p>
          <div class="flex flex-wrap items-baseline gap-x-2">
            <.member_name member={q.message.author} class="text-author font-semibold" />
            <.work_label :if={q.message.work_label} label={q.message.work_label} />
            <span
              class="min-w-0 max-w-full truncate text-meta font-medium text-ink-muted"
              title={q.room.name}
            >
              in {q.room.name}
            </span>
            <time
              datetime={Times.iso(q.inserted_at)}
              title={Times.full(q.inserted_at, @zone)}
              class="text-meta font-medium text-ink-muted"
            >
              {Times.short(q.inserted_at, @zone, DateTime.utc_now())}
            </time>
          </div>
          <div class="message-body text-body break-words">
            {Phoenix.HTML.raw(Techat.Chat.Mentions.html(q.message))}
          </div>
          <div>
            <.link
              id={"answer-#{q.id}"}
              navigate={~p"/rooms/#{q.room.slug}/threads/#{q.message_id}"}
              class="btn btn-warning btn-sm gap-1.5"
            >
              <.icon name="hero-chat-bubble-left-right" class="size-3.5" /> Answer in thread
            </.link>
          </div>
        </li>
      </ol>
      <nav :if={@page > 1 or @more?} class="flex gap-2" aria-label="Pages">
        <.link :if={@page > 1} patch={~p"/questions?page=#{@page - 1}"} class="btn btn-ghost btn-sm">
          Previous page
        </.link>
        <.link :if={@more?} patch={~p"/questions?page=#{@page + 1}"} class="btn btn-ghost btn-sm">
          Next page
        </.link>
      </nav>
    </Layouts.app>
    """
  end

  # A hand-made event changes nothing: the page has no events of its own.
  @impl true
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # A question arrived, was answered or was withdrawn.
  @impl true
  def handle_info(:questions_changed, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}
end
