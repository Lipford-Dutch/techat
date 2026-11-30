defmodule Mix.Tasks.Techat.Agent do
  @shortdoc "Adds, lists and revokes agents on a headless install"
  @moduledoc """
  Agents from the command line, the same as the agents page.

      mix techat.agent add --owner sam@example.com --name Claude
      mix techat.agent list
      mix techat.agent revoke ID

  `add` makes an agent owned by the active person with that email and
  prints its token, and only its token, on one line of standard output, so
  a script can capture it (`TOKEN=$(mix techat.agent add ...)`). The token is
  never shown again. `list` prints one line per agent: id, name, owner's
  email and `active` or `revoked`, separated by tabs. `revoke` acts as the
  install's owner, who may revoke any agent. Anything refused exits 1 with
  the reason on standard error and nothing on standard output.
  """
  use Mix.Task

  import Ecto.Query, only: [from: 2]

  alias Techat.Repo
  alias Techat.Accounts.{Agents, Member, Scope}

  @impl Mix.Task
  def run(["add" | args]) do
    {opts, rest, invalid} = OptionParser.parse(args, strict: [owner: :string, name: :string])

    if invalid != [] or rest != [] or opts[:owner] == nil or opts[:name] == nil do
      Mix.raise("Usage: mix techat.agent add --owner EMAIL --name NAME")
    end

    start()

    owner =
      Repo.one(
        from(m in Member,
          where: m.email == ^opts[:owner] and m.kind == "person" and is_nil(m.deactivated_at)
        )
      ) || Mix.raise("No active person signs in with #{opts[:owner]}, so no agent was added.")

    case Agents.add_agent(Scope.for_member(owner), %{"name" => opts[:name]}) do
      {:ok, _agent, token} -> Mix.shell().info(token)
      {:error, %Ecto.Changeset{} = cs} -> Mix.raise("The agent was not added: #{errors(cs)}")
      {:error, _} -> Mix.raise("The agent was not added.")
    end
  end

  def run(["list"]) do
    start()
    scope = Scope.for_member(install_owner())

    for agent <- Agents.list_agents(scope) ++ Agents.list_other_agents(scope) do
      status = if agent.deactivated_at, do: "revoked", else: "active"
      owner = if agent.owner, do: agent.owner.email, else: "-"
      Mix.shell().info(Enum.join([agent.id, agent.name, owner, status], "\t"))
    end
  end

  def run(["revoke", id]) do
    start()

    case Agents.revoke_agent(Scope.for_member(install_owner()), id) do
      {:ok, agent} -> Mix.shell().info("Revoked #{agent.name} (#{agent.id}).")
      {:error, _} -> Mix.raise("No agent has the id #{id}, so nothing was revoked.")
    end
  end

  def run(_args) do
    Mix.raise("""
    Usage:
      mix techat.agent add --owner EMAIL --name NAME
      mix techat.agent list
      mix techat.agent revoke ID\
    """)
  end

  # The app starts silently: only this task's own lines reach standard
  # output (see `mix techat.owner`). A start that fails still raises.
  defp start do
    Logger.configure(level: :none)
    Mix.Task.run("app.start")
    Logger.configure(level: :warning)
  end

  defp install_owner do
    Repo.one(
      from(m in Member,
        where: m.role == "owner" and is_nil(m.deactivated_at),
        order_by: [asc: m.id],
        limit: 1
      )
    ) || Mix.raise("This install has no active owner yet. Run mix techat.owner first.")
  end

  defp errors(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, _opts} -> message end)
    |> Enum.map_join(" ", fn {field, messages} -> "#{field}: #{Enum.join(messages, " ")}" end)
  end
end
