defmodule Mix.Tasks.Techat.Search.RebuildTest do
  use Techat.DataCase

  import ExUnit.CaptureIO

  alias Techat.Search
  alias Techat.Accounts.Scope

  defp rebuild, do: capture_io(fn -> Mix.Tasks.Techat.Search.Rebuild.run([]) end)

  test "rebuilds the index and says how many messages it indexed, in one line" do
    sam = member_fixture()
    room = room_fixture(sam)
    message_fixture(sam, room, "findable words")
    message_fixture(sam, room, "more words")
    Repo.query!("DELETE FROM messages_fts")
    assert {:ok, %{results: []}} = Search.search(Scope.for_member(sam), "findable")

    assert rebuild() == "Indexed 2 messages.\n"
    assert {:ok, %{results: [_]}} = Search.search(Scope.for_member(sam), "findable")
  end

  test "says message, not messages, for one and none" do
    assert rebuild() == "Indexed 0 messages.\n"
    sam = member_fixture()
    message_fixture(sam, room_fixture(sam), "alone")
    assert rebuild() == "Indexed 1 message.\n"
  end
end
