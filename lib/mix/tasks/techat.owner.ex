defmodule Mix.Tasks.Techat.Owner do
  @shortdoc "Creates the owner on a headless install"
  @moduledoc """
  Creates the owner on an install with no members, the same as the `/setup`
  page. The password is read from the first line of standard input, so it
  never appears in the shell history or the process list:

      printf '%s\\n' "$PASSWORD" | mix techat.owner --name "Sam" --email sam@example.com

  Exits 1 without changing anything when an owner already exists or the
  details are not valid. In a release: `techatctl owner` (`Techat.Release`).
  """
  use Mix.Task

  @impl Mix.Task
  def run(args) do
    {opts, _rest, invalid} = OptionParser.parse(args, strict: [name: :string, email: :string])

    if invalid != [] or opts[:name] == nil or opts[:email] == nil do
      Mix.raise("Usage: mix techat.owner --name NAME --email EMAIL (password on standard input)")
    end

    Mix.Task.run("app.config")
    Techat.Release.start()

    password =
      case IO.read(:stdio, :line) do
        line when is_binary(line) ->
          String.trim_trailing(line, "\n") |> String.trim_trailing("\r")

        _ ->
          Mix.raise("Give the password on standard input.")
      end

    Techat.Release.create_owner(opts[:name], opts[:email], password)
    |> Mix.Tasks.Techat.Agent.finish()
  end
end
