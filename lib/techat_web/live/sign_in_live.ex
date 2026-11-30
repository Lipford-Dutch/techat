defmodule TechatWeb.SignInLive do
  @moduledoc "Sign in with email and password. The form posts to `MemberSessionController`."
  use TechatWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    email = Phoenix.Flash.get(socket.assigns.flash, :email)
    form = to_form(%{"email" => email}, as: "member")
    {:ok, assign(socket, form: form, page_title: "Sign in")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.signed_out flash={@flash} title="Sign in">
      <:subtitle>New here? Ask the owner for an invite link.</:subtitle>
      <.form for={@form} id="sign-in-form" action={~p"/sign-in"} method="post">
        <.input
          field={@form[:email]}
          type="email"
          label="Email"
          autocomplete="username"
          spellcheck="false"
          required
          phx-mounted={JS.focus()}
        />
        <.input
          field={@form[:password]}
          type="password"
          label="Password"
          autocomplete="current-password"
          required
        />
        <.button variant="primary" class="btn btn-primary w-full">Sign in</.button>
      </.form>
      <p class="text-meta font-medium text-ink-muted">
        Forgot your password? Ask the owner for a reset link.
      </p>
    </Layouts.signed_out>
    """
  end
end
