defmodule Techat.Chat.ActionLimiter do
  @moduledoc """
  How often one member may do the small things a page can repeat in a loop:
  say they are typing (at most 10 in any 10 seconds, across all their
  windows), look up members for `@` completion (30 in any 10 seconds) and
  start or reopen a direct message (at most 20 in any 60 seconds), and add
  an agent or make it a new token (`agent`, at most 20 in any 60 seconds),
  ask an agent to start work (`work`, 20 in 60 seconds), make a
  connector token (`connector`, 20 in 60 seconds), make a personal access
  token (`token`, 20 in 60 seconds) and turn notifications
  on for a device or send it a test (`push`, 20 in 60 seconds), and put a
  reaction on a message or take it off (`react`, 30 in 10 seconds), and
  delete messages (`delete`, 30 in 10 seconds).
  Pinning and unpinning share a limit (`pin`, 20 in 60 seconds). An agent
  or token fetching a file through a signed address or asking for one
  (`file`, 240 in 60 seconds: enough to read every file in a busy room).
  The desktop app's notification feed is counted per session, not per
  member (`desktop`, 30 in 60 seconds, keyed by the session's id).
  Set per action under this module in the config, as
  `limits: [typing: {count, seconds}, direct: {count, seconds}]`. The table
  is a `Techat.Limiter`, keyed by action and member id only.
  """

  alias Techat.Limiter

  @table __MODULE__
  @max_rows 100_000
  @defaults [
    typing: {10, 10},
    search: {30, 10},
    direct: {20, 60},
    agent: {20, 60},
    work: {20, 60},
    connector: {20, 60},
    token: {20, 60},
    push: {20, 60},
    pin: {20, 60},
    react: {30, 10},
    delete: {30, 10},
    webhook_test: {10, 60},
    webhook_retry: {20, 60},
    file: {240, 60},
    desktop: {30, 60}
  ]
  # The sweeper keeps two of its windows; the longest limit sets it.
  @sweep_window 60

  @doc false
  def child_spec(_opts), do: Limiter.child_spec(name: @table, window: fn -> @sweep_window end)

  @doc """
  Counts one `action` by the member: `:ok`, or `{:error, :too_fast}` past
  its limit (and then it is not counted).
  """
  def hit(action, member_id) when is_atom(action) and is_integer(member_id) do
    {max, window} = limit(action)
    key = {action, member_id}

    with :ok <- Limiter.hit(@table, key, window, @max_rows),
         true <- Limiter.count(@table, key, window, 2) <= max do
      :ok
    else
      :full ->
        {:error, :too_fast}

      false ->
        Limiter.unhit(@table, key, window)
        {:error, :too_fast}
    end
  end

  @doc "Forgets every count. For tests."
  def reset, do: Limiter.reset(@table)

  defp limit(action) do
    limits = :techat |> Application.get_env(__MODULE__, []) |> Keyword.get(:limits, [])
    Keyword.get(limits, action) || Keyword.fetch!(@defaults, action)
  end
end
