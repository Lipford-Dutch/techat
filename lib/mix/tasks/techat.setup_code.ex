defmodule Mix.Tasks.Techat.SetupCode do
  @shortdoc "Prints a new one-time setup code for /setup"
  @moduledoc """
  A new one-time setup code for **Set up techat**, while there is no
  owner. It replaces the code the server printed to its log and works until
  the server next starts. Once an owner exists it refuses.

      mix techat.setup_code

  Prints the code on the first line. In a release: `techatctl setup-code`.
  """
  use Mix.Task

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.config")
    Techat.Release.run(["setup-code" | args]) |> Mix.Tasks.Techat.Agent.finish()
  end
end
