defmodule Techat.Push.Holds do
  @moduledoc """
  Devices on hold: one whose push service did not answer in time is
  skipped for five minutes, then ten, doubling up to an hour, until a send
  to it succeeds. A host that hangs then costs one timeout per hold, not one
  per message. Kept in memory (an ETS table `Techat.Push.Outbox` owns), so
  a restart forgets them; separate from the week-long removal rule.
  """

  @table __MODULE__
  @first_seconds 5 * 60
  @longest_seconds 60 * 60

  @doc false
  def create_table, do: :ets.new(@table, [:named_table, :public, :set])

  @doc "True while the device is on hold."
  def held?(device_id, now \\ now()) do
    case :ets.lookup(@table, device_id) do
      [{_, until, _seconds}] -> now < until
      [] -> false
    end
  end

  @doc "Puts the device on hold, twice as long as last time (five minutes first, an hour at most)."
  def hold(device_id, now \\ now()) do
    seconds =
      case :ets.lookup(@table, device_id) do
        [{_, _until, previous}] -> min(previous * 2, @longest_seconds)
        [] -> @first_seconds
      end

    :ets.insert(@table, {device_id, now + seconds * 1000, seconds})
    seconds
  end

  @doc "A send went through: no hold any more."
  def clear(device_id), do: :ets.delete(@table, device_id)

  @doc "Forgets every hold. For tests."
  def reset, do: :ets.delete_all_objects(@table)

  defp now, do: System.monotonic_time(:millisecond)
end
