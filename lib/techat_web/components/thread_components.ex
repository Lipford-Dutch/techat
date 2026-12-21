defmodule TechatWeb.ThreadComponents do
  @moduledoc """
  Threads on screen (`docs/DESIGN.md` section 6): the "Reply in thread"
  action and the line under a parent in the room, the "replied to a thread"
  mark on a reply also sent to the room, and the thread panel with its own
  composer. `TechatWeb.ThreadPanel` keeps the panel's state and events.
  """
  use Phoenix.Component
  use TechatWeb, :verified_routes

  import TechatWeb.CoreComponents, only: [icon: 1]
  import TechatWeb.MemberComponents, only: [avatar: 1, member_name: 1]
  import TechatWeb.MessageComponents, only: [message: 1]
  import TechatWeb.MessageGroupComponents, only: [message_group: 1]

  alias Phoenix.LiveView.JS
  alias TechatWeb.Times

  @doc "The path of a message's thread: its own, or its parent's for a reply."
  def thread_path(room, message),
    do: ~p"/rooms/#{room.slug}/threads/#{message.parent_id || message.id}"

  @doc "\"Reply in thread\", for a message's actions."
  attr :room, :map, required: true
  attr :message, :map, required: true

  def reply_action(assigns) do
    ~H"""
    <.link
      id={"reply-in-thread-#{@message.id}"}
      patch={thread_path(@room, @message)}
      data-key-reply
      class="btn btn-ghost btn-xs btn-square"
      aria-label="Reply in thread"
      title="Reply in thread"
    >
      <.icon name="hero-chat-bubble-left-right" class="size-4" />
    </.link>
    """
  end

  @doc """
  Under a message in the room: for a parent, its reply count, latest replier
  and the time of the last reply, which opens the thread; for a reply also
  sent to the room, "replied to a thread" linking to it.
  """
  attr :room, :map, required: true
  attr :message, :map, required: true
  attr :zone, :string, required: true
  attr :clock, :atom, default: :h24

  def thread_footer(assigns) do
    ~H"""
    <.link
      :if={@message.parent_id}
      id={"thread-mark-#{@message.id}"}
      patch={thread_path(@room, @message)}
      class="inline-block text-meta font-medium text-ink-muted underline-offset-2 hover:underline pointer-coarse:py-1"
    >
      replied to a thread
    </.link>
    <.link
      :if={is_nil(@message.parent_id) and @message.reply_count > 0}
      id={"thread-link-#{@message.id}"}
      patch={thread_path(@room, @message)}
      class="mt-1 inline-flex max-w-full flex-wrap items-center gap-2 text-code font-semibold text-primary underline-offset-2 hover:underline"
    >
      <.avatar
        :if={match?(%{name: _}, @message.last_replier)}
        member={@message.last_replier}
        size="small"
        decorative
      />
      <span>{replies(@message.reply_count)}</span>
      <.member_name
        :if={match?(%{name: _}, @message.last_replier)}
        member={@message.last_replier}
        class="font-medium text-ink-muted"
      />
      <time
        :if={@message.last_reply_at}
        datetime={Times.iso(@message.last_reply_at)}
        title={Times.full(@message.last_reply_at, @zone, @clock)}
        class="font-medium text-ink-muted"
      >
        {Times.short(@message.last_reply_at, @zone, @clock)}
      </time>
    </.link>
    """
  end

  @doc "\"1 reply\", \"2 replies\"."
  def replies(1), do: "1 reply"
  def replies(n), do: "#{n} replies"

  @doc """
  The thread panel on `surface-100`: beside the room on a wide screen (420px
  with a left `line` border), over it on a phone (`radius-lg`). The parent,
  then the replies oldest first, then its composer. Escape or the close button
  closes it; focus moves to its title when a thread opens.
  """
  attr :thread, :map, required: true, doc: "from TechatWeb.ThreadPanel"
  attr :replies, :any, required: true, doc: "the replies stream"
  attr :room, :map, required: true

  attr :label, :string,
    required: true,
    doc: "the room's name, or a direct message's other members"

  attr :zone, :string, required: true
  attr :clock, :atom, default: :h24
  attr :viewer_id, :integer, required: true
  attr :can_post, :boolean, required: true
  attr :can_pin, :boolean, default: false
  attr :members, :list, default: [], doc: "who `@` offers in the reply box (M3)"
  attr :search, :boolean, default: false, doc: "ask the server who `@` offers, for a big room"
  attr :upload, :any, default: nil, doc: "the composer's files, `@uploads.reply_files`"

  attr :startable, :list,
    default: [],
    doc: "the agents the viewer may ask to start (M8): the reply action and composer button"

  attr :chooser, :map, default: nil, doc: "the open agent chooser for a reply (M8), or nil"

  def thread_panel(assigns) do
    ~H"""
    <aside
      id="thread-panel"
      aria-labelledby={"thread-title-#{@thread.parent.id}"}
      phx-hook=".ThreadEscape"
      class="fixed inset-x-2 top-16 bottom-2 z-20 flex flex-col overflow-hidden rounded-lg border border-line bg-base-100 shadow-lg lg:static lg:z-auto lg:w-[420px] lg:shrink-0 lg:rounded-none lg:border-0 lg:border-l lg:border-line lg:shadow-none"
    >
      <header class="flex min-h-14 items-center gap-2 border-b border-line px-4">
        <h2
          id={"thread-title-#{@thread.parent.id}"}
          tabindex="-1"
          phx-mounted={JS.focus()}
          class="min-w-0 flex-1 truncate text-title font-semibold"
        >
          {if @room.kind == "direct", do: "Thread with", else: "Thread in"} {@label}
        </h2>
        <button
          :if={@thread.following?}
          id="thread-unfollow"
          type="button"
          class="btn btn-ghost btn-xs"
          phx-click="thread_unfollow"
        >
          Stop following
        </button>
        <button
          :if={!@thread.following?}
          id="thread-follow"
          type="button"
          class="btn btn-ghost btn-xs"
          phx-click="thread_follow"
        >
          Follow
        </button>
        <button
          id="thread-close"
          type="button"
          class="btn btn-ghost btn-sm btn-square"
          phx-click="close_thread"
          aria-label="Close the thread"
        >
          <.icon name="hero-x-mark" class="size-5" />
        </button>
      </header>

      <div
        id="thread-scroller"
        class="min-h-0 flex-1 overflow-y-auto px-2 py-2"
        phx-hook=".ThreadScroller"
        data-message-keys="thread"
        data-composer={@can_post && "thread-composer-body"}
        data-thread={@thread.parent.id}
        data-at={@thread.focus}
      >
        <ol id="thread-parent" role="feed" aria-label="Thread parent">
          <.message_group
            id={"thread-parent-#{@thread.parent.id}"}
            entry={%{message: @thread.parent, day: nil, head?: true}}
            zone={@zone}
            clock={@clock}
            viewer_id={@viewer_id}
            show_date
            keys
          >
            <.message
              message={@thread.parent}
              viewer_id={@viewer_id}
              scope="thread"
              permalink={~p"/rooms/#{@room.slug}?#{[at: @thread.parent.id]}"}
            >
              <:action :let={message}>
                <TechatWeb.ReactionComponents.react_action
                  :if={@can_post}
                  message={message}
                  viewer_id={@viewer_id}
                  scope="thread"
                />
                <button
                  :if={@can_pin and is_nil(message.parent_id)}
                  id={"thread-pin-#{message.id}"}
                  type="button"
                  class={[
                    "btn btn-ghost btn-xs btn-square",
                    message.pinned_at && "text-primary"
                  ]}
                  phx-click={if message.pinned_at, do: "unpin", else: "pin"}
                  phx-value-id={message.id}
                  data-key-pin
                  aria-label={if message.pinned_at, do: "Unpin", else: "Pin"}
                  title={if message.pinned_at, do: "Unpin", else: "Pin"}
                >
                  <.icon
                    name={if message.pinned_at, do: "hero-bookmark-solid", else: "hero-bookmark"}
                    class="size-4"
                  />
                </button>
                <TechatWeb.WorkComponents.start_action :if={@startable != []} message={message} />
              </:action>
              <:footer :let={message}>
                <TechatWeb.UploadComponents.attachments message={message} prefix="thread" />
                <TechatWeb.ReactionComponents.reactions
                  message={message}
                  viewer_id={@viewer_id}
                  can_react={@can_post}
                  scope="thread"
                />
                <TechatWeb.WorkComponents.work_status
                  message={message}
                  viewer_id={@viewer_id}
                  zone={@zone}
                  clock={@clock}
                  dom="thread-"
                />
              </:footer>
            </.message>
          </.message_group>
        </ol>
        <div
          role="separator"
          class="mx-2 my-1 flex items-center gap-3 text-meta font-medium text-ink-muted"
        >
          <span id="thread-count">{replies(@thread.parent.reply_count)}</span>
          <span class="h-px flex-1 bg-line" aria-hidden="true"></span>
        </div>
        <p :if={@thread.more?} class="py-1 text-center">
          <button
            type="button"
            class="btn btn-ghost btn-xs"
            phx-click="thread_load_older"
            data-loads-older
          >
            Load older replies
          </button>
        </p>
        <div
          id="thread-log"
          phx-hook="LiveLog"
          role="log"
          aria-live="off"
          aria-relevant="additions"
          aria-label="Replies"
        >
          <ol id="thread-replies" role="feed" aria-label="Replies" phx-update="stream">
            <.message_group
              :for={{dom_id, entry} <- @replies}
              id={dom_id}
              entry={entry}
              zone={@zone}
              clock={@clock}
              viewer_id={@viewer_id}
              show_date
              keys
            >
              <.message
                message={entry.message}
                viewer_id={@viewer_id}
                can_post={@can_post}
                editing={entry.editing?}
                edit_form={entry.edit_form}
                scope="thread"
                permalink={
                  ~p"/rooms/#{@room.slug}/threads/#{@thread.parent.id}?#{[at: entry.message.id]}"
                }
              >
                <:action :let={message}>
                  <TechatWeb.ReactionComponents.react_action
                    :if={@can_post}
                    message={message}
                    viewer_id={@viewer_id}
                    scope="thread"
                  />
                  <TechatWeb.WorkComponents.start_action :if={@startable != []} message={message} />
                </:action>
                <:footer :let={message}>
                  <TechatWeb.UploadComponents.attachments message={message} prefix="thread" />
                  <TechatWeb.ReactionComponents.reactions
                    message={message}
                    viewer_id={@viewer_id}
                    can_react={@can_post}
                    scope="thread"
                  />
                  <TechatWeb.WorkComponents.work_status
                    message={message}
                    viewer_id={@viewer_id}
                    zone={@zone}
                    dom="thread-"
                  />
                </:footer>
              </.message>
            </.message_group>
          </ol>
        </div>
        <p
          :if={!@thread.latest?}
          id="thread-not-latest"
          class="flex flex-wrap items-center gap-2 px-3 py-3 text-meta font-medium text-ink-muted"
        >
          These are older replies.
          <button type="button" class="btn btn-ghost btn-xs" phx-click="thread_load_newer">
            Load newer replies
          </button>
          <.link
            patch={~p"/rooms/#{@room.slug}/threads/#{@thread.parent.id}"}
            class="btn btn-ghost btn-xs"
          >
            Go to the latest
          </.link>
        </p>
      </div>

      <TechatWeb.WorkComponents.agent_chooser
        :if={@can_post and @chooser}
        message={@chooser.message}
        agents={@startable}
        error={@chooser.error}
      />
      <p
        id="thread-typing"
        class="min-h-4 px-4 pb-1 text-meta font-medium text-ink-muted"
        aria-live="polite"
      >
        {TechatWeb.RoomLive.typing_text(@thread.typing)}
      </p>
      <.thread_composer
        :if={@can_post}
        startable={Enum.map(@startable, & &1.id)}
        form={@thread.form}
        error={@thread.error}
        members={@members}
        search={@search}
        upload={@upload}
        draft={"#{@viewer_id}:thread:#{@thread.parent.id}"}
      />
      <TechatWeb.UploadComponents.attach_form
        :if={@can_post and @upload}
        upload={@upload}
        id="thread-attach-form"
        event="thread_validate_upload"
      />
      <p
        :if={!@can_post}
        id="thread-composer-closed"
        class="border-t border-line px-4 py-4 text-body text-ink-muted"
      >
        {if @room.archived_at,
          do: "This room is archived, so it is read-only.",
          else: "Join this room to reply in its threads."}
      </p>
    </aside>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".ThreadEscape">
      // Escape closes the panel wherever focus is, unless something sits
      // above it: an open dialog or popover (which keeps the key to itself,
      // app.js), or the sidebar drawer on a phone.
      // An edit box's own Escape (cancel the edit) stops before it gets here.
      // Closing never touches what is typed in a composer.
      export default {
        mounted() {
          this.onKey = e => {
            if (e.key !== "Escape" || e.defaultPrevented) return
            if (document.querySelector("dialog[open]")) return
            const drawer = document.getElementById("sidebar-backdrop")
            if (drawer && !drawer.classList.contains("hidden")) return
            this.pushEvent("close_thread", {}).catch(() => {}) // the connection is down
          }
          window.addEventListener("keydown", this.onKey)
        },
        destroyed() { window.removeEventListener("keydown", this.onKey) }
      }
    </script>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".ThreadScroller">
      // Opens at the newest reply (or the one a search result named, marked
      // for a moment) and follows new ones while you are at the bottom; older
      // replies loaded above keep your place. Another thread, or another
      // reply named, in the same panel opens the same way.
      export default {
        mounted() { this.open() },
        open() {
          this.shown = `${this.el.dataset.thread}:${this.el.dataset.at || ""}`
          const target = this.el.dataset.at && document.getElementById(`thread-reply-${this.el.dataset.at}`)
          if (target) {
            target.scrollIntoView({block: "center"})
            target.classList.add("search-hit")
            setTimeout(() => target.classList.remove("search-hit"), 3000)
          } else {
            this.el.scrollTop = this.el.scrollHeight
          }
        },
        // Away from the bottom, the reply at the top of the view stays put
        // whatever is added above or below it (its bottom edge is the anchor,
        // as in the room's list).
        beforeUpdate() {
          this.atBottom = this.el.scrollHeight - this.el.scrollTop - this.el.clientHeight < 80
          const top = this.el.getBoundingClientRect().top
          const first = Array.from(this.el.querySelectorAll("#thread-parent > li, #thread-replies > li"))
            .find(li => li.getBoundingClientRect().bottom > top)
          this.anchor = first && {id: first.id, bottom: first.getBoundingClientRect().bottom}
        },
        updated() {
          if (this.shown !== `${this.el.dataset.thread}:${this.el.dataset.at || ""}`) return this.open()
          const anchor = this.anchor && document.getElementById(this.anchor.id)
          if (this.atBottom) this.el.scrollTop = this.el.scrollHeight
          else if (anchor) this.el.scrollTop += anchor.getBoundingClientRect().bottom - this.anchor.bottom
        }
      }
    </script>
    """
  end

  attr :form, :any, required: true
  attr :error, :string, default: nil
  attr :members, :list, default: []
  attr :search, :boolean, default: false
  attr :upload, :any, default: nil
  attr :startable, :list, default: []
  attr :draft, :string, required: true

  defp thread_composer(assigns) do
    ~H"""
    <.form
      for={@form}
      id="thread-composer"
      phx-submit="thread_send"
      phx-drop-target={@upload && @upload.ref}
      class="relative px-4 pt-2 pb-4"
    >
      <div
        id="thread-mention-box"
        phx-update="ignore"
        class="absolute inset-x-4 bottom-full z-10"
      >
      </div>
      <TechatWeb.UploadComponents.chosen_files
        :if={@upload}
        upload={@upload}
        id="thread-chosen-files"
        cancel_event="thread_cancel_upload"
      />
      <div class="flex items-end gap-2 rounded-md border border-line-strong/80 bg-base-100 p-2 transition-[border-color,box-shadow] duration-150 focus-within:border-primary focus-within:ring-2 focus-within:ring-primary/15">
        <TechatWeb.UploadComponents.attach_button
          :if={@upload}
          upload={@upload}
          id="thread-attach-button"
        />
        <label for="thread-composer-body" class="sr-only">Reply in thread</label>
        <textarea
          id="thread-composer-body"
          name={@form[:body].name}
          rows="1"
          placeholder="Reply in thread"
          phx-hook="TechatWeb.ComposerComponents.Composer"
          data-typing="true"
          data-typing-event="thread_typing"
          data-mention-box="thread-mention-box"
          data-members={JSON.encode!(@members)}
          data-search={to_string(@search)}
          data-startable={JSON.encode!(@startable)}
          data-start-button="thread-composer-start"
          aria-autocomplete="list"
          aria-haspopup="listbox"
          data-draft={@draft}
          enterkeyhint="enter"
          aria-describedby="thread-composer-error"
          class="field-in-ring max-h-60 min-h-[2.25rem] flex-1 resize-none bg-transparent px-1 py-1.5 text-body outline-none focus-visible:outline-none"
        >{Phoenix.HTML.Form.normalize_value("textarea", @form[:body].value)}</textarea>
        <button
          :if={@startable != []}
          id="thread-composer-start"
          type="submit"
          name="intent"
          value="start"
          class="btn btn-sm whitespace-nowrap border-secondary/30 bg-agent-tint text-secondary hover:border-secondary/50 hover:bg-secondary/15"
          hidden
          phx-mounted={JS.ignore_attributes(["hidden"])}
        >
          <.icon name="hero-play" class="size-4" /> Ask to start
        </button>
        <button
          type="submit"
          class="btn btn-primary btn-sm btn-square"
          aria-label="Send"
          data-send
        >
          <.icon name="hero-paper-airplane" class="size-4" />
        </button>
      </div>
      <label class="mt-2 flex items-center gap-2 text-meta font-medium text-ink-muted">
        <input type="hidden" name={@form[:also_in_room].name} value="false" />
        <input
          id="thread-also-in-room"
          type="checkbox"
          name={@form[:also_in_room].name}
          value="true"
          checked={@form[:also_in_room].value in [true, "true"]}
          class="checkbox checkbox-sm border-line-strong"
        /> Also send to the room
      </label>
      <p id="thread-composer-error" class="mt-1 text-meta font-medium text-error" role="alert">
        {@error}
      </p>
    </.form>
    """
  end
end
