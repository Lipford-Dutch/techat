defmodule Techat.Accounts do
  @moduledoc """
  People and their sessions: the first-run owner, sign-in, sessions, a
  member's own profile and password resets. The owner's actions on other
  members are in `Techat.Accounts.Admin`, invites in `Techat.Accounts.Invites`.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, MemberToken, Scope, SetupCode, SignInLimiter}

  ## First run

  @doc "True while the install has no members, so the first visit creates the owner."
  def setup_needed?, do: not Repo.exists?(Member)

  @doc "A changeset for the setup, invite and registration forms."
  def change_registration(attrs \\ %{}) do
    Member.registration_changeset(%Member{}, attrs, hash_password: false, validate_unique: false)
  end

  @doc """
  Creates the owner on an install with no members. Two calls at once create
  one owner: the check and the insert run in one write transaction.

  `access` says where the request came from: `:local` for this machine
  (`techatctl owner`, or a browser on loopback, `TechatWeb.RemoteIp.local?/1`,
  when the server was started with `TECHAT_LOCAL_SETUP=true`),
  or `{:code, typed, address}` for anywhere else, which must give the
  current setup code (`Techat.Accounts.SetupCode`). A wrong code is
  `{:error, :setup_code}`; guesses count against the address in
  `Techat.Accounts.SignInLimiter` (ten per 15 minutes), past which every
  try is `{:error, :rate_limited}`. The code is gone once the owner exists.
  """
  def create_first_owner(attrs, access) do
    changeset = Member.registration_changeset(%Member{role: "owner"}, attrs)

    cond do
      not changeset.valid? ->
        {:error, Map.put(changeset, :action, :insert)}

      not setup_needed?() ->
        {:error, :already_set_up}

      true ->
        with :ok <- check_setup_access(access) do
          Repo.transact(fn ->
            if setup_needed?() do
              with {:ok, owner} <- Repo.insert(changeset) do
                SetupCode.clear()
                Techat.Chat.Memberships.join_default_rooms(owner)
                {:ok, owner}
              end
            else
              {:error, :already_set_up}
            end
          end)
        end
    end
  end

  defp check_setup_access(:local), do: :ok

  defp check_setup_access({:code, typed, address}) when is_binary(address) do
    pair_key = SignInLimiter.pair_key("setup-code", address)
    address_key = SignInLimiter.address_key(address)

    with :ok <- SignInLimiter.attempt([pair_key, address_key]) do
      if SetupCode.valid?(typed) do
        SignInLimiter.succeeded(pair_key, address_key)
        :ok
      else
        {:error, :setup_code}
      end
    end
  end

  defp check_setup_access(_access), do: {:error, :setup_code}

  ## Sign-in

  @doc """
  Checks an email and password from `address`. Only failures count: ten per
  email from one address and fifty per address in 15 minutes, counted before
  the password is checked so many at once get no further; a success
  clears that email's count from that address. A wrong email, a wrong
  password and a deactivated account give the same answer, `:invalid`, and
  take the same time.
  """
  def sign_in(email, password, address)
      when is_binary(email) and is_binary(password) and is_binary(address) do
    address_key = SignInLimiter.address_key(address)

    if valid_lookup?(email) do
      pair_key = SignInLimiter.pair_key(email, address)

      with :ok <- SignInLimiter.attempt([pair_key, address_key]) do
        member = Repo.get_by(Member, email: String.trim(email), kind: "person")
        password = if byte_size(password) <= 200, do: password

        if Member.valid_password?(member, password) and Member.active?(member) do
          SignInLimiter.succeeded(pair_key, address_key)
          {:ok, member}
        else
          {:error, :invalid}
        end
      end
    else
      # Too long or not text: no account can have it. Only the address counts.
      with :ok <- SignInLimiter.attempt([address_key]), do: {:error, :invalid}
    end
  end

  def sign_in(_email, _password, _address), do: {:error, :invalid}

  defp valid_lookup?(email), do: byte_size(email) <= 160 and String.valid?(email)

  ## Sessions

  @doc """
  Starts a session for the member and returns its token. `user_agent` is
  the signing-in browser's, kept to name the session on the profile.
  """
  def generate_session_token(%Member{} = member, user_agent \\ nil) do
    {token, record} = MemberToken.build_session_token(member, user_agent)
    Repo.insert!(record)
    token
  end

  @doc """
  The active member holding a session token used in the last 30 days, as
  `{member, session}` (the `MemberToken`), or nil.
  """
  def get_member_by_session_token(token) when is_binary(token) do
    token |> MemberToken.session_member_query() |> Repo.one()
  end

  def get_member_by_session_token(_), do: nil

  @doc "Marks a session token as used now, so it lasts another 30 days."
  def touch_session_token(token) do
    now = DateTime.utc_now(:second)

    Repo.update_all(from(t in MemberToken, where: t.token == ^token),
      set: [used_at: now, last_active_at: now]
    )

    :ok
  end

  # How often a session in use writes when it was last active.
  @active_every_seconds 5 * 60

  @doc """
  Notes that a session is in use, for "last active" on the profile: written
  at most once every #{div(@active_every_seconds, 60)} minutes, never on
  every request. `session` is the `MemberToken` the request was signed in
  with; `user_agent` is the request's, kept on a session that has none (one
  signed in before sessions kept it), in the same write.
  """
  def note_session_active(session, user_agent \\ nil)

  def note_session_active(%MemberToken{token: token, last_active_at: at} = session, user_agent) do
    now = DateTime.utc_now(:second)
    user_agent = if is_nil(session.user_agent), do: MemberToken.clean_user_agent(user_agent)
    stale? = is_nil(at) or DateTime.diff(now, at) >= @active_every_seconds

    if stale? or user_agent do
      changes = [last_active_at: now] ++ if(user_agent, do: [user_agent: user_agent], else: [])

      Repo.update_all(
        from(t in MemberToken, where: t.token == ^token and t.context == "session"),
        set: changes
      )
    end

    :ok
  end

  def note_session_active(_session, _user_agent), do: :ok

  @doc """
  The member's signed-in sessions, the one in use first and then newest
  activity first, each a map with
  its `id`, `user_agent`, `signed_in_at`, `last_active_at`, `current?`
  (the session `current_token` is) and `notifications?` (a push device
  belongs to it). Never the tokens themselves.
  """
  def list_sessions(%Scope{member: %Member{kind: "person", id: me}}, current_token) do
    from(t in MemberToken,
      where: t.member_id == ^me and t.context == "session",
      where: t.used_at > ago(^MemberToken.session_validity_in_days(), "day"),
      left_join: d in Techat.Push.Subscription,
      on: d.session_token_id == t.id,
      group_by: t.id,
      order_by: [
        desc: coalesce(t.last_active_at, coalesce(t.used_at, t.inserted_at)),
        desc: t.id
      ],
      select: %{
        id: t.id,
        token: t.token,
        user_agent: t.user_agent,
        signed_in_at: t.inserted_at,
        last_active_at: t.last_active_at,
        used_at: t.used_at,
        devices: count(d.id)
      }
    )
    |> Repo.all()
    |> Enum.map(fn session ->
      %{
        id: session.id,
        user_agent: session.user_agent,
        signed_in_at: session.signed_in_at,
        last_active_at: session.last_active_at || session.used_at,
        notifications?: session.devices > 0,
        current?: is_binary(current_token) and session.token == current_token
      }
    end)
    # A stable sort: the rest keep their order by activity.
    |> Enum.sort_by(&(not &1.current?))
  end

  def list_sessions(_scope, _current_token), do: []

  @doc """
  Signs out one of the acting member's other sessions, by id, as signing
  out there would: the session ends, its push device goes with it and its
  pages close. `{:error, :current}` for the session in use (sign out does
  that), `{:error, :not_found}` for anyone else's or one that is gone.
  """
  def sign_out_session(%Scope{member: %Member{kind: "person", id: me}}, id, current_token) do
    with {:ok, id} <- parse_id(id),
         %MemberToken{} = session <-
           Repo.one(
             from(t in MemberToken,
               where: t.id == ^id and t.member_id == ^me and t.context == "session"
             )
           ) || {:error, :not_found},
         true <- session.token != current_token || {:error, :current} do
      delete_session_token(session.token)
      disconnect([session.token])
      :ok
    end
  end

  def sign_out_session(_scope, _id, _current_token), do: {:error, :not_found}

  @doc """
  Signs out every session of the acting member but `current_token`, with
  every push device but the one this session turned on (a device that
  belongs to no session goes too), and closes their pages. Returns how
  many sessions ended.
  """
  def sign_out_other_sessions(%Scope{member: %Member{kind: "person", id: me}}, current_token)
      when is_binary(current_token) do
    {:ok, tokens} = Repo.transaction(fn -> end_sessions(me, current_token) end)
    disconnect(tokens)
    {:ok, length(tokens)}
  end

  def sign_out_other_sessions(_scope, _current_token), do: {:error, :not_found}

  @doc false
  # The id of a member's live session, for the push device it turns on.
  def session_token_id(member_id, token) when is_binary(token) do
    Repo.one(
      from(t in MemberToken,
        where: t.member_id == ^member_id and t.token == ^token and t.context == "session",
        select: t.id
      )
    )
  end

  @doc """
  Ends one session. The push device it turned on goes with it (the
  database deletes it with the token, `Techat.Push.Subscription`).
  """
  def delete_session_token(token) do
    Repo.delete_all(from(t in MemberToken, where: t.token == ^token and t.context == "session"))
    :ok
  end

  @doc """
  Signs a session out: ends it, and removes the push device with
  `endpoint` when its member has one, as the page signing out names the
  subscription it had (a device saved before devices had a session would
  otherwise stay).
  """
  def sign_out(token, endpoint) when is_binary(token) do
    member_id =
      Repo.one(
        from(t in MemberToken,
          where: t.token == ^token and t.context == "session",
          select: t.member_id
        )
      )

    if member_id && is_binary(endpoint) && byte_size(endpoint) <= 2_048,
      do: Techat.Push.forget_endpoint(member_id, endpoint)

    delete_session_token(token)
  end

  @doc "The PubSub topic a session's LiveViews listen on, so ending it disconnects them."
  def session_topic(token), do: "member_sessions:" <> Base.url_encode64(token)

  @doc false
  # Deletes a member's sessions, except `keep`, with the push devices they
  # turned on. Ending every session (a reset, a deactivation) removes every
  # device. Keeping one (sign out everywhere else, a password change)
  # removes every device but that session's: a device saved before devices
  # had a session goes too, so only the browser kept can still be notified.
  # Runs inside the caller's transaction; the caller disconnects the
  # returned tokens after it.
  def end_sessions(member_id, keep \\ nil) do
    query = from(t in MemberToken, where: t.member_id == ^member_id and t.context == "session")
    query = if keep, do: where(query, [t], t.token != ^keep), else: query
    keep_id = keep && session_token_id(member_id, keep)
    {_, tokens} = Repo.delete_all(select(query, [t], t.token))

    if keep_id,
      do: Techat.Push.Subscriptions.remove_for_member_except(member_id, keep_id),
      else: Techat.Push.Subscriptions.remove_for_member(member_id)

    tokens
  end

  @doc false
  def disconnect(tokens) do
    for token <- tokens do
      Phoenix.PubSub.broadcast(Techat.PubSub, session_topic(token), %Phoenix.Socket.Broadcast{
        topic: session_topic(token),
        event: "disconnect",
        payload: %{}
      })
    end

    :ok
  end

  ## Own profile

  @doc "A changeset for the member's own name."
  def change_name(%Scope{member: member}, attrs \\ %{}), do: Member.name_changeset(member, attrs)

  @doc "Changes the acting member's own display name."
  def update_name(%Scope{member: member}, attrs) do
    member |> Member.name_changeset(attrs) |> Repo.update()
  end

  @doc "A changeset for the password form, for live feedback."
  def change_password(%Scope{member: member}, attrs \\ %{}) do
    Member.password_changeset(member, attrs, hash_password: false)
  end

  @doc """
  Changes the acting member's own password when `attrs["current_password"]`
  is right, and ends their other sessions. `keep_token` is the session in use.
  """
  def update_password(%Scope{member: member}, keep_token, attrs) do
    current_password = attrs["current_password"]
    changeset = Member.password_changeset(member, attrs)

    cond do
      not Member.valid_password?(member, current_password) ->
        {:error,
         changeset
         |> Ecto.Changeset.add_error(:current_password, "That is not your current password.")
         |> Map.put(:action, :update)}

      not changeset.valid? ->
        {:error, Map.put(changeset, :action, :update)}

      true ->
        with {:ok, {member, tokens}} <-
               Repo.transact(fn ->
                 with {:ok, member} <- Repo.update(changeset) do
                   {:ok, {member, end_sessions(member.id, keep_token)}}
                 end
               end) do
          disconnect(tokens)
          {:ok, member}
        end
    end
  end

  ## Password reset by link

  @doc "The active member a reset link belongs to, or nil when it is used, expired or wrong."
  def get_member_by_reset_token(encoded) do
    with {:ok, query} <- MemberToken.reset_token_query(encoded),
         %MemberToken{} = record <- Repo.one(query),
         %Member{} = member <- Repo.get(Member, record.member_id),
         true <- Member.active?(member) do
      member
    else
      _ -> nil
    end
  end

  @doc """
  Sets a new password with a reset link. The link works once; using it ends
  every session the member had.
  """
  def reset_password(encoded, attrs) do
    case get_member_by_reset_token(encoded) do
      nil ->
        {:error, :invalid_link}

      member ->
        changeset = Member.password_changeset(member, attrs)

        if changeset.valid? do
          {:ok, query} = MemberToken.reset_token_query(encoded)

          result =
            Repo.transact(fn ->
              # Deleting the token is the "only once": of two requests at once,
              # one deletes it and the other finds nothing to delete.
              case Repo.delete_all(query) do
                {1, _} ->
                  {:ok, member} = Repo.update(changeset)
                  {:ok, {member, end_sessions(member.id)}}

                _ ->
                  {:error, :invalid_link}
              end
            end)

          with {:ok, {member, tokens}} <- result do
            disconnect(tokens)
            {:ok, member}
          end
        else
          {:error, Map.put(changeset, :action, :update)}
        end
    end
  end

  # The largest id SQLite can hold, 2^63 - 1.
  @max_id 9_223_372_036_854_775_807

  @doc false
  # An id from a form, a URL or JSON: 1 to 2^63 - 1, or {:error, :not_found}.
  # The one id parser of the app; a larger number would make the database
  # driver raise.
  def parse_id(id) when is_integer(id) and id > 0 and id <= @max_id, do: {:ok, id}

  # Digits only, no sign, space or leading zero: "+1", " 1", "01" and "1.0"
  # name nothing. At most 19 digits, then the same bound as an integer.
  def parse_id(id) when is_binary(id) do
    if id =~ ~r/\A[1-9][0-9]{0,18}\z/,
      do: parse_id(String.to_integer(id)),
      else: {:error, :not_found}
  end

  def parse_id(_), do: {:error, :not_found}
end
