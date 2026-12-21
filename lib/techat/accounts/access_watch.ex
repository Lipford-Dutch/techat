defmodule Techat.Accounts.AccessWatch do
  @moduledoc """
  Tells the running server's pages about a deactivation, a reactivation or
  an owner role changed by another process. `techatctl members ...` runs
  in its own process, so what `Techat.Accounts.Admin` broadcasts there
  never reaches this server's pages.

  Every `:every` milliseconds (10 seconds unless configured under this
  module) it asks the database, in one query, which people's rows changed
  since its last look, and tells each one's access topic
  (`Techat.Accounts.Admin.access_topic/1`). Each signed-in page rechecks
  its member (`TechatWeb.MemberAuth`): a deactivated person's pages go to
  sign-in, a former owner's owner pages close. A change made in this server
  is told at once as well; telling it twice changes nothing.

  A GenServer only so the timer lives as long as the app, like
  `Techat.Work.Sweeper`; a failed look is logged and the next one runs.
  """
  use GenServer

  import Ecto.Query, only: [from: 2]
  require Logger

  alias Techat.Accounts.{Admin, Member}
  alias Techat.Repo

  @doc false
  def start_link(opts) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc "How often it looks, in milliseconds."
  def every(opts \\ []) do
    Keyword.get_lazy(opts, :every, fn ->
      Application.get_env(:techat, __MODULE__, []) |> Keyword.get(:every, :timer.seconds(10))
    end)
  end

  @impl true
  def init(opts) do
    every = every(opts)
    schedule(every)
    {:ok, %{every: every, since: DateTime.utc_now(:second)}}
  end

  @impl true
  def handle_info(:look, %{every: every, since: since} = state) do
    # Timestamps have whole seconds, so the next look starts at this one's
    # second again (`>=`): a change made later in the same second is seen.
    now = DateTime.utc_now(:second)

    try do
      look(since)
      schedule(every)
      {:noreply, %{state | since: now}}
    rescue
      error ->
        Logger.warning("Access watch failed: #{Exception.message(error)}")
        schedule(every)
        {:noreply, state}
    end
  end

  @doc "Tells the access topic of every person whose row changed at or after `since`."
  def look(since) do
    from(m in Member, where: m.kind == "person" and m.updated_at >= ^since, select: m.id)
    |> Repo.all()
    |> Enum.each(&Admin.announce_access_change/1)
  end

  defp schedule(every), do: Process.send_after(self(), :look, every)
end
