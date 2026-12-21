defmodule Mix.Tasks.Techat.Invite do
  @shortdoc "Prints a one-time invite link"
  @moduledoc """
  A one-time invite link, the same as Members makes: it works once, for 7
  days. A headless install brings in its first person with it, after the
  owner (`mix techat.owner`).

      mix techat.invite
      mix techat.invite --guest --rooms general,client-acme

  With `--guest`, the link makes a guest who lands in those rooms (by
  address) and sees only them and their direct messages. Prints only the
  link. In a release: `techatctl invite`.
  """
  use Mix.Task

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.config")
    Techat.Release.run(["invite" | args]) |> Mix.Tasks.Techat.Agent.finish()
  end
end
