defmodule TechatWeb.TokensLive do
  @moduledoc """
  Connectors and tokens, `/settings/tokens`: a member's connectors
  (programs on their own machines that start their agents) and their
  personal access tokens (for their own scripts and tools, through the
  HTTP API and MCP). Each token is shown once. A guest gets 404 here
  (`TechatWeb.MemberAuth`), and the contexts refuse a guest too.
  """
  use TechatWeb, :live_view

  alias TechatWeb.{FormParams, Times}

  alias Techat.Work
  alias Techat.Accounts.{PersonalToken, PersonalTokens}

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {zone, clock} =
      if connected?(socket),
        do: Times.from_connect_params(get_connect_params(socket)),
        else: Times.from_connect_params(nil)

    {:ok,
     socket
     |> assign(page_title: "Connectors and tokens", zone: zone, clock: clock)
     |> assign(connector_form: to_form(Work.change_connector(), as: :connector))
     |> assign(connectors: Work.list_connectors(scope), new_connector_token: nil)
     |> assign(pat_form: to_form(PersonalTokens.change_token(), as: :pat))
     |> assign(pats: PersonalTokens.list_tokens(scope), new_pat: nil)}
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
      current_page={:tokens}
    >
      <:header>
        <h1 class="text-title font-semibold">Connectors and tokens</h1>
      </:header>
      <section aria-labelledby="connectors-heading" class="space-y-3">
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
          <.field_label for="new-connector-token">The connector's token</.field_label>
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
                JS.dispatch("techat:copy",
                  to: "#new-connector-token",
                  detail: %{note: "connector-copied"}
                )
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
        <p :if={@connectors == []} id="no-connectors" class={empty_state_class()}>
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
            <legend class={field_label_class()}>What it may do</legend>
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
          <.field_label for="new-pat-token">The token</.field_label>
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
                JS.dispatch("techat:copy", to: "#new-pat-token", detail: %{note: "pat-copied"})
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
        <p :if={@pats == []} id="no-pats" class={empty_state_class()}>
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
         |> put_flash(:info, "The token is revoked. It no longer works.")}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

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
end
