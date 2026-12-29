defmodule Techat.ChatFixtures do
  @moduledoc "Rooms and messages for tests."

  alias Techat.{Chat, Repo}
  alias Techat.Accounts.Scope
  alias Techat.Chat.{Markdown, Message}

  @doc "A room made by `member` (who joins it). Attrs: name, kind."
  def room_fixture(member, attrs \\ %{}) do
    attrs =
      attrs
      |> Map.new(fn {k, v} -> {to_string(k), v} end)
      |> Map.put_new("name", "Room #{System.unique_integer([:positive])}")
      |> Map.put_new("kind", "open")

    {:ok, room} = Chat.create_room(Scope.for_member(member), attrs)
    room
  end

  @doc "A message posted by `member` in `room` through the context."
  def message_fixture(member, room, body \\ nil) do
    body = body || "Message #{System.unique_integer([:positive])}"
    {:ok, message} = Chat.create_message(Scope.for_member(member), room, %{"body" => body})
    message
  end

  @doc """
  Inserts `count` messages by `member` in one statement, one second apart and
  ending now, for history tests. Nothing is broadcast.
  """
  def many_messages(member, room, count) do
    now = DateTime.utc_now()

    rows =
      for n <- 1..count do
        body = "Message number #{n}"

        %{
          room_id: room.id,
          author_id: member.id,
          body: body,
          body_html: elem(Markdown.render(body, []), 0),
          inserted_at: DateTime.add(now, n - count, :second),
          updated_at: now
        }
      end

    # SQLite takes at most 32,766 values in one statement.
    rows |> Enum.chunk_every(4_000) |> Enum.each(&Repo.insert_all(Message, &1))
    :ok
  end
end
