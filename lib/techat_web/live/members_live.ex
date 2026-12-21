defmodule TechatWeb.MembersLive do
  @moduledoc """
  The owners' members page: members and pending invites, deactivate and
  reactivate, make owner and remove owner, one-time reset links, and new
  invite links. Anyone but an active owner gets 404 (see the
  `:require_owner` hook in the router), and the page closes the moment its
  member stops being an owner.
  """
  use TechatWeb, :live_view

  alias Techat.Accounts.{Admin, Invites}
  alias TechatWeb.Times

  @impl true
  def mount(_params, _session, socket) do
    {zone, clock} =
      if connected?(socket),
        do: Times.from_connect_params(get_connect_params(socket)),
        else: Times.from_connect_params(nil)

    {:ok, assign(socket, page_title: "Members", new_link: nil, zone: zone, clock: clock)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    page = TechatWeb.FormParams.page(params)

    {:noreply, socket |> assign(page: page) |> load()}
  end

  defp load(socket) do
    scope = socket.assigns.current_scope

    with {:ok, members, more?} <- Admin.list_members(scope, socket.assigns.page),
         {:ok, invites} <- Invites.list_pending(scope) do
      assign(socket,
        members: members,
        more?: more?,
        invites: invites,
        owner_count: Admin.active_owner_count()
      )
    else
      # No longer an active owner (deactivated a moment ago): leave the page.
      {:error, :not_found} -> push_navigate(socket, to: ~p"/")
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rooms={@sidebar_rooms}
      threads_unread={@sidebar_threads_unread}
      sidebar={@sidebar}
      presence={@presence}
      update_ready={@update_ready?}
    >
      <:header>
        <h1 class="text-title font-semibold">Members</h1>
      </:header>
      <.one_time_link :if={@new_link} id="new-link" link={@new_link} />

      <section aria-labelledby="invite-heading" class="space-y-3">
        <h2 id="invite-heading" class="text-author font-semibold">Invite someone</h2>
        <p class="text-meta font-medium text-ink-muted">
          A link works once and for 7 days. Send it to one person yourself; techat sends no email.
        </p>
        <.button id="create-invite" variant="primary" phx-click="create_invite">
          Create invite link
        </.button>
      </section>

      <section aria-labelledby="members-heading" class="space-y-2">
        <h2 id="members-heading" class="text-author font-semibold">People</h2>
        <ul id="members" class="divide-y divide-line">
          <li
            :for={member <- @members}
            id={"member-#{member.id}"}
            class="flex flex-wrap items-center gap-3 py-3"
          >
            <.avatar member={member} size="message" decorative />
            <div class="min-w-0 flex-1">
              <p class="truncate text-author font-semibold">
                {member.name}
                <span :if={member.role == "owner"} class="badge badge-sm badge-ghost">owner</span>
              </p>
              <p class="truncate text-meta font-medium text-ink-muted">
                {member.email}
                <span :if={member.deactivated_at}>· deactivated</span>
              </p>
            </div>
            <div class="flex flex-wrap gap-2">
              <.button
                :if={member.id == @current_scope.member.id and @owner_count > 1}
                id="remove-own-owner"
                phx-click="remove_owner"
                phx-value-id={member.id}
                data-confirm="Stop being an owner? You stay a member, but you can no longer invite or deactivate people, manage connections or make others owners. Your tokens lose admin."
                class="btn btn-sm btn-error btn-outline"
              >
                Remove owner<span class="sr-only"> from yourself</span>
              </.button>
              <%= if member.id != @current_scope.member.id do %>
                <.button
                  :if={is_nil(member.deactivated_at)}
                  phx-click="reset_link"
                  phx-value-id={member.id}
                  class="btn btn-sm"
                >
                  Make reset link<span class="sr-only"> for {member.name}</span>
                </.button>
                <.button
                  :if={is_nil(member.deactivated_at) and member.role != "owner"}
                  phx-click="make_owner"
                  phx-value-id={member.id}
                  data-confirm={"Make #{member.name} an owner? #{member.name} will be able to invite and deactivate people, manage connections and make others owners."}
                  class="btn btn-sm"
                >
                  Make owner<span class="sr-only">{member.name}</span>
                </.button>
                <.button
                  :if={member.role == "owner" and (member.deactivated_at || @owner_count > 1)}
                  phx-click="remove_owner"
                  phx-value-id={member.id}
                  data-confirm={"Take the owner role from #{member.name}? They stay a member, but can no longer invite or deactivate people, manage connections or make others owners. Their tokens lose admin."}
                  class="btn btn-sm btn-error btn-outline"
                >
                  Remove owner<span class="sr-only"> from {member.name}</span>
                </.button>
                <.button
                  :if={is_nil(member.deactivated_at)}
                  phx-click="deactivate"
                  phx-value-id={member.id}
                  data-confirm={"Deactivate #{member.name}? They are signed out at once, and their personal access tokens and connectors are revoked."}
                  class="btn btn-sm btn-error btn-outline"
                >
                  Deactivate<span class="sr-only">{member.name}</span>
                </.button>
                <.button
                  :if={member.deactivated_at}
                  phx-click="reactivate"
                  phx-value-id={member.id}
                  class="btn btn-sm"
                >
                  Reactivate<span class="sr-only">{member.name}</span>
                </.button>
              <% end %>
            </div>
          </li>
        </ul>
        <.pagination
          prev_patch={if @page > 1, do: ~p"/members?page=#{@page - 1}"}
          next_patch={if @more?, do: ~p"/members?page=#{@page + 1}"}
          aria_label="Member pages"
        />
      </section>

      <section aria-labelledby="invites-heading" class="space-y-2">
        <h2 id="invites-heading" class="text-author font-semibold">Pending invites</h2>
        <p :if={@invites == []} class="text-meta font-medium text-ink-muted">No pending invites.</p>
        <ul id="invites" class="divide-y divide-line">
          <li
            :for={invite <- @invites}
            id={"invite-#{invite.id}"}
            class="flex items-center justify-between gap-3 py-3"
          >
            <span class="text-body">
              Made <time
                datetime={Times.iso(invite.inserted_at)}
                title={Times.full(invite.inserted_at, @zone, @clock)}
              >{Times.short(invite.inserted_at, @zone, @clock)}</time>,
              works until
              <time
                datetime={Times.iso(invite.expires_at)}
                title={Times.full(invite.expires_at, @zone, @clock)}
              >{Times.short(invite.expires_at, @zone, @clock)}</time>
            </span>
            <.button
              phx-click="revoke"
              phx-value-id={invite.id}
              data-confirm="Revoke this invite? Its link stops working."
              class="btn btn-sm btn-error btn-outline"
            >
              Revoke
            </.button>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :link, :map, required: true

  defp one_time_link(assigns) do
    ~H"""
    <div id={@id} class="space-y-2 rounded-md bg-base-200 p-3">
      <label for={"#{@id}-url"} class="text-meta font-medium">{@link.label}</label>
      <div class="flex gap-2">
        <input
          id={"#{@id}-url"}
          type="text"
          readonly
          value={@link.url}
          class="input w-full text-code font-mono"
        />
        <button
          type="button"
          class="btn"
          phx-click={JS.dispatch("techat:copy", to: "##{@id}-url") |> JS.show(to: "##{@id}-copied")}
        >
          Copy
        </button>
      </div>
      <p id={"#{@id}-copied"} class="hidden text-meta font-medium text-success" aria-live="polite">
        Copied.
      </p>
      <p class="text-meta font-medium text-ink-muted">
        This is the only time the link is shown. Copy it now.
      </p>
    </div>
    """
  end

  @impl true
  def handle_event("create_invite", _params, socket) do
    case Invites.create_invite(socket.assigns.current_scope) do
      {:ok, _invite, token} ->
        link = %{label: "Invite link", url: url(~p"/invite?token=#{token}")}
        {:noreply, socket |> assign(new_link: link) |> load()}

      {:error, :not_found} ->
        raise TechatWeb.NotFoundError
    end
  end

  def handle_event("revoke", %{"id" => id}, socket) do
    case Invites.revoke_invite(socket.assigns.current_scope, id) do
      :ok ->
        {:noreply,
         socket |> put_flash(:info, "Invite revoked. Its link no longer works.") |> load()}

      {:error, :not_found} ->
        {:noreply,
         socket |> put_flash(:error, "That invite is already used or revoked.") |> load()}
    end
  end

  def handle_event("deactivate", %{"id" => id}, socket) do
    case Admin.deactivate_member(socket.assigns.current_scope, id) do
      {:ok, member} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "#{member.name} is deactivated and signed out. Their personal access tokens and connectors are revoked."
         )
         |> load()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
    end
  end

  def handle_event("reactivate", %{"id" => id}, socket) do
    case Admin.reactivate_member(socket.assigns.current_scope, id) do
      {:ok, member} ->
        {:noreply, socket |> put_flash(:info, reactivated(member)) |> load()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
    end
  end

  def handle_event("make_owner", %{"id" => id}, socket) do
    case Admin.make_owner(socket.assigns.current_scope, id) do
      {:ok, member} ->
        {:noreply, socket |> put_flash(:info, "#{member.name} is now an owner.") |> load()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
    end
  end

  def handle_event("remove_owner", %{"id" => id}, socket) do
    # Taking it from yourself closes this page (`TechatWeb.MemberAuth`).
    case Admin.remove_owner(socket.assigns.current_scope, id) do
      {:ok, member} ->
        {:noreply, socket |> put_flash(:info, "#{member.name} is no longer an owner.") |> load()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
    end
  end

  def handle_event("reset_link", %{"id" => id}, socket) do
    case Admin.create_reset_token(socket.assigns.current_scope, id) do
      {:ok, token} ->
        link = %{
          label: "Password reset link (works once, for 24 hours)",
          url: url(~p"/reset-password?token=#{token}")
        }

        {:noreply, assign(socket, new_link: link)}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
    end
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # What comes back on a reactivation, and what the person makes again.
  defp reactivated(member) do
    "#{member.name} can sign in again, and their agents' tokens work again. " <>
      "Personal access tokens and connectors were revoked; #{member.name} makes new ones on their profile."
  end

  defp error_message(:last_owner),
    do: "That is the last active owner. Make someone else an owner first."

  defp error_message(:self), do: "You cannot deactivate yourself."

  defp error_message(:deactivated),
    do: "That member is deactivated. Reactivate them first."

  defp error_message(_), do: "That member no longer exists. Reload the page."
end
