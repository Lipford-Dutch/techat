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
    {zone, clock} =
      if connected?(socket),
        do: Times.from_connect_params(get_connect_params(socket)),
        else: Times.from_connect_params(nil)

    {:ok,
     socket
     |> assign(page_title: "Questions", zone: zone, clock: clock, questions_listener: true)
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
  def handle_event("choose_answer", %{"message" => id, "choice" => choice}, socket) do
    case Techat.Questions.choose(socket.assigns.current_scope, id, choice) do
      {:ok, _} ->
        {:noreply, socket}

      {:error, :too_fast} ->
        {:noreply, put_flash(socket, :error, "Wait a few seconds and try again.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not send that answer. Check the thread.")}
    end
  end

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
      current_page={:questions}
    >
      <:header>
        <h1 class="text-title font-semibold">Questions</h1>
      </:header>
      <p :if={@questions == [] and @page == 1} id="no-questions" class="text-body text-ink-muted">
        Nothing is waiting on you. When an agent asks you a question, it shows here until you
        answer it in its thread.
        <%= if @sidebar.agents == [] and @current_scope.member.role != "guest" do %>
          <.link
            id="no-questions-add-agent"
            navigate={~p"/agents?add=1"}
            class="text-primary underline"
          >Add an agent</.link> to put one to work.
        <% end %>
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
              title={Times.full(q.inserted_at, @zone, @clock)}
              class="text-meta font-medium text-ink-muted"
            >
              {Times.short(q.inserted_at, @zone, @clock)}
            </time>
          </div>
          <div class="message-body text-body break-words">
            {Phoenix.HTML.raw(Techat.Chat.Mentions.html(q.message))}
          </div>
          <TechatWeb.MessageComponents.choices :if={!q.message.deleted_at} question={q} />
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
      <.pagination
        prev_patch={if @page > 1, do: ~p"/questions?page=#{@page - 1}"}
        next_patch={if @more?, do: ~p"/questions?page=#{@page + 1}"}
      />
    </Layouts.app>
    """
  end

  # A question arrived, was answered or was withdrawn.
  @impl true
  def handle_info(:questions_changed, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}
end
