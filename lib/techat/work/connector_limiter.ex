defmodule Techat.Work.ConnectorLimiter do
  @moduledoc """
  How much connectors may ask: 120 requests a minute per connector (the
  contract's limit, `:per_connector`) and 600 a minute across all of one
  person's connectors (`:per_person`), so making more connectors does not
  lift the limit far. The minute is a fixed window on the clock, so a
  refusal can say when to try again. A `Techat.Limiter` keyed by ids only.
  """

  alias Techat.Limiter

  @table __MODULE__
  @max_rows 100_000
  @window 60

  @doc false
  def child_spec(_opts), do: Limiter.child_spec(name: @table, window: fn -> @window end)

  @doc "Counts one request: `:ok`, or `{:error, retry_after_seconds}` past a limit."
  def hit(connector_id, member_id) when is_integer(connector_id) and is_integer(member_id) do
    with :ok <- count({:connector, connector_id}, config(:per_connector, 120)),
         :ok <- count({:person, member_id}, config(:per_person, 600)) do
      :ok
    else
      {:error, _} = error ->
        error
    end
  end

  defp count(key, max) do
    with :ok <- Limiter.hit(@table, key, @window, @max_rows),
         true <- Limiter.count(@table, key, @window) <= max do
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

  defp config(key, default) do
    :techat |> Application.get_env(__MODULE__, []) |> Keyword.get(key, default)
  end
end
