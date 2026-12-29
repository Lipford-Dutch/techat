defmodule TechatWeb.CoreComponentsTest do
  @moduledoc """
  `core_components.ex` came from the Phoenix generator with components no
  page used. A component there leaves with its last caller.
  """
  use ExUnit.Case, async: true

  test "every component in CoreComponents has a caller in lib" do
    names = for {name, %{kind: :def}} <- TechatWeb.CoreComponents.__components__(), do: name
    assert :icon in names

    source = Path.wildcard("lib/**/*.{ex,heex}") |> Enum.map_join("\n", &File.read!/1)
    assert Enum.reject(names, &used?(&1, source)) == []
  end

  test "the check sees each way to call a component, and only a call" do
    assert used?(:list, "<.list>")
    assert used?(:list, "<.list\n  id={@id}\n/>")
    assert used?(:list, "<TechatWeb.CoreComponents.list id=\"x\" />")
    assert used?(:list, "CoreComponents.list(assigns)")
    assert used?(:list, "&CoreComponents.list/1")

    refute used?(:list, "<ul class=\"list\"><.list_row /></ul>")
    refute used?(:list, "def list(assigns) do")
    refute used?(:list, ~s(@doc """\n  <.list>\n  """))
  end

  # `<.name`, `<Module.name`, `Module.name(` or `&name/1`, outside documentation.
  defp used?(name, source) do
    source = String.replace(source, ~r/@(module)?doc """.*?"""/s, "")

    source =~ ~r/<([A-Z][\w.]*)?\.#{name}(?![\w-])/ or
      source =~ ~r/CoreComponents\.#{name}\(/ or
      source =~ ~r/&([A-Z][\w.]*\.)?#{name}\/1/
  end
end
