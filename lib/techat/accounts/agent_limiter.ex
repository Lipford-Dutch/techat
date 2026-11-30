defmodule Techat.Accounts.AgentLimiter do
  @moduledoc """
  How much one agent may do through the API, whatever its token: 60 posts and 600 reads
  a minute by default, set by `:posts_per_minute` and `:reads_per_minute`
  under this module in the config. A post is any request that writes
  (posting, asking, withdrawing); a read is any other. The minute is a fixed
  window on the clock, so a refusal can say when to try again. The table is
  a `Techat.Limiter`, keyed by the kind and the agent's id only, so making
  a new token does not start a fresh minute.
  """

  alias Techat.Limiter

  @table __MODULE__
  @max_rows 100_000
  @window 60

  @doc false
  def child_spec(_opts), do: Limiter.child_spec(name: @table, window: fn -> @window end)

  @doc """
  Counts one `:post` or `:read` by the agent. `:ok`, or
  `{:error, retry_after_seconds}` past the limit (and then it is not
  counted).
  """
  def hit(kind, agent_id) when kind in [:post, :read] and is_integer(agent_id) do
    key = {kind, agent_id}

    with :ok <- Limiter.hit(@table, key, @window, @max_rows),
         true <- Limiter.count(@table, key, @window) <= max(kind) do
      :ok
    else
      :full ->
        {:error, retry_after()}

      false ->
        Limiter.unhit(@table, key, @window)
        {:error, retry_after()}
    end
  end

  @doc "Forgets every count. For tests."
  def reset, do: Limiter.reset(@table)

  defp retry_after, do: @window - rem(System.system_time(:second), @window)

  defp max(:post), do: config(:posts_per_minute, 60)
  defp max(:read), do: config(:reads_per_minute, 600)

  defp config(key, default) do
    :techat |> Application.get_env(__MODULE__, []) |> Keyword.get(key, default)
  end
end
