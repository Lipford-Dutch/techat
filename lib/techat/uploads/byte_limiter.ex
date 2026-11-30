defmodule Techat.Uploads.ByteLimiter do
  @moduledoc """
  How many bytes one member may upload: at most `TECHAT_MAX_UPLOAD_MB_PER_HOUR`
  (500 MB by default) in any hour, attachments and photos together. Bytes
  count when an upload starts, sent or not, so files waiting in composers
  across all of a member's pages are bounded too. The table is a
  `Techat.Limiter`, counted like `Techat.Chat.PostLimiter`.
  """

  alias Techat.Limiter

  @table __MODULE__
  @max_rows 100_000

  @doc false
  def child_spec(_opts), do: Limiter.child_spec(name: @table, window: &window_seconds/0)

  @doc """
  Counts `bytes` for the member. `:ok`, or `{:error, :upload_bytes_exceeded}`
  when that would pass the limit, in which case nothing is counted.
  """
  def reserve(member_id, bytes) when is_integer(member_id) and is_integer(bytes) and bytes >= 0 do
    key = {:member, member_id}
    window = window_seconds()

    with :ok <- Limiter.hit(@table, key, window, @max_rows, bytes),
         true <- Limiter.count(@table, key, window, 2) <= max_bytes() do
      :ok
    else
      :full ->
        {:error, :upload_bytes_exceeded}

      false ->
        Limiter.unhit(@table, key, window, bytes)
        {:error, :upload_bytes_exceeded}
    end
  end

  def reserve(_member_id, _bytes), do: {:error, :upload_bytes_exceeded}

  @doc "Gives back bytes counted for an upload that was refused for another reason."
  def release(member_id, bytes) when is_integer(member_id) and is_integer(bytes) and bytes > 0,
    do: Limiter.unhit(@table, {:member, member_id}, window_seconds(), bytes)

  def release(_member_id, _bytes), do: :ok

  @doc "Forgets every count. For tests."
  def reset, do: Limiter.reset(@table)

  @doc false
  def window_seconds, do: 3600

  @doc "The limit in MB per hour."
  def max_mb do
    :techat
    |> Application.get_env(Techat.Uploads, [])
    |> Keyword.get(:max_upload_mb_per_hour, 500)
  end

  defp max_bytes, do: max_mb() * 1_000_000
end
