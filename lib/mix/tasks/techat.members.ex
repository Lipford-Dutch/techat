defmodule Mix.Tasks.Techat.Members do
  @shortdoc "Lists people, deactivates and reactivates them, and changes owners and guests"
  @moduledoc """
  People from the command line, by the same rules as Members:

      mix techat.members list
      mix techat.members deactivate --email sam@example.com
      mix techat.members reactivate --email sam@example.com
      mix techat.members owner --email sam@example.com
      mix techat.members member --email sam@example.com
      mix techat.members guest --email sam@example.com

  `list` prints one tab-separated line per person: id, name, email, role
  (`owner`, `member` or `guest`) and state (`active` or `deactivated`).
  Deactivating signs a person out and revokes their personal access tokens
  and connectors. `owner` makes them an owner; `member` makes a guest a
  member, or takes the owner role away; `guest` makes a member a guest, who
  sees only the rooms they are in (never someone with agents).
  The last active owner is never deactivated or made a member. In a
  release: `techatctl members`.
  """
  use Mix.Task

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.config")
    Techat.Release.run(["members" | args]) |> Mix.Tasks.Techat.Agent.finish()
  end
end
