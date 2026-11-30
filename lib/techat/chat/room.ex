defmodule Techat.Chat.Room do
  @moduledoc """
  A room: open (any member may join), private (members add each other) or
  direct. The slug is made once from the name and never changes, so links
  and agents keep working after a rename. A direct room (a direct message)
  has no name, a fixed member list and a `direct_key` naming its members.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @slug_max 40

  schema "rooms" do
    field :name, :string
    field :slug, :string
    field :kind, :string, default: "open"
    field :join_by_default, :boolean, default: false
    field :archived_at, :utc_datetime
    field :direct_key, :string
    belongs_to :created_by, Techat.Accounts.Member
    many_to_many :members, Techat.Accounts.Member, join_through: Techat.Chat.Membership

    timestamps(type: :utc_datetime)
  end

  @doc "A changeset for a new room: its name and kind."
  def create_changeset(room, attrs) do
    room
    |> cast(attrs, [:name, :kind])
    |> validate_name()
    |> validate_inclusion(:kind, ~w(open private), message: "Choose open or private.")
  end

  @doc "A changeset for a new name. The slug stays."
  def rename_changeset(room, attrs) do
    room
    |> cast(attrs, [:name])
    |> validate_name()
  end

  # The same rule as a member's display name (Techat.Names).
  defp validate_name(changeset), do: Techat.Names.validate(changeset, :name)

  @doc """
  The slug for a name: lowercase letters, digits and hyphens, at most
  #{@slug_max} characters. A name with none of those gives "room".
  """
  def slugify(name) when is_binary(name) do
    name
    |> String.normalize(:nfd)
    # Accents come apart from their letters under NFD; drop them ("é" -> "e").
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.trim("-")
    |> String.slice(0, @slug_max)
    |> String.trim_trailing("-")
    |> case do
      "" -> "room"
      slug -> slug
    end
  end

  @doc "True for a direct message."
  def direct?(%__MODULE__{kind: kind}), do: kind == "direct"

  @doc """
  What a person reads as the room's name. A direct message has none, so it
  is the other members' names, which needs `members` preloaded.
  """
  def label(%__MODULE__{kind: "direct", members: members}, viewer_id) when is_list(members) do
    case for(m <- members, m.id != viewer_id, do: m.name) |> Enum.sort() do
      [] -> "Just you"
      names -> Enum.join(names, ", ")
    end
  end

  def label(%__MODULE__{kind: "direct"}, _viewer_id), do: "Direct message"
  def label(%__MODULE__{name: name}, _viewer_id), do: name

  @doc "True when the room is archived and so read-only."
  def archived?(%__MODULE__{archived_at: nil}), do: false
  def archived?(%__MODULE__{}), do: true
end
