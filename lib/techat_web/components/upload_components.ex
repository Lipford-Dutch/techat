defmodule TechatWeb.UploadComponents do
  @moduledoc """
  Files in the room and its threads (`docs/DESIGN.md` section 6, "Upload
  preview"): the attach button and the files chosen in a composer, with a
  preview, progress and a remove button each; and, under a message, its
  images as `.upload--image` previews that open full size in a dialog, and
  its other files as an `.upload` row to download
  (`docs/design/components-reference.css`). The room's composer and the
  thread's each pass their own `id` and event prefix.
  """
  use Phoenix.Component
  use TechatWeb, :verified_routes

  import TechatWeb.CoreComponents, only: [icon: 1]
  alias Techat.Uploads
  alias Techat.Uploads.Upload

  @doc """
  The form that holds the composer's file input. It sits outside the
  composer's form, so typing never sends an upload event; the attach
  button, dropping files and pasting all feed it.
  """
  attr :upload, :any, required: true
  attr :id, :string, default: "attach-form"
  attr :event, :string, default: "validate_upload"

  def attach_form(assigns) do
    ~H"""
    <form id={@id} phx-change={@event} class="sr-only">
      <label for={@upload.ref}>Attach files</label>
      <.live_file_input upload={@upload} tabindex="-1" />
    </form>
    """
  end

  @doc """
  The attach buttons beside the composer's box: "Attach files" opens the
  file picker for any file, and pasting a file into the composer attaches
  it; "Attach photos" opens a picker for images only (`photo_accept/0`),
  so a phone offers its photo library and an iPhone sends JPEG.
  """
  attr :upload, :any, required: true
  attr :id, :string, default: "attach-button"

  def attach_button(assigns) do
    ~H"""
    <button
      id={@id}
      type="button"
      class="btn btn-ghost btn-sm btn-square"
      aria-label="Attach files"
      phx-hook=".Attach"
      data-input={@upload.ref}
      data-upload={@upload.name}
    >
      <.icon name="hero-paper-clip" class="size-4" />
    </button>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Attach">
      // The button opens the picker; files pasted into the composer are
      // uploaded like picked ones.
      export default {
        mounted() {
          this.el.addEventListener("click", () => document.getElementById(this.el.dataset.input)?.click())
          this.form = this.el.closest("form")
          this.onPaste = e => {
            const files = Array.from(e.clipboardData?.files || [])
            if (files.length > 0) {
              e.preventDefault()
              this.upload(this.el.dataset.upload, files)
            }
          }
          this.form?.addEventListener("paste", this.onPaste)
        },
        destroyed() { this.form?.removeEventListener("paste", this.onPaste) }
      }
    </script>
    <button
      id={"#{@id}-photos"}
      type="button"
      class="btn btn-ghost btn-sm btn-square"
      aria-label="Attach photos"
      phx-hook=".AttachPhotos"
      data-input={"#{@id}-photo-input"}
      data-upload={@upload.name}
    >
      <.icon name="hero-photo" class="size-4" />
    </button>
    <input
      id={"#{@id}-photo-input"}
      type="file"
      accept={photo_accept()}
      multiple
      class="sr-only"
      tabindex="-1"
      aria-hidden="true"
    />
    <script :type={Phoenix.LiveView.ColocatedHook} name=".AttachPhotos">
      // The photo picker: its own input, which asks for the four image
      // types only, so an iPhone hands over a JPEG instead of an HEIC.
      // What it picks is uploaded like any attached file. Its events stop
      // here, so the composer's form never sees the input.
      export default {
        mounted() {
          this.input = document.getElementById(this.el.dataset.input)
          this.el.addEventListener("click", () => this.input?.click())
          this.onChange = e => {
            e.stopPropagation()
            const files = Array.from(this.input.files || [])
            if (files.length > 0) this.upload(this.el.dataset.upload, files)
            this.input.value = ""
          }
          this.stop = e => e.stopPropagation()
          this.input?.addEventListener("change", this.onChange)
          this.input?.addEventListener("input", this.stop)
        },
        destroyed() {
          this.input?.removeEventListener("change", this.onChange)
          this.input?.removeEventListener("input", this.stop)
        }
      }
    </script>
    """
  end

  @doc """
  What the photo picker asks for: the four image types techat shows,
  JPEG first. Safari on an iPhone converts a photo to the first type
  listed when HEIC is not among them.
  """
  def photo_accept, do: "image/jpeg,image/png,image/gif,image/webp"

  @doc """
  The files chosen for the next message: an image preview or a file icon,
  the name, progress while it uploads, a remove button, and why a file
  was refused, in `danger`.
  """
  attr :upload, :any, required: true
  attr :id, :string, default: "chosen-files"
  attr :cancel_event, :string, default: "cancel_upload"

  def chosen_files(assigns) do
    assigns = assign(assigns, upload_errors: upload_errors(assigns.upload))

    ~H"""
    <div :if={@upload.entries != [] or @upload_errors != []} id={@id} class="mb-2">
      <ul class="flex flex-wrap gap-2" aria-label="Files to send">
        <li
          :for={entry <- @upload.entries}
          id={"#{@id}-#{entry.ref}"}
          data-upload-entry
          class={[
            "flex w-60 max-w-full items-center gap-2 rounded-md border bg-base-100 p-2",
            if(entry.valid?, do: "border-line", else: "border-error")
          ]}
        >
          <%= if image_name?(entry.client_name) and entry.valid? do %>
            <.live_img_preview
              entry={entry}
              alt=""
              class="size-10 shrink-0 rounded-md bg-base-300 object-cover"
            />
          <% else %>
            <span class="flex size-10 shrink-0 items-center justify-center rounded-md bg-base-300">
              <.icon name="hero-document" class="size-5 text-ink-muted" />
            </span>
          <% end %>
          <div class="min-w-0 flex-1">
            <p class="truncate text-meta font-medium">{entry.client_name}</p>
            <progress
              :if={entry.valid?}
              class="progress progress-primary h-1.5 w-full"
              value={entry.progress}
              max="100"
              aria-label={"Uploading #{entry.client_name}"}
            >
              {entry.progress}%
            </progress>
            <p
              :for={error <- upload_errors(@upload, entry)}
              class="text-meta font-medium text-error"
              role="alert"
            >
              {refusal(error)}
            </p>
          </div>
          <button
            type="button"
            class="btn btn-ghost btn-xs btn-square"
            phx-click={@cancel_event}
            phx-value-ref={entry.ref}
            aria-label={"Remove #{entry.client_name}"}
          >
            <.icon name="hero-x-mark" class="size-4" />
          </button>
        </li>
      </ul>
      <p :for={error <- @upload_errors} class="mt-1 text-meta font-medium text-error" role="alert">
        {refusal(error)}
      </p>
    </div>
    """
  end

  @doc "What to tell a member who chose an HEIC or HEIF photo, for files and photos alike."
  def heic_refusal, do: "iPhone photos in HEIC are not taken yet. Send it as a JPEG."

  @doc "What to tell a member about a refused file."
  def refusal(:too_large), do: refusal(:upload_too_large)

  def refusal(:upload_too_large),
    do: "Upload is over #{Uploads.max_upload_mb()} MB. Try a smaller file."

  def refusal(:too_many_files),
    do: "A message can carry up to #{Uploads.max_files()} files. Remove some and try again."

  def refusal(:uploads_too_fast),
    do: "You are uploading too fast. Wait a few minutes and try again."

  def refusal(:upload_bytes_exceeded),
    do:
      "Uploads are limited to #{Techat.Uploads.ByteLimiter.max_mb()} MB an hour, " <>
        "and this file would pass it. Wait a while and try again."

  def refusal(:heic), do: heic_refusal()

  def refusal(:files_pending), do: "Wait for the files to finish uploading, then send."

  def refusal(_), do: "This file could not be uploaded. Remove it and try again."

  @doc """
  The files under a message: image previews, then other files. `prefix`
  keeps ids apart when one message shows twice on a page (a reply also
  sent to the room, in the room and in its thread).
  """
  attr :message, :map, required: true
  attr :prefix, :string, default: "room"

  def attachments(assigns) do
    uploads = if is_list(assigns.message.uploads), do: assigns.message.uploads, else: []
    {images, files} = Enum.split_with(uploads, &Upload.image?/1)
    assigns = assign(assigns, images: images, files: files)

    ~H"""
    <div :if={@images != [] or @files != []} class="mt-1 space-y-1">
      <div :if={@images != []} class="flex flex-wrap gap-2">
        <.image_preview :for={upload <- @images} upload={upload} prefix={@prefix} />
      </div>
      <div :if={@files != []} class="flex flex-col items-start gap-1">
        <.file_row :for={upload <- @files} upload={upload} />
      </div>
    </div>
    """
  end

  attr :upload, :map, required: true
  attr :prefix, :string, required: true

  # `.upload--image`: a 240 by 150 box on `surface-300`, the thumbnail
  # covering it, so the list never jumps whatever the image's size or
  # when the thumbnail arrives. While the thumbnail is being made the box
  # is empty; an image with none says so with a photo icon. Only a file
  # stored before thumbnails existed (status nil, until the backfill) shows
  # its original here. The original loads in the dialog, when it opens.
  defp image_preview(assigns) do
    upload = assigns.upload

    assigns =
      assign(assigns,
        src: ~p"/uploads/#{upload.id}",
        dialog: "#{assigns.prefix}-upload-dialog-#{upload.id}",
        shown: preview_kind(upload),
        animated: upload.animated == true
      )

    ~H"""
    <button
      id={"#{@prefix}-upload-open-#{@upload.id}"}
      type="button"
      class="relative mt-1 block h-[150px] w-60 max-w-full cursor-zoom-in overflow-hidden rounded-md border border-line bg-base-300 p-0"
      phx-hook=".ImageDialog"
      data-dialog={@dialog}
      data-preview={@shown}
      aria-busy={if @shown == "pending", do: "true"}
      aria-label={
        if @animated,
          do: "Play #{@upload.original_name}",
          else: "Open #{@upload.original_name} full size"
      }
    >
      <img
        :if={@shown == "thumbnail"}
        src={~p"/uploads/#{@upload.id}/thumbnail"}
        alt={@upload.original_name}
        width={@upload.thumbnail_width}
        height={@upload.thumbnail_height}
        loading="lazy"
        decoding="async"
        class="block size-full object-cover"
      />
      <img
        :if={@shown == "original"}
        src={@src}
        alt={@upload.original_name}
        width={@upload.width}
        height={@upload.height}
        loading="lazy"
        decoding="async"
        class="block size-full object-cover"
      />
      <span
        :if={@shown == "none"}
        class="flex size-full flex-col items-center justify-center gap-1 text-ink-muted"
      >
        <.icon name="hero-photo" class="size-6" />
        <span class="text-meta font-medium">No preview</span>
      </span>
      <span
        :if={@animated and @shown == "thumbnail"}
        class="absolute inset-0 m-auto flex size-10 items-center justify-center rounded-full bg-neutral/70 text-neutral-content"
        aria-hidden="true"
      >
        <.icon name="hero-play-solid" class="size-5" />
      </span>
    </button>
    <%!-- A thumbnail arriving while the dialog is open patches the message:
         `open` is the browser's, so the patch must not take it away. --%>
    <dialog
      id={@dialog}
      class="modal"
      aria-label={@upload.original_name}
      phx-update="ignore"
      phx-mounted={Phoenix.LiveView.JS.ignore_attributes(["open"])}
    >
      <div class="modal-box w-auto max-w-[95vw] rounded-lg p-3">
        <div class="mb-2 flex items-center gap-2">
          <p class="min-w-0 flex-1 truncate text-meta font-medium">{@upload.original_name}</p>
          <a href={@src} download={@upload.original_name} class="btn btn-ghost btn-sm">
            Download
          </a>
          <form method="dialog">
            <button type="submit" class="btn btn-ghost btn-sm btn-square" aria-label="Close">
              <.icon name="hero-x-mark" class="size-4" />
            </button>
          </form>
        </div>
        <img
          data-src={@src}
          alt={@upload.original_name}
          width={@upload.width}
          height={@upload.height}
          class="h-auto max-h-[80vh] max-w-full object-contain"
        />
      </div>
      <form method="dialog" class="modal-backdrop">
        <button type="submit" tabindex="-1">Close</button>
      </form>
    </dialog>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".ImageDialog">
      // Opens the image full size, loading the original only now; Escape,
      // the close button or a click outside closes it.
      export default {
        mounted() {
          this.el.addEventListener("click", () => {
            const dialog = document.getElementById(this.el.dataset.dialog)
            const img = dialog?.querySelector("img[data-src]")
            if (img && !img.getAttribute("src")) img.src = img.dataset.src
            dialog?.showModal()
          })
        }
      }
    </script>
    """
  end

  # What the preview box shows: the thumbnail, nothing yet (one is being
  # made), "No preview" (none could be made), or, for a file stored before
  # thumbnails existed, the original.
  defp preview_kind(%Upload{} = upload) do
    cond do
      Upload.thumbnail?(upload) -> "thumbnail"
      upload.thumbnail_status == "pending" -> "pending"
      upload.thumbnail_status == "none" -> "none"
      true -> "original"
    end
  end

  attr :upload, :map, required: true

  # `.upload`: at most 320px wide, `space-3` between its parts, `space-2`
  # by `space-3` padding, a `line` border, `radius-md`, on `surface-100`.
  defp file_row(assigns) do
    ~H"""
    <a
      href={~p"/uploads/#{@upload.id}"}
      download={@upload.original_name}
      class="mt-1 inline-flex max-w-80 items-center gap-3 rounded-md border border-line bg-base-100 px-3 py-2 text-base-content no-underline hover:bg-base-200"
    >
      <.icon name="hero-document" class="size-6 shrink-0 text-ink-muted" />
      <span class="min-w-0">
        <span class="block truncate text-body font-semibold">{@upload.original_name}</span>
        <span class="block text-meta font-medium text-ink-muted">{format_size(@upload.size)}</span>
      </span>
      <.icon name="hero-arrow-down-tray" class="size-4 shrink-0 text-ink-muted" />
      <span class="sr-only">Download</span>
    </a>
    """
  end

  @doc "A file size for people: bytes, KB or MB, in the decimal units the limits use."
  def format_size(bytes) when is_integer(bytes) and bytes < 1000, do: "#{bytes} bytes"

  def format_size(bytes) when is_integer(bytes) and bytes < 1_000_000,
    do: "#{round(bytes / 1000)} KB"

  def format_size(bytes) when is_integer(bytes),
    do: "#{:erlang.float_to_binary(bytes / 1_000_000, decimals: 1)} MB"

  def format_size(_), do: ""

  # Chosen files are previewed by the browser; only the name hints at an
  # image here. What the file is gets decided on the server when it is sent.
  defp image_name?(name) do
    String.downcase(Path.extname(name)) in ~w(.png .jpg .jpeg .gif .webp)
  end
end
