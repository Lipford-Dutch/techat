defmodule TechatWeb.MemberSessionController do
  @moduledoc """
  Sign-in and sign-out. These are plain HTTP requests, not LiveView events,
  because only an HTTP response can set the session cookie.
  """
  use TechatWeb, :controller

  alias Techat.Accounts
  alias TechatWeb.MemberAuth

  @invalid "That email and password do not match. Check both and try again."

  def create(conn, %{"member" => %{"email" => email, "password" => password}})
      when is_binary(email) and is_binary(password) do
    case Accounts.sign_in(email, password, address(conn)) do
      {:ok, member} ->
        MemberAuth.sign_in_member(conn, member)

      {:error, :rate_limited} ->
        failed(conn, email, "Too many sign-in attempts. Wait 15 minutes and try again.")

      {:error, :deactivated} ->
        failed(conn, email, "This account is deactivated. Ask the owner to reactivate it.")

      {:error, :invalid} ->
        failed(conn, email, @invalid)
    end
  end

  def delete(conn, _params) do
    MemberAuth.sign_out_member(conn)
  end

  # Keeps the typed email for the form; the password is never sent back.
  defp failed(conn, email, message) do
    conn
    |> put_flash(:error, message)
    |> put_flash(:email, String.slice(email, 0, 160))
    |> redirect(to: ~p"/sign-in")
  end

  defp address(conn), do: conn.remote_ip |> :inet.ntoa() |> to_string()
end
