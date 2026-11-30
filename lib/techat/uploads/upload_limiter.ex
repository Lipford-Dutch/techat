defmodule Techat.Uploads.UploadLimiter do
  @moduledoc """
  How many files one member may store: at most 100 in any 10 minutes,
  attachments and photos together, set by `:per_member` and
  `:window_seconds` under this module in the config. The table is a
  `Techat.Limiter`, counted like `Techat.Chat.PostLimiter`.
  """

  alias Techat.Limiter

  @table __MODULE__
  @max_rows 100_000

  @doc false
  def child_spec(_opts), do: Limiter.child_spec(name: @table, window: &window_seconds/0)

  @doc """
  Counts `count` files stored by the member. `:ok`, or `{:error,
  :uploads_too_fast}` when that would pass the limit, in which case none
  is counted.
  """
  def hit(member_id, count) when is_integer(member_id) and is_integer(count) and count >= 0 do
    key = {:member, member_id}
    window = window_seconds()

    with :ok <- Limiter.hit(@table, key, window, @max_rows, count),
         true <- Limiter.count(@table, key, window, 2) <= per_member() do
      :ok
    else
      :full ->
        {:error, :uploads_too_fast}

      false ->
        Limiter.unhit(@table, key, window, count)
        {:error, :uploads_too_fast}
    end
  end

  @doc "Takes back `count` files counted by `hit/2`."
  def unhit(member_id, count) when is_integer(member_id) and is_integer(count) do
    Limiter.unhit(@table, {:member, member_id}, window_seconds(), count)
  end

  @doc "Forgets every count. For tests."
  def reset, do: Limiter.reset(@table)

  @doc false
  def window_seconds, do: config(:window_seconds, 600)

  defp per_member, do: config(:per_member, 100)

  defp config(key, default) do
    :techat |> Application.get_env(__MODULE__, []) |> Keyword.get(key, default)
  end
end
