defmodule TechatWeb.InviteLive do
  @moduledoc """
  Joining with an invite link: name, email and password, then signed in.
  A guest's link says so, and names the rooms they land in. A used,
  expired or revoked link shows a plain message.
  """
  use TechatWeb, :live_view

  alias TechatWeb.FormParams

  alias Techat.Accounts
  alias Techat.Accounts.Invites

  @impl true
  def mount(params, _session, socket) do
    token = params["token"]
    invite = Invites.get_pending(token)

    {:ok,
     socket
     |> assign(
       page_title: "Join techat",
       token: token,
       valid?: invite != nil,
       guest_rooms: if(invite && invite.role == "guest", do: Invites.invite_rooms(invite)),
       trigger_submit: false
     )
     |> assign_form(Accounts.change_registration())}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.signed_out :if={@valid?} flash={@flash} title="Join techat">
      <:subtitle>Choose the name others see, and how you sign in.</:subtitle>
      <p :if={@guest_rooms} id="invite-guest" class="text-body">
        You are invited as a guest of {Enum.map_join(@guest_rooms, ", ", & &1.name)}. You will see only {if length(
                                                                                                              @guest_rooms
                                                                                                            ) ==
                                                                                                              1,
                                                                                                            do:
                                                                                                              "that room",
                                                                                                            else:
                                                                                                              "those rooms"} and your direct messages.
      </p>
      <.form
        for={@form}
        id="invite-form"
        action={~p"/sign-in"}
        method="post"
        phx-change="validate"
        phx-submit="save"
        phx-trigger-action={@trigger_submit}
      >
        <.registration_fields form={@form} />
        <.button variant="primary" class="btn btn-primary w-full" phx-disable-with="Joining…">
          Join and sign in
        </.button>
      </.form>
    </Layouts.signed_out>
    <Layouts.signed_out :if={!@valid?} flash={@flash} title="This invite link no longer works">
      <p id="invite-invalid" class="text-body">
        It has been used, has expired or was revoked. Ask an owner for a new link.
      </p>
      <.link navigate={~p"/sign-in"} class="link link-primary">Sign in</.link>
    </Layouts.signed_out>
    """
  end

  @impl true
  def handle_event("validate", params, socket) do
    params = FormParams.fields(params, "member")
    changeset = Accounts.change_registration(params)
    {:noreply, assign_form(socket, Map.put(changeset, :action, :validate))}
  end

  def handle_event("save", params, socket) do
    params = FormParams.fields(params, "member")

    case Invites.accept_invite(socket.assigns.token, params) do
      {:ok, _member} -> {:noreply, assign(socket, trigger_submit: true)}
      {:error, :invalid_invite} -> {:noreply, assign(socket, valid?: false)}
      {:error, changeset} -> {:noreply, assign_form(socket, changeset)}
    end
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp assign_form(socket, changeset), do: assign(socket, form: to_form(changeset, as: "member"))
end
