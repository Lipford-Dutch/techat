defmodule Techat.Chat.Room do
  @moduledoc """
  A room: open (any member may join), private (members add each other) or,
  from M3, direct. The slug is made once from the name and never changes, so
  links and agents keep working after a rename.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @name_max 80
  @slug_max 40

  schema "rooms" do
    field :name, :string
    field :slug, :string
    field :kind, :string, default: "open"
    field :join_by_default, :boolean, default: false
    field :archived_at, :utc_datetime
    belongs_to :created_by, Techat.Accounts.Member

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

  defp validate_name(changeset) do
    changeset
    |> update_change(:name, &if(is_binary(&1), do: String.trim(&1), else: &1))
    |> validate_required([:name], message: "Enter a name.")
    |> validate_length(:name, max: @name_max, message: "Use #{@name_max} characters or fewer.")
    |> validate_change(:name, fn :name, value ->
      if not String.valid?(value) or String.match?(value, ~r/[[:cntrl:]]/u),
        do: [name: "Remove the control characters."],
        else: []
    end)
  end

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

  @doc "True when the room is archived and so read-only."
  def archived?(%__MODULE__{archived_at: nil}), do: false
  def archived?(%__MODULE__{}), do: true
end
