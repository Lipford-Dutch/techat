defmodule TechatWeb.ResetPasswordLive do
  @moduledoc """
  Setting a new password with a one-time link from an owner or the terminal. Using the link
  ends the member's other sessions and signs them in.
  """
  use TechatWeb, :live_view

  alias TechatWeb.FormParams

  alias Techat.Accounts

  @impl true
  def mount(params, _session, socket) do
    token = params["token"]
    member = Accounts.get_member_by_reset_token(token)

    {:ok,
     socket
     |> assign(page_title: "Choose a new password", token: token, member: member)
     |> assign(trigger_submit: false, refusal: nil, form: to_form(%{}, as: "member"))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.signed_out :if={@member} flash={@flash} title="Choose a new password">
      <:subtitle>For {@member.name}. Your other sessions end when you save.</:subtitle>
      <.form
        for={@form}
        id="reset-form"
        action={~p"/sign-in"}
        method="post"
        phx-change="validate"
        phx-submit="save"
        phx-trigger-action={@trigger_submit}
      >
        <input type="hidden" name="member[email]" value={@member.email} />
        <.input
          field={@form[:password]}
          type="password"
          label={"New password (at least #{Techat.Accounts.Member.password_min()} characters)"}
          autocomplete="new-password"
          required
        />
        <.form_refusal id="reset-refusal" message={@refusal} />
        <.button variant="primary" class="btn btn-primary w-full" phx-disable-with="Saving…">
          Save and sign in
        </.button>
      </.form>
    </Layouts.signed_out>
    <Layouts.signed_out :if={!@member} flash={@flash} title="This reset link no longer works">
      <p id="reset-invalid" class="text-body">
        It has been used or is more than 24 hours old. Ask an owner for a new one.
      </p>
      <.link navigate={~p"/sign-in"} class="link link-primary">Sign in</.link>
    </Layouts.signed_out>
    """
  end

  @impl true
  def handle_event("validate", params, socket) do
    params = FormParams.fields(params, "member")

    changeset =
      socket.assigns.member
      |> Techat.Accounts.Scope.for_member()
      |> Accounts.change_password(params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(changeset, as: "member"))}
  end

  def handle_event("save", params, socket) do
    params = FormParams.fields(params, "member")

    case Accounts.reset_password(socket.assigns.token, params) do
      {:ok, _member} ->
        {:noreply, assign(socket, trigger_submit: true)}

      {:error, :invalid_link} ->
        {:noreply, assign(socket, member: nil)}

      {:error, changeset} ->
        {:noreply,
         assign(socket,
           form: to_form(changeset, as: "member"),
           refusal: "Your password was not changed. Fix what is marked above and try again."
         )}
    end
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}
end
