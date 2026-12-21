defmodule Techat.Work.Connectors do
  @moduledoc """
  A person's connector tokens: made and revoked by that person on their
  profile, each with a name, shown once and stored only as a SHA-256
  digest (`Techat.Work.ConnectorToken`). A connector token works only on
  the connector routes and sees only its person's agents' work.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat.Access
  alias Techat.Work.{Connector, ConnectorToken}

  @max_per_person 20
  @touch_after_seconds 15
  @machine_max 64

  @doc "The most connectors one person may have."
  def max_per_person, do: @max_per_person

  @doc "A changeset for the form that names a new connector."
  def change_connector(attrs \\ %{}), do: Connector.changeset(%Connector{}, attrs)

  @doc "The acting person's connectors, newest first."
  def list_connectors(%Scope{member: %Member{id: me}} = scope) do
    if person?(scope) do
      from(c in Connector, where: c.member_id == ^me, order_by: [desc: c.id])
      |> Repo.all()
    else
      []
    end
  end

  def list_connectors(_scope), do: []

  @doc """
  Makes a connector for the acting person: `{:ok, connector, token}`, the
  token shown once. `{:error, :too_many}` past #{@max_per_person},
  `{:error, :too_fast}` past the per-member limit, or a changeset.
  """
  def add_connector(%Scope{member: %Member{id: me}} = scope, attrs) do
    changeset = Connector.changeset(%Connector{member_id: me}, attrs)

    with true <- person?(scope) || {:error, :not_found},
         true <- changeset.valid? || {:error, Map.put(changeset, :action, :insert)},
         :ok <- Techat.Chat.ActionLimiter.hit(:connector, me) do
      Repo.transact(fn ->
        count = Repo.aggregate(from(c in Connector, where: c.member_id == ^me), :count)

        cond do
          # Checked again under the write lock: a person made a guest a
          # moment ago makes no connector (`Techat.Accounts.Admin.make_guest/3`).
          not person?(scope) ->
            {:error, :not_found}

          count >= @max_per_person ->
            {:error, :too_many}

          true ->
            {token, digest} = ConnectorToken.build()

            with {:ok, connector} <-
                   changeset |> Ecto.Changeset.put_change(:token_hash, digest) |> Repo.insert() do
              {:ok, {connector, token}}
            end
        end
      end)
      |> case do
        {:ok, {connector, token}} -> {:ok, connector, token}
        error -> error
      end
    end
  end

  def add_connector(_scope, _attrs), do: {:error, :not_found}

  @doc "Revokes one of the acting person's connectors; its token stops working at once."
  def revoke_connector(%Scope{member: %Member{id: me}} = scope, id) do
    with true <- person?(scope) || {:error, :not_found},
         {:ok, id} <- Techat.Accounts.parse_id(id),
         {1, _} <-
           Repo.delete_all(from(c in Connector, where: c.id == ^id and c.member_id == ^me)) do
      # A take of this connector waiting for work stops waiting.
      Techat.Work.Events.connectors_changed(me)
      :ok
    else
      {0, _} -> {:error, :not_found}
      error -> error
    end
  end

  def revoke_connector(_scope, _id), do: {:error, :not_found}

  @doc """
  The connector holding a bearer token, with its person, as `{:ok,
  connector}`; `:error` for anything else (not a connector token, an
  unknown or revoked one, a person who was deactivated). Marks it checked
  in, at most every #{@touch_after_seconds} seconds, and records the
  machine it names (`X-Connector-Machine`) whenever that changes. A
  machine name that is missing or not usable (see `machine/1`) leaves the
  one recorded as it was.
  """
  def authenticate(token, machine \\ nil) do
    with {:ok, digest} <- ConnectorToken.hash_token(token),
         %Connector{} = connector <-
           Repo.one(from(c in Connector, where: c.token_hash == ^digest, preload: :member)),
         true <- Plug.Crypto.secure_compare(connector.token_hash, digest),
         %Member{kind: "person"} = member <- connector.member,
         # A guest has no connectors (`Techat.Accounts.Admin.make_guest/3`).
         true <- Access.full_member?(Scope.for_member(member)) do
      {:ok, touch(connector, machine(machine))}
    else
      _ -> :error
    end
  end

  @doc """
  A machine name as a connector sends it, tidied: trimmed, at most
  #{@machine_max} characters, printable text only. `nil` for anything
  else (missing, empty, not UTF-8, or holding control characters), which
  is ignored rather than refused, so an older connector is unaffected.
  """
  def machine(name) when is_binary(name) do
    name = String.trim(name)

    cond do
      name == "" -> nil
      not String.valid?(name) -> nil
      name =~ ~r/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u -> nil
      true -> String.slice(name, 0, @machine_max)
    end
  end

  def machine(_name), do: nil

  defp touch(%Connector{last_seen_at: seen, machine: known} = connector, machine) do
    now = DateTime.utc_now(:second)
    machine = machine || known

    if is_nil(seen) or DateTime.diff(now, seen) >= @touch_after_seconds or machine != known do
      Repo.update_all(from(c in Connector, where: c.id == ^connector.id),
        set: [last_seen_at: now, machine: machine]
      )

      %{connector | last_seen_at: now, machine: machine}
    else
      connector
    end
  end

  # A guest makes no connectors.
  defp person?(scope), do: Access.full_member?(scope)
end
