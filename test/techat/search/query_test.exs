defmodule Techat.Search.QueryTest do
  use ExUnit.Case, async: true

  alias Techat.Search.Query

  describe "in: filters" do
    test "parses bare, capitalized, hash-prefixed and quoted room filters" do
      for {input, expected_filter} <- [
            {"in:general", "in:general"},
            {"in:General", "in:General"},
            {"in:#general", "in:#general"},
            {"in:#General", "in:#General"},
            {~s(in:"Room Name"), ~s(in:"Room Name")},
            {~s(in:"#Room Name"), ~s(in:"#Room Name")},
            {~s(in:#"Room Name"), ~s(in:#"Room Name")}
          ] do
        assert {:ok, %{filters: [^expected_filter], match: "", words: []}} = Query.parse(input),
               "failed for #{inspect(input)}"
      end
    end

    test "combines quoted and hash-prefixed in: filters with words and other filters" do
      assert {:ok, %{filters: [~s(in:"Launch Plan")], match: ~s("budget"), words: ["budget"]}} =
               Query.parse(~s(in:"Launch Plan" budget))

      assert {:ok,
              %{
                filters: [~s(from:"Rae Lee"), "in:#General", "has:file"],
                match: ~s("notes"),
                words: ["notes"]
              }} = Query.parse(~s(from:"Rae Lee" in:#General has:file notes))
    end

    test "normalizes room filter values by stripping quotes and a leading #" do
      assert Query.room_filter("in:general") == "general"
      assert Query.room_filter("in:General") == "General"
      assert Query.room_filter("in:#general") == "general"
      assert Query.room_filter(~s(in:"Room Name")) == "Room Name"
      assert Query.room_filter(~s(in:"#Room Name")) == "Room Name"
      assert Query.room_filter(~s(in:#"Room Name")) == "Room Name"
    end

    test "does not treat empty or unclosed in: forms as room filters" do
      for input <- ["in:", ~s(in:""), "in:#", ~s(in:"#"), ~s(in:"unclosed)] do
        assert {:ok, %{filters: []}} = Query.parse(input),
               "expected no filter for #{inspect(input)}"
      end
    end
  end
end
