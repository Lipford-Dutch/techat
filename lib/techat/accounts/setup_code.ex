defmodule Techat.Accounts.SetupCode do
  @moduledoc """
  The one-time code that first run asks for on `/setup`, so whoever
  reaches a fresh install first through a tunnel, a forwarder or a
  published port cannot make themselves its owner. Only a server started
  with `TECHAT_LOCAL_SETUP=true` (the desktop app's own, and development)
  asks none of a browser on this machine (`TechatWeb.RemoteIp.local?/1`).

  A code is 24 random base58 characters (about 140 bits), shown in groups
  of four. Only its SHA-256 hash is kept, in `instance_settings`
  (`setup_code_hash`), so it cannot be read back: the server makes a new
  one each time it starts while there is no owner and prints it to its log
  (`announce/0`), and `techatctl setup-code` makes and prints another,
  which replaces it until the server next starts: the newest log line
  always holds the code that works. Creating the owner deletes it (`clear/0`). Checking
  compares hashes in constant time; guesses are counted by
  `Techat.Accounts.SignInLimiter` (`Techat.Accounts.create_first_owner/2`).
  """

  import Ecto.Query, warn: false
  require Logger

  alias Techat.Repo

  @key "setup_code_hash"
  @length 24

  @doc "Makes a new code, keeps its hash in place of any earlier one, and returns it."
  def new! do
    code = Techat.Base58Token.random(@length)

    Repo.insert_all(
      "instance_settings",
      [%{key: @key, value: hash(code), updated_at: DateTime.utc_now(:second)}],
      on_conflict: {:replace, [:value, :updated_at]},
      conflict_target: :key
    )

    code |> String.graphemes() |> Enum.chunk_every(4) |> Enum.map_join("-", &Enum.join/1)
  end

  @doc """
  True when `typed` is the current code. Spaces and dashes are ignored, so
  the code may be typed as printed or without its groups.
  """
  def valid?(typed) when is_binary(typed) and byte_size(typed) <= 200 do
    stored = Repo.one(from(s in "instance_settings", where: s.key == @key, select: s.value))
    is_binary(stored) and Plug.Crypto.secure_compare(hash(normalize(typed)), stored)
  end

  def valid?(_typed), do: false

  @doc "Deletes the code: the owner exists. Runs inside the caller's transaction."
  def clear do
    Repo.delete_all(from(s in "instance_settings", where: s.key == @key))
    :ok
  end

  @doc """
  At start: while the install has no owner, makes a new code and prints it
  to the log, with where to use it. Prints nothing once there is an owner.

  A server that asks no code of this computer (`TECHAT_LOCAL_SETUP=true`)
  and listens on loopback only (`TECHAT_BIND=127.0.0.1`, as the desktop
  app's local workspace does) can be reached from nowhere else: it makes no
  code and says only to open techat on this computer.
  """
  def announce(local_only? \\ local_only?()) do
    cond do
      not Techat.Accounts.setup_needed?() ->
        :ok

      local_only? ->
        Logger.warning("techat has no owner yet. Open techat on this computer.")

      true ->
        code = new!()

        Logger.warning(
          "techat has no owner yet. Open techat in a browser on this computer, or from " <>
            "anywhere with this one-time setup code: #{code} " <>
            "(techatctl setup-code makes a new one; techatctl owner creates the owner from the terminal)"
        )
    end

    :ok
  end

  @doc """
  True when first run needs no code here and nobody else can reach the
  server: local setup is on and it listens on a loopback address only.
  """
  def local_only? do
    http = Application.get_env(:techat, TechatWeb.Endpoint, [])[:http] || []

    Application.get_env(:techat, :local_setup, false) == true and loopback?(http[:ip])
  end

  defp loopback?({127, _, _, _}), do: true
  defp loopback?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp loopback?(_ip), do: false

  @doc false
  def child_spec(_opts) do
    %{id: __MODULE__, start: {Task, :start_link, [&announce/0]}, restart: :temporary}
  end

  defp normalize(typed), do: String.replace(typed, ~r/[\s-]/u, "")

  defp hash(code), do: Base.encode16(:crypto.hash(:sha256, code), case: :lower)
end
