defmodule Techat.Accounts.Invites do
  @moduledoc """
  Invite links, the only way to join after the owner. The owner makes,
  lists and revokes them; anyone holding a pending link can join once, as a
  member or, when the link says so, as a guest of the rooms it names.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Admin, Invite, Member, MemberToken}
  alias Techat.Chat.Room

  @list_limit 50

  @doc """
  Makes an invite and returns `{:ok, invite, token}`. The token is shown once
  as a link; only its hash is stored. An owner makes one on Members; the
  operator (`:operator`, `techatctl invite`) from the terminal.

  Options: `role:` `"member"` (the default) or `"guest"`, and for a guest
  `room_ids:`, the open or private rooms they land in: at least one, each
  one the maker may read (the operator, any) and not archived.
  `{:error, :no_rooms}` for a guest invite without such a room.
  """
  def create_invite(scope, opts \\ []) do
    # Never through a personal access token, whatever its scopes.
    at_keyboard? = match?(%Techat.Accounts.Scope{token_scopes: nil}, scope)
    role = Keyword.get(opts, :role, "member")

    with true <-
           (scope == :operator or (at_keyboard? and Admin.owner?(scope))) || {:error, :not_found},
         true <- role in ~w(member guest) || {:error, :not_found},
         {:ok, room_ids} <- pick_rooms(scope, role, Keyword.get(opts, :room_ids, [])) do
      token = :crypto.strong_rand_bytes(32)
      expires_at = DateTime.add(DateTime.utc_now(:second), Invite.validity_in_days(), :day)

      invite =
        Repo.insert!(%Invite{
          token_hash: MemberToken.hash(token),
          created_by_id: if(scope == :operator, do: nil, else: scope.member.id),
          expires_at: expires_at,
          role: role,
          room_ids: room_ids
        })

      {:ok, invite, Base.url_encode64(token, padding: false)}
    end
  end

  defp pick_rooms(_scope, "member", _ids), do: {:ok, nil}

  defp pick_rooms(scope, "guest", ids) when is_list(ids) do
    ids =
      Enum.flat_map(ids, fn id ->
        case Techat.Accounts.parse_id(id) do
          {:ok, id} -> [id]
          _ -> []
        end
      end)

    case Repo.all(from(r in guest_rooms(scope), where: r.id in ^ids, select: r.id)) do
      [] -> {:error, :no_rooms}
      found -> {:ok, Enum.sort(found)}
    end
  end

  defp pick_rooms(_scope, _role, _ids), do: {:error, :no_rooms}

  # The rooms a guest invite may name: open or private, not archived, and
  # readable by its maker.
  defp guest_rooms(scope) do
    base = if scope == :operator, do: Room, else: Techat.Chat.Access.readable_rooms(scope)
    from(r in base, where: r.kind != "direct" and is_nil(r.archived_at))
  end

  @doc "The rooms an owner may name in a guest invite, by name."
  def guest_room_choices(scope) do
    if Admin.owner?(scope) do
      Repo.all(from(r in guest_rooms(scope), order_by: [asc: fragment("lower(?)", r.name)]))
    else
      []
    end
  end

  @doc """
  The rooms a guest invite names that still exist and are not archived, by
  name: what the invite page shows and where the guest lands. Empty for a
  member invite.
  """
  def invite_rooms(%Invite{role: "guest", room_ids: ids}) when is_list(ids) do
    Repo.all(
      from(r in Room,
        where: r.id in ^ids and r.kind != "direct" and is_nil(r.archived_at),
        order_by: [asc: fragment("lower(?)", r.name)]
      )
    )
  end

  def invite_rooms(_invite), do: []

  @doc "Pending invites, newest first, at most #{@list_limit}."
  def list_pending(scope) do
    if Admin.owner?(scope) do
      now = DateTime.utc_now()

      invites =
        from(i in Invite,
          where: is_nil(i.used_at) and is_nil(i.revoked_at) and i.expires_at > ^now,
          order_by: [desc: i.inserted_at, desc: i.id],
          limit: @list_limit
        )
        |> Repo.all()

      {:ok, invites}
    else
      {:error, :not_found}
    end
  end

  @doc "Revokes a pending invite so its link stops working."
  def revoke_invite(scope, id) do
    with true <- Admin.owner?(scope) || {:error, :not_found},
         {:ok, id} <- Techat.Accounts.parse_id(id) do
      now = DateTime.utc_now(:second)

      case Repo.update_all(
             from(i in Invite, where: i.id == ^id and is_nil(i.used_at) and is_nil(i.revoked_at)),
             set: [revoked_at: now, updated_at: now]
           ) do
        {1, _} -> :ok
        {0, _} -> {:error, :not_found}
      end
    end
  end

  @doc "The pending invite for a link's token, or nil when it is used, expired, revoked or wrong."
  def get_pending(encoded) do
    with {:ok, token} <- MemberToken.decode(encoded),
         hash = MemberToken.hash(token),
         %Invite{} = invite <- Repo.get_by(Invite, token_hash: hash),
         true <- Plug.Crypto.secure_compare(invite.token_hash, hash),
         true <- Invite.pending?(invite) do
      invite
    else
      _ -> nil
    end
  end

  @doc """
  Joins with an invite: creates the member and uses up the link. Of two
  requests at once with one link, one creates a member and the other gets
  `{:error, :invalid_invite}`: marking the link used is a conditional update
  that only one of them can win.
  """
  def accept_invite(encoded, attrs) do
    with %Invite{} = invite <- get_pending(encoded) || {:error, :invalid_invite},
         changeset = Member.registration_changeset(%Member{role: invite.role || "member"}, attrs),
         true <- changeset.valid? || {:error, Map.put(changeset, :action, :insert)} do
      Repo.transact(fn ->
        now = DateTime.utc_now(:second)

        with {:ok, member} <- Repo.insert(changeset),
             {1, _} <-
               Repo.update_all(
                 from(i in Invite,
                   where: i.id == ^invite.id and is_nil(i.used_at) and is_nil(i.revoked_at),
                   where: i.expires_at > ^now
                 ),
                 set: [used_at: now, member_id: member.id, updated_at: now]
               ) do
          # A member joins the rooms everyone joins; a guest only the
          # invite's rooms.
          if member.role == "guest",
            do:
              Techat.Chat.Memberships.join_rooms(member, Enum.map(invite_rooms(invite), & &1.id)),
            else: Techat.Chat.Memberships.join_default_rooms(member)

          {:ok, member}
        else
          {0, _} -> {:error, :invalid_invite}
          {:error, changeset} -> {:error, changeset}
        end
      end)
    end
  end
end
