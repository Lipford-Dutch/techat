defmodule TechatWeb.ProfileLive do
  @moduledoc """
  A member's own profile: their photo, their name, their password, the
  devices they are signed in on (each can be signed out), their
  connectors (programs on their own machines that start their agents) and
  their personal access tokens (for their own scripts and tools, through
  the HTTP API and MCP). Each token is shown once.
  """
  use TechatWeb, :live_view

  alias TechatWeb.{FormParams, Times}

  alias Techat.{Accounts, Uploads, Work}
  alias Techat.Accounts.{MemberToken, PersonalToken, PersonalTokens}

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
     |> assign(connector_form: to_form(Work.change_connector(), as: :connector))
     |> assign(connectors: Work.list_connectors(scope), new_connector_token: nil)
     |> assign(pat_form: to_form(PersonalTokens.change_token(), as: :pat))
     |> assign(pats: PersonalTokens.list_tokens(scope), new_pat: nil)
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
          <label for={@uploads.photo.ref} class="label">Choose a photo</label>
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
        </ul>
        <button
          :if={Enum.any?(@sessions, &(!&1.current?))}
          id="sign-out-others"
          type="button"
          class="btn btn-sm"
          phx-click="sign_out_other_sessions"
          data-confirm="Sign out everywhere else? Every other device's pages close and they stop getting notifications."
        >
          Sign out everywhere else
        </button>
      </section>

      <section
        :if={not Techat.Accounts.Member.guest?(@current_scope.member)}
        aria-labelledby="connectors-heading"
        class="space-y-3 border-t border-line pt-6"
      >
        <h2 id="connectors-heading" class="text-title font-semibold">Your connectors</h2>
        <p class="text-meta font-medium text-ink-muted">
          A connector runs on your own computer and starts your agents when someone asks them
          to work. Make one token for each computer you connect.
        </p>
        <.form
          for={@connector_form}
          id="connector-form"
          phx-change="validate_connector"
          phx-submit="add_connector"
        >
          <.input field={@connector_form[:name]} type="text" label="Connector name" required />
          <.button variant="primary" phx-disable-with="Making…">Make a connector token</.button>
        </.form>
        <div
          :if={@new_connector_token}
          id="new-connector-box"
          class="one-time grid max-w-[520px] gap-2 rounded-md bg-base-200 p-4"
        >
          <label for="new-connector-token" class="text-meta font-medium">The connector's token</label>
          <div class="one-time__row flex gap-2">
            <input
              id="new-connector-token"
              type="text"
              readonly
              value={@new_connector_token}
              class="input w-full text-code font-mono"
            />
            <button
              type="button"
              class="btn"
              phx-click={
                JS.dispatch("techat:copy", to: "#new-connector-token")
                |> JS.show(to: "#connector-copied")
              }
            >
              Copy
            </button>
          </div>
          <p
            id="connector-copied"
            class="hidden text-meta font-medium text-success"
            aria-live="polite"
          >
            Copied.
          </p>
          <p class="text-meta font-medium text-ink-muted">
            This is the only time the token is shown. Put it in the connector's token file.
          </p>
        </div>
        <p :if={@connectors == []} id="no-connectors" class="text-body text-ink-muted">
          You have no connectors yet.
        </p>
        <ul id="connectors" class="divide-y divide-line">
          <li
            :for={c <- @connectors}
            id={"connector-#{c.id}"}
            class="flex flex-wrap items-center gap-3 py-2"
          >
            <div class="min-w-0 flex-1">
              <p class="truncate text-body font-semibold">{c.name}</p>
              <p class="text-meta font-medium text-ink-muted">
                <%= if c.last_seen_at do %>
                  Last checked in
                  <time
                    datetime={Times.iso(c.last_seen_at)}
                    title={Times.full(c.last_seen_at, @zone, @clock)}
                  >
                    {Times.short(c.last_seen_at, @zone, @clock)}
                  </time>
                  <span :if={c.machine}>
                    from {c.machine}
                  </span>
                <% else %>
                  Has not checked in yet.
                <% end %>
              </p>
            </div>
            <button
              type="button"
              class="btn btn-sm btn-error btn-outline"
              phx-click="revoke_connector"
              phx-value-id={c.id}
              data-confirm={"Revoke #{c.name}? Its token stops working at once."}
            >
              Revoke<span class="sr-only">{c.name}</span>
            </button>
          </li>
        </ul>
      </section>

      <section
        :if={not Techat.Accounts.Member.guest?(@current_scope.member)}
        aria-labelledby="pats-heading"
        class="space-y-3 border-t border-line pt-6"
      >
        <h2 id="pats-heading" class="text-title font-semibold">Personal access tokens</h2>
        <p class="text-meta font-medium text-ink-muted">
          A personal access token lets a script or tool of your own read and post as you,
          through the HTTP API or MCP. It sees only what you can see. Make one for each tool.
        </p>
        <.form for={@pat_form} id="pat-form" phx-change="validate_pat" phx-submit="add_pat">
          <.input field={@pat_form[:name]} type="text" label="Token name" required />
          <fieldset class="mb-2 space-y-1">
            <legend class="label mb-1">What it may do</legend>
            <label
              :for={{value, label, hint} <- pat_scope_choices(@current_scope.member.role == "owner")}
              class="flex items-start gap-3 py-1"
            >
              <input
                type="checkbox"
                name="pat[scopes][]"
                value={value}
                id={"pat-scope-#{value}"}
                checked={value in pat_scopes(@pat_form)}
                class="checkbox checkbox-sm mt-0.5"
              />
              <span>
                <span class="block text-body">{label}</span>
                <span class="block text-meta font-medium text-ink-muted">{hint}</span>
              </span>
            </label>
            <p
              :for={msg <- Enum.map(@pat_form[:scopes].errors, &translate_error/1)}
              :if={@pat_form.source.action}
              class="text-meta font-medium text-error"
              role="alert"
            >
              {msg}
            </p>
          </fieldset>
          <.button variant="primary" phx-disable-with="Making…">Make a token</.button>
        </.form>
        <div
          :if={@new_pat}
          id="new-pat-box"
          class="one-time grid max-w-[520px] gap-2 rounded-md bg-base-200 p-4"
        >
          <label for="new-pat-token" class="text-meta font-medium">The token</label>
          <div class="one-time__row flex gap-2">
            <input
              id="new-pat-token"
              type="text"
              readonly
              value={@new_pat}
              class="input w-full text-code font-mono"
            />
            <button
              type="button"
              class="btn"
              phx-click={
                JS.dispatch("techat:copy", to: "#new-pat-token")
                |> JS.show(to: "#pat-copied")
              }
            >
              Copy
            </button>
          </div>
          <p id="pat-copied" class="hidden text-meta font-medium text-success" aria-live="polite">
            Copied.
          </p>
          <p class="text-meta font-medium text-ink-muted">
            This is the only time the token is shown. Send it as Authorization: Bearer.
          </p>
        </div>
        <p :if={@pats == []} id="no-pats" class="text-body text-ink-muted">
          You have no personal access tokens yet.
        </p>
        <ul id="pats" class="divide-y divide-line">
          <li :for={t <- @pats} id={"pat-#{t.id}"} class="flex flex-wrap items-center gap-3 py-2">
            <div class="min-w-0 flex-1">
              <p class="truncate text-body font-semibold">{t.name}</p>
              <p class="text-meta font-medium text-ink-muted">
                {scope_words(t.scopes)} ·
                <%= if t.last_used_at do %>
                  Last used
                  <time
                    datetime={Times.iso(t.last_used_at)}
                    title={Times.full(t.last_used_at, @zone, @clock)}
                  >
                    {Times.short(t.last_used_at, @zone, @clock)}
                  </time>
                <% else %>
                  Not used yet.
                <% end %>
              </p>
            </div>
            <button
              type="button"
              class="btn btn-sm"
              phx-click="rotate_pat"
              phx-value-id={t.id}
              data-confirm={"Make a new value for #{t.name}? The old one stops working at once."}
            >
              Rotate<span class="sr-only">{t.name}</span>
            </button>
            <button
              type="button"
              class="btn btn-sm btn-error btn-outline"
              phx-click="revoke_pat"
              phx-value-id={t.id}
              data-confirm={"Revoke #{t.name}? It stops working at once."}
            >
              Revoke<span class="sr-only">{t.name}</span>
            </button>
          </li>
        </ul>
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

  ## Connectors

  def handle_event("validate_connector", params, socket) do
    changeset = Work.change_connector(FormParams.fields(params, "connector"))

    {:noreply,
     assign(socket, connector_form: to_form(changeset, as: :connector, action: :validate))}
  end

  def handle_event("add_connector", params, socket) do
    scope = socket.assigns.current_scope

    case Work.add_connector(scope, FormParams.fields(params, "connector")) do
      {:ok, connector, token} ->
        {:noreply,
         socket
         |> assign(new_connector_token: token, connectors: Work.list_connectors(scope))
         |> assign(connector_form: to_form(Work.change_connector(), as: :connector))
         |> put_flash(:info, "#{connector.name} was made. Copy its token below.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, connector_form: to_form(changeset, as: :connector))}

      {:error, :too_many} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "You have #{Techat.Work.Connectors.max_per_person()} connectors. Revoke one first."
         )}

      {:error, :too_fast} ->
        {:noreply,
         put_flash(socket, :error, "You are making tokens too fast. Wait a minute and try again.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "The connector was not made. Reload and try again.")}
    end
  end

  def handle_event("revoke_connector", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope

    case Work.revoke_connector(scope, id) do
      :ok ->
        {:noreply,
         socket
         |> assign(connectors: Work.list_connectors(scope), new_connector_token: nil)
         |> put_flash(:info, "The connector is revoked. Its token no longer works.")}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  ## Personal access tokens

  def handle_event("validate_pat", params, socket) do
    changeset = PersonalTokens.change_token(pat_params(params))
    {:noreply, assign(socket, pat_form: to_form(changeset, as: :pat, action: :validate))}
  end

  def handle_event("add_pat", params, socket) do
    scope = socket.assigns.current_scope

    case PersonalTokens.add_token(scope, pat_params(params)) do
      {:ok, record, token} ->
        {:noreply,
         socket
         |> assign(new_pat: token, pats: PersonalTokens.list_tokens(scope))
         |> assign(pat_form: to_form(PersonalTokens.change_token(), as: :pat))
         |> put_flash(:info, "#{record.name} was made. Copy it below.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, pat_form: to_form(changeset, as: :pat))}

      {:error, :too_many} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "You have #{PersonalTokens.max_per_person()} personal access tokens. Revoke one first."
         )}

      {:error, :too_fast} ->
        {:noreply,
         put_flash(socket, :error, "You are making tokens too fast. Wait a minute and try again.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "The token was not made. Reload and try again.")}
    end
  end

  def handle_event("rotate_pat", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope

    case PersonalTokens.rotate_token(scope, id) do
      {:ok, record, token} ->
        {:noreply,
         socket
         |> assign(new_pat: token, pats: PersonalTokens.list_tokens(scope))
         |> put_flash(:info, "#{record.name} has a new value. Copy it below.")}

      {:error, :too_fast} ->
        {:noreply,
         put_flash(socket, :error, "You are making tokens too fast. Wait a minute and try again.")}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  def handle_event("revoke_pat", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope

    case PersonalTokens.revoke_token(scope, id) do
      :ok ->
        {:noreply,
         socket
         |> assign(pats: PersonalTokens.list_tokens(scope), new_pat: nil)
         |> assign_sessions()
         |> put_flash(:info, "The token is revoked. It no longer works.")}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp assign_sessions(socket) do
    %{current_scope: scope} = socket.assigns
    assign(socket, :sessions, Accounts.list_sessions(scope, socket.assigns[:session_token]))
  end

  # The form's fields, with scopes always a list of strings: none checked
  # sends no key at all, and a hand-made event may send anything.
  defp pat_params(params) do
    fields = FormParams.fields(params, "pat")

    scopes =
      case params do
        %{"pat" => %{"scopes" => list}} when is_list(list) -> Enum.filter(list, &is_binary/1)
        _ -> []
      end

    Map.put(fields, "scopes", scopes)
  end

  defp pat_scopes(form) do
    case form[:scopes].value do
      list when is_list(list) -> list
      _ -> []
    end
  end

  defp pat_scope_choices(owner?) do
    [
      {"read", "Read", "Rooms, messages, threads, search and mentions."},
      {"write", "Write", "Post messages and thread replies."},
      owner? &&
        {"admin", "Admin",
         "Outbound webhook status, pause and resume under /api/admin. Off unless you need it."},
      {"start_agents", "Start agents",
       "Ask an agent to start work on a message, as Ask to start does. Off unless you need it."}
    ]
    |> Enum.filter(fn
      {value, _, _} -> value in PersonalToken.scopes()
      _ -> false
    end)
  end

  defp scope_words(scopes) do
    words = %{
      "read" => "Read",
      "write" => "Write",
      "admin" => "Admin",
      "start_agents" => "Start agents"
    }

    Enum.map_join(scopes, ", ", &Map.get(words, &1, &1))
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
