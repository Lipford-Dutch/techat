defmodule Techat.Uploads.PendingWriter do
  @moduledoc """
  Where LiveView writes a file while it uploads: a new file in
  `Techat.Uploads.Storage.pending_dir/0`, inside the data folder, instead of
  the system temp folder Plug would pick. Passed to `allow_upload/3` as its
  `:writer`.

  It refuses a file that grows past the size the browser declared, so the
  bytes counted when the upload started (`Techat.Uploads.ByteLimiter`) are
  the most it can hold. The file is removed when the upload process ends:
  after the message is sent (its bytes are already linked into `uploads/`),
  when it is cancelled, or when the page closes.
  """
  @behaviour Phoenix.LiveView.UploadWriter

  alias Techat.Uploads.Storage

  @impl true
  def init(opts) do
    path =
      Path.join(Storage.pending_dir(), Base.encode16(:crypto.strong_rand_bytes(16), case: :lower))

    with :ok <- File.mkdir_p(Storage.pending_dir()),
         {:ok, file} <- File.open(path, [:binary, :write, :exclusive]) do
      watcher = remove_when_done(self(), path)

      {:ok,
       %{path: path, file: file, size: 0, max: Keyword.fetch!(opts, :max_bytes), watcher: watcher}}
    end
  end

  @impl true
  def meta(state), do: %{path: state.path}

  @impl true
  def write_chunk(data, state) do
    size = state.size + byte_size(data)

    if size > state.max do
      {:error, :larger_than_declared, state}
    else
      case :file.write(state.file, data) do
        :ok -> {:ok, %{state | size: size}}
        {:error, reason} -> {:error, reason, state}
      end
    end
  end

  @impl true
  def close(state, reason) do
    File.close(state.file)
    if reason != :done, do: File.rm(state.path)
    {:ok, state}
  end

  # The upload runs in its own process; a small watcher removes the file
  # once that process ends, however it ends.
  defp remove_when_done(owner, path) do
    spawn(fn ->
      ref = Process.monitor(owner)

      receive do
        {:DOWN, ^ref, :process, _, _} -> File.rm(path)
      end
    end)
  end
end
