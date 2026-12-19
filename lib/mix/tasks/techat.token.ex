defmodule Mix.Tasks.Techat.Token do
  @shortdoc "Makes, lists, rotates and revokes personal access tokens"
  @moduledoc """
  A person's personal access tokens (`tcp_`) from the command line, the
  same as the profile page.

      mix techat.token add --owner sam@example.com --name ci [--scopes read,write]
      mix techat.token list --owner sam@example.com
      mix techat.token rotate TOKEN_ID --owner sam@example.com
      mix techat.token revoke TOKEN_ID --owner sam@example.com

  `add` and `rotate` print the token, and only the token, once. Scopes are
  `read`, `write`, `admin` (owners only) and `start_agents`; `read,write`
  when left out, never `admin` or `start_agents` unless named. In a release:
  `techatctl token`.
  """
  use Mix.Task

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.config")
    Techat.Release.run(["token" | args]) |> Mix.Tasks.Techat.Agent.finish()
  end
end
