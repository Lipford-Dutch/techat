defmodule TechatWeb.ProfileLive do
  @moduledoc """
  A member's own profile: their photo, their name, their password and the
  devices they are signed in on (each can be signed out). Connectors and
  personal access tokens are on their own page, `TechatWeb.TokensLive`.
  """
  use TechatWeb, :live_view

  alias TechatWeb.{FormParams, Times}

  alias Techat.{Accounts, Uploads}
  alias Techat.Accounts.MemberToken

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {zone, clock} =
      if connected?(socket),
        do: Times.from_connect_params(get_connect_params(socket)),
        else: Times.from_connect_params(nil)

    {:ok,
     socket
     |> assign(page_title: "Profile", zone: zone, clock: clock)
     |> assign(name_form: to_form(Accounts.change_name(scope)))
     |> assign(password_form: to_form(%{}, as: "password"), photo_error: nil)
     |> assign_sessions()
     |> allow_upload(:photo,
       accept: :any,
       max_entries: 1,
       max_file_size: Uploads.max_photo_bytes(),
       auto_upload: true,
       validator: &TechatWeb.MessageFiles.reserve(scope.member.id, &1),
       writer: fn _name, entry, _socket ->
         {Techat.Uploads.PendingWriter, max_bytes: entry.client_size}
       end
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
        <h1 class="text-title font-semibold">Profile</h1>
      </:header>
      <div class="flex items-center gap-4">
        <.avatar member={@current_scope.member} size="profile" decorative />
        <div class="min-w-0">
          <p class="truncate text-title font-semibold">{@current_scope.member.name}</p>
          <p class="truncate text-meta font-medium text-ink-muted">
            Signs in as {@current_scope.member.email}
          </p>
        </div>
      </div>

      <section aria-labelledby="photo-heading" class="space-y-3">
        <h2 id="photo-heading" class="text-title font-semibold">Photo</h2>
        <p class="text-meta font-medium text-ink-muted">
          A PNG, JPEG or WebP image up to {Uploads.max_photo_mb()} MB. It shows in a circle.
        </p>
        <.form
          for={%{}}
          as={:photo}
          id="photo-form"
          phx-change="validate_photo"
          phx-submit="save_photo"
          class="space-y-3"
        >
          <.field_label for={@uploads.photo.ref}>Choose a photo</.field_label>
          <.live_file_input
            upload={@uploads.photo}
            accept="image/png,image/jpeg,image/webp"
            class="file-input w-full max-w-sm"
          />
          <div :for={entry <- @uploads.photo.entries} id="photo-entry" class="flex items-center gap-3">
            <.live_img_preview
              :if={entry.valid?}
              entry={entry}
              alt=""
              class="size-16 shrink-0 rounded-full bg-base-300 object-cover"
            />
            <progress
              :if={entry.valid?}
              class="progress progress-primary h-1.5 w-40"
              value={entry.progress}
              max="100"
              aria-label="Uploading the photo"
            >
              {entry.progress}%
            </progress>
            <p
              :for={error <- upload_errors(@uploads.photo, entry)}
              class="text-meta font-medium text-error"
              role="alert"
            >
              {photo_refusal(if error == :too_large, do: :photo_too_large, else: error)}
            </p>
          </div>
          <p :if={@photo_error} id="photo-error" class="text-meta font-medium text-error" role="alert">
            {@photo_error}
          </p>
          <div class="flex flex-wrap gap-2">
            <.button variant="primary" phx-disable-with="Saving…">Save photo</.button>
            <button
              :if={@current_scope.member.photo_id}
              id="remove-photo"
              type="button"
              class="btn"
              phx-click="remove_photo"
            >
              Remove photo
            </button>
          </div>
        </.form>
      </section>

      <section aria-labelledby="name-heading" class="space-y-3 border-t border-line pt-6">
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

      <section aria-labelledby="sessions-heading" class="space-y-3 border-t border-line pt-6">
        <h2 id="sessions-heading" class="text-title font-semibold">Signed-in devices</h2>
        <ul id="sessions" class="divide-y divide-line">
          <li
            :for={session <- @sessions}
            id={"session-#{session.id}"}
            class="flex flex-wrap items-center gap-3 py-2"
          >
            <div class="min-w-0 flex-1">
              <p class="flex flex-wrap items-center gap-2 text-body font-semibold">
                <span class="truncate">{MemberToken.device_name(session.user_agent)}</span>
                <span :if={session.current?} class="badge badge-primary text-meta font-medium">
                  This device
                </span>
              </p>
              <p class="text-meta font-medium text-ink-muted">
                Signed in
                <time
                  datetime={Times.iso(session.signed_in_at)}
                  title={Times.full(session.signed_in_at, @zone, @clock)}
                >
                  {Times.short(session.signed_in_at, @zone, @clock)}
                </time>
                · Last active
                <time
                  datetime={Times.iso(session.last_active_at)}
                  title={Times.full(session.last_active_at, @zone, @clock)}
                >
                  {Times.short(session.last_active_at, @zone, @clock)}
                </time>
                <span :if={session.notifications?}>· Gets notifications</span>
              </p>
            </div>
            <button
              :if={!session.current?}
              type="button"
              class="btn btn-sm"
              phx-click="sign_out_session"
              phx-value-id={session.id}
              data-confirm={"Sign out #{MemberToken.device_name(session.user_agent)}? Its pages close and it stops getting notifications."}
            >
              Sign out<span class="sr-only">{MemberToken.device_name(session.user_agent)}</span>
            </button>
          </li>
          <li
            :for={device <- @old_devices}
            id={"old-device-#{device.id}"}
            class="flex flex-wrap items-center gap-3 py-2"
          >
            <div class="min-w-0 flex-1">
              <p class="text-body font-semibold">A device from before this version</p>
              <p class="text-meta font-medium text-ink-muted">
                {device.name} · Gets notifications · Shows here until it opens techat again
              </p>
            </div>
            <button
              type="button"
              class="btn btn-sm"
              phx-click="remove_old_device"
              phx-value-id={device.id}
              data-confirm="Remove this device? It stops getting notifications."
            >
              Remove<span class="sr-only">{device.name}</span>
            </button>
          </li>
        </ul>
        <button
          :if={Enum.any?(@sessions, &(!&1.current?)) or @old_devices != []}
          id="sign-out-others"
          type="button"
          class="btn btn-sm"
          phx-click="sign_out_other_sessions"
          data-confirm="Sign out everywhere else? Only this device stays signed in and gets notifications. Every other device's pages close and they stop getting notifications."
        >
          Sign out everywhere else
        </button>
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
         |> assign_sessions()
         |> put_flash(:info, "Password changed. Your other sessions have ended.")}

      {:error, changeset} ->
        {:noreply, assign(socket, password_form: to_form(changeset, as: "password"))}
    end
  end

  def handle_event("validate_photo", _params, socket),
    do: {:noreply, assign(socket, photo_error: nil)}

  def handle_event("save_photo", _params, socket) do
    scope = socket.assigns.current_scope
    upload = socket.assigns.uploads.photo

    cond do
      Enum.any?(upload.entries, &(not &1.valid?)) ->
        {:noreply, socket}

      upload.entries == [] ->
        {:noreply, assign(socket, photo_error: "Choose a photo first.")}

      Enum.any?(upload.entries, &(not &1.done?)) ->
        {:noreply,
         assign(socket, photo_error: "Wait for the photo to finish uploading, then save.")}

      true ->
        [result] =
          consume_uploaded_entries(socket, :photo, fn %{path: path}, entry ->
            {:ok,
             Uploads.set_photo(scope, scope.member.id, %{path: path, name: entry.client_name})}
          end)

        case result do
          {:ok, member} ->
            {:noreply,
             socket
             |> assign(current_scope: %{scope | member: member}, photo_error: nil)
             |> put_flash(:info, "Photo saved.")}

          {:error, reason} ->
            {:noreply, assign(socket, photo_error: photo_refusal(reason))}
        end
    end
  end

  def handle_event("remove_photo", _params, socket) do
    scope = socket.assigns.current_scope

    case Uploads.remove_photo(scope, scope.member.id) do
      {:ok, member} ->
        {:noreply,
         socket
         |> assign(current_scope: %{scope | member: member}, photo_error: nil)
         |> put_flash(:info, "Photo removed.")}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  ## Signed-in devices

  def handle_event("sign_out_session", %{"id" => id}, socket) do
    %{current_scope: scope, session_token: token} = socket.assigns

    case Accounts.sign_out_session(scope, id, token) do
      :ok ->
        {:noreply, socket |> assign_sessions() |> put_flash(:info, "That device is signed out.")}

      {:error, _} ->
        {:noreply, assign_sessions(socket)}
    end
  end

  def handle_event("sign_out_other_sessions", _params, socket) do
    %{current_scope: scope, session_token: token} = socket.assigns

    case Accounts.sign_out_other_sessions(scope, token) do
      {:ok, _count} ->
        {:noreply,
         socket |> assign_sessions() |> put_flash(:info, "You are signed out everywhere else.")}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  # A push device saved before devices belonged to a session: removed by
  # its own id, only ever one of this member's (`Techat.Push`).
  def handle_event("remove_old_device", %{"id" => id}, socket) do
    case Techat.Push.remove_device(socket.assigns.current_scope, id) do
      :ok ->
        {:noreply, socket |> assign_sessions() |> put_flash(:info, "That device is removed.")}

      {:error, _} ->
        {:noreply, assign_sessions(socket)}
    end
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp assign_sessions(socket) do
    %{current_scope: scope} = socket.assigns

    socket
    |> assign(:sessions, Accounts.list_sessions(scope, socket.assigns[:session_token]))
    |> assign(:old_devices, Techat.Push.devices_without_session(scope))
  end

  defp photo_refusal(:photo_too_large),
    do: "Photo is over #{Uploads.max_photo_mb()} MB. Try a smaller image."

  defp photo_refusal(:photo_gif),
    do: "A GIF cannot be a photo. Use a PNG, JPEG or WebP image."

  defp photo_refusal(:heic), do: TechatWeb.UploadComponents.heic_refusal()

  defp photo_refusal(:photo_not_image),
    do: "This file is not a PNG, JPEG or WebP image. Choose one of those."

  defp photo_refusal(:upload_bytes_exceeded),
    do: TechatWeb.UploadComponents.refusal(:upload_bytes_exceeded)

  defp photo_refusal(:uploads_too_fast),
    do: "You are uploading too fast. Wait a few minutes and try again."

  defp photo_refusal(_), do: "The photo could not be saved. Try again."
end
