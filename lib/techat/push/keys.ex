defmodule Techat.Push.Keys do
  @moduledoc """
  The install's own VAPID key pair (P-256), which signs every push and whose
  public half each browser is given when it subscribes. Made on first start
  and kept in `push_keys.json` in the data folder, readable by the owner of
  the file only (mode 0600). Never in the repo and never in a log line: the
  struct shows only its public key when inspected.
  """

  @derive {Inspect, only: [:public_key]}
  defstruct [:public_key, :private_key]

  @file_name "push_keys.json"

  @doc "Where the key pair is kept."
  def path, do: Path.join(Techat.Data.dir!(), @file_name)

  @doc "The key pair, made and saved first when there is none."
  def ensure! do
    case read(path()) do
      {:ok, keys} ->
        File.chmod!(path(), 0o600)
        keys

      :missing ->
        write!(generate())

      {:error, reason} ->
        raise "#{path()} cannot be read as techat's push keys (#{reason}). Move it aside and start techat again to make new ones, then turn notifications on again on each device."
    end
  end

  @doc "The key pair, as saved; made first if it is missing."
  def load! do
    case read(path()) do
      {:ok, keys} -> keys
      _ -> ensure!()
    end
  end

  @doc "Makes and saves a new key pair, replacing the old one."
  def replace!, do: write!(generate())

  @doc "The public key as a browser takes it: URL-safe Base64 of the 65-byte point."
  def public_key_text(%__MODULE__{public_key: key}), do: Base.url_encode64(key, padding: false)

  defp generate do
    {public, private} = :crypto.generate_key(:ecdh, :prime256v1)
    %__MODULE__{public_key: public, private_key: private}
  end

  defp read(path) do
    with {:ok, text} <- File.read(path),
         {:ok, %{"public_key" => public, "private_key" => private}} <- Jason.decode(text),
         {:ok, public} <- Base.url_decode64(public, padding: false),
         {:ok, private} <- Base.url_decode64(private, padding: false),
         true <- byte_size(public) == 65 and byte_size(private) == 32 do
      {:ok, %__MODULE__{public_key: public, private_key: private}}
    else
      {:error, :enoent} -> :missing
      {:error, reason} when is_atom(reason) -> {:error, reason}
      _ -> {:error, "not a key pair"}
    end
  end

  # The file is made 0600 before the private key is written into it, then
  # renamed into place, so the key is never readable by others, even for a
  # moment, and a crash leaves the old file whole.
  defp write!(%__MODULE__{} = keys) do
    target = path()
    temp = target <> ".tmp-" <> Base.url_encode64(:crypto.strong_rand_bytes(6))

    text =
      Jason.encode!(%{
        "public_key" => Base.url_encode64(keys.public_key, padding: false),
        "private_key" => Base.url_encode64(keys.private_key, padding: false)
      })

    file = File.open!(temp, [:write, :exclusive, :binary])

    try do
      File.chmod!(temp, 0o600)
      IO.binwrite(file, text)
    after
      File.close(file)
    end

    File.rename!(temp, target)
    keys
  end
end
