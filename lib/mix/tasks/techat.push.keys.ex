defmodule Mix.Tasks.Techat.Push.Keys do
  @shortdoc "Prints the install's push public key, or replaces the key pair"
  @moduledoc """
  Prints the public half of the install's own push key pair (VAPID), which
  techat made on its first start and keeps in the data folder:

      mix techat.push.keys

  With `--rotate` it makes a new key pair. Every device was subscribed with
  the old public key and cannot be sent to with the new one, so every
  device is removed too and the task says how many; each person turns
  notifications on again on each device.

      mix techat.push.keys --rotate

  The private key is never printed. In a release: `techatctl push-keys`.
  """
  use Mix.Task

  @impl Mix.Task
  def run(args) do
    {opts, rest, invalid} = OptionParser.parse(args, strict: [rotate: :boolean])

    if invalid != [] or rest != [] do
      Mix.raise("Usage: mix techat.push.keys [--rotate]")
    end

    Mix.Task.run("app.config")
    Techat.Release.push_keys(opts[:rotate] == true) |> Mix.Tasks.Techat.Agent.finish()
  end
end
