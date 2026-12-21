defmodule TechatWeb.AdminLive do
  @moduledoc """
  The owner's connections page, `/admin`: this install's id, whether
  outbound webhooks are paused (a restore pauses them) with a Resume
  button, the outbound webhooks (`Techat.Webhooks`) and the inbound room
  alert endpoints (`Techat.RoomAlerts`). Secrets and tokens are shown once,
  when made. Anyone but an active owner gets 404 (the `:require_owner`
  hook in the router).
  """
  use TechatWeb, :live_view

  alias Techat.{Instance, RoomAlerts, Webhooks}
  alias Techat.Webhooks.Webhook
  alias TechatWeb.{FormParams, Times}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Techat.PubSub, "links")
    zone = if connected?(socket), do: Times.zone((get_connect_params(socket) || %{})["time_zone"])
    if connected?(socket), do: Phoenix.PubSub.subscribe(Techat.PubSub, Instance.topic())

    {:ok,
     socket
     |> assign(page_title: "Connections", zone: zone || "Etc/UTC")
     |> assign(new_secret: nil, new_hook: nil, pair_code: nil)
     |> assign(webhook_form: to_form(Webhooks.change_webhook(), as: :webhook))
     |> assign(hook_form: to_form(%{"name" => "", "room_id" => ""}, as: :hook))
     |> load()}
  end

  defp load(socket) do
    scope = socket.assigns.current_scope

    assign(socket,
      connections: Techat.Link.list(),
      delivery_errors: Techat.Link.errors(),
      instance_id: Instance.instance_id(),
      outbound: Instance.outbound_status(),
      webhooks: Webhooks.list_webhooks(scope),
      hooks: RoomAlerts.list_hooks(scope),
      rooms: Webhooks.choosable_rooms(scope)
    )
  end

  @impl true
  def handle_info(:links_changed, socket),
    do: {:noreply, socket |> assign(pair_code: nil) |> load()}

  def handle_info(:outbound_changed, socket), do: {:noreply, load(socket)}
  def handle_info(_msg, socket), do: {:noreply, socket}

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
        <h1 class="text-title font-semibold">Connections</h1>
      </:header>

      <div
        :if={@outbound.paused}
        id="outbound-paused"
        role="status"
        class="flex flex-wrap items-center gap-3 rounded-md bg-base-200 p-4"
      >
        <.icon name="hero-pause-circle" class="size-5 shrink-0 text-ink-muted" />
        <p class="min-w-0 flex-1 text-body">
          <%= if @outbound.reason == "restore" do %>
            Outbound webhooks are paused because this copy was restored from a backup.
            Nothing is sent to other apps until you resume.
          <% else %>
            Outbound webhooks are paused. Nothing is sent to other apps until you resume.
          <% end %>
        </p>
        <.button id="resume-outbound" phx-click="resume_outbound" variant="primary">
          Resume
        </.button>
      </div>

      <section aria-labelledby="instance-heading" class="space-y-2">
        <h2 id="instance-heading" class="text-author font-semibold">This install</h2>
        <p class="text-meta font-medium text-ink-muted">
          Other apps know this install by its id. It names no one.
        </p>
        <p id="instance-id" class="text-code font-mono">{@instance_id}</p>
        <.button
          :if={not @outbound.paused}
          id="pause-outbound"
          phx-click="pause_outbound"
          class="btn btn-sm"
        >
          Pause outbound webhooks
        </.button>
      </section>

      <section id="connected-apps" class="space-y-3 border-t border-line pt-6">
        <h2 class="text-author font-semibold">Connected apps</h2>
        <p :if={@connections == []} class="text-meta text-ink-muted">
          Connect another app by its address.
        </p>
        <div :for={c <- @connections} class="space-y-2">
          <p>{c.peer["origin"]} · {c.status} {c.reason}</p>
          <p class="text-meta">Granted here · {Enum.join(c.granted["granted_to_peer"], ", ")}</p>
          <p class="text-meta">Granted there · {Enum.join(c.granted["granted_by_peer"], ", ")}</p>
          <p :if={@delivery_errors[c.id]} class="text-meta">
            Last failed delivery · {@delivery_errors[c.id]}
          </p>
          <button
            :for={
              action <- [
                if(c.status == "active", do: "pause", else: "resume"),
                "disconnect",
                "forget"
              ]
            }
            class="btn btn-sm"
            phx-click="manage_link"
            phx-value-key={c.key}
            phx-value-action={action}
            data-confirm={
              if action in ["disconnect", "forget"],
                do: "Remove this connection? Forget only removes it here."
            }
          >{String.capitalize(action)}</button>
        </div>
        <details :for={mode <- ["mint", "connect"]}>
          <summary class="cursor-pointer text-meta font-medium">
            {if mode == "mint", do: "Pair an app", else: "Connect with a code"}
          </summary>
          <form id={"link-"<>mode} phx-submit="pair_link" class="grid max-w-[520px] gap-2 py-2">
            <input type="hidden" name="mode" value={mode} />
            <label :if={mode == "connect"}>App address
            <input type="url" name="origin" class="input" required /></label>
            <label :if={mode == "connect"}>Pairing code
            <input type="password" name="code" autocomplete="off" class="input" required /></label>
            <label :for={scope <- Techat.Link.scopes()}><input
              type="checkbox"
              name="grants[]"
              value={scope}
              checked
            /> {scope}</label>
            <label><input type="checkbox" name="private" value="yes" /> Allow private addresses</label>
            <button class="btn btn-sm">{if mode == "mint", do: "Make pairing code", else: "Connect"}</button>
          </form>
        </details>
        <.secret_box :if={@pair_code} id="pair-code" label="Pairing code" value={@pair_code}>
          Use once within 10 minutes with {Techat.Link.origin()}.
        </.secret_box>
      </section>
      <section aria-labelledby="webhooks-heading" class="space-y-3 border-t border-line pt-6">
        <h2 id="webhooks-heading" class="text-author font-semibold">Outbound webhooks</h2>
        <p class="text-meta font-medium text-ink-muted">
          techat sends a signed request (Standard Webhooks) for each event you choose.
          Direct messages are never sent.
        </p>
        <.form
          for={@webhook_form}
          id="webhook-form"
          phx-change="validate_webhook"
          phx-submit="add_webhook"
        >
          <.input field={@webhook_form[:name]} type="text" label="Name" required />
          <.input field={@webhook_form[:url]} type="url" label="URL" required />
          <.input
            field={@webhook_form[:room_id]}
            type="select"
            label="Room"
            options={[{"Every open room", ""} | Enum.map(@rooms, &{&1.name, &1.id})]}
          />
          <fieldset class="mb-2 space-y-1">
            <legend class="label mb-1">Events</legend>
            <label :for={event <- Webhook.events()} class="flex items-center gap-3 py-1">
              <input
                type="checkbox"
                name="webhook[events][]"
                value={event}
                id={"webhook-event-#{event}"}
                checked={event in as_list(@webhook_form[:events].value)}
                class="checkbox checkbox-sm"
              />
              <span class="text-code font-mono">{event}</span>
            </label>
            <p
              :for={msg <- Enum.map(@webhook_form[:events].errors, &translate_error/1)}
              :if={@webhook_form.source.action}
              class="text-meta font-medium text-error"
              role="alert"
            >
              {msg}
            </p>
          </fieldset>
          <.input
            field={@webhook_form[:allow_private]}
            type="checkbox"
            label="Allow private addresses (the same machine, the LAN or Tailscale) and http"
          />
          <.button variant="primary" phx-disable-with="Adding…">Add webhook</.button>
        </.form>

        <.secret_box :if={@new_secret} id="new-secret" label="Signing secret" value={@new_secret}>
          This is the only time the secret is shown. Give it to the receiving app.
        </.secret_box>

        <p :if={@webhooks == []} id="no-webhooks" class="text-body text-ink-muted">
          No outbound webhooks yet.
        </p>
        <ul id="webhooks" class="divide-y divide-line">
          <li
            :for={w <- @webhooks}
            id={"webhook-#{w.id}"}
            class="flex flex-wrap items-center gap-3 py-2"
          >
            <div class="min-w-0 flex-1">
              <p class="truncate text-body font-semibold">{w.name}</p>
              <p class="truncate text-meta font-medium text-ink-muted">{w.url}</p>
              <p class="text-meta font-medium text-ink-muted">
                {if w.room, do: w.room.name, else: "Every open room"} · {Enum.join(w.events, ", ")}
                <span :if={w.allow_private}>· private addresses allowed</span>
              </p>
              <p class="text-meta font-medium text-ink-muted">
                <%= cond do %>
                  <% w.last_error -> %>
                    Last try {Times.full(w.last_attempt_at, @zone)}: {w.last_error}
                  <% w.last_success_at -> %>
                    Last delivered {Times.full(w.last_success_at, @zone)}.
                  <% true -> %>
                    Nothing sent yet.
                <% end %>
              </p>
              <p
                :if={w.broken_reason}
                class="flex items-center gap-1 text-meta font-semibold text-error"
              >
                <.icon name="hero-exclamation-triangle-micro" class="size-3.5 shrink-0" />
                <span>Skipped: {w.broken_reason}</span>
              </p>
            </div>
            <div class="flex gap-2">
              <button
                type="button"
                class="btn btn-sm"
                phx-click="rotate_webhook"
                phx-value-id={w.id}
                data-confirm={"Make a new secret for #{w.name}? The old one stops working at once."}
              >
                New secret<span class="sr-only"> for {w.name}</span>
              </button>
              <button
                type="button"
                class="btn btn-sm btn-error btn-outline"
                phx-click="remove_webhook"
                phx-value-id={w.id}
                data-confirm={"Remove #{w.name}? Nothing more is sent to it."}
              >
                Remove<span class="sr-only">{w.name}</span>
              </button>
            </div>
          </li>
        </ul>
      </section>

      <section aria-labelledby="alerts-heading" class="space-y-3 border-t border-line pt-6">
        <h2 id="alerts-heading" class="text-author font-semibold">Room alerts</h2>
        <p class="text-meta font-medium text-ink-muted">
          An app such as onq, rapport, datum or penciled can post alerts into a room.
          Each endpoint posts as its own agent, and works only for its room.
        </p>
        <.form for={@hook_form} id="hook-form" phx-submit="add_hook">
          <.input
            field={@hook_form[:name]}
            type="text"
            label="Agent name, such as onq alerts"
            required
          />
          <.input
            field={@hook_form[:room_id]}
            type="select"
            label="Room"
            prompt="Choose a room"
            options={Enum.map(@rooms, &{&1.name, &1.id})}
            required
          />
          <.button variant="primary" phx-disable-with="Making…">Make an endpoint</.button>
        </.form>

        <div
          :if={@new_hook}
          id="new-hook-box"
          class="one-time grid max-w-[520px] gap-2 rounded-md bg-base-200 p-4"
        >
          <p class="text-meta font-medium">Endpoint</p>
          <p id="new-hook-url" class="text-code font-mono break-all">{@new_hook.url}</p>
          <p class="text-meta font-medium">Signing secret</p>
          <p id="new-hook-secret" class="text-code font-mono break-all">{@new_hook.secret}</p>
          <p class="text-meta font-medium">Token, for an app that cannot sign</p>
          <p id="new-hook-token" class="text-code font-mono break-all">{@new_hook.token}</p>
          <p class="text-meta font-medium text-ink-muted">
            This is the only time the secret and token are shown.
          </p>
        </div>

        <p :if={@hooks == []} id="no-hooks" class="text-body text-ink-muted">
          No room alert endpoints yet.
        </p>
        <ul id="hooks" class="divide-y divide-line">
          <li :for={h <- @hooks} id={"hook-#{h.id}"} class="flex flex-wrap items-center gap-3 py-2">
            <div class="min-w-0 flex-1">
              <p class="truncate text-body font-semibold">{h.name} · {h.room.name}</p>
              <p class="truncate text-meta font-medium text-ink-muted font-mono">
                {hook_url(h.id)}
              </p>
              <p class="text-meta font-medium text-ink-muted">
                <%= if h.last_used_at do %>
                  Last alert {Times.full(h.last_used_at, @zone)}
                <% else %>
                  No alerts yet.
                <% end %>
              </p>
              <p
                :if={h.broken_reason}
                class="flex items-center gap-1 text-meta font-semibold text-error"
              >
                <.icon name="hero-exclamation-triangle-micro" class="size-3.5 shrink-0" />
                <span>Broken: {h.broken_reason}</span>
              </p>
            </div>
            <button
              type="button"
              class="btn btn-sm btn-error btn-outline"
              phx-click="remove_hook"
              phx-value-id={h.id}
              data-confirm={"Remove the endpoint for #{h.room.name}? Its agent is revoked."}
            >
              Remove<span class="sr-only">{h.name}</span>
            </button>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, required: true
  slot :inner_block

  defp secret_box(assigns) do
    ~H"""
    <div id={@id} class="one-time grid max-w-[520px] gap-2 rounded-md bg-base-200 p-4">
      <label for={"#{@id}-value"} class="text-meta font-medium">{@label}</label>
      <div class="one-time__row flex gap-2">
        <input
          id={"#{@id}-value"}
          type="text"
          readonly
          value={@value}
          class="input w-full text-code font-mono"
        />
        <button
          type="button"
          class="btn"
          phx-click={JS.dispatch("techat:copy", to: "##{@id}-value")}
        >
          Copy
        </button>
      </div>
      <p class="text-meta font-medium text-ink-muted">{render_slot(@inner_block)}</p>
    </div>
    """
  end

  @impl true
  def handle_event("pair_link", %{"mode" => mode} = params, socket) do
    grants = Enum.filter(Techat.Link.scopes(), &(&1 in List.wrap(params["grants"])))
    private = params["private"] == "yes"

    cond do
      not Techat.Accounts.Admin.owner?(socket.assigns.current_scope) ->
        {:noreply, socket}

      mode == "mint" ->
        {:noreply, assign(socket, pair_code: Techat.Link.mint(private, grants))}

      Techat.Link.connect(params["origin"], params["code"], private, grants) == :ok ->
        {:noreply, load(socket)}

      true ->
        {:noreply,
         put_flash(socket, :error, "Could not connect. Check the address and use a fresh code.")}
    end
  end

  def handle_event("manage_link", %{"key" => key, "action" => action}, socket)
      when is_binary(key) do
    if Techat.Accounts.Admin.owner?(socket.assigns.current_scope) and
         Techat.Link.manage(key, action) != :error do
      {:noreply, load(socket)}
    else
      {:noreply,
       put_flash(socket, :error, "Could not verify the connection. Check the other app.")}
    end
  end

  def handle_event("resume_outbound", _params, socket) do
    Instance.resume_outbound()

    {:noreply, socket |> load() |> put_flash(:info, "Outbound webhooks are on again.")}
  end

  def handle_event("pause_outbound", _params, socket) do
    Instance.pause_outbound("manual")
    {:noreply, socket |> load() |> put_flash(:info, "Outbound webhooks are paused.")}
  end

  def handle_event("validate_webhook", params, socket) do
    changeset = Webhooks.change_webhook(webhook_params(params))
    {:noreply, assign(socket, webhook_form: to_form(changeset, action: :validate, as: :webhook))}
  end

  def handle_event("add_webhook", params, socket) do
    case Webhooks.add_webhook(socket.assigns.current_scope, webhook_params(params)) do
      {:ok, webhook, secret} ->
        {:noreply,
         socket
         |> load()
         |> assign(
           new_secret: secret,
           webhook_form: to_form(Webhooks.change_webhook(), as: :webhook)
         )
         |> put_flash(:info, "#{webhook.name} was added. Copy its secret below.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, webhook_form: to_form(changeset, as: :webhook))}

      {:error, :too_many} ->
        {:noreply, put_flash(socket, :error, "There are 20 webhooks. Remove one first.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "The webhook was not added. Reload and try again.")}
    end
  end

  def handle_event("rotate_webhook", %{"id" => id}, socket) do
    case Webhooks.rotate_secret(socket.assigns.current_scope, id) do
      {:ok, secret} ->
        {:noreply,
         socket
         |> assign(new_secret: secret)
         |> put_flash(:info, "A new secret was made. Copy it below.")}

      {:error, _} ->
        {:noreply, load(socket)}
    end
  end

  def handle_event("remove_webhook", %{"id" => id}, socket) do
    case Webhooks.remove_webhook(socket.assigns.current_scope, id) do
      :ok ->
        {:noreply,
         socket
         |> load()
         |> assign(new_secret: nil)
         |> put_flash(:info, "The webhook is removed.")}

      {:error, _} ->
        {:noreply, load(socket)}
    end
  end

  def handle_event("add_hook", params, socket) do
    attrs = FormParams.fields(params, "hook")
    attrs = %{"name" => attrs["name"] || "", "room_id" => attrs["room_id"] || ""}

    case RoomAlerts.add_hook(socket.assigns.current_scope, attrs) do
      {:ok, hook, secrets} ->
        {:noreply,
         socket
         |> load()
         |> assign(new_hook: Map.put(secrets, :url, hook_url(hook.id)))
         |> assign(hook_form: to_form(%{"name" => "", "room_id" => ""}, as: :hook))
         |> put_flash(:info, "The endpoint was made. Copy its secret below.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        message =
          changeset
          |> Ecto.Changeset.traverse_errors(fn {msg, _} -> msg end)
          |> Map.values()
          |> List.flatten()
          |> Enum.join(" ")

        {:noreply, put_flash(socket, :error, "The endpoint was not made. #{message}")}

      {:error, :too_fast} ->
        {:noreply, put_flash(socket, :error, "You are adding agents too fast. Wait a minute.")}

      {:error, _} ->
        {:noreply,
         put_flash(socket, :error, "Choose a room you can post in, then make the endpoint.")}
    end
  end

  def handle_event("remove_hook", %{"id" => id}, socket) do
    case RoomAlerts.remove_hook(socket.assigns.current_scope, id) do
      :ok ->
        {:noreply,
         socket
         |> load()
         |> assign(new_hook: nil)
         |> put_flash(:info, "The endpoint is removed and its agent revoked.")}

      {:error, _} ->
        {:noreply, load(socket)}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp hook_url(id), do: TechatWeb.Endpoint.url() <> "/hooks/alerts/#{id}"

  defp webhook_params(params) do
    fields = FormParams.fields(params, "webhook")

    events =
      case params do
        %{"webhook" => %{"events" => list}} when is_list(list) -> Enum.filter(list, &is_binary/1)
        _ -> []
      end

    fields
    |> Map.put("events", events)
    |> Map.put("allow_private", fields["allow_private"] == "true")
  end

  defp as_list(value) when is_list(value), do: value
  defp as_list(_), do: []
end
