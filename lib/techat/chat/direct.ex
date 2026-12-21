defmodule Techat.Chat.Direct do
  @moduledoc """
  Direct messages: rooms of kind `direct` with a fixed list of two to
  eight people and no name. Starting one with the same people reopens the
  existing conversation; a unique key made from the sorted member ids keeps
  it one, also when two people start it at the same moment. Access is the
  ordinary rule (`Techat.Chat.Access`): only its members may read it. A
  guest is in one only with people who share a room with them; one they are
  already in stays readable.
  Reached through `Techat.Chat`.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat.{Access, Events, Membership, Room}

  @max_members 8
  @list_limit 200

  @doc "The most people in one direct message, the starter included."
  def max_members, do: @max_members

  @doc """
  Opens the direct message between the acting member and these others,
  starting it if it does not exist. Returns `{:ok, room}`, or
  `{:error, reason}`: `:no_members` when nobody else is chosen,
  `:too_many` past #{@max_members} people, `:no_member` when one is not an
  active member, `:too_fast` past the rate in `Techat.Chat.ActionLimiter`.
  """
  def start_direct(%Scope{member: %Member{id: me}} = scope, other_ids) when is_list(other_ids) do
    # A direct message is between people; agents never start or join one.
    with true <- (Access.person?(scope) and Access.active?(scope)) || {:error, :not_found},
         # A long list is refused before anything is parsed or looked up.
         true <- length(other_ids) <= 2 * @max_members || {:error, :too_many},
         :ok <- Techat.Chat.ActionLimiter.hit(:direct, me),
         {:ok, ids} <- parse_ids(other_ids),
         ids = Enum.sort(Enum.uniq([me | ids])),
         :ok <- check_size(ids),
         true <- length(active(ids)) == length(ids) || {:error, :no_member},
         true <- guests_share_rooms?(ids) || {:error, :no_member} do
      key = Enum.join(ids, ",")

      result =
        Repo.transact(fn ->
          case Repo.get_by(Room, direct_key: key) do
            %Room{} = room -> {:ok, {room, :existing}}
            nil -> insert_direct(key, ids)
          end
        end)

      case result do
        {:ok, {room, :new}} ->
          Events.rooms_changed(ids)
          {:ok, room}

        {:ok, {room, :existing}} ->
          {:ok, room}

        # Another request made it first, between our read and our write.
        {:error, %Ecto.Changeset{}} ->
          {:ok, Repo.get_by!(Room, direct_key: key)}

        error ->
          error
      end
    end
  end

  def start_direct(_scope, _ids), do: {:error, :no_member}

  defp insert_direct(key, ids) do
    changeset =
      %Room{kind: "direct", name: "", direct_key: key, slug: "dm-" <> random_slug()}
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.unique_constraint(:direct_key)

    with {:ok, room} <- Repo.insert(changeset) do
      now = DateTime.utc_now(:second)

      rows =
        for id <- ids,
            do: %{room_id: room.id, member_id: id, inserted_at: now, updated_at: now}

      Repo.insert_all(Membership, rows)
      {:ok, {room, :new}}
    end
  end

  defp parse_ids(ids) do
    Enum.reduce_while(ids, {:ok, []}, fn id, {:ok, acc} ->
      case Techat.Accounts.parse_id(id) do
        {:ok, id} -> {:cont, {:ok, [id | acc]}}
        _ -> {:halt, {:error, :no_member}}
      end
    end)
  end

  defp check_size(ids) do
    cond do
      length(ids) < 2 -> {:error, :no_members}
      length(ids) > @max_members -> {:error, :too_many}
      true -> :ok
    end
  end

  # A guest is in a direct message only with people who share a room with
  # them (an open or private room, not another direct message), whoever
  # starts it: a guest learns of nobody outside their rooms.
  defp guests_share_rooms?(ids) do
    guests = Repo.all(from(m in Member, where: m.id in ^ids and m.role == "guest", select: m.id))

    Enum.all?(guests, fn guest ->
      others = List.delete(ids, guest)
      MapSet.subset?(MapSet.new(others), MapSet.new(room_mates(guest, others)))
    end)
  end

  # Of `candidates`, the ones who share an open or private room with `member_id`.
  defp room_mates(member_id, candidates) do
    from(m in Membership,
      join: r in Room,
      on: r.id == m.room_id and r.kind != "direct",
      join: mine in Membership,
      on: mine.room_id == m.room_id and mine.member_id == ^member_id,
      where: m.member_id in ^candidates,
      distinct: true,
      select: m.member_id
    )
    |> Repo.all()
  end

  defp active(ids),
    do:
      Repo.all(
        from(m in Member,
          where: m.id in ^ids and m.kind == "person" and is_nil(m.deactivated_at),
          select: m.id
        )
      )

  defp random_slug,
    do: :crypto.strong_rand_bytes(8) |> Base.encode32(case: :lower, padding: false)

  @doc """
  The member's direct messages for the sidebar, with their members, most
  recently started first, at most #{@list_limit}.
  """
  def list_my_direct(%Scope{} = scope) do
    from(r in Access.readable_rooms(scope),
      join: m in Membership,
      on: m.room_id == r.id and m.member_id == ^scope.member.id,
      where: r.kind == "direct",
      order_by: [desc: r.id],
      limit: @list_limit,
      preload: :members
    )
    |> Repo.all()
  end

  def list_my_direct(_scope), do: []

  @doc """
  Active people someone may start a direct message with, by name: everyone
  else, except a guest who shares no room with them. A guest's choices are
  only the people who share a room with them.
  """
  def list_direct_choices(%Scope{member: %Member{id: me}} = scope) do
    if Access.person?(scope) and Access.active?(scope) do
      query =
        from(m in Member,
          as: :person,
          where: m.id != ^me and m.kind == "person" and is_nil(m.deactivated_at),
          order_by: [asc: fragment("lower(?)", m.name), asc: m.id],
          limit: @list_limit
        )

      shares_a_room =
        from(ms in Membership,
          join: r in Room,
          on: r.id == ms.room_id and r.kind != "direct",
          join: mine in Membership,
          on: mine.room_id == ms.room_id and mine.member_id == ^me,
          where: ms.member_id == parent_as(:person).id
        )

      if Access.guest?(scope),
        do: query |> where(exists(shares_a_room)) |> Repo.all(),
        else: query |> where([m], m.role != "guest" or exists(shares_a_room)) |> Repo.all()
    else
      []
    end
  end

  @doc """
  What the member reads as the room's name, as `{:ok, label}`: for a direct
  message, the other members. `{:error, :not_found}` for anyone who may not
  read the room, so its members' names never reach them.
  """
  def room_label(%Scope{member: %Member{id: me}} = scope, %Room{} = room) do
    with :ok <- Access.check_read(scope, room) do
      case room do
        %Room{kind: "direct"} -> {:ok, room |> Repo.preload(:members) |> Room.label(me)}
        %Room{name: name} -> {:ok, name}
      end
    end
  end

  def room_label(_scope, _room), do: {:error, :not_found}
end
