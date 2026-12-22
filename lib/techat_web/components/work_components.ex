defmodule TechatWeb.WorkComponents do
  @moduledoc """
  Work requests on screen (`docs/DESIGN.md` section 6, `.work-status` in
  the component reference): the status line under a message, one per
  request, in `meta` at 600 weight with an icon and always the word:
  queued and started in `waiting`, finished in `success`, failed in
  `danger`, cancelled in `ink-muted`. A failed or cancelled request shows
  its reason; a queued one that no connector of the owner's has asked for
  lately says it is waiting for that connector. Whoever asked and the
  agent's owner get Cancel while it is queued or started. Also the
  composer's "Ask to start" button and the message action that opens the
  agent chooser.
  """
  use Phoenix.Component

  import TechatWeb.CoreComponents, only: [icon: 1]
  import TechatWeb.MemberComponents, only: [label: 1]

  alias Techat.Work.{Request, Timeouts}
  alias TechatWeb.Times

  attr :message, :map, required: true
  attr :viewer_id, :integer, required: true
  attr :zone, :string, required: true
  attr :clock, :atom, default: :h24
  attr :dom, :string, default: "", doc: ~s(an id prefix: "" in the room, "thread-" in the panel)

  @doc "The status lines of a message's work requests; nothing when it has none."
  def work_status(assigns) do
    assigns = assign(assigns, requests: requests(assigns.message))

    ~H"""
    <ul :if={@requests != []} class="mt-1 space-y-0.5" aria-label="Work requests">
      <li
        :for={r <- @requests}
        id={"#{@dom}work-request-#{r.id}"}
        data-status={r.status}
        class="flex flex-wrap items-center gap-x-1 gap-y-0.5"
      >
        <.state r={r} zone={@zone} clock={@clock} />
        <span class="text-meta font-medium text-ink-muted">· work request for</span>
        <TechatWeb.MemberComponents.agent_badge member={r.agent} />
        <button
          :if={Request.open?(r) and can_cancel?(r, @viewer_id)}
          type="button"
          class="btn btn-ghost btn-xs"
          phx-click="cancel_work"
          phx-value-id={r.id}
          data-confirm="Cancel this work request? A session already running is stopped."
        >
          Cancel<span class="sr-only"> the work request for {label(r.agent)}</span>
        </button>
      </li>
    </ul>
    """
  end

  attr :r, :map, required: true
  attr :zone, :string, required: true
  attr :clock, :atom, default: :h24

  @doc """
  The state itself (`.work-status` and `.work-status--<status>` in the
  component reference): the icon and the word, with the reason or what it
  waits for, in the state's color. Never color alone.
  """
  def state(assigns) do
    ~H"""
    <span class={[
      "work-status work-status--#{@r.status} inline-flex items-center gap-1 text-meta font-semibold",
      color(@r.status)
    ]}>
      <.icon name={icon_name(@r.status)} class="size-3.5 shrink-0" />
      <span class="sr-only">Work request:</span>
      {state_text(@r, DateTime.utc_now(:second), @zone, @clock)}
    </span>
    """
  end

  defp requests(%{work_requests: requests}) when is_list(requests), do: requests
  defp requests(_message), do: []

  @doc "The state word with its reason or what it waits for, in the viewer's time zone."
  def state_text(request, now, zone, clock \\ :h24)

  def state_text(%Request{status: "queued", connector_quiet?: true} = r, now, _zone, _clock) do
    age = queued_age(r.inserted_at, now)
    "queued#{age}, waiting for #{owner_name(r)}'s connector"
  end

  def state_text(%Request{status: "queued"} = r, now, _zone, _clock) do
    "queued#{queued_age(r.inserted_at, now)}"
  end

  def state_text(%Request{status: status, reason: reason}, _now, _zone, _clock)
      when status in ["failed", "cancelled"] and is_binary(reason),
      do: "#{status}: #{reason}"

  def state_text(%Request{status: "started"} = r, now, zone, clock) do
    on = if r.machine, do: " on #{r.machine}", else: ""

    cond do
      not is_nil(r.progress_at) and
          (not is_nil(r.silent_warned_at) or
             DateTime.diff(now, r.progress_at) >= Timeouts.silent_warning_seconds(r)) ->
        "started#{on}; no word since #{Times.short(r.progress_at, zone, clock, now)}"

      r.progress ->
        "started#{on}: #{r.progress}"

      true ->
        "started#{on}"
    end
  end

  def state_text(%Request{status: status}, _now, _zone, _clock), do: status

  defp queued_age(nil, _now), do: ""

  defp queued_age(%DateTime{} = inserted_at, %DateTime{} = now) do
    seconds = max(DateTime.diff(now, inserted_at), 0)

    cond do
      seconds < 60 ->
        ""

      seconds < 3600 ->
        m = div(seconds, 60)
        " #{m} #{if m == 1, do: "minute", else: "minutes"}"

      seconds < 86_400 ->
        h = div(seconds, 3600)
        " #{h} #{if h == 1, do: "hour", else: "hours"}"

      true ->
        d = div(seconds, 86_400)
        " #{d} #{if d == 1, do: "day", else: "days"}"
    end
  end

  defp owner_name(%Request{agent: %{owner: %{name: name}}}), do: name
  defp owner_name(_request), do: "its owner"

  defp can_cancel?(%Request{requester_id: id}, id), do: true
  defp can_cancel?(%Request{agent: %{owner_id: id}}, id), do: true
  defp can_cancel?(_request, _viewer_id), do: false

  @doc "The text color class for a status."
  def color(status) when status in ["queued", "started"], do: "text-warning"
  def color("finished"), do: "text-success"
  def color("failed"), do: "text-error"
  def color(_status), do: "text-ink-muted"

  @doc "The icon for a status."
  def icon_name("queued"), do: "hero-clock"
  def icon_name("started"), do: "hero-play-circle"
  def icon_name("finished"), do: "hero-check-circle"
  def icon_name("failed"), do: "hero-x-circle"
  def icon_name(_cancelled), do: "hero-minus-circle"

  attr :message, :map, required: true

  @doc "The message action that opens the chooser of agents to ask to start."
  def start_action(assigns) do
    ~H"""
    <button
      type="button"
      class="btn btn-ghost btn-xs btn-square"
      phx-click="choose_agent"
      phx-value-id={@message.id}
      aria-label="Ask an agent to start work on this message"
      title="Ask to start"
    >
      <.icon name="hero-play" class="size-4" />
    </button>
    """
  end

  attr :message, :map, required: true, doc: "the message the request will be about"
  attr :agents, :list, required: true, doc: "the agents the viewer may ask"
  attr :error, :string, default: nil

  @doc """
  The chooser above the composer: which agent to ask to start work on a
  message, "Ask to start" and "Cancel". Escape closes it.
  """
  def agent_chooser(assigns) do
    ~H"""
    <form
      id="agent-chooser"
      phx-submit="ask_to_start"
      phx-window-keydown="close_chooser"
      phx-key="Escape"
      class="mx-4 mb-2 space-y-2 rounded-md border border-line bg-base-200 p-3"
      aria-labelledby="agent-chooser-title"
    >
      <input type="hidden" name="message_id" value={@message.id} />
      <p id="agent-chooser-title" class="text-meta font-semibold">
        Ask an agent to start work on this message
      </p>
      <p class="line-clamp-2 text-meta font-medium text-ink-muted">
        {preview(@message)}
      </p>
      <fieldset class="space-y-1">
        <legend class="text-meta font-medium">Agent</legend>
        <label
          :for={{agent, i} <- Enum.with_index(@agents)}
          id={"agent-chooser-#{agent.id}"}
          class="flex min-h-8 cursor-pointer items-center gap-2"
        >
          <input
            type="radio"
            name="agent_id"
            value={agent.id}
            checked={i == 0}
            class="radio radio-sm"
            phx-mounted={i == 0 && Phoenix.LiveView.JS.focus()}
          />
          <TechatWeb.MemberComponents.agent_badge member={agent} />
        </label>
      </fieldset>
      <div class="flex flex-wrap items-end gap-2">
        <button type="submit" class="btn btn-primary btn-sm">Ask to start</button>
        <button type="button" class="btn btn-ghost btn-sm" phx-click="close_chooser">Cancel</button>
      </div>
      <p :if={@error} id="agent-chooser-error" class="text-meta font-medium text-error" role="alert">
        {@error}
      </p>
    </form>
    """
  end

  defp preview(message) do
    (message.body || "")
    |> String.split("\n")
    |> Enum.map(&String.trim/1)
    |> Enum.find("", &(&1 != ""))
    |> String.slice(0, 120)
  end

  @doc "Why asking an agent to start was refused, in words for the asker."
  def refusal({:not_allowed, agent}) do
    owner = owner_name(%Request{agent: agent})
    "Only #{owner} can start #{label(agent)}. Ask #{owner} to allow you."
  end

  def refusal(:one_agent),
    do: "Mention exactly one agent in the room to ask it to start. The message was not sent."

  def refusal(:agent_not_in_room), do: "That agent is not in this room. Its owner can add it."
  def refusal(:already_asked), do: "That agent already has a request for this message."
  def refusal(:archived), do: "This room is archived, so it is read-only."
  def refusal(:not_joined), do: "Join this room to ask an agent to start."

  def refusal(:too_fast),
    do: "You are asking agents to start too fast. Wait a minute and try again."

  def refusal(_reason), do: "That agent cannot be asked to start here. Reload the page."
end
