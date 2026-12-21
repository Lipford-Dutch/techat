defmodule TechatWeb.MessageGroupComponents do
  @moduledoc """
  The message group from `docs/DESIGN.md` section 6, one stream item at a
  time: a day separator when the date changes, then for the first message of
  a group the avatar, `author` name and `meta` time, and for the rest the
  time on hover in the avatar's gutter. The message itself goes in the inner
  block. Flat, no bubbles; hover gives a soft `surface-200` wash. A message that
  mentions the viewer sits on `mention-tint`, and the first unread one has
  the "New" line above it. An agent's message is the same group with the
  agent ring on the avatar, the agent badge after the name and its work
  label, if any; a later message from the same agent with another work
  label starts a new group, so the label always shows.

  With `keys` (a room's list and a thread's), the item is an article in a
  feed that moves by keyboard (`assets/js/message_keys.js`): out of the Tab
  order until it is the list's one stop, and focus on it, or on a control
  in it, shows the wash, the time and the actions as a hover does.
  """
  use Phoenix.Component

  import TechatWeb.CoreComponents, only: [icon: 1]
  import TechatWeb.MemberComponents, only: [avatar: 1, member_name: 1, work_label: 1]
  alias TechatWeb.Times

  attr :id, :string, required: true
  attr :entry, :map, required: true, doc: "from TechatWeb.MessageEntries"
  attr :zone, :string, required: true
  attr :clock, :atom, default: :h24

  attr :show_date, :boolean,
    default: false,
    doc: "include the date when there is no day separator"

  attr :viewer_id, :integer, default: nil, doc: "the acting member, for the mention tint"
  attr :now, :any, default: nil, doc: "the clock, for tests"

  attr :keys, :boolean,
    default: false,
    doc: "an article in a list moved through by keyboard (a room's, a thread's)"

  slot :inner_block, required: true

  def message_group(assigns) do
    message = assigns.entry.message
    now = assigns.now || DateTime.utc_now()

    label =
      if assigns.show_date,
        do: Times.short(message.inserted_at, assigns.zone, assigns.clock, now),
        else: Times.time(message.inserted_at, assigns.zone, assigns.clock)

    assigns =
      assign(assigns,
        message: message,
        now: now,
        time_label: label,
        full: Times.full(message.inserted_at, assigns.zone, assigns.clock),
        iso: Times.iso(message.inserted_at)
      )

    ~H"""
    <li
      id={@id}
      data-message-id={@message.id}
      data-own={@keys && to_string(not is_nil(@viewer_id) and @message.author_id == @viewer_id)}
      data-removed={@keys && Techat.Chat.Message.deleted?(@message)}
      role={@keys && "article"}
      tabindex={@keys && "-1"}
      phx-mounted={@keys && Phoenix.LiveView.JS.ignore_attributes(["tabindex"])}
      class={["group/item rounded-md", @entry.head? && "pt-3"]}
    >
      <div
        :if={@entry.day}
        role="separator"
        aria-label={Times.day_full(@entry.day)}
        class="flex items-center gap-3 py-2 text-meta font-medium text-ink-muted"
      >
        <span class="h-px flex-1 bg-line" aria-hidden="true"></span>
        <span aria-hidden="true">{Times.day(@entry.day, @zone, @now)}</span>
        <span class="h-px flex-1 bg-line" aria-hidden="true"></span>
      </div>
      <div
        :if={@entry[:new?]}
        id="new-line"
        role="separator"
        aria-label="New messages"
        class="flex items-center gap-3 py-2 text-meta font-medium text-primary"
      >
        <span class="h-px flex-1 bg-primary" aria-hidden="true"></span>
        <span aria-hidden="true">New</span>
      </div>
      <%!-- tabindex="-1": a tap on a device without hover focuses the
           message, which shows its actions (message_components.ex). With
           `keys` the item itself takes that focus. --%>
      <div
        tabindex={!@keys && "-1"}
        class={[
          "group/message relative flex gap-3 rounded-md px-3 py-1",
          if(Techat.Chat.Mentions.mentions?(@message, @viewer_id),
            do: "message-group--mention",
            else:
              "hover:bg-base-200/70 group-focus-visible/item:bg-base-200/70 group-has-[:focus-visible]/item:bg-base-200/70 transition-colors duration-150"
          )
        ]}
      >
        <div class="flex w-9 shrink-0 justify-end">
          <.avatar :if={@entry.head?} member={@message.author} size="message" decorative />
          <time
            :if={not @entry.head?}
            datetime={@iso}
            title={@full}
            class="invisible block whitespace-nowrap pt-1 text-meta font-medium text-ink-muted group-hover/message:visible group-focus-visible/item:visible group-has-[:focus-visible]/item:visible"
          >
            {Times.time(@message.inserted_at, @zone, @clock)}
          </time>
        </div>
        <div class="min-w-0 flex-1">
          <div class="message-measure">
            <div :if={@entry.head?} class="flex flex-wrap items-baseline gap-x-2">
              <.member_name member={@message.author} class="text-author font-semibold" />
              <.work_label :if={@message.work_label} label={@message.work_label} />
              <time datetime={@iso} title={@full} class="text-meta font-medium text-ink-muted">
                {@time_label}
              </time>
              <span
                :if={not is_nil(@message.pinned_at)}
                class="pinned-label inline-flex items-center gap-1 text-meta font-medium text-ink-muted"
              >
                <.icon name="hero-bookmark-micro" class="size-3.5 shrink-0" />
                <span>Pinned</span>
              </span>
            </div>
            <div
              :if={not @entry.head? and not is_nil(@message.pinned_at)}
              class="mb-0.5 flex items-center"
            >
              <span class="pinned-label inline-flex items-center gap-1 text-meta font-medium text-ink-muted">
                <.icon name="hero-bookmark-micro" class="size-3.5 shrink-0" />
                <span>Pinned</span>
              </span>
            </div>
            {render_slot(@inner_block)}
          </div>
        </div>
      </div>
    </li>
    """
  end
end
