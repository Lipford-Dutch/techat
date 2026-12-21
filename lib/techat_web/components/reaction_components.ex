defmodule TechatWeb.ReactionComponents do
  @moduledoc """
  Reactions on screen (`docs/DESIGN.md` section 6, "Reactions"): the pills
  under a message, one per reaction used, and the "Add a reaction" action
  that opens the palette of six. Both send `react` (`thread_react` in the
  thread panel) with the message id and the key; `Techat.Chat` checks access.
  Every pill and every choice has its word for screen readers and as a
  tooltip; who reacted is in the tooltip too. Never color alone: your own
  reaction is also `aria-pressed`.
  """
  use Phoenix.Component

  import TechatWeb.CoreComponents, only: [icon: 1]
  import TechatWeb.MemberComponents, only: [label: 1]

  # Heroicon class for each palette key (`Techat.Chat.Reactions.keys/0`).
  # Kept in the web layer where Tailwind scans `@source "../../lib/techat_web"`.
  @icons %{
    "check" => "hero-check-micro",
    "thumbs_up" => "hero-hand-thumb-up-micro",
    "eyes" => "hero-eye-micro",
    "heart" => "hero-heart-micro",
    "celebrate" => "hero-sparkles-micro",
    "question" => "hero-question-mark-circle-micro"
  }

  @doc "The Heroicon class name for a reaction key."
  def icon_name(key), do: Map.fetch!(@icons, key)

  @doc "The map of reaction keys to Heroicon class names."
  def icons, do: @icons

  attr :message, :map, required: true
  attr :viewer_id, :integer, required: true
  attr :can_react, :boolean, default: false, doc: "whether the viewer may post in the room"
  attr :scope, :string, default: nil, doc: ~s(nil for the room, "thread" in the thread panel)

  @doc "The pills under a message; nothing when it has none or is removed."
  def reactions(assigns) do
    assigns =
      assign(assigns,
        items: items(assigns.message, assigns.viewer_id),
        ev: event_prefix(assigns.scope),
        dom: dom_prefix(assigns.scope)
      )

    ~H"""
    <ul
      :if={@items != []}
      id={"#{@dom}reactions-#{@message.id}"}
      class="mt-1 flex flex-wrap gap-1"
      aria-label="Reactions"
    >
      <li :for={r <- @items}>
        <button
          :if={@can_react}
          type="button"
          id={"#{@dom}reaction-#{@message.id}-#{r.key}"}
          class={["reaction", r.mine? && "reaction--mine"]}
          phx-click={@ev <> "react"}
          phx-value-id={@message.id}
          phx-value-key={r.key}
          aria-pressed={to_string(r.mine?)}
          aria-label={"#{r.label}, #{r.count}: #{r.names}"}
          title={"#{r.label}: #{r.names}"}
        >
          <.icon name={icon_name(r.key)} class="size-3.5 shrink-0" />
          <span aria-hidden="true">{r.count}</span>
        </button>
        <span
          :if={!@can_react}
          id={"#{@dom}reaction-#{@message.id}-#{r.key}"}
          class={["reaction", r.mine? && "reaction--mine"]}
          title={"#{r.label}: #{r.names}"}
        >
          <.icon name={icon_name(r.key)} class="size-3.5 shrink-0" />
          <span aria-hidden="true">{r.count}</span>
          <span class="sr-only">{r.label}, {r.count}: {r.names}</span>
        </span>
      </li>
    </ul>
    """
  end

  attr :message, :map, required: true
  attr :viewer_id, :integer, required: true
  attr :scope, :string, default: nil

  @doc """
  The "Add a reaction" action among a message's hover actions: a popover
  with the six, each a button with its word. Escape or a click elsewhere
  closes it (the `Popover` hook); choosing one redraws the message, which
  closes it too.
  """
  def react_action(assigns) do
    mine =
      for %{reaction: key, member_id: id} <- reactions_of(assigns.message),
          id == assigns.viewer_id,
          into: MapSet.new(),
          do: key

    assigns =
      assign(assigns,
        mine: mine,
        palette: Techat.Chat.reaction_palette(),
        ev: event_prefix(assigns.scope),
        dom: dom_prefix(assigns.scope)
      )

    ~H"""
    <details id={"#{@dom}react-#{@message.id}"} class="relative" phx-hook="Popover">
      <summary
        class="btn btn-ghost btn-xs btn-square list-none [&::-webkit-details-marker]:hidden"
        aria-label="Add a reaction"
        title="Add a reaction"
      >
        <.icon name="hero-face-smile" class="size-4" />
      </summary>
      <div
        role="group"
        aria-label="Reactions"
        class="absolute top-full right-0 z-20 mt-1 flex gap-0.5 rounded-md border border-line bg-base-100 p-1 shadow-md"
      >
        <button
          :for={r <- @palette}
          type="button"
          id={"#{@dom}react-#{@message.id}-#{r.key}"}
          class={[
            "btn btn-ghost btn-xs btn-square",
            MapSet.member?(@mine, r.key) && "bg-mention-tint text-primary"
          ]}
          phx-click={@ev <> "react"}
          phx-value-id={@message.id}
          phx-value-key={r.key}
          aria-pressed={to_string(MapSet.member?(@mine, r.key))}
          aria-label={r.label}
          title={r.label}
        >
          <.icon name={icon_name(r.key)} class="size-4" />
        </button>
      </div>
    </details>
    """
  end

  @doc "What to say when a reaction is refused."
  def refusal(:too_fast), do: "You are reacting too fast. Wait a few seconds and try again."
  def refusal(:archived), do: "This room is archived, so it is read-only."
  def refusal(:not_joined), do: "Join this room to react in it."
  def refusal(_), do: "That message is not there any more."

  defp items(message, viewer_id) do
    if Techat.Chat.Message.deleted?(message) do
      []
    else
      for item <- Techat.Chat.reaction_summary(message, viewer_id) do
        Map.put(item, :names, names(item.members, viewer_id))
      end
    end
  end

  # "You, Ana and Claude · Sam".
  defp names(members, viewer_id) do
    {mine, others} = Enum.split_with(members, &(&1 && &1.id == viewer_id))
    words = if(mine != [], do: ["You"], else: []) ++ Enum.map(others, &name/1)

    case words do
      [one] -> one
      many -> Enum.join(Enum.drop(many, -1), ", ") <> " and " <> List.last(many)
    end
  end

  defp name(nil), do: "someone"
  defp name(member), do: label(member)

  defp reactions_of(%{reactions: reactions}) when is_list(reactions), do: reactions
  defp reactions_of(_message), do: []

  defp event_prefix("thread"), do: "thread_"
  defp event_prefix(_), do: ""

  defp dom_prefix("thread"), do: "thread-"
  defp dom_prefix(_), do: ""
end
