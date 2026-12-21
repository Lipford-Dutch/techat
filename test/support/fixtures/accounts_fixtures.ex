defmodule Techat.AccountsFixtures do
  @moduledoc "Members, owners, invites and session helpers for tests."

  import Ecto.Query

  alias Techat.Repo
  alias Techat.Accounts.{Member, MemberToken, Invite}

  def unique_member_email, do: "member#{System.unique_integer([:positive])}@example.com"
  def valid_member_password, do: "correct horse battery"

  def valid_member_attributes(attrs \\ %{}) do
    Enum.into(attrs, %{
      "name" => "Member #{System.unique_integer([:positive])}",
      "email" => unique_member_email(),
      "password" => valid_member_password()
    })
  end

  @doc "A person with the `member` role."
  def member_fixture(attrs \\ %{}), do: insert_member("member", attrs)

  @doc """
  A person with the `owner` role, inserted directly. Tests use it to have
  several owners without going through `Techat.Accounts.Admin.make_owner/2`.
  """
  def owner_fixture(attrs \\ %{}), do: insert_member("owner", attrs)

  @doc """
  A person with the `guest` role, inserted directly, in `rooms` only (no
  rooms joined by default), as a guest invite would leave them.
  """
  def guest_fixture(rooms, attrs \\ %{}) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)

    guest =
      %Member{role: "guest"}
      |> Member.registration_changeset(valid_member_attributes(attrs))
      |> Repo.insert!()

    Techat.Chat.Memberships.join_rooms(guest, Enum.map(rooms, & &1.id))
    guest
  end

  defp insert_member(role, attrs) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)

    member =
      %Member{role: role}
      |> Member.registration_changeset(valid_member_attributes(attrs))
      |> Repo.insert!()

    # As on joining for real: every new person is in the rooms joined by default.
    Techat.Chat.Memberships.join_default_rooms(member)
    member
  end

  @doc """
  An agent owned by `owner`, as `{agent, token}`, added through the context.
  With `rooms:` it is added to those rooms, by its owner.
  """
  def agent_fixture(owner, attrs \\ %{}) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
    {rooms, attrs} = Map.pop(attrs, "rooms", [])
    attrs = Map.put_new(attrs, "name", "Agent #{System.unique_integer([:positive])}")
    scope = Techat.Accounts.Scope.for_member(owner)
    {:ok, agent, token} = Techat.Accounts.Agents.add_agent(scope, attrs)

    for room <- rooms do
      {:ok, _} = Techat.Accounts.Agents.add_to_room(scope, agent.id, room.id)
    end

    {agent, token}
  end

  @doc """
  A personal access token for `person`, as `{record, token}`, made through
  the context with `scopes` (`read` and `write` when left out).
  """
  def pat_fixture(person, scopes \\ ["read", "write"], name \\ "Script") do
    scope = Techat.Accounts.Scope.for_member(person)

    {:ok, record, token} =
      Techat.Accounts.PersonalTokens.add_token(scope, %{"name" => name, "scopes" => scopes})

    {record, token}
  end

  @doc "A pending invite made by `owner`, with its token."
  def invite_fixture(owner) do
    {:ok, invite, token} =
      Techat.Accounts.Invites.create_invite(Techat.Accounts.Scope.for_member(owner))

    {invite, token}
  end

  def expire_invite(%Invite{id: id}) do
    past = DateTime.add(DateTime.utc_now(:second), -1, :second)
    Repo.update_all(from(i in Invite, where: i.id == ^id), set: [expires_at: past])
  end

  @doc "Moves when a session token was last used, or a reset token made."
  def age_token(token_or_hash, amount, unit) do
    dt = DateTime.add(DateTime.utc_now(:second), -amount, unit)

    Repo.update_all(from(t in MemberToken, where: t.token == ^token_or_hash),
      set: [used_at: dt, inserted_at: dt]
    )
  end

  def session_tokens(%Member{id: id}) do
    Repo.all(
      from(t in MemberToken,
        where: t.member_id == ^id and t.context == "session",
        select: t.token
      )
    )
  end
end
