defmodule TechatWeb.ComposerComponents do
  @moduledoc """
  The composer at the bottom of a room, on `surface-100` with a `line-strong`
  border. Enter sends, Shift+Enter makes a new line. When a send fails the
  text stays and the reason shows under it. Plug-in point: `<:beside>` puts
  something beside the box (the attach button in M5).
  """
  use Phoenix.Component

  import TechatWeb.CoreComponents, only: [icon: 1]

  attr :form, :any, required: true
  attr :room_name, :string, required: true
  attr :error, :string, default: nil, doc: "why the last send failed"
  slot :beside, doc: "controls beside the box"

  def composer(assigns) do
    ~H"""
    <.form
      for={@form}
      id="composer"
      phx-submit="send"
      class="border-t border-line bg-base-100 px-4 pt-3 pb-4"
    >
      <div class="flex items-end gap-2 rounded-md border border-line-strong bg-base-100 p-2 focus-within:border-primary">
        {render_slot(@beside)}
        <label for="composer-body" class="sr-only">Message {@room_name}</label>
        <textarea
          id="composer-body"
          name={@form[:body].name}
          rows="1"
          placeholder={"Message #{@room_name}"}
          phx-hook=".Composer"
          aria-describedby="composer-help composer-error"
          class="max-h-60 min-h-[2.25rem] flex-1 resize-none bg-transparent px-1 py-1.5 text-body outline-none focus-visible:outline-none"
        >{Phoenix.HTML.Form.normalize_value("textarea", @form[:body].value)}</textarea>
        <button type="submit" class="btn btn-primary btn-sm btn-square" aria-label="Send">
          <.icon name="hero-paper-airplane" class="size-4" />
        </button>
      </div>
      <p id="composer-error" class="mt-1 text-meta font-medium text-error" role="alert">
        {@error}
      </p>
      <p id="composer-help" class="sr-only">Enter sends. Shift and Enter makes a new line.</p>
    </.form>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Composer">
      // Enter sends, Shift+Enter makes a new line, Escape cancels an edit.
      // The box grows with its text, and empties only once the server has
      // saved the message, so a failed send keeps what was typed.
      export default {
        mounted() {
          this.resize = () => {
            this.el.style.height = "auto"
            this.el.style.height = this.el.scrollHeight + "px"
          }
          this.el.addEventListener("input", this.resize)
          this.el.addEventListener("keydown", e => {
            if (e.key === "Enter" && !e.shiftKey && !e.isComposing) {
              e.preventDefault()
              if (this.el.value.trim() !== "") this.el.form.requestSubmit()
            } else if (e.key === "Escape" && this.el.dataset.cancelEvent) {
              // Cancels the edit only, not the thread panel around it.
              e.stopPropagation()
              this.pushEvent(this.el.dataset.cancelEvent, {id: this.el.dataset.cancelId})
            }
          })
          // `id` names the composer that sent: the room's or the thread's.
          this.handleEvent("composer:sent", ({id}) => {
            if (this.el.id !== (id || "composer-body")) return
            this.el.value = ""
            this.resize()
          })
          this.resize()
        }
      }
    </script>
    """
  end
end
