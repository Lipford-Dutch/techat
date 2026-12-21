defmodule Techat.StdinWatch do
  @moduledoc """
  Stops techat when its standard input closes, for a server another program
  started and must not outlive (the desktop app's local workspace).

  The desktop app starts the server with standard input as a pipe it holds
  open and never writes to. When the app ends, however it ends (a quit, a
  crash, a `kill -9`), the operating system closes that pipe, this process
  reads end of file and stops the node with `System.stop/1`, so the
  database and the data folder's lock are let go of cleanly.

  Started only when `TECHAT_STOP_ON_STDIN_CLOSE=true` (see docs/CONFIG.md):
  Docker, `mix phx.server` and a release started by hand never read their
  standard input here.
  """

  use Task, restart: :transient

  require Logger

  @doc """
  The children to start: this watcher when `config :techat,
  :stop_on_stdin_close` is true, else none.
  """
  def children do
    if Application.get_env(:techat, :stop_on_stdin_close, false), do: [__MODULE__], else: []
  end

  @doc """
  Reads `:device` (standard input by default) until it ends, then calls
  `:stop` (by default `System.stop(0)`).
  """
  def start_link(opts \\ []) do
    device = Keyword.get(opts, :device, :stdio)
    stop = Keyword.get(opts, :stop, fn -> System.stop(0) end)
    Task.start_link(__MODULE__, :run, [device, stop])
  end

  @doc false
  def run(device, stop) do
    case IO.binread(device, :line) do
      data when is_binary(data) ->
        # Nothing is ever written to the pipe; anything that is, is ignored.
        run(device, stop)

      _eof_or_error ->
        Logger.notice(
          "Standard input closed: the program that started techat has ended, so techat stops."
        )

        stop.()
    end
  end
end
