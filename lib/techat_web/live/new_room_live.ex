defmodule TechatWeb.NewRoomLive do
  @moduledoc "Makes a room: its name, and whether it is open or private."
  use TechatWeb, :live_view

  alias Techat.Chat
  alias TechatWeb.FormParams

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "New room",
       form: to_form(Chat.change_room(%{"kind" => "open"}), as: :room)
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
        <h1 class="text-title font-semibold">New room</h1>
      </:header>
      <.form
        for={@form}
        id="new-room-form"
        phx-change="validate"
        phx-submit="create"
        class="space-y-4"
      >
        <.input field={@form[:name]} type="text" label="Name" required maxlength="80" />
        <fieldset class="space-y-2">
          <legend class="text-body font-semibold">Who can find it</legend>
          <label class="flex items-start gap-2">
            <input
              type="radio"
              name={@form[:kind].name}
              value="open"
              checked={@form[:kind].value == "open"}
              class="radio radio-sm mt-1"
            />
            <span>
              <span class="text-body">Open</span>
              <span class="block text-meta font-medium text-ink-muted">
                Listed in Browse rooms; any member can join.
              </span>
            </span>
          </label>
          <label class="flex items-start gap-2">
            <input
              type="radio"
              name={@form[:kind].name}
              value="private"
              checked={@form[:kind].value == "private"}
              class="radio radio-sm mt-1"
            />
            <span>
              <span class="text-body">Private</span>
              <span class="block text-meta font-medium text-ink-muted">
                Not listed; only the people in it can see it, and they add others.
              </span>
            </span>
          </label>
        </fieldset>
        <.button variant="primary" phx-disable-with="Creating…">Create room</.button>
      </.form>
    </Layouts.app>
    """
  end

  @impl true
  def handle_event("validate", params, socket) do
    params = FormParams.fields(params, "room")

    {:noreply,
     assign(socket, form: to_form(Chat.change_room(params), action: :validate, as: :room))}
  end

  def handle_event("create", params, socket) do
    params = FormParams.fields(params, "room")

    case Chat.create_room(socket.assigns.current_scope, params) do
      {:ok, room} ->
        {:noreply, push_navigate(socket, to: ~p"/rooms/#{room.slug}")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: :room))}

      {:error, _} ->
        {:noreply,
         put_flash(socket, :error, "The room was not created. Reload the page and try again.")}
    end
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}
end
