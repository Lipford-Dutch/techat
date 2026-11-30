defmodule TechatWeb.MessageEntriesTest do
  use ExUnit.Case, async: true

  alias TechatWeb.MessageEntries

  defp msg(id, author_id, at), do: %{id: id, author_id: author_id, inserted_at: at}

  test "a new group starts with a new author, after five minutes, or on a new day" do
    messages = [
      msg(1, 1, ~U[2026-11-30 10:00:00Z]),
      msg(2, 1, ~U[2026-11-30 10:05:00Z]),
      msg(3, 1, ~U[2026-11-30 10:10:01Z]),
      msg(4, 2, ~U[2026-11-30 10:10:02Z]),
      msg(5, 2, ~U[2026-12-01 00:00:01Z])
    ]

    entries = MessageEntries.build(messages, nil, "Etc/UTC")
    assert Enum.map(entries, & &1.head?) == [true, false, true, true, true]
    assert Enum.map(entries, & &1.day) == [~D[2026-11-30], nil, nil, nil, ~D[2026-12-01]]
  end

  test "the day follows the viewer's zone" do
    previous = msg(1, 1, ~U[2026-11-30 04:58:00Z])
    message = msg(2, 1, ~U[2026-11-30 05:01:00Z])

    # In New York these straddle midnight; in UTC they do not.
    assert %{day: ~D[2026-11-30], head?: true} =
             MessageEntries.entry(message, previous, "America/New_York")

    assert %{day: nil, head?: false} = MessageEntries.entry(message, previous, "Etc/UTC")
  end
end
