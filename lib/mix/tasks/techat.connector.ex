defmodule Mix.Tasks.Techat.Connector do
  @shortdoc "Makes, lists and revokes connector tokens"
  @moduledoc """
  A person's connectors (`tcc_` tokens) from the command line, the same as
  Connectors and tokens (`/settings/tokens`), so a computer with no browser
  can run the connector.

      mix techat.connector add --owner sam@example.com --name laptop
      mix techat.connector list --owner sam@example.com
      mix techat.connector revoke ID --owner sam@example.com

  `add` prints the token, and only the token, once. `list` prints one
  tab-separated line per connector: id, name, last check-in (`never`
  before the first) and the machine it last named (`-` for none). In a
  release: `techatctl connector`.
  """
  use Mix.Task

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.config")
    Techat.Release.run(["connector" | args]) |> Mix.Tasks.Techat.Agent.finish()
  end
end
