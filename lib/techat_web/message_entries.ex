defmodule TechatWeb.MessageEntries do
  @moduledoc """
  How a room's messages are laid out: each message becomes an entry that
  says whether it starts a group (a new author, more than five minutes since
  the one before, or a new day) and whether a day separator goes above it.
  The room page streams entries, so it needs only the message before each one,
  never the whole history.
  """

  alias TechatWeb.Times

  @group_gap_seconds 5 * 60

  @doc "Entries for a run of messages, oldest first; `previous` is the message before the first."
  def build(messages, previous, zone) do
    {entries, _} =
      Enum.map_reduce(messages, previous, fn message, previous ->
        {entry(message, previous, zone), message}
      end)

    entries
  end

  @doc "The entry for one message, given the message before it (or nil)."
  def entry(message, previous, zone, extra \\ %{}) do
    day = Times.local_date(message.inserted_at, zone)
    new_day? = is_nil(previous) or Times.local_date(previous.inserted_at, zone) != day

    Map.merge(
      %{
        id: message.id,
        message: message,
        day: if(new_day?, do: day),
        head?: new_day? or starts_group?(message, previous),
        editing?: false,
        edit_form: nil
      },
      extra
    )
  end

  defp starts_group?(_message, nil), do: true

  defp starts_group?(message, previous) do
    message.author_id != previous.author_id or
      Map.get(message, :work_label) != Map.get(previous, :work_label) or
      DateTime.diff(message.inserted_at, previous.inserted_at) > @group_gap_seconds
  end
end
