defmodule TechatWeb.ErrorJSON do
  @moduledoc """
  Errors for JSON requests (`/api`) that reach the endpoint's error
  rendering, in the API's one error shape (`TechatWeb.Api.Errors`), or
  the connector routes' `{"error": "..."}`.
  """

  def render(template, assigns) do
    status = template |> String.split(".") |> hd()
    message = Phoenix.Controller.status_message_from_template(template)

    case assigns do
      %{conn: conn} ->
        if TechatWeb.Api.Errors.connector_path?(conn),
          do: %{error: message},
          else: shaped(status, message)

      _ ->
        shaped(status, message)
    end
  end

  defp shaped(status, message) do
    %{
      error: %{
        code: code(status),
        message: message
      }
    }
  end

  defp code("400"), do: "bad_request"
  defp code("401"), do: "unauthorized"
  defp code("404"), do: "not_found"
  defp code("413"), do: "too_large"
  defp code("5" <> _), do: "server_error"
  defp code(_), do: "error"
end
