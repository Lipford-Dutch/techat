defmodule Techat.Chat.PostLimiter do
  @moduledoc """
  How fast one member may post: at most 30 messages in any 10 seconds, set
  by `:per_member` and `:window_seconds` under this module in the config.
  The table is a `Techat.Limiter`; counting the previous window as well
  (a span of 2) makes the limit hold for any 10 seconds, not only for
  windows that start on the clock.
  """

  alias Techat.Limiter

  @table __MODULE__
  @max_rows 100_000

  @doc false
  def child_spec(_opts), do: Limiter.child_spec(name: @table, window: &window_seconds/0)

  @doc """
  Counts one post by the member. `:ok`, or `{:error, :too_fast}` when it
  would pass the limit, in which case it is not counted. The count is taken
  first and checked after, so two posts at once cannot both slip under it.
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

  @doc false
  def window_seconds, do: config(:window_seconds, 10)

  defp per_member, do: config(:per_member, 30)

  defp config(key, default) do
    :techat |> Application.get_env(__MODULE__, []) |> Keyword.get(key, default)
  end
end
