defmodule TechatWeb.MembersLive do
  @moduledoc """
  The owners' members page: members and pending invites, deactivate and
  reactivate, make owner and remove owner, make guest and make member,
  one-time reset links, and new invite links for a member or a guest. Anyone but an active owner gets 404 (see the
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

    {:ok,
     assign(socket,
       page_title: "Members",
       new_link: nil,
       zone: zone,
       clock: clock,
       invite_role: "member",
       invite_for: "",
       invite_for_error: nil,
       guest_form: nil,
       local_links?: false
     )}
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
        invite_rooms: invite_room_names(scope, invites),
        guest_choices: Invites.guest_room_choices(scope),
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
        <span id="invite-desktop-app" phx-hook="DesktopApp" hidden></span>
        <h2 id="invite-heading" class="text-author font-semibold">Invite someone</h2>
        <p class="text-meta font-medium text-ink-muted">
          A link works once and for 7 days. Send it to one person yourself; techat sends no email.
        </p>
        <p :if={@local_links?} id="invite-local-only" class="text-meta font-medium">
          Links made here work only on this computer: this workspace runs on it and nowhere else.
        </p>
        <form id="invite-form" phx-change="invite_role" phx-submit="create_invite" class="space-y-3">
          <div class="flex flex-wrap items-start gap-x-6 gap-y-3">
            <div class="w-full max-w-xs space-y-1">
              <.field_label for="invite-for">Who is it for (optional)</.field_label>
              <input
                id="invite-for"
                type="text"
                name="for_name"
                value={@invite_for}
                maxlength={Invites.for_name_max()}
                autocomplete="off"
                placeholder="Sam"
                aria-describedby={@invite_for_error && "invite-for-error"}
                aria-invalid={@invite_for_error && "true"}
                class="input w-full"
              />
              <p
                :if={@invite_for_error}
                id="invite-for-error"
                class="text-meta font-medium text-error"
                role="alert"
              >
                {@invite_for_error}
              </p>
            </div>
            <fieldset class="space-y-1">
              <legend class="text-meta font-medium">They join as</legend>
              <label class="flex items-center gap-2 text-body">
                <input
                  type="radio"
                  name="role"
                  value="member"
                  class="radio radio-sm"
                  checked={@invite_role == "member"}
                /> Member
              </label>
              <label class="flex items-center gap-2 text-body">
                <input
                  type="radio"
                  name="role"
                  value="guest"
                  class="radio radio-sm"
                  checked={@invite_role == "guest"}
                /> Guest: sees only the rooms you choose
              </label>
            </fieldset>
          </div>
          <fieldset :if={@invite_role == "guest"} id="invite-rooms" class="space-y-1">
            <legend class="text-meta font-medium">Rooms they land in</legend>
            <p :if={@guest_choices == []} class="text-meta font-medium text-ink-muted">
              No rooms to choose. Make a room first.
            </p>
            <label :for={room <- @guest_choices} class="flex items-center gap-2 text-body">
              <input type="checkbox" name="room_ids[]" value={room.id} class="checkbox checkbox-sm" />
              {room.name}
            </label>
          </fieldset>
          <.button id="create-invite" variant="primary">
            Create invite link
          </.button>
        </form>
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
                <.role_badge member={member} />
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
                  :if={member.role == "member"}
                  phx-click="guest_form"
                  phx-value-id={member.id}
                  class="btn btn-sm"
                >
                  Make guest<span class="sr-only">{member.name}</span>
                </.button>
                <.button
                  :if={member.role == "guest"}
                  phx-click="make_member"
                  phx-value-id={member.id}
                  data-confirm={"Make #{member.name} a member? They will see and can join every open room, make rooms, add people and agents, and make tokens."}
                  class="btn btn-sm"
                >
                  Make member<span class="sr-only">{member.name}</span>
                </.button>
                <.button
                  :if={is_nil(member.deactivated_at) and member.role == "member"}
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
            <form
              :if={@guest_form && @guest_form.member.id == member.id}
              id="guest-form"
              phx-submit="make_guest"
              class="w-full space-y-2 rounded-md bg-base-200 p-3"
            >
              <input type="hidden" name="member_id" value={member.id} />
              <p class="text-body">
                As a guest, {member.name} sees only the rooms they are in and their direct messages. They can no longer browse, join or make rooms, add people, pin, add agents, make tokens or ask an agent to start. Their tokens and connectors are revoked.
              </p>
              <fieldset :if={@guest_form.rooms != []} class="space-y-1">
                <legend class="text-meta font-medium">Take them out of</legend>
                <label :for={room <- @guest_form.rooms} class="flex items-center gap-2 text-body">
                  <input
                    type="checkbox"
                    name="leave[]"
                    value={room.id}
                    class="checkbox checkbox-sm"
                  />
                  {room.name}
                </label>
              </fieldset>
              <div class="flex gap-2">
                <.button
                  class="btn btn-sm btn-primary"
                  data-confirm={"Make #{member.name} a guest? They keep only the rooms you left unticked and their direct messages."}
                >
                  Make guest
                </.button>
                <button type="button" phx-click="close_guest_form" class="btn btn-sm">
                  Cancel
                </button>
              </div>
            </form>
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
            <span class="min-w-0 text-body break-words">
              <span :if={invite.for_name} class="font-semibold">For {invite.for_name} ·</span>
              <span :if={invite.role == "guest"}>
                {guest_of(@invite_rooms[invite.id])} ·
              </span>
              <span :if={invite.role != "guest"}>Member ·</span>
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
      <label for={"#{@id}-url"} class="block text-meta font-medium break-words">{@link.label}</label>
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
          phx-click={JS.dispatch("techat:copy", to: "##{@id}-url", detail: %{note: "#{@id}-copied"})}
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
  def handle_event("invite_role", %{"role" => role} = params, socket)
      when role in ~w(member guest) do
    {:noreply, assign(socket, invite_role: role, invite_for: for_name_param(params))}
  end

  def handle_event("create_invite", params, socket) do
    role = if params["role"] == "guest", do: "guest", else: "member"
    room_ids = if is_list(params["room_ids"]), do: params["room_ids"], else: []
    for_name = if is_binary(params["for_name"]), do: params["for_name"]

    case Invites.create_invite(socket.assigns.current_scope,
           role: role,
           room_ids: room_ids,
           for_name: for_name
         ) do
      {:ok, invite, token} ->
        label = if invite.role == "guest", do: "Guest invite link", else: "Invite link"
        label = if invite.for_name, do: "#{label} for #{invite.for_name}", else: label
        link = %{label: label, url: url(~p"/invite?token=#{token}")}

        {:noreply,
         socket
         |> assign(new_link: link, invite_role: "member", invite_for: "", invite_for_error: nil)
         |> load()}

      {:error, {:for_name, message}} ->
        {:noreply, assign(socket, invite_for: for_name_param(params), invite_for_error: message)}

      {:error, :no_rooms} ->
        {:noreply, put_flash(socket, :error, "Choose at least one room for the guest.")}

      {:error, :not_found} ->
        raise TechatWeb.NotFoundError
    end
  end

  def handle_event("guest_form", %{"id" => id}, socket) do
    case Admin.guest_room_choices(socket.assigns.current_scope, id) do
      {:ok, rooms} ->
        member = Enum.find(socket.assigns.members, &(to_string(&1.id) == to_string(id)))

        if member,
          do: {:noreply, assign(socket, guest_form: %{member: member, rooms: rooms})},
          else: {:noreply, socket}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
    end
  end

  def handle_event("close_guest_form", _params, socket),
    do: {:noreply, assign(socket, guest_form: nil)}

  def handle_event("make_guest", %{"member_id" => id} = params, socket) do
    leave = if is_list(params["leave"]), do: params["leave"], else: []

    case Admin.make_guest(socket.assigns.current_scope, id, leave) do
      {:ok, member} ->
        {:noreply,
         socket
         |> assign(guest_form: nil)
         |> put_flash(:info, "#{member.name} is now a guest.")
         |> load()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
    end
  end

  def handle_event("make_member", %{"id" => id}, socket) do
    case Admin.make_member(socket.assigns.current_scope, id) do
      {:ok, member} ->
        {:noreply, socket |> put_flash(:info, "#{member.name} is now a member.") |> load()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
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

  # The page runs in the desktop app (the DesktopApp hook). Its local
  # workspace listens on this computer only, so its invite links say so.
  def handle_event("desktop_app", _params, socket),
    do: {:noreply, assign(socket, local_links?: loopback_links?())}

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # The rooms of each guest invite the viewer may read, and a count of the
  # rest, so a private room's name stays with the people in it.
  defp invite_room_names(scope, invites) do
    for %{role: "guest"} = invite <- invites,
        into: %{},
        do: {invite.id, Invites.invite_rooms_for(scope, invite)}
  end

  defp for_name_param(%{"for_name" => name}) when is_binary(name),
    do: String.slice(name, 0, Invites.for_name_max())

  defp for_name_param(_params), do: ""

  defp guest_of({[], 0}), do: "Guest, with no room left"

  defp guest_of({rooms, hidden}) do
    names = Enum.map(rooms, & &1.name)

    rest =
      if hidden > 0,
        do: ["#{hidden} private #{if hidden == 1, do: "room", else: "rooms"}"],
        else: []

    "Guest of " <> join_and(names ++ rest)
  end

  defp guest_of(nil), do: guest_of({[], 0})

  defp join_and([one]), do: one
  defp join_and(items), do: Enum.join(Enum.drop(items, -1), ", ") <> " and " <> List.last(items)

  # What comes back on a reactivation, and what the person makes again.
  defp reactivated(member) do
    "#{member.name} can sign in again, and their agents' tokens work again. " <>
      "Personal access tokens and connectors were revoked; #{member.name} makes new ones on their profile."
  end

  defp error_message(:last_owner),
    do: "That is the last active owner. Make someone else an owner first."

  defp error_message(:self), do: "You cannot deactivate yourself."

  defp error_message(:has_agents),
    do: "Revoke their agents on the Agents page first. A guest has no agents."

  defp error_message(:owner), do: "That person is an owner. Remove the owner role first."

  defp error_message(:guest), do: "That person is a guest. Make them a member first."

  defp error_message(:deactivated),
    do: "That member is deactivated. Reactivate them first."

  defp error_message(_), do: "That member no longer exists. Reload the page."

  # Whether the links this install makes (`url/1`) point at a loopback
  # address, where only this computer can open them.
  defp loopback_links?, do: loopback_url?(url(~p"/"))

  @doc false
  def loopback_url?(link) do
    case URI.parse(link).host do
      "localhost" ->
        true

      host when is_binary(host) ->
        case :inet.parse_address(String.to_charlist(host)) do
          {:ok, {127, _, _, _}} -> true
          {:ok, {0, 0, 0, 0, 0, 0, 0, 1}} -> true
          _ -> false
        end

      _ ->
        false
    end
  end
end
