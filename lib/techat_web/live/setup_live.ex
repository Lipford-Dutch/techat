defmodule TechatWeb.SetupLive do
  @moduledoc """
  First run: creates the owner on an install with no members, then signs them
  in. Answers 404 once any member exists.

  It also asks for the one-time setup code the server printed to its log
  (`Techat.Accounts.SetupCode`); `Techat.Accounts.create_first_owner/2`
  checks it. The only request that gives none comes from this machine
  (`TechatWeb.RemoteIp.local?/1`) to a server whose starter opted in with
  `TECHAT_LOCAL_SETUP=true`, read from the first HTTP request by
  `TechatWeb.MemberAuth.setup_session/1`.
  """
  use TechatWeb, :live_view

  alias TechatWeb.FormParams

  alias Techat.Accounts

  @impl true
  def mount(_params, session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Set up techat", trigger_submit: false)
     |> assign(
       local?: session["setup_local"] == true,
       address: session["setup_address"],
       code: "",
       code_error: nil,
       refusal: nil
     )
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
        <div :if={not @local?} id="setup-code-field">
          <.input
            id="setup_code"
            name="setup[code]"
            type="text"
            label="Setup code"
            value={@code}
            errors={List.wrap(@code_error)}
            autocomplete="off"
            spellcheck="false"
            required
          />
          <p class="-mt-1 mb-3 text-meta font-medium text-ink-muted">
            techat printed it to its log when it started: run
            <code class="text-code font-mono">docker compose logs techat</code>
            on its machine, or <code class="text-code font-mono">techatctl setup-code</code>
            for a new one. Or create the owner there with <code class="text-code font-mono">techatctl owner</code>.
          </p>
        </div>
        <.registration_fields form={@form} />
        <.form_refusal id="setup-refusal" message={@refusal} />
        <.button variant="primary" class="btn btn-primary w-full" phx-disable-with="Creating…">
          Create the owner and sign in
        </.button>
      </.form>
    </Layouts.signed_out>
    """
  end

  @impl true
  def handle_event("validate", params, socket) do
    member = FormParams.fields(params, "member")
    changeset = Accounts.change_registration(member)

    {:noreply,
     socket
     |> assign(code: code(params))
     |> assign_form(Map.put(changeset, :action, :validate))}
  end

  def handle_event("save", params, socket) do
    member = FormParams.fields(params, "member")
    socket = assign(socket, code: code(params), code_error: nil, refusal: nil)

    case Accounts.create_first_owner(member, access(socket)) do
      {:ok, _owner} ->
        {:noreply, assign(socket, trigger_submit: true)}

      {:error, :already_set_up} ->
        {:noreply,
         socket
         |> put_flash(
           :refusal,
           "The owner was already created. Sign in, or ask the owner for an invite."
         )
         |> redirect(to: ~p"/sign-in")}

      {:error, :setup_code} ->
        {:noreply,
         socket
         |> assign(
           code_error: "Check the code.",
           refusal:
             "That setup code is not right. Check the log, or run techatctl setup-code for a new one."
         )
         |> assign_form(Accounts.change_registration(member))}

      {:error, :rate_limited} ->
        {:noreply,
         socket
         |> assign(refusal: "Too many tries. Wait 15 minutes and try again.")
         |> assign_form(Accounts.change_registration(member))}

      {:error, changeset} ->
        {:noreply,
         socket
         |> assign(refusal: "The owner was not created. Fix what is marked above and try again.")
         |> assign_form(changeset)}
    end
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp access(%{assigns: %{local?: true}}), do: :local

  defp access(%{assigns: %{code: code, address: address}}) when is_binary(address),
    do: {:code, code, address}

  defp access(_socket), do: {:code, "", "unknown"}

  defp code(params), do: params |> FormParams.fields("setup") |> FormParams.text("code")

  defp assign_form(socket, changeset), do: assign(socket, form: to_form(changeset, as: "member"))
end
