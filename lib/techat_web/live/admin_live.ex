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
    if connected?(socket) do
      Phoenix.PubSub.subscribe(Techat.PubSub, "links")
      Phoenix.PubSub.subscribe(Techat.PubSub, Techat.Link.admin_topic())
      Phoenix.PubSub.subscribe(Techat.PubSub, Webhooks.topic())
    end

    {zone, clock} =
      if connected?(socket),
        do: Times.from_connect_params(get_connect_params(socket)),
        else: Times.from_connect_params(nil)

    if connected?(socket), do: Phoenix.PubSub.subscribe(Techat.PubSub, Instance.topic())

    {:ok,
     socket
     |> assign(page_title: "Connections", zone: zone, clock: clock)
     |> assign(
       new_secret: nil,
       new_hook: nil,
       pair_code: nil,
       pair_code_digest: nil,
       connecting?: false,
       resuming_key: nil,
       adding_webhook?: false,
       adding_hook?: false,
       testing_webhook_ids: MapSet.new(),
       open_deliveries: MapSet.new(),
       webhooks_reload_cooldown?: false,
       webhooks_reload_dirty?: false
     )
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
  def handle_info(:links_changed, socket), do: {:noreply, load(socket)}

  def handle_info({:pairing_code_used, digest}, socket) do
    socket =
      if socket.assigns.pair_code_digest == digest,
        do: assign(socket, pair_code: nil, pair_code_digest: nil),
        else: socket

    {:noreply, load(socket)}
  end

  def handle_info({:pair_code_expired, code}, socket) do
    socket =
      if socket.assigns.pair_code == code,
        do: assign(socket, pair_code: nil, pair_code_digest: nil),
        else: socket

    {:noreply, socket}
  end

  def handle_info(:outbound_changed, socket), do: {:noreply, load(socket)}

  # Coalesce bursts of delivery updates: reload immediately on the first
  # broadcast, then at most once per second while more arrive.
  def handle_info(:webhooks_changed, socket) do
    if socket.assigns.webhooks_reload_cooldown? do
      {:noreply, assign(socket, :webhooks_reload_dirty?, true)}
    else
      Process.send_after(self(), :flush_webhooks_reload, 1_000)

      {:noreply,
       socket
       |> assign(
         webhooks: Webhooks.list_webhooks(socket.assigns.current_scope),
         webhooks_reload_cooldown?: true,
         webhooks_reload_dirty?: false
       )}
    end
  end

  def handle_info(:flush_webhooks_reload, socket) do
    if socket.assigns.webhooks_reload_dirty? do
      Process.send_after(self(), :flush_webhooks_reload, 1_000)

      {:noreply,
       socket
       |> assign(
         webhooks: Webhooks.list_webhooks(socket.assigns.current_scope),
         webhooks_reload_dirty?: false
       )}
    else
      {:noreply, assign(socket, :webhooks_reload_cooldown?, false)}
    end
  end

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
            Outbound webhooks and push notifications are paused because this copy was
            restored from a backup. Nothing is sent to other apps or to anyone's devices
            until you resume.
          <% else %>
            Outbound webhooks and push notifications are paused. Nothing is sent to other
            apps or to anyone's devices until you resume.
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
      </section>

      <section id="connected-apps" class="space-y-3 border-t border-line pt-6">
        <h2 class="text-author font-semibold">Connected apps</h2>
        <p :if={@connections == []} id="no-connections" class={empty_state_class()}>
          Connect another app by its address.
        </p>
        <div
          :for={c <- @connections}
          id={"link-connection-#{c.id}"}
          class="space-y-2 rounded-md border border-line p-3"
        >
          <p class="text-body font-semibold">{c.peer["origin"]}</p>
          <p class="text-meta font-medium text-ink-muted">{link_status_text(c)}</p>
          <p class="text-meta text-ink-muted">
            Granted here: {format_scopes(c.granted["granted_to_peer"])}
          </p>
          <p class="text-meta text-ink-muted">
            Granted there: {format_scopes(c.granted["granted_by_peer"])}
          </p>
          <p class="text-meta text-ink-muted">
            <span>
              <%= if c.last_push_at do %>
                Last push <.time_stamp at={c.last_push_at} zone={@zone} clock={@clock} />
              <% else %>
                No pushes yet
              <% end %>
            </span>
            ·
            <span>
              <%= if c.last_pull_at do %>
                Last pull <.time_stamp at={c.last_pull_at} zone={@zone} clock={@clock} />
              <% else %>
                No pulls yet
              <% end %>
            </span>
            ·
            <span>
              {c.skipped_events || 0} skipped {if (c.skipped_events || 0) == 1,
                do: "event",
                else: "events"}
            </span>
          </p>
          <p :if={@delivery_errors[c.id]} class="text-meta font-medium text-error">
            Last failed delivery
            <span :if={@delivery_errors[c.id].at}>
              <.time_stamp at={@delivery_errors[c.id].at} zone={@zone} clock={@clock} />
            </span>
            · {@delivery_errors[c.id].error}
          </p>
          <div class="flex flex-wrap gap-2">
            <button
              :if={c.status == "active"}
              type="button"
              class="btn btn-sm"
              phx-click="manage_link"
              phx-value-key={c.key}
              phx-value-action="pause"
            >
              Pause
            </button>
            <button
              :if={c.status != "active"}
              type="button"
              class="btn btn-sm btn-primary"
              phx-click="manage_link"
              phx-value-key={c.key}
              phx-value-action="resume"
              disabled={@resuming_key == c.key}
            >
              {if @resuming_key == c.key, do: "Resuming…", else: "Resume"}
            </button>
            <button
              type="button"
              class="btn btn-sm btn-error btn-outline"
              phx-click="manage_link"
              phx-value-key={c.key}
              phx-value-action="disconnect"
              title="Disconnect and tell the other app too"
              data-confirm={"Disconnect from #{c.peer["origin"]}? This tells the other app too."}
            >
              Disconnect
            </button>
            <button
              type="button"
              class="btn btn-sm btn-ghost"
              phx-click="manage_link"
              phx-value-key={c.key}
              phx-value-action="forget"
              title="Remove this connection here only"
              data-confirm={"Forget #{c.peer["origin"]}? This removes it here only and does not tell the other app."}
            >
              Forget
            </button>
          </div>
          <p class="text-meta text-ink-muted">
            Disconnect tells the other app too. Forget removes it here only.
          </p>
        </div>
        <details :for={mode <- ["mint", "connect"]}>
          <summary class="cursor-pointer text-meta font-medium">
            {if mode == "mint", do: "Pair an app", else: "Connect with a code"}
          </summary>
          <form id={"link-" <> mode} phx-submit="pair_link" class="grid max-w-[520px] gap-2 py-2">
            <input type="hidden" name="mode" value={mode} />
            <div :if={mode == "connect"}>
              <.field_label for="link-connect-origin">App address</.field_label>
              <input id="link-connect-origin" type="url" name="origin" class="input w-full" required />
            </div>
            <div :if={mode == "connect"}>
              <.field_label for="link-connect-code">Pairing code</.field_label>
              <input
                id="link-connect-code"
                type="password"
                name="code"
                autocomplete="off"
                class="input w-full"
                required
              />
            </div>
            <fieldset class="space-y-1">
              <legend class={field_label_class()}>Permissions to grant</legend>
              <label :for={scope <- Techat.Link.scopes()} class="flex items-start gap-2 py-0.5">
                <input
                  type="checkbox"
                  name="grants[]"
                  value={scope}
                  checked
                  class="checkbox checkbox-sm mt-0.5"
                />
                <span class="min-w-0">
                  <span class="block text-code font-mono">{scope}</span>
                  <span class="block text-meta text-ink-muted">{scope_description(scope)}</span>
                </span>
              </label>
            </fieldset>
            <label class="flex items-start gap-3 py-1 text-body">
              <input type="checkbox" name="private" value="yes" class="checkbox checkbox-sm mt-0.5" />
              Allow private addresses
            </label>
            <button
              class="btn btn-sm"
              disabled={mode == "connect" and @connecting?}
            >
              <%= cond do %>
                <% mode == "mint" -> %>
                  Make pairing code
                <% @connecting? -> %>
                  Connecting…
                <% true -> %>
                  Connect
              <% end %>
            </button>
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
        <p :if={@webhooks == []} id="no-webhooks" class={empty_state_class()}>
          No outbound webhooks yet.
        </p>
        <ul id="webhooks" class="divide-y divide-line">
          <li
            :for={w <- @webhooks}
            id={"webhook-#{w.id}"}
            class="space-y-2 py-3"
          >
            <div class="flex flex-wrap items-center gap-3">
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
                      Last try
                      <.time_stamp at={w.last_attempt_at} zone={@zone} clock={@clock} />: {w.last_error}
                    <% w.last_success_at -> %>
                      Last delivered
                      <.time_stamp at={w.last_success_at} zone={@zone} clock={@clock} />.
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
              <div class="flex flex-wrap gap-2">
                <button
                  id={"send-test-webhook-#{w.id}"}
                  type="button"
                  class="btn btn-sm"
                  phx-click="test_webhook"
                  phx-value-id={w.id}
                  disabled={MapSet.member?(@testing_webhook_ids, w.id)}
                >
                  {if MapSet.member?(@testing_webhook_ids, w.id),
                    do: "Sending…",
                    else: "Send test event"}<span class="sr-only"> to {w.name}</span>
                </button>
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
            </div>
            <div>
              <button
                id={"deliveries-toggle-#{w.id}"}
                type="button"
                class="btn btn-ghost btn-xs px-1 text-meta font-medium text-ink-muted"
                phx-click="toggle_deliveries"
                phx-value-id={w.id}
                aria-expanded={to_string(MapSet.member?(@open_deliveries, w.id))}
                aria-controls={"webhook-deliveries-#{w.id}"}
              >
                Deliveries<span :if={w.deliveries != []}> ({length(w.deliveries)})</span>
              </button>
              <div
                :if={MapSet.member?(@open_deliveries, w.id)}
                id={"webhook-deliveries-#{w.id}"}
                class="mt-2 rounded-md border border-line bg-base-100 px-3 py-2"
              >
                <p :if={w.deliveries == []} class="text-meta text-ink-muted">
                  No deliveries yet.
                </p>
                <ul :if={w.deliveries != []} class="divide-y divide-line">
                  <li
                    :for={d <- w.deliveries}
                    id={"webhook-delivery-#{d.id}"}
                    class="flex flex-wrap items-center gap-x-3 gap-y-1 py-1.5 text-meta"
                  >
                    <span class="tabular-nums text-ink-muted">
                      <.time_stamp
                        at={d.attempted_at || d.inserted_at}
                        zone={@zone}
                        clock={@clock}
                      />
                    </span>
                    <span class="font-mono text-code">{d.event_type}</span>
                    <span class={delivery_status_class(d.status)}>
                      {d.result_text || "Pending"}
                    </span>
                    <span class="tabular-nums text-ink-muted">
                      {d.attempts} {if d.attempts == 1, do: "try", else: "tries"}
                    </span>
                    <span :if={d.retry_note} class="text-ink-muted">{d.retry_note}</span>
                    <button
                      :if={d.retryable}
                      id={"retry-delivery-#{d.id}"}
                      type="button"
                      class="btn btn-xs ml-auto"
                      phx-click="retry_delivery"
                      phx-value-id={d.id}
                    >
                      Retry
                    </button>
                  </li>
                </ul>
              </div>
            </div>
          </li>
        </ul>
        <button
          id="add-webhook-toggle"
          type="button"
          class="btn btn-sm"
          phx-click="toggle_add"
          phx-value-form="webhook"
          aria-expanded={to_string(@adding_webhook?)}
          aria-controls="webhook-form"
        >
          Add a webhook
        </button>
        <.form
          :if={@adding_webhook?}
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
            <legend class={field_label_class()}>Events</legend>
            <label :for={event <- Webhook.events()} class="flex items-start gap-3 py-1">
              <input
                type="checkbox"
                name="webhook[events][]"
                value={event}
                id={"webhook-event-#{event}"}
                checked={event in as_list(@webhook_form[:events].value)}
                class="checkbox checkbox-sm mt-0.5"
              />
              <span>
                <span class="block text-code font-mono">{event}</span>
                <span
                  id={"webhook-event-#{event}-means"}
                  class="block text-meta font-medium text-ink-muted"
                >
                  {event_sentence(event)}
                </span>
              </span>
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
      </section>

      <section aria-labelledby="alerts-heading" class="space-y-3 border-t border-line pt-6">
        <h2 id="alerts-heading" class="text-author font-semibold">Room alerts</h2>
        <p class="text-meta font-medium text-ink-muted">
          An app such as onq, rapport, datum or penciled can post alerts into a room.
          Each endpoint posts as its own agent, and works only for its room.
        </p>
        <p :if={@hooks == []} id="no-hooks" class={empty_state_class()}>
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
                  Last alert <.time_stamp at={h.last_used_at} zone={@zone} clock={@clock} />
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
        <button
          id="add-hook-toggle"
          type="button"
          class="btn btn-sm"
          phx-click="toggle_add"
          phx-value-form="hook"
          aria-expanded={to_string(@adding_hook?)}
          aria-controls="hook-form"
        >
          Add an alert endpoint
        </button>
        <.form :if={@adding_hook?} for={@hook_form} id="hook-form" phx-submit="add_hook">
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
      </section>

      <section
        :if={not @outbound.paused}
        id="pause-sending"
        aria-labelledby="pause-heading"
        class="space-y-3 border-t border-line pt-6"
      >
        <h2 id="pause-heading" class="text-author font-semibold">Pause sending</h2>
        <p class="text-body text-ink-muted">
          Stops outbound webhooks and push notifications until you resume. Connected apps
          pause one by one above.
        </p>
        <.button id="pause-outbound" phx-click="pause_outbound" class="btn btn-sm">
          Pause webhooks and push
        </.button>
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
      <.field_label for={"#{@id}-value"}>{@label}</.field_label>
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
          phx-click={
            JS.dispatch("techat:copy", to: "##{@id}-value", detail: %{note: "#{@id}-copied"})
          }
        >
          Copy
        </button>
      </div>
      <p id={"#{@id}-copied"} class="hidden text-meta font-medium text-success" aria-live="polite">
        Copied.
      </p>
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
        code = Techat.Link.mint(private, grants)
        Process.send_after(self(), {:pair_code_expired, code}, 600_000)

        {:noreply,
         assign(socket, pair_code: code, pair_code_digest: Techat.Base58Token.digest(code))}

      mode == "connect" and socket.assigns.connecting? ->
        {:noreply, socket}

      mode == "connect" ->
        origin = params["origin"]
        code = params["code"]

        {:noreply,
         socket
         |> assign(connecting?: true)
         |> start_async(:connect_link, fn ->
           Techat.Link.connect(origin, code, private, grants)
         end)}

      true ->
        {:noreply, socket}
    end
  end

  def handle_event("manage_link", %{"key" => key, "action" => "resume"}, socket)
      when is_binary(key) do
    cond do
      not Techat.Accounts.Admin.owner?(socket.assigns.current_scope) ->
        {:noreply, socket}

      socket.assigns.resuming_key == key ->
        {:noreply, socket}

      true ->
        {:noreply,
         socket
         |> assign(resuming_key: key)
         |> start_async({:resume_link, key}, fn -> Techat.Link.manage(key, "resume") end)}
    end
  end

  def handle_event("manage_link", %{"key" => key, "action" => action}, socket)
      when is_binary(key) do
    if Techat.Accounts.Admin.owner?(socket.assigns.current_scope) and
         Techat.Link.manage(key, action) != :error do
      {:noreply, load(socket)}
    else
      {:noreply,
       put_flash(socket, :error, "Could not update the connection. Check the other app.")}
    end
  end

  def handle_event("resume_outbound", _params, socket) do
    Instance.resume_outbound()

    {:noreply,
     socket
     |> load()
     |> put_flash(:info, "Outbound webhooks and push notifications are on again.")}
  end

  def handle_event("pause_outbound", _params, socket) do
    Instance.pause_outbound("manual")

    {:noreply,
     socket |> load() |> put_flash(:info, "Outbound webhooks and push notifications are paused.")}
  end

  # The Add a webhook and Add an alert endpoint disclosures.
  def handle_event("toggle_add", %{"form" => "webhook"}, socket),
    do: {:noreply, update(socket, :adding_webhook?, &(!&1))}

  def handle_event("toggle_add", %{"form" => "hook"}, socket),
    do: {:noreply, update(socket, :adding_hook?, &(!&1))}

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
           adding_webhook?: false,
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

  def handle_event("toggle_deliveries", %{"id" => id}, socket) do
    case Techat.Accounts.parse_id(id) do
      {:ok, webhook_id} ->
        {:noreply,
         update(socket, :open_deliveries, fn set ->
           if MapSet.member?(set, webhook_id),
             do: MapSet.delete(set, webhook_id),
             else: MapSet.put(set, webhook_id)
         end)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("test_webhook", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope

    with true <- Techat.Accounts.Admin.owner?(scope),
         {:ok, webhook_id} <- Techat.Accounts.parse_id(id),
         false <- MapSet.member?(socket.assigns.testing_webhook_ids, webhook_id) do
      if Instance.outbound_paused?() do
        {:noreply,
         put_flash(
           socket,
           :error,
           "Outbound webhooks are paused. Resume sending before sending a test event."
         )}
      else
        {:noreply,
         socket
         |> update(:testing_webhook_ids, &MapSet.put(&1, webhook_id))
         |> start_async({:test_webhook, webhook_id}, fn ->
           Webhooks.send_test_event(scope, webhook_id)
         end)}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("retry_delivery", %{"id" => id}, socket) do
    case Webhooks.retry_delivery(socket.assigns.current_scope, id) do
      :ok ->
        {:noreply, socket |> load() |> put_flash(:info, "Retry queued.")}

      {:error, :paused} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Outbound webhooks are paused. Resume sending before retrying."
         )}

      {:error, :too_fast} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "You are retrying deliveries too fast. Wait a minute and try again."
         )}

      {:error, reason} ->
        {:noreply,
         socket
         |> load()
         |> put_flash(:error, Webhooks.reason_sentence(reason))}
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
         |> assign(adding_hook?: false)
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

  # What each outbound webhook event means, in a sentence.
  defp event_sentence("message.created"), do: "A message is posted in the room."
  defp event_sentence("message.updated"), do: "A message is edited."
  defp event_sentence("message.deleted"), do: "A message is removed."
  defp event_sentence("mention.created"), do: "A message mentions someone."

  defp event_sentence("work.updated"),
    do: "An agent's work is queued, starts, finishes, fails or is cancelled."

  defp event_sentence(_event), do: ""

  defp delivery_status_class("delivered"), do: "font-medium text-success"
  defp delivery_status_class("failed"), do: "font-medium text-error"
  defp delivery_status_class(_), do: "font-medium text-ink-muted"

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

  @impl true
  def handle_async(:connect_link, {:ok, :ok}, socket) do
    {:noreply, socket |> assign(connecting?: false) |> load() |> put_flash(:info, "Connected.")}
  end

  def handle_async(:connect_link, {:ok, {:error, reason}}, socket) do
    {:noreply,
     socket
     |> assign(connecting?: false)
     |> load()
     |> put_flash(:error, connect_error(reason))}
  end

  def handle_async(:connect_link, _other, socket) do
    {:noreply,
     socket
     |> assign(connecting?: false)
     |> load()
     |> put_flash(:error, connect_error(:unknown))}
  end

  def handle_async({:resume_link, _key}, {:ok, :ok}, socket) do
    {:noreply,
     socket
     |> assign(resuming_key: nil)
     |> load()
     |> put_flash(:info, "Connection resumed.")}
  end

  def handle_async({:resume_link, _key}, _other, socket) do
    {:noreply,
     socket
     |> assign(resuming_key: nil)
     |> load()
     |> put_flash(:error, "Could not verify the connection. Check the other app.")}
  end

  def handle_async({:test_webhook, webhook_id}, {:ok, {:ok, _delivery}}, socket) do
    {:noreply,
     socket
     |> update(:testing_webhook_ids, &MapSet.delete(&1, webhook_id))
     |> load()}
  end

  def handle_async({:test_webhook, webhook_id}, {:ok, {:error, :paused}}, socket) do
    {:noreply,
     socket
     |> update(:testing_webhook_ids, &MapSet.delete(&1, webhook_id))
     |> load()
     |> put_flash(
       :error,
       "Outbound webhooks are paused. Resume sending before sending a test event."
     )}
  end

  def handle_async({:test_webhook, webhook_id}, {:ok, {:error, :too_fast}}, socket) do
    {:noreply,
     socket
     |> update(:testing_webhook_ids, &MapSet.delete(&1, webhook_id))
     |> load()
     |> put_flash(
       :error,
       "You are sending test events too fast. Wait a minute and try again."
     )}
  end

  def handle_async({:test_webhook, webhook_id}, _other, socket) do
    {:noreply,
     socket
     |> update(:testing_webhook_ids, &MapSet.delete(&1, webhook_id))
     |> load()}
  end

  defp link_status_text(%{status: "active"}), do: "Active"

  defp link_status_text(%{status: "paused", reason: "restore"}),
    do: "Paused after a restore. Resume when this copy is the live one."

  defp link_status_text(%{status: "paused", reason: "unconfirmed"}),
    do: "Connected, but the other app did not confirm. Press Resume to check again."

  defp link_status_text(%{status: "paused", reason: "delivery_failures"}),
    do: "Paused after repeated delivery failures. Press Resume to check again."

  defp link_status_text(%{status: "paused"}), do: "Paused."
  defp link_status_text(%{status: status}), do: String.capitalize(status)

  defp scope_description("previews:read"), do: "Read linked room and thread titles."
  defp scope_description("events:read"), do: "Read the link event feed."
  defp scope_description("events:write"), do: "Post signed activity updates into linked rooms."
  defp scope_description("items:write"), do: "Create cards and to-dos from chat."
  defp scope_description(scope), do: scope

  defp format_scopes([]), do: "None"
  defp format_scopes(scopes) when is_list(scopes), do: Enum.join(scopes, ", ")
  defp format_scopes(_), do: "None"

  attr :at, :any, default: nil
  attr :zone, :string, required: true
  attr :clock, :atom, default: :h24

  defp time_stamp(assigns) do
    dt =
      case assigns.at do
        %DateTime{} = dt -> dt
        iso when is_binary(iso) -> Times.parse_iso(iso)
        _ -> nil
      end

    assigns = assign(assigns, :dt, dt)

    ~H"""
    <time :if={@dt} datetime={Times.iso(@dt)} title={Times.full(@dt, @zone, @clock)}>
      {Times.short(@dt, @zone, @clock)}
    </time>
    <span :if={is_nil(@dt) and is_binary(@at)}>{@at}</span>
    """
  end

  defp connect_error(:invalid_address),
    do: "That is not a valid app address. Enter the https:// address with no path."

  defp connect_error(:unreachable),
    do: "Could not reach that address. Check that the other app is running and try again."

  defp connect_error(:address_not_allowed),
    do:
      "That private or local address is not allowed. Tick \"Allow private addresses\" if you trust this network."

  defp connect_error(:address_blocked),
    do: "techat never connects to that address. Check the other app's address."

  defp connect_error(:peer_refused_address),
    do: "The other app refused this techat's address. Ask its owner to check what it allows."

  defp connect_error(:pairing_code_invalid),
    do:
      "That pairing code is invalid or expired. Make a fresh code on the other app and try again."

  defp connect_error(:already_connected), do: "Already connected to this app."

  defp connect_error(:unconfirmed),
    do: "Connected, but the other app did not confirm. Press Resume to check again."

  defp connect_error(_),
    do: "Could not connect. Check the address and use a fresh code."
end
