defmodule TechatWeb.NotificationsLive do
  @moduledoc """
  The member's Notifications page: turn notifications on or off for this
  device, see, rename and remove their devices, choose which of the four
  kinds they want and whether message text is shown, and send a test.

  What this browser can do is only known in the browser, so the page's hook
  (`.PushDevice`) reports it (`device_state`) and does the browser's part
  of turning notifications on: it asks for permission only when the button
  is clicked, subscribes with the install's public key, and sends the
  subscription here (`subscribe`), which `Techat.Push` checks and saves.
  """
  use TechatWeb, :live_view

  alias Techat.Push
  alias TechatWeb.{FormParams, Times}

  @states ~w(checking insecure ios_install unsupported desktop denied off subscribed)

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {zone, clock} =
      if connected?(socket),
        do: Times.from_connect_params(get_connect_params(socket)),
        else: Times.from_connect_params(nil)

    {:ok,
     socket
     |> assign(page_title: "Notifications", zone: zone, clock: clock)
     |> assign(public_key: Push.public_key(), device_state: "checking", endpoint: nil)
     |> assign(device_error: nil, renaming: nil, rename_form: nil)
     |> assign_devices()
     |> assign_settings(Push.settings(scope))}
  end

  defp assign_devices(socket) do
    %{current_scope: scope, endpoint: endpoint} = socket.assigns
    current = if endpoint, do: Push.device_for_endpoint(scope, endpoint)
    assign(socket, devices: Push.list_devices(scope), current: current)
  end

  defp assign_settings(socket, settings) do
    assign(socket,
      settings: settings,
      settings_form: to_form(Push.change_settings(settings), as: :settings)
    )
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
      current_page={:notifications}
    >
      <:header>
        <h1 class="text-title font-semibold">Notifications</h1>
      </:header>
      <p class="text-body text-ink-muted">
        techat can tell your phone or computer when someone needs you, even when techat is
        closed. Turn it on in each browser you use.
      </p>

      <section
        id="this-device"
        aria-labelledby="this-device-heading"
        class="space-y-3"
        phx-hook=".PushDevice"
        data-key={@public_key}
      >
        <h2 id="this-device-heading" class="text-title font-semibold">This device</h2>
        <div aria-live="polite" class="space-y-3">
          <p id="device-state" class="text-body">{state_text(@device_state, @current)}</p>
          <div :if={@device_state == "off" or (@device_state == "subscribed" and !@current)}>
            <button id="turn-on" type="button" class="btn btn-primary" data-push-action="enable">
              <.icon name="hero-bell" class="size-5" /> Turn on notifications for this device
            </button>
          </div>
          <div :if={@device_state == "subscribed" and @current} class="flex flex-wrap gap-2">
            <button
              id="send-test"
              type="button"
              class="btn btn-primary"
              phx-click="send_test"
              phx-value-id={@current.id}
            >
              Send a test notification
            </button>
            <button id="turn-off" type="button" class="btn" data-push-action="disable">
              Turn off for this device
            </button>
          </div>
          <p
            :if={@device_error}
            id="device-error"
            class="text-meta font-medium text-error"
            role="alert"
          >
            {@device_error}
          </p>
        </div>
      </section>

      <section
        id="install"
        aria-labelledby="install-heading"
        class="scroll-mt-16 space-y-3 border-t border-line pt-6"
      >
        <h2 id="install-heading" class="text-title font-semibold">Install the app</h2>
        <p class="hidden text-body [@media(display-mode:standalone)]:block">
          techat is running as an installed app here.
        </p>
        <div class="space-y-2 [@media(display-mode:standalone)]:hidden">
          <p class="text-body">
            Installed, techat opens in its own window and shows your unread count on its icon.
            On an iPhone or iPad, notifications need it.
          </p>
          <ul class="list-disc space-y-1 pl-5 text-body">
            <li>iPhone or iPad: open techat in Safari, tap Share, then Add to Home Screen.</li>
            <li>Android: the browser menu, then Install app or Add to Home screen.</li>
            <li>Chrome or Edge on a computer: the install icon in the address bar.</li>
            <li>Safari on a Mac: File, then Add to Dock.</li>
          </ul>
          <p class="text-meta font-medium text-ink-muted">
            Firefox on a computer does not install apps; notifications work in the tab.
          </p>
        </div>
      </section>

      <section aria-labelledby="devices-heading" class="space-y-3 border-t border-line pt-6">
        <h2 id="devices-heading" class="text-title font-semibold">Your devices</h2>
        <p :if={@devices == []} id="no-devices" class={empty_state_class()}>
          No device gets notifications yet. Turn them on above, in each browser you use.
        </p>
        <ul :if={@devices != []} id="devices" class="space-y-2">
          <li
            :for={device <- @devices}
            id={"device-#{device.id}"}
            class="space-y-2 rounded-md border border-line bg-base-100 p-3"
          >
            <div class="flex flex-wrap items-center gap-2">
              <span class="min-w-0 truncate text-body font-semibold">{device.name}</span>
              <span :if={@current && @current.id == device.id} class="badge badge-primary badge-sm">
                This device
              </span>
            </div>
            <p class="flex flex-wrap gap-x-3 text-meta font-medium text-ink-muted">
              <span>
                Added
                <time
                  datetime={Times.iso(device.inserted_at)}
                  title={Times.full(device.inserted_at, @zone, @clock)}
                >
                  {Times.short(device.inserted_at, @zone, @clock)}
                </time>
              </span>
              <span :if={device.last_used_at}>
                Last used
                <time
                  datetime={Times.iso(device.last_used_at)}
                  title={Times.full(device.last_used_at, @zone, @clock)}
                >
                  {Times.short(device.last_used_at, @zone, @clock)}
                </time>
              </span>
              <span :if={!device.last_used_at}>Not used yet</span>
            </p>
            <.form
              :if={@renaming == device.id}
              for={@rename_form}
              id={"rename-#{device.id}"}
              phx-submit="rename_device"
              class="space-y-2"
            >
              <input type="hidden" name="device_id" value={device.id} />
              <.input field={@rename_form[:name]} type="text" label="Device name" required />
              <div class="flex flex-wrap gap-2">
                <.button variant="primary" phx-disable-with="Saving…">Save name</.button>
                <button type="button" class="btn" phx-click="cancel_rename">Cancel</button>
              </div>
            </.form>
            <div :if={@renaming != device.id} class="flex flex-wrap gap-2">
              <button
                type="button"
                class="btn btn-sm"
                phx-click="start_rename"
                phx-value-id={device.id}
              >
                Rename
              </button>
              <button
                type="button"
                class="btn btn-sm btn-error btn-outline"
                phx-click="remove_device"
                phx-value-id={device.id}
                data-confirm={"Remove #{device.name}? It stops getting notifications."}
              >
                Remove
              </button>
            </div>
          </li>
        </ul>
      </section>

      <section aria-labelledby="kinds-heading" class="space-y-3 border-t border-line pt-6">
        <h2 id="kinds-heading" class="text-title font-semibold">What to send</h2>
        <p id="room-levels-note" class="text-body">
          Each room has its own level: open the bell at the top of a room.
        </p>
        <.form for={@settings_form} id="settings-form" phx-submit="save_settings" class="space-y-1">
          <fieldset id="kinds" class="space-y-1">
            <legend class={field_label_class()}>Tell me about</legend>
            <.kind field={@settings_form[:mentions]} label="Mentions">
              Someone mentions you with @.
            </.kind>
            <.kind field={@settings_form[:direct_messages]} label="Direct messages">
              A new message in one of your direct messages.
            </.kind>
            <.kind field={@settings_form[:questions]} label="Questions">
              An agent asks you a question and is waiting on you.
            </.kind>
            <.kind field={@settings_form[:work]} label="Work requests">
              Work you asked for finished or failed, and work for your agents that failed.
            </.kind>
          </fieldset>
          <.kind field={@settings_form[:show_text]} label="Show message text">
            Show the start of a direct message or a private room's message in the
            notification. Turn it off to show only who wrote and where, for anyone who can see
            your screen. Messages in open rooms always show their start. Either way the push
            service carrying it cannot read it: it is encrypted for your device.
          </.kind>
          <.button variant="primary" phx-disable-with="Saving…">Save choices</.button>
        </.form>
        <p class="text-meta font-medium text-ink-muted">
          Nothing is sent about a room you have open in front of you. Several messages in one
          conversation close together make one notification.
        </p>
      </section>
    </Layouts.app>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".PushDevice">
      // A URL-safe Base64 key as the bytes the push manager takes.
      const keyBytes = text => {
        const base64 = (text + "===".slice((text.length + 3) % 4)).replace(/-/g, "+").replace(/_/g, "/")
        return Uint8Array.from(atob(base64), c => c.charCodeAt(0))
      }

      // Bytes as URL-safe Base64 without padding, as the server writes keys.
      const keyText = buffer => btoa(String.fromCharCode(...new Uint8Array(buffer)))
        .replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "")

      // A name for this browser, which the member can change: "Firefox on Android".
      const deviceName = () => {
        const ua = navigator.userAgent
        const browser = /Edg\//.test(ua) ? "Edge" : /Firefox\//.test(ua) ? "Firefox"
          : /Chrome\//.test(ua) ? "Chrome" : /Safari\//.test(ua) ? "Safari" : "Browser"
        const system = /Android/.test(ua) ? "Android" : /iPhone/.test(ua) ? "iPhone"
          : /iPad/.test(ua) || (/Macintosh/.test(ua) && navigator.maxTouchPoints > 1) ? "iPad"
          : /Windows/.test(ua) ? "Windows" : /Mac OS X/.test(ua) ? "macOS"
          : /Linux/.test(ua) ? "Linux" : null
        return system ? `${browser} on ${system}` : browser
      }

      const appleMobile = () => /iPhone|iPad|iPod/.test(navigator.userAgent) ||
        (/Macintosh/.test(navigator.userAgent) && navigator.maxTouchPoints > 1)
      const installed = () => window.matchMedia("(display-mode: standalone)").matches ||
        navigator.standalone === true

      export default {
        mounted() {
          this.el.addEventListener("click", event => {
            const action = event.target.closest("[data-push-action]")?.dataset.pushAction
            if (action === "enable") this.enable()
            if (action === "disable") this.disable()
          })
          this.handleEvent("push:unsubscribe", () => this.dropSubscription())
          this.report()
        },
        reconnected() { this.report() },

        async registration() {
          return (await navigator.serviceWorker.getRegistration("/")) ||
            navigator.serviceWorker.register("/sw.js", {scope: "/"})
        },

        async state() {
          // The desktop app's webview has no Web Push: the app shows them
          // itself (assets/js/desktop.js). app.js marks the page before any
          // LiveView joins (`inDesktopApp`, the one test for the app).
          if (document.documentElement.hasAttribute("data-desktop-app")) return {state: "desktop"}
          if (!window.isSecureContext) return {state: "insecure"}
          if (appleMobile() && !installed()) return {state: "ios_install"}
          if (!("serviceWorker" in navigator) || !("PushManager" in window) || !("Notification" in window))
            return {state: "unsupported"}
          if (Notification.permission === "denied") return {state: "denied"}
          // Without permission there is no subscription to look up, and in
          // WebKit getSubscription() then can stop the page answering (#149).
          if (Notification.permission !== "granted") return {state: "off"}
          const registration = await this.registration()
          const subscription = await registration.pushManager.getSubscription()
          if (subscription) return {state: "subscribed", endpoint: subscription.endpoint}
          return {state: "off"}
        },

        async report() {
          try { this.pushEvent("device_state", await this.state()) }
          catch (_error) { this.pushEvent("device_state", {state: "unsupported"}) }
        },

        // The browser asks for permission only here, on the member's click.
        async enable() {
          const permission = await Notification.requestPermission()
          if (permission !== "granted") return this.report()
          try {
            const registration = await this.registration()
            const old = await registration.pushManager.getSubscription()
            if (old) await old.unsubscribe()
            const subscription = await registration.pushManager.subscribe({
              userVisibleOnly: true,
              applicationServerKey: keyBytes(this.el.dataset.key),
            })
            const json = subscription.toJSON()
            // The key this subscription was made with, so the server can
            // refuse one made before its keys were replaced.
            const key = subscription.options?.applicationServerKey
              ? keyText(subscription.options.applicationServerKey) : this.el.dataset.key
            this.pushEvent("subscribe", {endpoint: json.endpoint, keys: json.keys, name: deviceName(), key: key},
              reply => {
                if (!reply.ok) subscription.unsubscribe()
                this.report()
              })
          } catch (_error) {
            this.pushEvent("subscribe_failed", {})
            this.report()
          }
        },

        async disable() {
          const subscription = await (await this.registration()).pushManager.getSubscription()
          if (subscription) {
            this.pushEvent("turn_off", {endpoint: subscription.endpoint})
            await subscription.unsubscribe()
          }
          this.report()
        },

        async dropSubscription() {
          if (Notification.permission !== "granted") return this.report()
          const subscription = await (await this.registration()).pushManager.getSubscription()
          if (subscription) await subscription.unsubscribe()
          this.report()
        },
      }
    </script>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true
  attr :label, :string, required: true
  slot :inner_block, required: true

  # One switch with what it means under it, matching the token scopes
  # (label in `body`, description in `meta`).
  defp kind(assigns) do
    assigns =
      assign(assigns,
        checked: Phoenix.HTML.Form.normalize_value("checkbox", assigns.field.value)
      )

    ~H"""
    <label for={@field.id} class="flex items-start gap-3 py-1">
      <input type="hidden" name={@field.name} value="false" />
      <input
        type="checkbox"
        id={@field.id}
        name={@field.name}
        value="true"
        checked={@checked}
        class="checkbox checkbox-sm mt-0.5"
      />
      <span>
        <span class="block text-body">{@label}</span>
        <span class="block text-meta font-medium text-ink-muted">
          {render_slot(@inner_block)}
        </span>
      </span>
    </label>
    """
  end

  defp state_text("checking", _current), do: "Checking what this browser can do…"

  defp state_text("insecure", _current),
    do:
      "Notifications need techat to be opened over HTTPS. Ask whoever runs this install to put it on HTTPS."

  defp state_text("ios_install", _current),
    do:
      "On an iPhone or iPad, add techat to your Home Screen first: tap Share, then Add to Home Screen. Then open techat from the Home Screen and come back to this page."

  defp state_text("unsupported", _current),
    do: "This browser cannot show notifications from a website. Try another browser."

  defp state_text("desktop", _current),
    do:
      "The desktop app shows notifications itself while it is open, by the choices below. To get them while it is closed, turn them on in your browser or on your phone."

  defp state_text("denied", _current),
    do:
      "Notifications are blocked for techat in this browser. Allow them in the browser's settings for this site, then reload this page."

  defp state_text("subscribed", nil), do: "Notifications are off on this device."

  defp state_text("subscribed", current),
    do: "Notifications are on for this device (#{current.name})."

  defp state_text(_off, _current), do: "Notifications are off on this device."

  ## Events

  @impl true
  def handle_event("device_state", params, socket) do
    state = FormParams.text(params, "state")
    endpoint = FormParams.text(params, "endpoint")

    {:noreply,
     socket
     |> assign(
       device_state: if(state in @states, do: state, else: "unsupported"),
       endpoint: if(state == "subscribed" and endpoint != "", do: endpoint)
     )
     |> assign_devices()}
  end

  def handle_event("subscribe", params, socket) do
    case Push.subscribe(socket.assigns.current_scope, params, socket.assigns.session_token) do
      {:ok, device} ->
        {:reply, %{ok: true},
         socket
         |> assign(device_error: nil, endpoint: device.endpoint)
         |> assign_devices()}

      {:error, reason} ->
        {:reply, %{ok: false}, assign(socket, device_error: refusal(reason))}
    end
  end

  def handle_event("subscribe_failed", _params, socket) do
    {:noreply,
     assign(socket,
       device_error:
         "This browser would not turn notifications on. Reload the page and try again."
     )}
  end

  def handle_event("turn_off", params, socket) do
    scope = socket.assigns.current_scope

    case Push.device_for_endpoint(scope, FormParams.text(params, "endpoint")) do
      nil -> :ok
      device -> Push.remove_device(scope, device.id)
    end

    {:noreply, socket |> assign(endpoint: nil, device_error: nil) |> assign_devices()}
  end

  def handle_event("send_test", params, socket) do
    with {:ok, id} <- device_id(params, "id"),
         :ok <- Push.send_test(socket.assigns.current_scope, id) do
      {:noreply,
       put_flash(
         socket,
         :info,
         "A test notification is on its way. It should arrive in a few seconds."
       )}
    else
      {:error, reason} -> {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  def handle_event("start_rename", params, socket) do
    with {:ok, id} <- device_id(params, "id") do
      Push.get_device(socket.assigns.current_scope, id)
    end
    |> case do
      {:ok, device} ->
        form = to_form(Push.change_device_name(device), as: :device)
        {:noreply, assign(socket, renaming: device.id, rename_form: form)}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  def handle_event("cancel_rename", _params, socket),
    do: {:noreply, assign(socket, renaming: nil, rename_form: nil)}

  def handle_event("rename_device", params, socket) do
    scope = socket.assigns.current_scope

    with {:ok, id} <- device_id(params, "device_id") do
      Push.rename_device(scope, id, FormParams.fields(params, "device"))
    end
    |> case do
      {:ok, _device} ->
        {:noreply, socket |> assign(renaming: nil, rename_form: nil) |> assign_devices()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, rename_form: to_form(changeset, as: :device))}

      {:error, _} ->
        {:noreply, socket |> assign(renaming: nil, rename_form: nil) |> assign_devices()}
    end
  end

  def handle_event("remove_device", params, socket) do
    %{current_scope: scope, current: current} = socket.assigns

    with {:ok, id} <- device_id(params, "id"),
         :ok <- Push.remove_device(scope, id) do
      {:ok, id}
    end
    |> case do
      {:ok, id} ->
        socket =
          if current && current.id == id,
            do: socket |> assign(endpoint: nil) |> push_event("push:unsubscribe", %{}),
            else: socket

        {:noreply,
         socket
         |> put_flash(:info, "The device is removed. It no longer gets notifications.")
         |> assign_devices()}

      {:error, :not_found} ->
        {:noreply, assign_devices(socket)}
    end
  end

  def handle_event("save_settings", params, socket) do
    scope = socket.assigns.current_scope

    case Push.update_settings(scope, FormParams.fields(params, "settings")) do
      {:ok, settings} ->
        {:noreply,
         socket |> assign_settings(settings) |> put_flash(:info, "Your choices are saved.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, settings_form: to_form(changeset, as: :settings))}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # A device id from an event: digits only, 1 to 2^63 - 1
  # (`Techat.Accounts.parse_id/1`); anything else is not one of yours.
  defp device_id(params, key) do
    case Techat.Accounts.parse_id(FormParams.text(params, key)) do
      {:ok, id} -> {:ok, id}
      _ -> {:error, :not_found}
    end
  end

  defp refusal(:too_many),
    do:
      "You have #{Push.max_devices()} devices with notifications on. Remove one under Your devices, then try again."

  defp refusal(:stale_key),
    do:
      "techat's notification keys changed after this page was loaded. Reload the page and turn notifications on again."

  defp refusal(:paused),
    do: "Notifications are paused on this install. An owner resumes them on Connections."

  defp refusal(:endpoint_taken),
    do:
      "Another person's device already uses this browser's notifications. Ask them to turn notifications off here, then try again."

  defp refusal(:too_fast), do: "You are doing that too often. Wait a minute and try again."
  defp refusal(:not_found), do: "That device is not one of yours."

  defp refusal(_reason),
    do:
      "This browser's push service is not one techat can reach, so notifications cannot be turned on here."
end
