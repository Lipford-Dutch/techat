defmodule Techat.Chat.Rooms do
  @moduledoc """
  Finding, listing, creating, renaming and archiving rooms. Reached through
  `Techat.Chat`.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Admin, Scope}
  alias Techat.Chat.{Access, Events, Membership, Room}

  @page_size 50
  @sidebar_limit 200
  # Paths under /rooms that are pages, not rooms.
  @reserved_slugs ~w(new)

  @doc "How many rooms one page of the browse list holds."
  def page_size, do: @page_size

  @doc "The room with this slug, when the member may read it; else `{:error, :not_found}`."
  def get_room(scope, slug) when is_binary(slug) and byte_size(slug) <= 64 do
    case Repo.get_by(Access.readable_rooms(scope), slug: slug) do
      nil -> {:error, :not_found}
      room -> {:ok, room}
    end
  end

  def get_room(_scope, _slug), do: {:error, :not_found}

  @doc "The room with this id, when the member may read it; else `{:error, :not_found}`."
  def get_room_by_id(scope, id) do
    with {:ok, id} <- Techat.Accounts.parse_id(id),
         %Room{} = room <- Repo.get(Room, id) || {:error, :not_found},
         :ok <- Access.check_read(scope, room) do
      {:ok, room}
    end
  end

  @doc """
  The member's rooms for the sidebar: joined and not archived, by name, at
  most #{@sidebar_limit}. Direct messages are listed apart
  (`Techat.Chat.Direct.list_my_direct/1`).
  """
  def list_my_rooms(%Scope{} = scope) do
    from(r in Access.readable_rooms(scope),
      join: m in Membership,
      on: m.room_id == r.id and m.member_id == ^scope.member.id,
      where: is_nil(r.archived_at) and r.kind != "direct",
      order_by: [asc: fragment("lower(?)", r.name), asc: r.id],
      limit: @sidebar_limit
    )
    |> Repo.all()
  end

  @doc """
  One page of open rooms for "Browse rooms", by name, as
  `{rooms, joined_ids, more?}`. Pages start at 1. Private rooms are never
  listed here, and a guest, who browses no rooms, gets none.
  """
  def list_open_rooms(%Scope{} = scope, page \\ 1) when is_integer(page) and page > 0 do
    if Access.guest?(scope), do: {[], MapSet.new(), false}, else: open_rooms_page(scope, page)
  end

  defp open_rooms_page(scope, page) do
    rooms =
      from(r in Access.readable_rooms(scope),
        where: r.kind == "open" and is_nil(r.archived_at),
        order_by: [asc: fragment("lower(?)", r.name), asc: r.id],
        limit: ^(@page_size + 1),
        offset: ^((page - 1) * @page_size)
      )
      |> Repo.all()

    rooms_page = Enum.take(rooms, @page_size)
    {rooms_page, joined_ids(scope, rooms_page), length(rooms) > @page_size}
  end

  @doc "Archived rooms the member may read, newest first, at most #{@page_size}."
  def list_archived_rooms(%Scope{} = scope) do
    from(r in Access.readable_rooms(scope),
      where: not is_nil(r.archived_at),
      order_by: [desc: r.archived_at, desc: r.id],
      limit: @page_size
    )
    |> Repo.all()
  end

  defp joined_ids(_scope, []), do: MapSet.new()

  defp joined_ids(scope, rooms) do
    ids = Enum.map(rooms, & &1.id)

    from(m in Membership,
      where: m.member_id == ^scope.member.id and m.room_id in ^ids,
      select: m.room_id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  @doc "A changeset for the new-room form."
  def change_room(attrs \\ %{}), do: Room.create_changeset(%Room{}, attrs)

  @doc """
  Creates an open or private room; its creator is its first member. Two rooms
  with the same name get two slugs (`ops`, `ops-2`): the slug is picked and
  the room inserted in one write transaction, and a unique index backs it.
  """
  def create_room(%Scope{} = scope, attrs) do
    changeset = Room.create_changeset(%Room{created_by_id: scope.member.id}, attrs)

    # Agents and guests never create rooms.
    with true <- Access.full_member?(scope) || {:error, :not_found},
         true <- changeset.valid? || {:error, Map.put(changeset, :action, :insert)} do
      result =
        Repo.transact(fn ->
          slug = free_slug(Room.slugify(Ecto.Changeset.get_field(changeset, :name)))

          with {:ok, room} <-
                 changeset
                 |> Ecto.Changeset.put_change(:slug, slug)
                 |> Ecto.Changeset.unique_constraint(:slug,
                   message: "Another room took this name a moment ago. Try again."
                 )
                 |> Repo.insert() do
            Repo.insert!(%Membership{room_id: room.id, member_id: scope.member.id})
            {:ok, room}
          end
        end)

      with {:ok, _room} <- result, do: Events.rooms_changed(scope.member.id)
      result
    end
  end

  defp free_slug(base) do
    taken =
      from(r in Room,
        where: r.slug == ^base or like(r.slug, ^"#{base}-%"),
        select: r.slug
      )
      |> Repo.all()
      |> MapSet.new()
      |> MapSet.union(MapSet.new(@reserved_slugs))

    Stream.iterate(1, &(&1 + 1))
    |> Stream.map(fn
      1 -> base
      n -> "#{base}-#{n}"
    end)
    |> Enum.find(&(not MapSet.member?(taken, &1)))
  end

  @doc """
  True when the member may rename and archive the room: its creator, or the
  owner of the install, while they may read it. Nobody renames or archives a
  direct message, and no agent or guest manages a room.
  """
  def can_manage?(%Scope{} = scope, %Room{} = room) do
    Access.person?(scope) and not Room.direct?(room) and Access.can_read?(scope, room) and
      (room.created_by_id == scope.member.id or Admin.owner?(scope)) and
      Access.full_member?(scope)
  end

  def can_manage?(_scope, _room), do: false

  @doc "A changeset for the rename form."
  def change_rename(%Room{} = room, attrs \\ %{}), do: Room.rename_changeset(room, attrs)

  @doc "Renames a room. The slug, and so its address, stays."
  def rename_room(scope, room_id, attrs) do
    with {:ok, room} <- managed_room(scope, room_id),
         {:ok, room} <- room |> Room.rename_changeset(attrs) |> Repo.update() do
      announce(room)
      {:ok, room}
    end
  end

  @doc "Archives a room: it leaves the sidebar and takes no posts until unarchived."
  def archive_room(scope, room_id), do: set_archived(scope, room_id, DateTime.utc_now(:second))

  @doc "Unarchives a room."
  def unarchive_room(scope, room_id), do: set_archived(scope, room_id, nil)

  defp set_archived(scope, room_id, value) do
    with {:ok, room} <- managed_room(scope, room_id),
         {:ok, {room, withdrawn}} <-
           Repo.transact(fn ->
             with {:ok, room} <-
                    room |> Ecto.Changeset.change(archived_at: value) |> Repo.update() do
               withdrawn =
                 if value,
                   do: Techat.Questions.withdraw_for([room_id: room.id], "room_archived"),
                   else: []

               {:ok, {room, withdrawn}}
             end
           end) do
      announce(room)
      Techat.Questions.announce(withdrawn)
      if value, do: Techat.Work.recheck(:room_id, room.id)
      {:ok, room}
    end
  end

  defp managed_room(scope, room_id) do
    with {:ok, room} <- get_room_by_id(scope, room_id) do
      if can_manage?(scope, room), do: {:ok, room}, else: {:error, :not_allowed}
    end
  end

  # A rename or an archive shows on the room page and in members' sidebars.
  defp announce(room) do
    Events.to_room(room.id, {:room_updated, room})

    from(m in Membership, where: m.room_id == ^room.id, select: m.member_id)
    |> Repo.all()
    |> Events.rooms_changed()
  end
end
