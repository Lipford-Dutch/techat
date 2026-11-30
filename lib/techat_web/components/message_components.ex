defmodule TechatWeb.MessageComponents do
  @moduledoc """
  One message's body: its text, "edited", "This message was removed.", the
  edit form, and the actions shown on hover or focus. Plug-in points:

    * `<:action :let={message}>` adds a button to the actions (threads,
      reactions later).
    * `<:footer :let={message}>` adds something under the message (a reply
      count, an upload).
  """
  use Phoenix.Component

  import TechatWeb.CoreComponents, only: [icon: 1]

  attr :message, :map, required: true
  attr :viewer_id, :integer, required: true, doc: "the acting member's id"
  attr :can_post, :boolean, default: false, doc: "whether the viewer may post in the room"
  attr :editing, :boolean, default: false
  attr :edit_form, :any, default: nil, doc: "the edit form while editing"

  slot :action, doc: "extra buttons among the message's actions; receives the message"
  slot :footer, doc: "something under the message; receives the message"

  def message(assigns) do
    assigns =
      assign(assigns,
        deleted?: Techat.Chat.Message.deleted?(assigns.message),
        own?: assigns.message.author_id == assigns.viewer_id
      )

    ~H"""
    <div class="min-w-0">
      <%= cond do %>
        <% @deleted? -> %>
          <p class="text-body italic text-ink-muted">This message was removed.</p>
        <% @editing -> %>
          <.edit_form message={@message} form={@edit_form} />
        <% true -> %>
          <div class="message-body text-body break-words">
            {Phoenix.HTML.raw(@message.body_html)}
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
          phx-click="edit"
          phx-value-id={@message.id}
          aria-label="Edit this message"
        >
          <.icon name="hero-pencil-square" class="size-4" />
        </button>
        <button
          :if={@own? and @can_post}
          type="button"
          class="btn btn-ghost btn-xs btn-square text-error"
          phx-click="delete"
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

  defp edit_form(assigns) do
    ~H"""
    <.form
      for={@form}
      id={"edit-form-#{@message.id}"}
      phx-submit="save_edit"
      class="space-y-2 py-1"
    >
      <input type="hidden" name="message_id" value={@message.id} />
      <label for={"edit-body-#{@message.id}"} class="sr-only">Edit message</label>
      <textarea
        id={"edit-body-#{@message.id}"}
        name={@form[:body].name}
        rows="3"
        phx-hook="TechatWeb.ComposerComponents.Composer"
        phx-mounted={Phoenix.LiveView.JS.focus()}
        data-cancel-event="cancel_edit"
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
          phx-click="cancel_edit"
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

  defp errors(form) do
    Enum.map(form[:body].errors, &TechatWeb.CoreComponents.translate_error/1)
  end
end
