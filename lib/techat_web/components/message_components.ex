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
  """
  use Phoenix.Component

  import TechatWeb.CoreComponents, only: [icon: 1]

  attr :message, :map, required: true
  attr :viewer_id, :integer, required: true, doc: "the acting member's id"
  attr :can_post, :boolean, default: false, doc: "whether the viewer may post in the room"
  attr :editing, :boolean, default: false
  attr :edit_form, :any, default: nil, doc: "the edit form while editing"
  attr :scope, :string, default: nil, doc: ~s(nil for the room, "thread" in the thread panel)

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
        class="absolute top-1 right-2 flex gap-1 rounded-md border border-line bg-base-100 p-0.5 opacity-0 group-hover/message:opacity-100 focus-within:opacity-100"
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
        <span class="self-center text-meta font-medium text-ink-muted">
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
