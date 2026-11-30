defmodule TechatWeb.Api.ConnectorController do
  @moduledoc """
  The connector routes of `docs/CONNECTOR-API.md`, for the connector
  token's person: take the next request (waiting a bounded time), report
  it started, finished or declined, and read it. Errors are
  `{"error": "..."}`; a refused report is a 409 with the request as it
  stands under `work`.
  """
  use TechatWeb, :controller

  alias Techat.Work
  alias TechatWeb.Api.{ConnectorJSON, Errors}

  @int32 -2_147_483_648..2_147_483_647

  @doc "`GET /api/connector/work?wait=`: 200 with the request and its claim, or 204."
  def take(conn, params) do
    with {:ok, wait} <- wait(params["wait"]) do
      case Work.take(conn.assigns.current_connector, wait) do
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

  @doc "`POST /api/connector/work/:id/started` with `claim`."
  def started(conn, %{"id" => id} = params) do
    connector = conn.assigns.current_connector

    with {:ok, claim} <- claim(params) do
      answer(conn, Work.report_started(connector, id, claim))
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
