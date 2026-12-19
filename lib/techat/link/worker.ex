defmodule Techat.Link.Worker do
  @moduledoc "Server-only outbox delivery, disconnect retries and periodic gap recovery."
  use GenServer
  import Ecto.Query
  alias Techat.{Link, Repo}
  alias Techat.Link.{Connection, Contract, Delivery, Events}
  alias Techat.Webhooks.Signature

  def start_link(_), do: GenServer.start_link(__MODULE__, nil)
  @impl true
  def init(_) do
    if Phoenix.Endpoint.server?(:techat, TechatWeb.Endpoint),
      do: Process.send_after(self(), :tick, 2000)

    {:ok, 0}
  end

  @impl true
  def handle_info(:tick, next) do
    now = System.system_time(:second)

    for c <- Repo.all(from c in Connection, where: c.status == "active" or c.retry_at <= ^now) do
      tick(c, now, now >= next)
    end

    Process.send_after(self(), :tick, 5000)
    {:noreply, if(now >= next, do: now + 60, else: next)}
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

    {delay, error} =
      case result do
        {:ok, _, _} -> {nil, nil}
        {:error, n, _} when n in [400, 401, 403] -> {nil, "HTTP #{n}"}
        other -> {retry(other, d.attempts), "Delivery failed"}
      end

    Repo.update_all(from(x in Delivery, where: x.id == ^d.id),
      set: [due: if(delay, do: System.system_time(:second) + delay), error: error],
      inc: [attempts: 1]
    )
  end

  defp retry(result, i) do
    case {Enum.at([60, 300, 1800, 7200, 21600, 43200], i), result} do
      {nil, _} ->
        nil

      {delay, {:error, n, {_, value}}} when n in [429, 503] ->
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
        if Contract.valid?("events-page", r) and
             Enum.all?(r["events"], &(Events.accept(c, &1) == :ok)),
           do: cursor(c, r["next_cursor"])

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
