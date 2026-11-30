defmodule TechatWeb.ProfileLive do
  @moduledoc "A member's own profile: their name and their password."
  use TechatWeb, :live_view

  alias TechatWeb.FormParams

  alias Techat.Accounts

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(page_title: "Profile")
     |> assign(name_form: to_form(Accounts.change_name(scope)))
     |> assign(password_form: to_form(%{}, as: "password"))}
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
    >
      <div class="flex items-center gap-4">
        <.avatar member={@current_scope.member} size="profile" decorative />
        <div class="min-w-0">
          <h1 class="truncate text-title font-semibold">{@current_scope.member.name}</h1>
          <p class="truncate text-meta font-medium text-ink-muted">
            Signs in as {@current_scope.member.email}
          </p>
        </div>
      </div>

      <section aria-labelledby="name-heading" class="space-y-3">
        <h2 id="name-heading" class="text-title font-semibold">Name</h2>
        <.form for={@name_form} id="name-form" phx-change="validate_name" phx-submit="save_name">
          <.input field={@name_form[:name]} type="text" label="Name others see" required />
          <.button variant="primary" phx-disable-with="Saving…">Save name</.button>
        </.form>
      </section>

      <section aria-labelledby="password-heading" class="space-y-3 border-t border-line pt-6">
        <h2 id="password-heading" class="text-title font-semibold">Password</h2>
        <p class="text-meta font-medium text-ink-muted">
          Changing it signs you out everywhere else.
        </p>
        <.form for={@password_form} id="password-form" phx-submit="save_password">
          <.input
            field={@password_form[:current_password]}
            type="password"
            label="Current password"
            autocomplete="current-password"
            required
          />
          <.input
            field={@password_form[:password]}
            type="password"
            label={"New password (at least #{Techat.Accounts.Member.password_min()} characters)"}
            autocomplete="new-password"
            required
          />
          <.button variant="primary" phx-disable-with="Saving…">Change password</.button>
        </.form>
      </section>
    </Layouts.app>
    """
  end

  @impl true
  def handle_event("validate_name", params, socket) do
    params = FormParams.fields(params, "member")
    changeset = Accounts.change_name(socket.assigns.current_scope, params)
    {:noreply, assign(socket, name_form: to_form(changeset, action: :validate))}
  end

  def handle_event("save_name", params, socket) do
    params = FormParams.fields(params, "member")
    scope = socket.assigns.current_scope

    case Accounts.update_name(scope, params) do
      {:ok, member} ->
        scope = %{scope | member: member}

        {:noreply,
         socket
         |> assign(current_scope: scope, name_form: to_form(Accounts.change_name(scope)))
         |> put_flash(:info, "Name saved.")}

      {:error, changeset} ->
        {:noreply, assign(socket, name_form: to_form(changeset))}
    end
  end

  def handle_event("save_password", params, socket) do
    params = FormParams.fields(params, "password")
    %{current_scope: scope, session_token: token} = socket.assigns

    case Accounts.update_password(scope, token, params) do
      {:ok, member} ->
        {:noreply,
         socket
         |> assign(current_scope: %{scope | member: member})
         |> assign(password_form: to_form(%{}, as: "password"))
         |> put_flash(:info, "Password changed. Your other sessions have ended.")}

      {:error, changeset} ->
        {:noreply, assign(socket, password_form: to_form(changeset, as: "password"))}
    end
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}
end
