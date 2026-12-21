defmodule Techat.Accounts.Invites do
  @moduledoc """
  Invite links, the only way to join after the owner. The owner makes,
  lists and revokes them; anyone holding a pending link can join once.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Admin, Invite, Member, MemberToken}

  @list_limit 50

  @doc """
  Makes an invite and returns `{:ok, invite, token}`. The token is shown once
  as a link; only its hash is stored. An owner makes one on Members; the
  operator (`:operator`, `techatctl invite`) from the terminal.
  """
  def create_invite(scope) do
    # Never through a personal access token, whatever its scopes.
    at_keyboard? = match?(%Techat.Accounts.Scope{token_scopes: nil}, scope)

    if scope == :operator or (at_keyboard? and Admin.owner?(scope)) do
      token = :crypto.strong_rand_bytes(32)
      expires_at = DateTime.add(DateTime.utc_now(:second), Invite.validity_in_days(), :day)

      invite =
        Repo.insert!(%Invite{
          token_hash: MemberToken.hash(token),
          created_by_id: if(scope == :operator, do: nil, else: scope.member.id),
          expires_at: expires_at
        })

      {:ok, invite, Base.url_encode64(token, padding: false)}
    else
      {:error, :not_found}
    end
  end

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
         changeset = Member.registration_changeset(%Member{role: "member"}, attrs),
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
          Techat.Chat.Memberships.join_default_rooms(member)
          {:ok, member}
        else
          {0, _} -> {:error, :invalid_invite}
          {:error, changeset} -> {:error, changeset}
        end
      end)
    end
  end
end
