defmodule TechatWeb.MessageFiles do
  @moduledoc """
  The files chosen for a message in a LiveView, shared by the room's
  composer (`:files`) and the thread panel's (`:reply_files`), so both get
  the same limits and refusals.

  Each file uploads as soon as it is chosen, through
  `Techat.Uploads.PendingWriter` into the data folder's `tmp/`. Its declared
  size counts against the member's bytes per hour when it starts
  (`Techat.Uploads.ByteLimiter`). On send the files stay with LiveView
  (postponed) until the message is saved, so a refused send keeps them.
  """

  import Phoenix.LiveView, only: [allow_upload: 3, cancel_upload: 3, consume_uploaded_entries: 3]
  import Phoenix.Component, only: [upload_errors: 1, upload_errors: 2]

  alias Techat.Uploads
  alias Techat.Uploads.{ByteLimiter, PendingWriter}

  @doc "Declares the upload `name` on the socket with the message limits."
  def allow(socket, name) do
    member_id = socket.assigns.current_scope.member.id

    allow_upload(socket, name,
      accept: :any,
      max_entries: Uploads.max_files(),
      max_file_size: Uploads.max_upload_bytes(),
      auto_upload: true,
      validator: &reserve(member_id, &1),
      writer: fn _name, entry, _socket -> {PendingWriter, max_bytes: entry.client_size} end
    )
  end

  @doc false
  # Counts a file's declared size when its upload starts; the writer refuses
  # anything larger, so that is the most it can be. An HEIC photo is refused
  # here, by what the browser says it is, before any of it is sent (and by
  # its bytes again when it is posted, `Techat.Uploads.describe_all/1`).
  def reserve(member_id, %{client_size: size} = entry) when is_integer(size) do
    if Uploads.heic_name_or_type?(Map.get(entry, :client_name), Map.get(entry, :client_type)) do
      {:error, :heic}
    else
      case ByteLimiter.reserve(member_id, size) do
        :ok -> :ok
        {:error, reason} -> {:error, reason}
      end
    end
  end

  def reserve(_member_id, _entry), do: {:error, :upload_unreadable}

  @doc """
  Sends the chosen files: when every one has arrived and none was refused,
  calls `fun` with them (`%{path:, name:, reserved:}`). When `fun` returns
  `{:ok, _}` LiveView lets the files go; otherwise they stay chosen. Answers
  what `fun` answered, or `{:error, reason}` when the files are not ready.
  """
  def send(socket, name, fun) do
    with :ok <- ready(socket.assigns.uploads[name]) do
      files =
        consume_uploaded_entries(socket, name, fn %{path: path}, entry ->
          {:postpone, %{path: path, name: entry.client_name, reserved: entry.client_size}}
        end)

      case fun.(files) do
        {:ok, _} = ok ->
          consume_uploaded_entries(socket, name, fn _meta, _entry -> {:ok, nil} end)
          ok

        other ->
          other
      end
    end
  end

  # Every chosen file has arrived and none was refused.
  defp ready(upload) do
    errors = upload_errors(upload) ++ Enum.flat_map(upload.entries, &upload_errors(upload, &1))

    cond do
      errors != [] -> {:error, hd(errors)}
      Enum.any?(upload.entries, &(not &1.done?)) -> {:error, :files_pending}
      true -> :ok
    end
  end

  @doc "Removes one chosen file; a ref that is not there changes nothing."
  def cancel(socket, name, ref) when is_binary(ref) do
    if Enum.any?(socket.assigns.uploads[name].entries, &(&1.ref == ref)),
      do: cancel_upload(socket, name, ref),
      else: socket
  end

  def cancel(socket, _name, _ref), do: socket

  @doc "True for a refusal that is about files."
  def refusal?(reason),
    do:
      reason in [
        :too_large,
        :upload_too_large,
        :too_many_files,
        :uploads_too_fast,
        :upload_bytes_exceeded,
        :upload_unreadable,
        :heic,
        :files_pending,
        :external_client_failure
      ]
end
