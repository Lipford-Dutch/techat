defmodule TechatWeb.MessageComponents do
  @moduledoc """
  One message's body: its text, "edited", "This message was removed.", the
  edit form, and the actions shown on hover or focus. Plug-in points:

    * `<:action :let={message}>` adds a button to the actions (threads,
      reactions later).
    * `<:footer :let={message}>` adds something under the message (a reply
      count, an upload).

  In the thread panel `scope="thread"` gives its events and ids a `thread_`
  and `thread-` prefix, so a reply shown in both the room and its thread is
  edited in one place at a time.

  An agent's question shows as the question card (`question/1`).
  """
  use Phoenix.Component

  import TechatWeb.CoreComponents, only: [icon: 1]

  attr :message, :map, required: true
  attr :viewer_id, :integer, required: true, doc: "the acting member's id"
  attr :can_post, :boolean, default: false, doc: "whether the viewer may post in the room"
  attr :editing, :boolean, default: false
  attr :edit_form, :any, default: nil, doc: "the edit form while editing"
  attr :scope, :string, default: nil, doc: ~s(nil for the room, "thread" in the thread panel)

  attr :answer_path, :string,
    default: nil,
    doc: "where a question's answer button goes (its thread); nil focuses the thread composer"

  slot :action, doc: "extra buttons among the message's actions; receives the message"
  slot :footer, doc: "something under the message; receives the message"

  def message(assigns) do
    assigns =
      assign(assigns,
        deleted?: Techat.Chat.Message.deleted?(assigns.message),
        own?: assigns.message.author_id == assigns.viewer_id,
        ev: event_prefix(assigns.scope)
      )

    ~H"""
    <div class="min-w-0">
      <%= cond do %>
        <% question?(@message) -> %>
          <.question
            message={@message}
            viewer_id={@viewer_id}
            answer_path={@answer_path}
            dom={"#{dom_prefix(@scope)}question-#{@message.id}"}
          />
        <% @deleted? -> %>
          <p class="text-body italic text-ink-muted">This message was removed.</p>
        <% @editing -> %>
          <.edit_form message={@message} form={@edit_form} scope={@scope} />
        <% true -> %>
          <div class="message-body text-body break-words">
            {Phoenix.HTML.raw(Techat.Chat.Mentions.html(@message))}
          </div>
          <span :if={@message.edited_at} class="text-meta font-medium text-ink-muted">
            edited
          </span>
      <% end %>
      <div :if={@footer != []}>{render_slot(@footer, @message)}</div>
      <div
        :if={not @deleted? and not @editing and ((@own? and @can_post) or @action != [])}
        class={
          [
            "message-actions absolute -top-3 right-3 z-10 flex gap-1 rounded-md border border-line bg-base-100 p-0.5 opacity-0 shadow-sm transition-opacity duration-150 group-hover/message:opacity-100 focus-within:opacity-100",
            # Without hover a tap shows them; until then a tap goes through
            # them. Full-size for a finger, they sit clear of the text.
            "[@media(hover:none)]:pointer-events-none [@media(hover:none)]:group-focus-within/message:pointer-events-auto [@media(hover:none)]:group-focus-within/message:opacity-100 pointer-coarse:-top-9"
          ]
        }
      >
        {render_slot(@action, @message)}
        <button
          :if={@own? and @can_post}
          type="button"
          class="btn btn-ghost btn-xs btn-square"
          phx-click={@ev <> "edit"}
          phx-value-id={@message.id}
          aria-label="Edit this message"
        >
          <.icon name="hero-pencil-square" class="size-4" />
        </button>
        <button
          :if={@own? and @can_post}
          type="button"
          class="btn btn-ghost btn-xs btn-square text-error"
          phx-click={@ev <> "delete"}
          phx-value-id={@message.id}
          data-confirm="Remove this message? Its text is deleted for everyone."
          aria-label="Remove this message"
        >
          <.icon name="hero-trash" class="size-4" />
        </button>
      </div>
    </div>
    """
  end

  @doc """
  The question card (`docs/DESIGN.md` section 6, `.question` in the
  component reference). For the person asked, while it waits: on
  `waiting-tint`, `radius-md`, "Waiting on you" in `waiting` above the
  question and an "Answer in thread" button. For everyone else: "Waiting on
  Sam" in `ink-muted` above it, no tint. Answered, it is a plain message
  with "Answered" in `success`; withdrawn, "Withdrawn" in `ink-muted`, with
  the reason under it when it was withdrawn for the agent (the agent was
  taken out of the room, the person asked left, ...). A removed question
  keeps its label and reads "This message was removed." Never a colored
  stripe, and the state is always a word.
  """
  attr :message, :map, required: true
  attr :viewer_id, :integer, required: true
  attr :answer_path, :string, default: nil
  attr :dom, :string, required: true

  def question(assigns) do
    question = assigns.message.question
    deleted? = Techat.Chat.Message.deleted?(assigns.message)

    on_viewer? =
      question.status == "waiting" and question.asked_id == assigns.viewer_id and not deleted?

    assigns =
      assign(assigns,
        q: question,
        deleted?: deleted?,
        reason: Techat.Questions.Question.withdrawn_text(question.withdrawn_reason),
        on_viewer?: on_viewer?,
        label: question_label(question, on_viewer?)
      )

    ~H"""
    <div
      id={@dom}
      data-question={@q.status}
      class={[
        "question grid gap-2",
        @on_viewer? && "question--on-you mt-1 rounded-md border border-warning/30 bg-waiting-tint p-3"
      ]}
    >
      <p class={[
        "question__label inline-flex items-center gap-1 text-meta font-semibold",
        label_color(@q.status, @on_viewer?)
      ]}>
        <.icon name={label_icon(@q.status)} class="size-3.5" />
        <span class="sr-only">Question:</span>
        {@label}
      </p>
      <p :if={@reason} class="question__reason text-meta font-medium text-ink-muted">
        {@reason}
      </p>
      <p :if={@deleted?} class="text-body italic text-ink-muted">This message was removed.</p>
      <div :if={!@deleted?} class="message-body text-body break-words">
        {Phoenix.HTML.raw(Techat.Chat.Mentions.html(@message))}
      </div>
      <span :if={@message.edited_at && !@deleted?} class="text-meta font-medium text-ink-muted">edited</span>
      <.choices :if={@on_viewer?} question={@q} />
      <div :if={@on_viewer?} class="flex gap-2">
        <.link
          :if={@answer_path}
          patch={@answer_path}
          class="btn btn-warning btn-sm gap-1.5"
          id={"#{@dom}-answer"}
        >
          <.icon name="hero-chat-bubble-left-right" class="size-3.5" /> Answer in thread
        </.link>
        <button
          :if={!@answer_path}
          type="button"
          class="btn btn-warning btn-sm gap-1.5"
          id={"#{@dom}-answer"}
          phx-click={Phoenix.LiveView.JS.focus(to: "#thread-composer-body")}
        >
          <.icon name="hero-chat-bubble-left-right" class="size-3.5" /> Answer in thread
        </button>
      </div>
    </div>
    """
  end

  attr :question, :any, required: true

  def choices(assigns) do
    ~H"""
    <div :if={@question.choices not in [nil, []]} class="flex flex-wrap gap-2">
      <button
        :for={choice <- @question.choices}
        type="button"
        class="btn btn-sm question-choice"
        phx-click="choose_answer"
        phx-value-message={@question.message_id}
        phx-value-choice={choice}
        phx-disable-with={choice}
      >{choice}</button>
    </div>
    """
  end

  defp question?(%{question: %Techat.Questions.Question{}}), do: true
  defp question?(_message), do: false

  defp question_label(%{status: "waiting"}, true), do: "Waiting on you"
  defp question_label(%{status: "waiting", asked: %{name: name}}, false), do: "Waiting on #{name}"
  defp question_label(%{status: "waiting"}, false), do: "Waiting"
  defp question_label(%{status: "answered"}, _), do: "Answered"
  defp question_label(%{status: "withdrawn"}, _), do: "Withdrawn"

  defp label_color("waiting", true), do: "text-warning"
  defp label_color("answered", _), do: "text-success"
  defp label_color(_status, _on_viewer?), do: "text-ink-muted"

  defp label_icon("waiting"), do: "hero-question-mark-circle"
  defp label_icon("answered"), do: "hero-check-circle"
  defp label_icon(_), do: "hero-minus-circle"

  attr :message, :map, required: true
  attr :form, :any, required: true
  attr :scope, :string, default: nil

  defp edit_form(assigns) do
    assigns = assign(assigns, ev: event_prefix(assigns.scope), dom: dom_prefix(assigns.scope))

    ~H"""
    <.form
      for={@form}
      id={"#{@dom}edit-form-#{@message.id}"}
      phx-submit={@ev <> "save_edit"}
      class="space-y-2 py-1"
    >
      <input type="hidden" name="message_id" value={@message.id} />
      <label for={"#{@dom}edit-body-#{@message.id}"} class="sr-only">Edit message</label>
      <textarea
        id={"#{@dom}edit-body-#{@message.id}"}
        name={@form[:body].name}
        rows="3"
        phx-hook="TechatWeb.ComposerComponents.Composer"
        phx-mounted={Phoenix.LiveView.JS.focus()}
        data-cancel-event={@ev <> "cancel_edit"}
        data-cancel-id={@message.id}
        class="textarea w-full border-line-strong bg-base-100 text-body"
      >{Phoenix.HTML.Form.normalize_value("textarea", @form[:body].value)}</textarea>
      <p :for={error <- errors(@form)} class="text-meta font-medium text-error" role="alert">
        {error}
      </p>
      <div class="flex gap-2">
        <button type="submit" class="btn btn-primary btn-sm">Save</button>
        <button
          type="button"
          class="btn btn-ghost btn-sm"
          phx-click={@ev <> "cancel_edit"}
          phx-value-id={@message.id}
        >
          Cancel
        </button>
        <span class="self-center text-meta [@media(hover:none)]:hidden font-medium text-ink-muted">
          Enter saves, Escape cancels.
        </span>
      </div>
    </.form>
    """
  end

  defp event_prefix("thread"), do: "thread_"
  defp event_prefix(_), do: ""

  defp dom_prefix("thread"), do: "thread-"
  defp dom_prefix(_), do: ""

  defp errors(form) do
    Enum.map(form[:body].errors, &TechatWeb.CoreComponents.translate_error/1)
  end
end
