defmodule Techat.Push.Subscriptions do
  @moduledoc """
  A person's devices that may be sent notifications, and their settings.
  Each function takes the person acting and works only on their own rows:
  someone else's device answers `{:error, :not_found}`, as one that does not
  exist. Agents have no devices.

  One rule crosses people, and only in `subscribe/3`: a browser profile
  holds one push subscription per site, so when two people share a profile
  (one computer, one browser user), the second to turn notifications on
  gets the same subscription the first had: the same endpoint and the same
  keys (`p256dh` and `auth`). Only then does the endpoint move to the
  second person, and the first person's row for it goes, since the browser
  can no longer receive for them. An endpoint that is another person's
  device, sent with any other keys, is refused (`{:error,
  :endpoint_taken}`) and their row is left as it is: knowing someone's
  endpoint is not enough to remove their device or to have their
  notifications encrypted to other keys. The caller's own rows for the
  endpoint are replaced whatever their keys. `renew/3` never moves a row
  between people: a renewal moves one of the caller's own devices to a new
  endpoint, and a new endpoint that is already someone else's device is
  refused the same way.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Push.{Endpoint, Settings, Subscription}

  @max_per_person 10
  @endpoint_max_bytes 2_048
  # A run of failed sends this long removes the device.
  @failing_for_seconds 7 * 24 * 60 * 60

  @doc "The most devices one person may have."
  def max_per_person, do: @max_per_person

  @doc "The acting person's devices, oldest first."
  def list(%Scope{member: %Member{kind: "person", id: me}}) do
    from(s in Subscription,
      where: s.member_id == ^me,
      order_by: [asc: s.id],
      limit: @max_per_person
    )
    |> Repo.all()
  end

  def list(_scope), do: []

  @doc "The acting person's device with this endpoint, or nil."
  def get_by_endpoint(%Scope{member: %Member{kind: "person", id: me}}, endpoint)
      when is_binary(endpoint) do
    Repo.one(from(s in Subscription, where: s.member_id == ^me and s.endpoint == ^endpoint))
  end

  def get_by_endpoint(_scope, _endpoint), do: nil

  @doc "One of the acting person's devices: `{:ok, subscription}` or `{:error, :not_found}`."
  def get(%Scope{member: %Member{kind: "person", id: me}}, id) do
    with {:ok, id} <- Techat.Accounts.parse_id(id),
         %Subscription{} = s <- Repo.get_by(Subscription, id: id, member_id: me) do
      {:ok, s}
    else
      _ -> {:error, :not_found}
    end
  end

  def get(_scope, _id), do: {:error, :not_found}

  @doc """
  Saves this browser for the acting person, from what the browser's push
  manager gives: `"endpoint"`, `"keys"` (`"p256dh"` and `"auth"`, URL-safe
  Base64) and a suggested `"name"`. An endpoint this person saved before is
  replaced; one another person saved is moved only when the keys match too
  (a shared browser profile, see the moduledoc), else `:endpoint_taken`.
  `{:ok, subscription}`, or `{:error, reason}`: `:invalid` for a malformed
  subscription, `:private_address` or `:unresolved` for an endpoint that is
  not a push service techat will call, `:too_many` past
  #{@max_per_person} devices, `:too_fast` past the per-member limit, and
  `:stale_key` when `"key"`, the public key the browser subscribed with,
  is not the install's key now (the page was loaded before the keys were
  replaced, so every push to it would fail).

  `session_token` is the session of the page that asked: the device is
  deleted with it (`Techat.Push.Subscription`). A session that has ended
  answers `{:error, :not_found}`. Without one (tests, and only tests), the
  device belongs to no session.
  """
  def subscribe(scope, attrs, session_token \\ nil)

  def subscribe(%Scope{member: %Member{kind: "person", id: me}} = scope, attrs, session_token)
      when is_map(attrs) do
    with true <- Techat.Chat.Access.active?(scope) || {:error, :not_found},
         {:ok, session_id} <- session_id(me, session_token),
         {:ok, endpoint, p256dh, auth} <- parse(attrs),
         true <- attrs["key"] == Techat.Push.public_key() || {:error, :stale_key},
         {:ok, _} <- Endpoint.check(endpoint),
         :ok <- Techat.Chat.ActionLimiter.hit(:push, me) do
      name = suggested_name(attrs["name"])

      Repo.transact(fn ->
        taken? =
          Repo.exists?(
            from(s in Subscription,
              where:
                s.endpoint == ^endpoint and s.member_id != ^me and
                  (s.p256dh != ^p256dh or s.auth != ^auth)
            )
          )

        if not taken?,
          do: Repo.delete_all(from(s in Subscription, where: s.endpoint == ^endpoint))

        count = Repo.aggregate(from(s in Subscription, where: s.member_id == ^me), :count)

        cond do
          taken? ->
            {:error, :endpoint_taken}

          count >= @max_per_person ->
            {:error, :too_many}

          true ->
            Repo.insert(%Subscription{
              member_id: me,
              endpoint: endpoint,
              p256dh: p256dh,
              auth: auth,
              name: name,
              session_token_id: session_id
            })
        end
      end)
      |> tap(fn result ->
        if match?({:ok, _}, result), do: Techat.Accounts.GettingStarted.changed(me)
      end)
    end
  end

  def subscribe(_scope, _attrs, _session_token), do: {:error, :not_found}

  @doc """
  Swaps one of the acting person's devices to the subscription a browser
  renewed it with (its service worker's `pushsubscriptionchange`), keeping
  its name and session. `attrs` is what `subscribe/3` takes, plus
  `"old_endpoint"` when the browser still knows it; without it, the device
  `session_token` turned on is the one renewed. `{:ok, subscription}`, or
  `{:error, reason}` as for `subscribe/3`, `:not_found` when there is no
  such device, and `:endpoint_taken` when the new endpoint is another
  person's device (which is left as it is).
  """
  def renew(%Scope{member: %Member{kind: "person", id: me}} = scope, session_token, attrs)
      when is_map(attrs) do
    with true <- Techat.Chat.Access.active?(scope) || {:error, :not_found},
         %Subscription{} = device <- renewed_device(me, session_token, attrs["old_endpoint"]),
         {:ok, endpoint, p256dh, auth} <- parse(attrs),
         true <- attrs["key"] == Techat.Push.public_key() || {:error, :stale_key},
         {:ok, _} <- Endpoint.check(endpoint),
         :ok <- Techat.Chat.ActionLimiter.hit(:push, me) do
      Repo.transact(fn ->
        others = from(s in Subscription, where: s.endpoint == ^endpoint and s.id != ^device.id)

        if Repo.exists?(from(s in others, where: s.member_id != ^me)) do
          {:error, :endpoint_taken}
        else
          Repo.delete_all(others)
          swap(device, endpoint, p256dh, auth)
        end
      end)
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  def renew(_scope, _session_token, _attrs), do: {:error, :not_found}

  @doc """
  Ties a device saved before devices belonged to a session (one with no
  `session_token_id`) to the session of the page that still holds it, so
  signing that session out, or every other one, removes it. The page sends
  what its push manager has, `"endpoint"` and `"keys"`, and only a row of
  the acting person's own with that endpoint and those same keys is
  adopted: the rule `subscribe/3` sets for moving a device (knowing an
  endpoint is not enough). A device that already has a session is left as
  it is. `{:ok, adopted}` with how many rows changed (0 or 1), or
  `{:error, :not_found}` with no live session and `{:error, :invalid}` for a
  malformed subscription.
  """
  def adopt(%Scope{member: %Member{kind: "person", id: me}} = scope, session_token, attrs)
      when is_map(attrs) do
    with true <- Techat.Chat.Access.active?(scope) || {:error, :not_found},
         true <- is_binary(session_token) || {:error, :not_found},
         {:ok, session_id} <- session_id(me, session_token),
         {:ok, endpoint, p256dh, auth} <- parse(attrs) do
      {count, _} =
        Repo.update_all(
          from(s in Subscription,
            where:
              s.member_id == ^me and s.endpoint == ^endpoint and s.p256dh == ^p256dh and
                s.auth == ^auth and is_nil(s.session_token_id)
          ),
          set: [session_token_id: session_id]
        )

      {:ok, count}
    end
  end

  def adopt(_scope, _session_token, _attrs), do: {:error, :not_found}

  @doc """
  The acting person's devices that belong to no session, oldest first:
  saved before devices were tied to the session that turned them on, and
  not yet adopted by their browser (`adopt/3`).
  """
  def without_session(%Scope{member: %Member{kind: "person", id: me}}) do
    from(s in Subscription,
      where: s.member_id == ^me and is_nil(s.session_token_id),
      order_by: [asc: s.id]
    )
    |> Repo.all()
  end

  def without_session(_scope), do: []

  defp swap(device, endpoint, p256dh, auth) do
    device
    |> Ecto.Changeset.change(
      endpoint: endpoint,
      p256dh: p256dh,
      auth: auth,
      failing_since: nil,
      failures: 0
    )
    |> Repo.update()
  end

  defp renewed_device(member_id, _session_token, old_endpoint)
       when is_binary(old_endpoint) and byte_size(old_endpoint) <= @endpoint_max_bytes do
    Repo.one(
      from(s in Subscription, where: s.member_id == ^member_id and s.endpoint == ^old_endpoint)
    )
  end

  defp renewed_device(member_id, session_token, nil) when is_binary(session_token) do
    case Techat.Accounts.session_token_id(member_id, session_token) do
      nil ->
        nil

      session_id ->
        Repo.one(
          from(s in Subscription,
            where: s.member_id == ^member_id and s.session_token_id == ^session_id,
            order_by: [desc: s.id],
            limit: 1
          )
        )
    end
  end

  defp renewed_device(_member_id, _session_token, _old_endpoint), do: nil

  defp session_id(_member_id, nil), do: {:ok, nil}

  defp session_id(member_id, token) when is_binary(token) do
    case Techat.Accounts.session_token_id(member_id, token) do
      nil -> {:error, :not_found}
      id -> {:ok, id}
    end
  end

  defp session_id(_member_id, _token), do: {:error, :not_found}

  defp parse(%{"endpoint" => endpoint, "keys" => %{"p256dh" => p256dh, "auth" => auth}})
       when is_binary(endpoint) and is_binary(p256dh) and is_binary(auth) and
              byte_size(endpoint) <= 2_048 and byte_size(p256dh) <= 200 and
              byte_size(auth) <= 100 do
    with {:ok, p256dh} <- decode(p256dh),
         {:ok, auth} <- decode(auth),
         true <- byte_size(auth) == 16 and valid_point?(p256dh) do
      {:ok, endpoint, p256dh, auth}
    else
      _ -> {:error, :invalid}
    end
  end

  defp parse(_attrs), do: {:error, :invalid}

  defp decode(text),
    do: text |> String.trim_trailing("=") |> Base.url_decode64(padding: false)

  # A browser's key must be a point on P-256, or nothing can be encrypted to it.
  defp valid_point?(<<4, _::binary-64>> = point) do
    {_public, private} = :crypto.generate_key(:ecdh, :prime256v1)
    _ = :crypto.compute_key(:ecdh, point, private, :prime256v1)
    true
  rescue
    _ -> false
  end

  defp valid_point?(_), do: false

  defp suggested_name(name) do
    changeset = Subscription.name_changeset(%Subscription{}, %{"name" => name})
    if changeset.valid?, do: Ecto.Changeset.get_field(changeset, :name), else: "This browser"
  end

  @doc "A changeset for renaming a device."
  def change_name(subscription \\ %Subscription{}, attrs \\ %{}),
    do: Subscription.name_changeset(subscription, attrs)

  @doc "Renames one of the acting person's devices: `{:ok, subscription}`, a changeset or `:not_found`."
  def rename(scope, id, attrs) do
    with {:ok, subscription} <- get(scope, id) do
      subscription |> Subscription.name_changeset(attrs) |> Repo.update()
    end
  end

  @doc "Removes one of the acting person's devices: `:ok` or `{:error, :not_found}`."
  def remove(%Scope{member: %Member{kind: "person", id: me}}, id) do
    with {:ok, id} <- Techat.Accounts.parse_id(id),
         {1, _} <-
           Repo.delete_all(from(s in Subscription, where: s.id == ^id and s.member_id == ^me)) do
      Techat.Accounts.GettingStarted.changed(me)
      :ok
    else
      _ -> {:error, :not_found}
    end
  end

  def remove(_scope, _id), do: {:error, :not_found}

  @doc """
  Removes the member's device with this endpoint, if there is one: a
  browser signing out says which endpoint it had, so a device saved before
  devices belonged to a session goes too.
  """
  def forget_endpoint(member_id, endpoint) when is_binary(endpoint) do
    Repo.delete_all(
      from(s in Subscription, where: s.member_id == ^member_id and s.endpoint == ^endpoint)
    )

    :ok
  end

  def forget_endpoint(_member_id, _endpoint), do: :ok

  @doc false
  # Every device of one member, as ending all their sessions needs.
  def remove_for_member(member_id) do
    Repo.delete_all(from(s in Subscription, where: s.member_id == ^member_id))
    :ok
  end

  @doc false
  # Every device of one member but those of the session `keep_id`, as
  # ending every other session needs: devices with no session go too.
  def remove_for_member_except(member_id, keep_id) do
    Repo.delete_all(
      from(s in Subscription,
        where:
          s.member_id == ^member_id and
            (is_nil(s.session_token_id) or s.session_token_id != ^keep_id)
      )
    )

    :ok
  end

  @doc "Removes every device of every person, as replacing the keys needs. Returns how many."
  def remove_all do
    {count, _} = Repo.delete_all(Subscription)
    count
  end

  @doc false
  # True when the member has a device.
  def any?(member_id), do: Repo.exists?(from(s in Subscription, where: s.member_id == ^member_id))

  @doc false
  # Every device of one member, for sending.
  def for_member(member_id),
    do: Repo.all(from(s in Subscription, where: s.member_id == ^member_id, order_by: [asc: s.id]))

  @doc false
  # A send went through: the device was used now and is not failing.
  def sent(%Subscription{id: id}) do
    now = DateTime.utc_now(:second)

    Repo.update_all(from(s in Subscription, where: s.id == ^id),
      set: [last_used_at: now, failing_since: nil, failures: 0]
    )

    :ok
  end

  @doc false
  # The push service says the device is gone (404 or 410): remove it.
  def gone(%Subscription{id: id}) do
    Repo.delete_all(from(s in Subscription, where: s.id == ^id))
    :ok
  end

  @doc false
  # Any other failure counts; the device goes once it has failed for a week.
  def failed(%Subscription{id: id}, now \\ DateTime.utc_now(:second)) do
    Repo.update_all(from(s in Subscription, where: s.id == ^id and is_nil(s.failing_since)),
      set: [failing_since: now]
    )

    Repo.update_all(from(s in Subscription, where: s.id == ^id), inc: [failures: 1])
    cutoff = DateTime.add(now, -@failing_for_seconds)

    Repo.delete_all(from(s in Subscription, where: s.id == ^id and s.failing_since <= ^cutoff))

    :ok
  end

  ## Settings

  @doc "The acting person's settings; every kind on when they have changed nothing."
  def settings(%Scope{member: %Member{id: me}}), do: settings_for(me)

  @doc false
  def settings_for(member_id),
    do: Repo.get_by(Settings, member_id: member_id) || %Settings{member_id: member_id}

  @doc "A changeset for the settings form."
  def change_settings(%Settings{} = settings, attrs \\ %{}),
    do: Settings.changeset(settings, attrs)

  @doc "Saves the acting person's settings: `{:ok, settings}` or a changeset."
  # One row per person, written as an upsert so two saves at once both land.
  def update_settings(%Scope{member: %Member{kind: "person"}} = scope, attrs)
      when is_map(attrs) do
    changeset = scope |> settings() |> Settings.changeset(attrs)

    with {:ok, settings} <- Ecto.Changeset.apply_action(changeset, :update) do
      Repo.insert(Ecto.put_meta(%{settings | id: nil}, state: :built),
        on_conflict: {:replace, Settings.kinds() ++ [:show_text]},
        conflict_target: :member_id,
        returning: true
      )
    end
  end

  def update_settings(_scope, _attrs), do: {:error, :not_found}
end
