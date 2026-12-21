defmodule Mix.Tasks.Techat.Outbound do
  @shortdoc "Shows, pauses or resumes outbound webhooks and push notifications"
  @moduledoc """
      mix techat.outbound status
      mix techat.outbound pause
      mix techat.outbound resume

  A restore pauses outbound webhooks and push notifications so a restored
  copy never fires into sibling apps or onto the original's devices;
  `resume` turns them back on. In a release:
  `techatctl outbound`.
  """
  use Mix.Task

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.config")
    Techat.Release.run(["outbound" | args]) |> Mix.Tasks.Techat.Agent.finish()
  end
end
