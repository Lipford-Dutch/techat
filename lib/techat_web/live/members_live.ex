defmodule TechatWeb.MembersLive do
  @moduledoc """
  The owner's members page: members and pending invites, deactivate and
  reactivate, one-time reset links, and new invite links. Anyone but an
  active owner gets 404 (see the `:require_owner` hook in the router).
  """
  use TechatWeb, :live_view

  alias Techat.Accounts.{Admin, Invites}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: "Members", new_link: nil)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    page =
      case Integer.parse(params["page"] || "1") do
        {page, ""} when page > 0 and page < 100_000 -> page
        _ -> 1
      end

    {:noreply, socket |> assign(page: page) |> load()}
  end

  defp load(socket) do
    scope = socket.assigns.current_scope

    with {:ok, members, more?} <- Admin.list_members(scope, socket.assigns.page),
         {:ok, invites} <- Invites.list_pending(scope) do
      assign(socket, members: members, more?: more?, invites: invites)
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
    >
      <h1 class="text-title font-semibold">Members</h1>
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
            <div :if={member.id != @current_scope.member.id} class="flex flex-wrap gap-2">
              <.button
                :if={is_nil(member.deactivated_at)}
                phx-click="reset_link"
                phx-value-id={member.id}
                class="btn btn-sm"
              >
                Make reset link<span class="sr-only"> for {member.name}</span>
              </.button>
              <.button
                :if={is_nil(member.deactivated_at)}
                phx-click="deactivate"
                phx-value-id={member.id}
                data-confirm={"Deactivate #{member.name}? They are signed out at once."}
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
            </div>
          </li>
        </ul>
        <nav aria-label="Member pages" class="flex gap-3">
          <.link :if={@page > 1} patch={~p"/members?page=#{@page - 1}"} class="link link-primary">
            Previous page
          </.link>
          <.link :if={@more?} patch={~p"/members?page=#{@page + 1}"} class="link link-primary">
            Next page
          </.link>
        </nav>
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
              Made {format_time(invite.inserted_at)}, works until {format_time(invite.expires_at)}
            </span>
            <.button
              phx-click="revoke"
              phx-value-id={invite.id}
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
         |> put_flash(:info, "#{member.name} is deactivated and signed out.")
         |> load()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
    end
  end

  def handle_event("reactivate", %{"id" => id}, socket) do
    case Admin.reactivate_member(socket.assigns.current_scope, id) do
      {:ok, member} ->
        {:noreply, socket |> put_flash(:info, "#{member.name} can sign in again.") |> load()}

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

  defp error_message(:last_owner),
    do: "That is the last active owner, so they stay active."

  defp error_message(:self), do: "You cannot deactivate yourself."

  defp error_message(:deactivated),
    do: "That member is deactivated. Reactivate them first."

  defp error_message(_), do: "That member no longer exists. Reload the page."

  # docs/DESIGN.md: today as 09:41, anything older as 2026-11-28 16:53.
  defp format_time(%DateTime{} = time) do
    if DateTime.to_date(time) == Date.utc_today(),
      do: Calendar.strftime(time, "%H:%M"),
      else: Calendar.strftime(time, "%Y-%m-%d %H:%M")
  end
end
