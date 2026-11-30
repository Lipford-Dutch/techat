defmodule Techat.Search.SearchLimiter do
  @moduledoc """
  How fast one member may search: at most 20 searches in any 10 seconds, set
  by `:per_member` and `:window_seconds` under this module in the config. It
  is a `Techat.Limiter`, counted like `Techat.Chat.PostLimiter`.
  """

  alias Techat.Limiter

  @table __MODULE__
  @max_rows 100_000

  @doc false
  def child_spec(_opts), do: Limiter.child_spec(name: @table, window: &window_seconds/0)

  @doc """
  Counts one search by the member: `:ok`, or `{:error, :too_fast}` when it
  would pass the limit, in which case it is not counted.
  """
  def hit(member_id) when is_integer(member_id) do
    key = {:member, member_id}
    window = window_seconds()

    with :ok <- Limiter.hit(@table, key, window, @max_rows),
         true <- Limiter.count(@table, key, window, 2) <= per_member() do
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

  defp window_seconds, do: config(:window_seconds, 10)
  defp per_member, do: config(:per_member, 20)

  defp config(key, default) do
    :techat |> Application.get_env(__MODULE__, []) |> Keyword.get(key, default)
  end
end
