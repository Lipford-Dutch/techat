defmodule Mix.Tasks.Techat.Agent do
  @shortdoc "Adds, lists and revokes agents on a headless install"
  @moduledoc """
  Agents from the command line, the same as the agents page.

      mix techat.agent add --owner sam@example.com --name Claude
      mix techat.agent token add ID --owner EMAIL --name NAME
      mix techat.agent token list ID --owner EMAIL
      mix techat.agent token revoke ID TOKEN_ID --owner EMAIL
      mix techat.agent list
      mix techat.agent revoke ID

  `add` makes an agent owned by the active person with that email and
  prints its token, and only its token, on one line of standard output, so
  a script can capture it (`TOKEN=$(mix techat.agent add ...)`). The token is
  never shown again. `list` prints one line per agent: id, name, owner's
  email and `active` or `revoked`, separated by tabs. `revoke` acts as the
  install's owner, who may revoke any agent. Anything refused exits 1 with
  the reason on standard error and nothing on standard output. In a
  release: `techatctl agent` (`Techat.Release`).
  """
  use Mix.Task

  alias Techat.Release

  @impl Mix.Task
  def run(["add" | args]) do
    {opts, rest, invalid} = OptionParser.parse(args, strict: [owner: :string, name: :string])

    if invalid != [] or rest != [] or opts[:owner] == nil or opts[:name] == nil do
      Mix.raise("Usage: mix techat.agent add --owner EMAIL --name NAME")
    end

    Mix.Task.run("app.config")
    Release.add_agent(opts[:owner], opts[:name]) |> finish()
  end

  def run(["token" | _] = args) do
    Mix.Task.run("app.config")
    Release.run(["agent" | args]) |> finish()
  end

  def run(["list"]) do
    Mix.Task.run("app.config")
    Release.list_agents() |> finish()
  end

  def run(["revoke", id]) do
    Mix.Task.run("app.config")
    Release.revoke_agent(id) |> finish()
  end

  def run(_args) do
    Mix.raise("""
    Usage:
      mix techat.agent add --owner EMAIL --name NAME
      mix techat.agent token add ID --owner EMAIL --name NAME
      mix techat.agent token list ID --owner EMAIL
      mix techat.agent token revoke ID TOKEN_ID --owner EMAIL
      mix techat.agent list
      mix techat.agent revoke ID\
    """)
  end

  @doc false
  # Prints a `Techat.Release` answer, or raises with its reason (exit 1).
  def finish({:ok, ""}), do: :ok
  def finish({:ok, text}), do: Mix.shell().info(text)
  def finish({:note, text}), do: Mix.shell().error(text)
  def finish({:usage, text}), do: Mix.raise(text)
  def finish({:error, reason}), do: Mix.raise(reason)
  # `Techat.Release.stoppable/2`, when a process it was linked to took it along.
  def finish({1, :stderr, text}), do: Mix.raise(text)
end
