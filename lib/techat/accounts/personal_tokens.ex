defmodule Techat.Accounts.PersonalTokens do
  @moduledoc """
  Personal access tokens: a person makes them on their profile for scripts
  and tools of their own, names each one, chooses its scopes, and revokes
  it there. Each is shown once and stored only as a SHA-256 digest
  (`Techat.Accounts.PersonalToken`). A token acts as its person, through
  the same context functions the pages call, so it never reads or posts
  anywhere they could not; its scopes narrow that further. A token stops
  working at once when it is revoked or its person is deactivated.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, PersonalToken, Scope}
  alias Techat.Chat.Access

  @max_per_person 20
  @touch_after_seconds 60

  @doc "The most personal access tokens one person may have."
  def max_per_person, do: @max_per_person

  @doc "A changeset for the form that makes a token, with the default scopes."
  def change_token(attrs \\ %{}) do
    attrs = Map.put_new(attrs, "scopes", PersonalToken.default_scopes())
    PersonalToken.changeset(%PersonalToken{}, attrs)
  end

  @doc "The acting person's tokens, newest first."
  def list_tokens(%Scope{member: %Member{id: me}} = scope) do
    if acting_person?(scope),
      do: Repo.all(from(t in PersonalToken, where: t.member_id == ^me, order_by: [desc: t.id])),
      else: []
  end

  def list_tokens(_scope), do: []

  @doc """
  Makes a token for the acting person: `{:ok, token_record, token}`, the
  token shown once. Scopes left out mean none were chosen. A token cannot
  make another one. `{:error, :too_many}` past #{@max_per_person},
  `{:error, :too_fast}` past the per-member limit, or a changeset.
  """
  def add_token(%Scope{member: %Member{id: me}} = scope, attrs) when is_map(attrs) do
    attrs = Map.put_new(attrs, "scopes", [])

    changeset =
      %PersonalToken{member_id: me}
      |> PersonalToken.changeset(attrs)
      |> owner_only_admin(scope)

    with true <- (acting_person?(scope) and is_nil(scope.token_scopes)) || {:error, :not_found},
         true <- changeset.valid? || {:error, Map.put(changeset, :action, :insert)},
         :ok <- Techat.Chat.ActionLimiter.hit(:token, me) do
      Repo.transact(fn ->
        count = Repo.aggregate(from(t in PersonalToken, where: t.member_id == ^me), :count)

        cond do
          # Checked again under the write lock: a person made a guest a
          # moment ago makes no token (`Techat.Accounts.Admin.make_guest/3`).
          not acting_person?(scope) ->
            {:error, :not_found}

          count >= @max_per_person ->
            {:error, :too_many}

          true ->
            {token, digest} = PersonalToken.build()

            with {:ok, record} <-
                   changeset |> Ecto.Changeset.put_change(:token_hash, digest) |> Repo.insert() do
              {:ok, {record, token}}
            end
        end
      end)
      |> case do
        {:ok, {record, token}} -> {:ok, record, token}
        error -> error
      end
    end
  end

  def add_token(_scope, _attrs), do: {:error, :not_found}

  # Only an owner may give a token the `admin` scope.
  defp owner_only_admin(changeset, scope) do
    scopes = Ecto.Changeset.get_field(changeset, :scopes) || []

    if "admin" in scopes and not Techat.Accounts.Admin.owner?(scope),
      do: Ecto.Changeset.add_error(changeset, :scopes, "Only an owner can give a token admin."),
      else: changeset
  end

  @doc """
  Gives one of the acting person's tokens a new value, keeping its name and
  scopes: `{:ok, token_record, token}`, the new value shown once. The old
  value stops working at once. `{:error, :not_found}` for a token that is
  not theirs, or when acting through a token.
  """
  def rotate_token(%Scope{member: %Member{id: me}} = scope, id) do
    {token, digest} = PersonalToken.build()

    with true <- (acting_person?(scope) and is_nil(scope.token_scopes)) || {:error, :not_found},
         {:ok, id} <- Techat.Accounts.parse_id(id),
         :ok <- Techat.Chat.ActionLimiter.hit(:token, me),
         {1, _} <-
           Repo.update_all(from(t in PersonalToken, where: t.id == ^id and t.member_id == ^me),
             set: [token_hash: digest, last_used_at: nil]
           ) do
      {:ok, Repo.get!(PersonalToken, id), token}
    else
      {0, _} -> {:error, :not_found}
      error -> error
    end
  end

  def rotate_token(_scope, _id), do: {:error, :not_found}

  @doc "Revokes one of the acting person's tokens; it stops working at once."
  def revoke_token(%Scope{member: %Member{id: me}} = scope, id) do
    with true <- (acting_person?(scope) and is_nil(scope.token_scopes)) || {:error, :not_found},
         {:ok, id} <- Techat.Accounts.parse_id(id),
         {1, _} <-
           Repo.delete_all(from(t in PersonalToken, where: t.id == ^id and t.member_id == ^me)) do
      :ok
    else
      {0, _} -> {:error, :not_found}
      error -> error
    end
  end

  def revoke_token(_scope, _id), do: {:error, :not_found}

  @doc """
  The person holding a bearer token, as `{:ok, scope}`: a scope for that
  person carrying the token's scopes (`Techat.Accounts.Scope`). `:error`
  for anything else: not a personal access token, an unknown or revoked
  one, or a person who was deactivated. Marks it used, at most once a
  minute.
  """
  def authenticate(token) do
    with {:ok, digest} <- PersonalToken.hash_token(token),
         # Found by its digest through the unique index; see
         # `Techat.Accounts.AgentToken` for why no other compare.
         %PersonalToken{} = record <-
           Repo.one(from(t in PersonalToken, where: t.token_hash == ^digest, preload: :member)),
         %Member{kind: "person"} = member <- record.member,
         true <- Access.full_member?(Scope.for_member(member)) do
      touch(record)
      {:ok, %Scope{member: member, token_scopes: effective_scopes(record.scopes, member)}}
    else
      _ -> :error
    end
  end

  # `admin` works only while its person is an owner: a token made by an
  # owner who is no longer one loses it.
  defp effective_scopes(scopes, %Member{role: "owner"}), do: scopes
  defp effective_scopes(scopes, _member), do: List.delete(scopes, "admin")

  defp touch(%PersonalToken{id: id, last_used_at: used_at}) do
    now = DateTime.utc_now(:second)

    if is_nil(used_at) or DateTime.diff(now, used_at) >= @touch_after_seconds do
      Repo.update_all(from(t in PersonalToken, where: t.id == ^id), set: [last_used_at: now])
    end

    :ok
  end

  # A guest makes no tokens.
  defp acting_person?(scope), do: Access.full_member?(scope)
end
