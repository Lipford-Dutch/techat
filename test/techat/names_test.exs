defmodule Techat.NamesTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset

  defp check(name) do
    {%{}, %{name: :string}}
    |> cast(%{"name" => name}, [:name])
    |> Techat.Names.validate(:name)
  end

  test "trims spaces and zero-width characters at the ends, keeps joiners inside" do
    assert get_change(check("\u200B\uFEFF Sam \u200D"), :name) == "Sam"
    assert get_change(check("👩\u200D💻 Dev"), :name) == "👩\u200D💻 Dev"
  end

  test "refuses blanks, control characters, bidi controls and names with nothing to read" do
    errors = fn name ->
      check(name).errors |> Keyword.get_values(:name) |> Enum.map(&elem(&1, 0))
    end

    assert errors.("\u200B") == ["Enter a name."]
    assert errors.("a\u0000b") == ["Remove the control characters."]
    assert errors.("a" <> <<0x202E::utf8>> <> "b") == ["Remove the invisible direction marks."]
    assert errors.("a" <> <<0x2066::utf8>> <> "b") == ["Remove the invisible direction marks."]
    assert errors.("...") == ["Use at least one letter, digit or emoji."]
    assert errors.(String.duplicate("a", 81)) == ["Use 80 characters or fewer."]
    assert errors.("李小龙") == []
    assert errors.("🚀") == []
  end
end
