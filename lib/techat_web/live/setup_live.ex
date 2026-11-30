defmodule TechatWeb.SetupLive do
  @moduledoc """
  First run: creates the owner on an install with no members, then signs them
  in. Answers 404 once any member exists.
  """
  use TechatWeb, :live_view

  alias TechatWeb.FormParams

  alias Techat.Accounts

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Set up techat", trigger_submit: false)
     |> assign_form(Accounts.change_registration())}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.signed_out flash={@flash} title="Set up techat">
      <:subtitle>Create the owner account. The owner invites everyone else.</:subtitle>
      <.form
        for={@form}
        id="setup-form"
        action={~p"/sign-in"}
        method="post"
        phx-change="validate"
        phx-submit="save"
        phx-trigger-action={@trigger_submit}
      >
        <.registration_fields form={@form} />
        <.button variant="primary" class="btn btn-primary w-full" phx-disable-with="Creating…">
          Create the owner and sign in
        </.button>
      </.form>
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

    case Accounts.create_first_owner(params) do
      {:ok, _owner} ->
        {:noreply, assign(socket, trigger_submit: true)}

      {:error, :already_set_up} ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           "The owner was already created. Sign in, or ask the owner for an invite."
         )
         |> redirect(to: ~p"/sign-in")}

      {:error, changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp assign_form(socket, changeset), do: assign(socket, form: to_form(changeset, as: "member"))
end
