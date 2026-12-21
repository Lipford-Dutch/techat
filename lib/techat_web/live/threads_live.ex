defmodule TechatWeb.ThreadsLive do
  @moduledoc """
  `/threads`: the threads the member follows, those with unread replies
  first, then the rest by newest activity, a page at a time. Each opens its
  thread beside its room, and each can be stopped following.
  """
  use TechatWeb, :live_view

  alias Techat.Chat
  alias Techat.Chat.Room
  alias TechatWeb.Times

  import TechatWeb.ThreadComponents, only: [replies: 1, thread_path: 2]

  @impl true
  def mount(_params, _session, socket) do
    {zone, clock} =
      if connected?(socket),
        do: Times.from_connect_params(get_connect_params(socket)),
        else: Times.from_connect_params(nil)

    # `threads_listener` asks the sidebar hook to pass `:threads_changed` on.
    {:ok, assign(socket, page_title: "Threads", zone: zone, clock: clock, threads_listener: true)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, socket |> assign(page: TechatWeb.FormParams.page(params)) |> load()}
  end

  defp load(socket) do
    {threads, more?} =
      Chat.list_followed_threads(socket.assigns.current_scope, socket.assigns.page)

    assign(socket, threads: threads, more?: more?, now: DateTime.utc_now())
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
      update_ready={@update_ready?}
      current_page={:threads}
    >
      <:header>
        <h1 class="text-title font-semibold">Threads</h1>
      </:header>
      <p :if={@threads == [] and @page == 1} id="threads-empty" class="text-body text-ink-muted">
        You follow no threads yet. You follow a thread when you start it or reply in it.
        <%= if @current_scope.member.role != "guest" do %>
          <.link id="threads-browse" navigate={~p"/rooms"} class="text-primary underline">Browse rooms</.link>
          to join more conversations.
        <% end %>
      </p>
      <ul id="threads" class="divide-y divide-line">
        <li
          :for={%{parent: parent, unread?: unread?} <- @threads}
          id={"thread-#{parent.id}"}
          class="flex gap-3 py-3"
        >
          <div class="min-w-0 flex-1 space-y-1">
            <p class="flex flex-wrap items-center gap-x-2 text-meta font-medium text-ink-muted">
              <span
                class="min-w-0 max-w-full truncate"
                title={Room.label(parent.room, @current_scope.member.id)}
              >
                {Room.label(parent.room, @current_scope.member.id)}
              </span>
              <span aria-hidden="true">·</span>
              <.member_name member={parent.author} />
              <span :if={unread?} class="badge badge-primary badge-sm">Unread replies</span>
              <span :if={parent.room.archived_at} class="badge badge-ghost badge-sm">archived</span>
            </p>
            <.link
              navigate={thread_path(parent.room, parent)}
              class={[
                "block truncate text-body hover:underline pointer-coarse:py-1",
                unread? && "font-semibold"
              ]}
            >
              <%= cond do %>
                <% parent.deleted_at -> %>
                  <span class="italic text-ink-muted">This message was removed.</span>
                <% Techat.Text.visible?(parent.body) -> %>
                  {String.slice(parent.body, 0, 200)}
                <% true -> %>
                  <span class="text-ink-muted">{files_line(parent.uploads)}</span>
              <% end %>
            </.link>
            <p class="text-meta font-medium text-ink-muted">
              {replies(parent.reply_count)}
              <span :if={parent.last_reply_at}>
                · last reply
                <time
                  datetime={Times.iso(parent.last_reply_at)}
                  title={Times.full(parent.last_reply_at, @zone, @clock)}
                >
                  {Times.short(parent.last_reply_at, @zone, @clock, @now)}
                </time>
              </span>
            </p>
          </div>
          <button
            type="button"
            class="btn btn-ghost btn-xs self-center"
            phx-click="unfollow"
            phx-value-id={parent.id}
          >
            Stop following
          </button>
        </li>
      </ul>
      <.pagination
        prev_patch={if @page > 1, do: ~p"/threads?page=#{@page - 1}"}
        next_patch={if @more?, do: ~p"/threads?page=#{@page + 1}"}
      />
    </Layouts.app>
    """
  end

  @impl true
  def handle_event("unfollow", %{"id" => id}, socket) do
    case Chat.unfollow_thread(socket.assigns.current_scope, id) do
      :ok ->
        {:noreply, socket |> load() |> put_flash(:info, "You stopped following that thread.")}

      {:error, _} ->
        {:noreply, load(socket)}
    end
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def handle_info(:threads_changed, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  # The line for a parent that is files only: their names, in place of text.
  defp files_line(uploads) when is_list(uploads) and uploads != [] do
    names = Enum.map_join(uploads, ", ", & &1.original_name)
    if length(uploads) == 1, do: "File: #{names}", else: "Files: #{names}"
  end

  defp files_line(_uploads), do: "Files"
end
