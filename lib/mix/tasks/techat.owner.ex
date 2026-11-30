defmodule Mix.Tasks.Techat.Owner do
  @shortdoc "Creates the owner on a headless install"
  @moduledoc """
  Creates the owner on an install with no members, the same as the `/setup`
  page. The password is read from the first line of standard input, so it
  never appears in the shell history or the process list:

      printf '%s\\n' "$PASSWORD" | mix techat.owner --name "Sam" --email sam@example.com

  Exits 1 without changing anything when an owner already exists or the
  details are not valid.
  """
  use Mix.Task

  @impl Mix.Task
  def run(args) do
    {opts, _rest, invalid} = OptionParser.parse(args, strict: [name: :string, email: :string])

    if invalid != [] or opts[:name] == nil or opts[:email] == nil do
      Mix.raise("Usage: mix techat.owner --name NAME --email EMAIL (password on standard input)")
    end

    # Only this task's own line goes to the terminal. The app's start is
    # silent: in dev it would log about the file watcher, which this task
    # does not use. A start that fails still raises.
    Logger.configure(level: :none)
    Mix.Task.run("app.start")
    Logger.configure(level: :warning)

    password =
      case IO.read(:stdio, :line) do
        line when is_binary(line) ->
          String.trim_trailing(line, "\n") |> String.trim_trailing("\r")

        _ ->
          Mix.raise("Give the password on standard input.")
      end

    attrs = %{"name" => opts[:name], "email" => opts[:email], "password" => password}

    case Techat.Accounts.create_first_owner(attrs) do
      {:ok, owner} ->
        Mix.shell().info("Created the owner #{owner.name} <#{owner.email}>.")

      {:error, :already_set_up} ->
        Mix.raise("An owner already exists, so nothing was changed.")

      {:error, changeset} ->
        Mix.raise("The owner was not created: #{errors(changeset)}")
    end
  end

  defp errors(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, _opts} -> message end)
    |> Enum.map_join(" ", fn {field, messages} -> "#{field}: #{Enum.join(messages, " ")}" end)
  end
end
