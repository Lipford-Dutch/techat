defmodule TechatWeb.Api.ConnectorController do
  @moduledoc """
  The connector routes of `docs/CONNECTOR-API.md`, for the connector
  token's person: take the next request (waiting a bounded time, for any
  of the person's agents or only those named in `agent_ids`), report it
  started, finished or declined, report progress while it runs, and read
  it. Errors are
  `{"error": "..."}`; a refused report is a 409 with the request as it
  stands under `work`.
  """
  use TechatWeb, :controller

  alias Techat.Work
  alias TechatWeb.Api.{ConnectorJSON, Errors}

  @int32 -2_147_483_648..2_147_483_647
  @max_agent_ids 100

  @doc """
  `GET /api/connector/work?wait=&agent_ids=`: 200 with the request and its
  claim, or 204. Without `agent_ids`, work for any of the person's agents.
  """
  def take(conn, params) do
    with {:ok, wait} <- wait(params["wait"]),
         {:ok, agent_ids} <- agent_ids(params) do
      case Work.take(conn.assigns.current_connector, wait, agent_ids) do
        {:ok, request, claim} -> json(conn, ConnectorJSON.work(request, claim))
        :none -> send_resp(conn, 204, "")
        {:error, :revoked} -> revoked(conn)
      end
    else
      {:error, message} -> unprocessable(conn, message)
    end
  end

  @doc "`GET /api/connector/work/:id`: the request as it stands, never with a claim."
  def show(conn, %{"id" => id}) do
    case Work.get_for_connector(conn.assigns.current_connector, id) do
      {:ok, request} -> json(conn, ConnectorJSON.work(request))
      {:error, _} -> Errors.not_found(conn)
    end
  end

  @doc """
  `POST /api/connector/work/:id/started` with `claim` and, optionally,
  `progress_interval_seconds`: how often this connector will report
  progress on it, which the server times silence from.
  """
  def started(conn, %{"id" => id} = params) do
    connector = conn.assigns.current_connector

    with {:ok, claim} <- claim(params),
         {:ok, interval} <- progress_interval(params) do
      answer(conn, Work.report_started(connector, id, claim, interval))
    else
      {:error, message} -> refuse_or_404(conn, connector, id, message)
    end
  end

  @doc "`POST /api/connector/work/:id/finished` with `claim` and `exit_status`."
  def finished(conn, %{"id" => id} = params) do
    connector = conn.assigns.current_connector

    with {:ok, claim} <- claim(params),
         {:ok, exit_status} <- exit_status(params) do
      answer(conn, Work.report_finished(connector, id, claim, exit_status))
    else
      {:error, message} -> refuse_or_404(conn, connector, id, message)
    end
  end

  @doc "`POST /api/connector/work/:id/declined` with `claim` and a `reason` code."
  def declined(conn, %{"id" => id} = params) do
    connector = conn.assigns.current_connector

    with {:ok, claim} <- claim(params),
         {:ok, code} <- decline_code(params) do
      answer(conn, Work.report_declined(connector, id, claim, code))
    else
      {:error, message} -> refuse_or_404(conn, connector, id, message)
    end
  end

  @doc """
  `POST /api/connector/work/:id/progress` with `claim`, `message` and
  optionally `kind`: 201 with the progress line as kept.
  """
  def progress(conn, %{"id" => id} = params) do
    connector = conn.assigns.current_connector

    with {:ok, claim} <- claim(params),
         {:ok, message} <- progress_message(params),
         {:ok, kind} <- progress_kind(params) do
      case Work.report_progress(connector, id, claim, kind, message) do
        {:ok, request} ->
          conn
          |> put_status(201)
          |> json(ConnectorJSON.progress(request))

        other ->
          answer(conn, other)
      end
    else
      {:error, message} -> refuse_or_404(conn, connector, id, message)
    end
  end

  # The token stopped working while the take waited: as the plug would say.
  defp revoked(conn) do
    conn
    |> put_resp_header("www-authenticate", ~s(Bearer realm="techat"))
    |> Errors.send_error(
      401,
      "unauthorized",
      "This connector token was revoked, or its person deactivated."
    )
  end

  defp answer(conn, {:ok, request}), do: json(conn, ConnectorJSON.work(request))

  defp answer(conn, {:conflict, message, request}) do
    conn
    |> put_status(409)
    |> json(%{error: message, work: ConnectorJSON.work(request)})
  end

  defp answer(conn, {:error, _}), do: Errors.not_found(conn)

  # A request this connector may not see is a 404 whatever the body holds.
  defp refuse_or_404(conn, connector, id, message) do
    case Work.get_for_connector(connector, id) do
      {:ok, _} -> unprocessable(conn, message)
      {:error, _} -> Errors.not_found(conn)
    end
  end

  defp unprocessable(conn, message), do: Errors.send_error(conn, 422, "invalid", message)

  ## Fields

  # `wait`: a whole number from 0; anything above the limit is the limit.
  defp wait(nil), do: {:ok, 0}

  defp wait(value) when is_binary(value) do
    cond do
      value =~ ~r/\A[0-9]+\z/ and byte_size(value) > 6 -> {:ok, Work.max_wait_seconds()}
      value =~ ~r/\A[0-9]+\z/ -> {:ok, min(String.to_integer(value), Work.max_wait_seconds())}
      value =~ ~r/\A-[0-9]+\z/ -> {:error, "wait must be 0 or more."}
      true -> {:error, "wait must be a whole number."}
    end
  end

  defp wait(_value), do: {:error, "wait must be a whole number."}

  # `agent_ids`: agent ids separated by commas. Absent means every agent.
  defp agent_ids(%{"agent_ids" => value}) when is_binary(value) do
    ids = String.split(value, ",")

    cond do
      not Enum.all?(ids, &(&1 =~ ~r/\A[0-9]{1,18}\z/)) ->
        {:error, "agent_ids must be agent ids separated by commas."}

      length(ids) > @max_agent_ids ->
        {:error, "agent_ids may name at most #{@max_agent_ids} agents."}

      true ->
        {:ok, ids |> Enum.map(&String.to_integer/1) |> Enum.uniq()}
    end
  end

  defp agent_ids(%{"agent_ids" => _}),
    do: {:error, "agent_ids must be agent ids separated by commas."}

  defp agent_ids(_params), do: {:ok, nil}

  # `message`: text with words in it, kept as one line, cut at the limit.
  defp progress_message(%{"message" => message}) when is_binary(message) do
    line =
      if String.valid?(message) do
        message
        |> String.replace(~r/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\s]+/u, " ")
        |> String.trim()
        |> String.slice(0, Work.progress_max())
        |> String.trim_trailing()
      else
        ""
      end

    if line == "",
      do: {:error, "message must be text with words in it."},
      else: {:ok, line}
  end

  defp progress_message(%{"message" => nil}), do: {:error, "message is required."}
  defp progress_message(%{"message" => _}), do: {:error, "message must be text."}
  defp progress_message(_params), do: {:error, "message is required."}

  defp progress_kind(%{"kind" => kind}) when is_binary(kind) do
    if kind in Work.progress_kinds(),
      do: {:ok, kind},
      else: {:error, "kind must be one of #{Enum.join(Work.progress_kinds(), ", ")}."}
  end

  defp progress_kind(%{"kind" => nil}), do: {:ok, hd(Work.progress_kinds())}

  defp progress_kind(%{"kind" => _}),
    do: {:error, "kind must be one of #{Enum.join(Work.progress_kinds(), ", ")}."}

  defp progress_kind(_params), do: {:ok, hd(Work.progress_kinds())}

  # `progress_interval_seconds`: optional, a whole number of seconds in range.
  defp progress_interval(%{"progress_interval_seconds" => nil}), do: {:ok, nil}

  defp progress_interval(%{"progress_interval_seconds" => n}) when is_integer(n) do
    range = Work.progress_interval_range()

    if n in range,
      do: {:ok, n},
      else: {:error, progress_interval_error(range)}
  end

  defp progress_interval(%{"progress_interval_seconds" => _}),
    do: {:error, progress_interval_error(Work.progress_interval_range())}

  defp progress_interval(_params), do: {:ok, nil}

  defp progress_interval_error(first..last//_),
    do: "progress_interval_seconds must be a whole number from #{first} to #{last}."

  defp claim(%{"claim" => claim}) when is_binary(claim) do
    if byte_size(claim) in 1..200 and String.valid?(claim),
      do: {:ok, claim},
      else: {:error, "claim must be the text the take gave."}
  end

  defp claim(%{"claim" => nil}), do: {:error, "claim is required."}
  defp claim(%{"claim" => _}), do: {:error, "claim must be text."}
  defp claim(_params), do: {:error, "claim is required."}

  defp exit_status(%{"exit_status" => n}) when is_integer(n) and n in @int32, do: {:ok, n}

  defp exit_status(%{"exit_status" => n}) when is_integer(n),
    do: {:error, "exit_status must fit in 32 bits."}

  defp exit_status(%{"exit_status" => nil}), do: {:error, "exit_status is required."}
  defp exit_status(%{"exit_status" => _}), do: {:error, "exit_status must be a whole number."}
  defp exit_status(_params), do: {:error, "exit_status is required."}

  defp decline_code(%{"reason" => code}) when is_binary(code) do
    if code in Work.decline_codes(),
      do: {:ok, code},
      else: {:error, "reason must be one of #{Enum.join(Work.decline_codes(), ", ")}."}
  end

  defp decline_code(%{"reason" => nil}), do: {:error, "reason is required."}

  defp decline_code(%{"reason" => _}),
    do: {:error, "reason must be one of #{Enum.join(Work.decline_codes(), ", ")}."}

  defp decline_code(_params), do: {:error, "reason is required."}
end
