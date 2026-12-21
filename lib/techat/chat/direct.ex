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
  alias Techat.Chat.{Access, Events, Membership, Message, Room, Rooms}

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
          unhide_for_member(room.id, me)
          {:ok, room}

        # Another request made it first, between our read and our write.
        {:error, %Ecto.Changeset{}} ->
          room = Repo.get_by!(Room, direct_key: key)
          unhide_for_member(room.id, me)
          {:ok, room}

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
  The member's direct messages for the sidebar, with their members, sorted by
  their last message (newest first; one with no message sorts by when it was
  started), excluding conversations closed by this member, at most #{@list_limit}.
  """
  def list_my_direct(%Scope{} = scope) do
    latest_messages =
      from(msg in Message,
        group_by: msg.room_id,
        select: %{
          room_id: msg.room_id,
          last_at: max(msg.inserted_at),
          last_id: max(msg.id)
        }
      )

    from(r in Access.readable_rooms(scope),
      join: m in Membership,
      on: m.room_id == r.id and m.member_id == ^scope.member.id,
      left_join: last in subquery(latest_messages),
      on: last.room_id == r.id,
      where: r.kind == "direct" and is_nil(m.hidden_at),
      order_by: [
        desc:
          fragment(
            "strftime('%Y-%m-%dT%H:%M:%fZ', coalesce(?, ?))",
            last.last_at,
            r.inserted_at
          ),
        desc_nulls_last: last.last_id,
        desc: r.id
      ],
      limit: @list_limit,
      preload: :members
    )
    |> Repo.all()
  end

  def list_my_direct(_scope), do: []

  @doc """
  Hides a direct message from the acting member's sidebar only. Closing
  changes nothing for the other people; the conversation returns when a new
  message arrives in it or when opened again from New direct message.
  """
  def close_direct(%Scope{member: %Member{id: me}} = scope, room_id) do
    with true <- (Access.person?(scope) and Access.active?(scope)) || {:error, :not_found},
         {:ok, room} <- Rooms.get_room_by_id(scope, room_id),
         true <- Room.direct?(room) || {:error, :not_found} do
      now = DateTime.utc_now(:second)

      Repo.update_all(
        from(m in Membership, where: m.room_id == ^room.id and m.member_id == ^me),
        set: [hidden_at: now]
      )

      Events.rooms_changed(me)
      {:ok, room}
    end
  end

  def close_direct(_scope, _room_id), do: {:error, :not_found}

  @doc false
  # Brings a closed direct message back to the sidebar for any member who had
  # closed it, when a new message arrives.
  def unhide_direct(%Room{kind: "direct", id: room_id}) do
    hidden_ids =
      from(m in Membership,
        where: m.room_id == ^room_id and not is_nil(m.hidden_at),
        select: m.member_id
      )
      |> Repo.all()

    if hidden_ids != [] do
      Repo.update_all(
        from(m in Membership, where: m.room_id == ^room_id and m.member_id in ^hidden_ids),
        set: [hidden_at: nil]
      )

      Events.rooms_changed(hidden_ids)
    end

    :ok
  end

  def unhide_direct(_room), do: :ok

  defp unhide_for_member(room_id, member_id) do
    {count, _} =
      from(m in Membership,
        where: m.room_id == ^room_id and m.member_id == ^member_id and not is_nil(m.hidden_at)
      )
      |> Repo.update_all(set: [hidden_at: nil])

    if count > 0, do: Events.rooms_changed(member_id)
    :ok
  end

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
