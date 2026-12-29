defmodule Techat.DocsTablesTest do
  # The Markdown tables in docs/ (CONFIG.md's list of settings above all):
  # a blank line inside a table ends it, and the rows after it render as a
  # paragraph of pipes. A row that starts a table must be a header, so the
  # line after it is the |---| separator.
  use ExUnit.Case, async: true

  @docs Path.wildcard(Path.expand("../../docs/**/*.md", __DIR__))

  test "the docs are found" do
    assert Enum.any?(@docs, &String.ends_with?(&1, "docs/CONFIG.md"))
  end

  test "no table row is cut off from its table by a blank line" do
    broken =
      for path <- @docs,
          {line, number} <- orphan_rows(File.read!(path)),
          do: "#{Path.relative_to(path, File.cwd!())}:#{number}: #{String.slice(line, 0, 60)}"

    assert broken == []
  end

  # Settings Docker leaves out on purpose: the image and compose.yml fix the
  # address, port and data folder, and the other two are for a server
  # started without Docker (.env.example, CONFIG.md).
  @not_in_compose ~w(TECHAT_BIND TECHAT_DATA TECHAT_LOCAL_SETUP TECHAT_STOP_ON_STDIN_CLOSE)

  test "compose.yml passes every documented setting on to techat" do
    root = Path.expand("../..", __DIR__)
    config = File.read!(Path.join(root, "docs/CONFIG.md"))
    [app_settings, _docker_only] = String.split(config, "\n## Docker only\n")

    documented =
      Regex.scan(~r/^\| `([A-Z][A-Z0-9_]+)` \|/m, app_settings, capture: :all_but_first)
      |> List.flatten()

    assert "TECHAT_AGENT_DISCOVERY" in documented

    passed =
      Regex.scan(
        ~r/^      ([A-Z][A-Z0-9_]+): \$\{/m,
        File.read!(Path.join(root, "compose.yml")),
        capture: :all_but_first
      )
      |> List.flatten()

    assert documented -- (passed ++ @not_in_compose) == []
  end

  # Lines that begin a table (a row after a line that is not a row) but are
  # not followed by a separator; fenced code is skipped.
  defp orphan_rows(text) do
    lines = text |> String.split("\n") |> Enum.with_index(1)

    {found, _fenced, _previous} =
      lines
      |> Enum.zip(tl(lines) ++ [{"", 0}])
      |> Enum.reduce({[], false, ""}, fn {{line, number}, {next, _}}, {found, fenced, previous} ->
        cond do
          String.starts_with?(line, "```") ->
            {found, not fenced, line}

          fenced ->
            {found, fenced, line}

          row?(line) and not row?(previous) and not separator?(next) ->
            {[{line, number} | found], fenced, line}

          true ->
            {found, fenced, line}
        end
      end)

    Enum.reverse(found)
  end

  defp row?(line), do: String.starts_with?(String.trim_leading(line), "|")
  defp separator?(line), do: String.trim(line) =~ ~r/\A\|[\s:|-]+\|\z/
end
