defmodule Techat.Link.Worker do
  @moduledoc "Server-only outbox delivery, disconnect retries, periodic gap recovery and per-room preview refresh."
  use GenServer
  import Ecto.Query
  alias Techat.{Link, Repo}
  alias Techat.Link.{Connection, Contract, Delivery, Events, Rooms}
  alias Techat.Webhooks.Signature

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  def request_refresh(room) do
    if Process.whereis(__MODULE__) do
      GenServer.cast(__MODULE__, {:refresh_room, room})
    else
      :ok
    end
  end

  @impl true
  def init(_) do
    if Phoenix.Endpoint.server?(:techat, TechatWeb.Endpoint),
      do: Process.send_after(self(), :tick, 2000)

    {:ok, %{next: 0, refreshing: %{}, refs: %{}}}
  end

  @impl true
  def handle_cast({:refresh_room, room}, %{refreshing: refreshing, refs: refs} = state) do
    if Map.has_key?(refreshing, room.id) do
      {:noreply, state}
    else
      task =
        Task.Supervisor.async_nolink(Techat.Webhooks.Tasks, fn ->
          if Rooms.refresh(room) == :changed do
            Link.room_refreshed(room.id, :ok)
          end
        end)

      {:noreply,
       %{
         state
         | refreshing: Map.put(refreshing, room.id, task.ref),
           refs: Map.put(refs, task.ref, room.id)
       }}
    end
  end

  @impl true
  def handle_info({ref, _result}, %{refreshing: refreshing, refs: refs} = state)
      when is_reference(ref) do
    Process.demonitor(ref, [:flush])
    {room_id, refs} = Map.pop(refs, ref)
    {:noreply, %{state | refreshing: Map.delete(refreshing, room_id), refs: refs}}
  end

  def handle_info(
        {:DOWN, ref, :process, _pid, _reason},
        %{refreshing: refreshing, refs: refs} = state
      ) do
    {room_id, refs} = Map.pop(refs, ref)
    {:noreply, %{state | refreshing: Map.delete(refreshing, room_id), refs: refs}}
  end

  def handle_info(:tick, %{next: next} = state) do
    now = System.system_time(:second)

    for c <- Repo.all(from c in Connection, where: c.status == "active" or c.retry_at <= ^now) do
      tick(c, now, now >= next)
    end

    Process.send_after(self(), :tick, 5000)
    {:noreply, %{state | next: if(now >= next, do: now + 60, else: next)}}
  end

  def tick(%{status: "revoked"} = c, now, _) do
    result = if now < c.retry_until, do: Link.call(c, "DELETE", "/api/link/v1/connection")

    if now >= c.retry_until or match?({:ok, _, _}, result) or match?({:error, 401, _}, result) do
      Repo.update_all(from(x in Connection, where: x.id == ^c.id),
        set: [encrypted: nil, retry_at: nil]
      )
    else
      Repo.update_all(from(x in Connection, where: x.id == ^c.id), set: [retry_at: now + 300])
    end
  end

  def tick(%{status: "active"} = c, now, poll) do
    # Preserve create/delete ordering across retries.
    d =
      Repo.one(
        from d in Delivery,
          where: d.connection_id == ^c.id and not is_nil(d.due),
          order_by: d.id,
          limit: 1
      )

    if d && d.due <= now && active?(c), do: push(c, d)

    if poll and c.peer["app"] == "cairn" and Link.granted?(c, "events:read") and active?(c),
      do: pull(c)
  end

  def tick(_, _, _), do: :ok
  defp active?(c), do: Repo.get!(Connection, c.id).status == "active"

  defp push(c, d) do
    body = Jason.encode!(d.event)

    result =
      with {:ok, {_, creds}} <- Link.secrets(c) do
        headers =
          Signature.headers(
            creds["signing_secret"],
            d.event_id,
            System.system_time(:second),
            body
          )

        Link.call(c, "POST", "/api/link/v1/events", body, headers)
      end

    at = Link.now()

    {delay, error, succeeded?} =
      case result do
        {:ok, _, _} -> {nil, nil, true}
        {:error, n, _} when n in [400, 401, 403] -> {nil, "HTTP #{n}", false}
        other -> {retry(other, d.attempts), "Delivery failed", false}
      end

    Repo.update_all(from(x in Delivery, where: x.id == ^d.id),
      set: [
        due: if(delay, do: System.system_time(:second) + delay),
        error: error,
        attempted_at: at
      ],
      inc: [attempts: 1]
    )

    if succeeded? do
      Repo.update_all(from(x in Connection, where: x.id == ^c.id), set: [last_push_at: at])
    end

    Link.admin_changed(:ok)
  end

  defp retry(result, i) do
    case {Enum.at([60, 300, 1800, 7200, 21600, 43200], i), result} do
      {nil, _} ->
        nil

      {delay, {:error, n, %{retry_after: {_, value}}}} when n in [429, 503] ->
        case Integer.parse(value) do
          {seconds, ""} -> max(delay, min(seconds, 86400))
          _ -> delay
        end

      {delay, _} ->
        delay
    end
  end

  defp pull(c) do
    query = if c.cursor, do: "?after=" <> URI.encode_www_form(c.cursor), else: ""

    case Link.call(c, "GET", "/api/link/v1/events" <> query) do
      {:ok, 200, r} ->
        if Contract.valid?("events-page", r) do
          outcome =
            Enum.reduce_while(r["events"], :ok, fn event, :ok ->
              case Events.accept(c, event) do
                :ok ->
                  {:cont, :ok}

                {:error, :paused} ->
                  {:halt, :paused}

                :invalid_request ->
                  Events.skip(c, event)
                  {:cont, :ok}
              end
            end)

          if outcome == :ok do
            Repo.update_all(from(x in Connection, where: x.id == ^c.id),
              set: [cursor: r["next_cursor"], last_pull_at: Link.now()]
            )

            Link.admin_changed(:ok)
          end
        end

      {:error, 410, _} ->
        Repo.update_all(from(p in Link.Project, where: p.connection_id == ^c.id),
          set: [fetched: nil]
        )

        cursor(c, nil)

      _ ->
        :ok
    end
  end

  defp cursor(c, value),
    do: Repo.update_all(from(x in Connection, where: x.id == ^c.id), set: [cursor: value])
end
