defmodule TechatWeb.SignInLive do
  @moduledoc """
  Sign in with email and password. The form posts to
  `MemberSessionController`; a refusal comes back as the `:refusal` flash
  and shows above the button, with the email kept.
  """
  use TechatWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    email = Phoenix.Flash.get(socket.assigns.flash, :email)
    refusal = Phoenix.Flash.get(socket.assigns.flash, :refusal)
    form = to_form(%{"email" => email}, as: "member")
    {:ok, assign(socket, form: form, refusal: refusal, page_title: "Sign in")}
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  @impl true
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.signed_out flash={@flash} title="Sign in">
      <:subtitle>New here? Ask an owner for an invite link.</:subtitle>
      <.form for={@form} id="sign-in-form" action={~p"/sign-in"} method="post">
        <.input
          field={@form[:email]}
          type="email"
          label="Email"
          autocomplete="username"
          spellcheck="false"
          required
          phx-mounted={!@refusal && JS.focus()}
        />
        <.input
          field={@form[:password]}
          type="password"
          label="Password"
          autocomplete="current-password"
          required
          phx-mounted={@refusal && JS.focus()}
        />
        <.form_refusal id="sign-in-refusal" message={@refusal} />
        <.button variant="primary" class="btn btn-primary w-full">Sign in</.button>
      </.form>
      <p class="text-meta font-medium text-ink-muted">
        Forgot your password? Ask an owner for a reset link.
      </p>
    </Layouts.signed_out>
    """
  end
end
