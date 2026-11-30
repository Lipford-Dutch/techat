defmodule TechatWeb.ErrorJSON do
  @moduledoc """
  Errors for JSON requests (`/api`) that reach the endpoint's error
  rendering, in the API's one error shape (`TechatWeb.Api.Errors`).
  """

  def render(template, _assigns) do
    status = template |> String.split(".") |> hd()

    %{
      error: %{
        code: code(status),
        message: Phoenix.Controller.status_message_from_template(template)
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
