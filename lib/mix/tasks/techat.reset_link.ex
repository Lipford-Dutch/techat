defmodule Mix.Tasks.Techat.ResetLink do
  @shortdoc "Prints a one-time password reset link for a person"
  @moduledoc """
  A one-time password reset link for a person, the same as an owner makes
  on Members: it works once, for 24 hours, and earlier links for that
  person stop working. The shell is the authority, so this is how an owner
  who forgot their password gets back in.

      mix techat.reset_link --email sam@example.com

  Prints only the link. In a release: `techatctl reset-link`.
  """
  use Mix.Task

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.config")
    Techat.Release.run(["reset-link" | args]) |> Mix.Tasks.Techat.Agent.finish()
  end
end
