defmodule Techat.SecretKey do
  @moduledoc """
  The key that signs cookies, kept in `secret_key_base` in the data folder.

  `config/runtime.exs` reads it, or makes one, before the server has the data
  folder to itself, and writes nothing. Once it has (`Techat.ServingLock`),
  `settle/0` writes a key made just now, and makes sure that the key in use
  is the one in the folder. With `SECRET_KEY_BASE` set there is no file and
  nothing to do.
  """

  @doc """
  `:ok` when the key in use is the one on disk, written now if there was
  none, or `{:error, sentence}`. Only for whoever holds the server's lock.
  """
  def settle do
    case Application.get_env(:techat, :secret_key_file) do
      nil ->
        :ok

      path ->
        settle(path, Application.fetch_env!(:techat, TechatWeb.Endpoint)[:secret_key_base])
    end
  end

  @doc false
  def settle(path, key) do
    case File.read(path) do
      {:ok, text} ->
        if String.trim(text) == key,
          do: :ok,
          else:
            {:error,
             "the key that signs cookies, #{path}, was replaced while techat was starting, " <>
               "so it did not start. Start techat again."}

      {:error, :enoent} ->
        write(path, key)

      {:error, reason} ->
        {:error,
         "the key that signs cookies, #{path}, cannot be read (#{reason}), so techat did not start."}
    end
  end

  # By another name first, so a half-written file is never read as the key.
  defp write(path, key) do
    temp = path <> ".tmp-" <> Base.encode16(:crypto.strong_rand_bytes(4))

    with :ok <- File.write(temp, "", [:exclusive]),
         :ok <- File.chmod(temp, 0o600),
         :ok <- File.write(temp, key),
         :ok <- File.rename(temp, path) do
      :ok
    else
      {:error, reason} ->
        File.rm(temp)

        {:error,
         "the key that signs cookies, #{path}, cannot be written (#{reason}), so techat did not start."}
    end
  end
end
