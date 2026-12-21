defmodule TechatWeb.NewDirectLive do
  @moduledoc """
  "New direct message": pick one to seven other people and open the
  conversation with them, the one that already exists or a new one.
  """
  use TechatWeb, :live_view

  alias Techat.Chat

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "New direct message",
       choices: Chat.list_direct_choices(socket.assigns.current_scope),
       error: nil
     )}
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
    >
      <:header>
        <h1 class="text-title font-semibold">New direct message</h1>
      </:header>
      <p :if={@choices == []} id="no-choices" class="text-body text-ink-muted">
        Nobody else is here yet. Invite someone first.
      </p>
      <form :if={@choices != []} id="new-direct-form" phx-submit="start" class="space-y-4">
        <fieldset class="min-w-0 space-y-2">
          <legend class="text-body font-semibold">
            Who is in it (up to {Chat.direct_max_members() - 1} people besides you)
          </legend>
          <label
            :for={member <- @choices}
            id={"choice-#{member.id}"}
            class="flex items-center gap-3 rounded-md px-2 py-1.5 hover:bg-base-300"
          >
            <input
              type="checkbox"
              name="member_ids[]"
              value={member.id}
              class="checkbox checkbox-sm"
            />
            <.presence_avatar
              member={member}
              status={TechatWeb.PresenceHook.status(@presence, member.id)}
            />
            <span class="min-w-0 flex-1 truncate text-body" title={member.name}>
              {member.name}
            </span>
            <.role_badge member={member} only="guest" />
          </label>
        </fieldset>
        <p :if={@error} id="new-direct-error" class="text-meta font-medium text-error" role="alert">
          {@error}
        </p>
        <.button variant="primary" phx-disable-with="Opening…">Open direct message</.button>
      </form>
    </Layouts.app>
    """
  end

  @impl true
  def handle_event("start", params, socket) do
    ids =
      case params do
        %{"member_ids" => ids} when is_list(ids) -> Enum.filter(ids, &is_binary/1)
        _ -> []
      end

    case Chat.start_direct(socket.assigns.current_scope, ids) do
      {:ok, room} -> {:noreply, push_navigate(socket, to: ~p"/rooms/#{room.slug}")}
      {:error, reason} -> {:noreply, assign(socket, error: refusal(reason))}
    end
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp refusal(:no_members), do: "Choose at least one person."

  defp refusal(:too_fast),
    do: "You are opening direct messages too fast. Wait a minute and try again."

  defp refusal(:too_many) do
    max = Chat.direct_max_members()
    "A direct message holds up to #{max} people, you included. Choose #{max - 1} or fewer."
  end

  defp refusal(_), do: "One of those people cannot be added. Reload the page and choose again."
end
