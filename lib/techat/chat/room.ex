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
  @topic_max 200

  schema "rooms" do
    field :name, :string
    field :slug, :string
    field :topic, :string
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

  @doc "A changeset for a room's name and optional one-line topic. The slug stays."
  def rename_changeset(room, attrs) do
    room
    |> cast(attrs, [:name, :topic])
    |> validate_name()
    |> validate_topic()
  end

  # The same rule as a member's display name (Techat.Names).
  defp validate_name(changeset), do: Techat.Names.validate(changeset, :name)

  # Optional one-line plain text, up to 200 characters. Blank clears the topic to nil.
  defp validate_topic(changeset) do
    changeset
    |> update_change(:topic, &normalize_topic/1)
    |> validate_length(:topic,
      max: @topic_max,
      message: "Use #{@topic_max} characters or fewer."
    )
    |> validate_length(:topic,
      max: @topic_max * 4,
      count: :bytes,
      message: "This topic is too long to save. Use fewer or simpler characters."
    )
    |> validate_change(:topic, fn :topic, topic ->
      if not String.valid?(topic) or topic =~ ~r/[[:cntrl:]\p{Zl}\p{Zp}]/u do
        [{:topic, "Keep the topic on one line with no control characters."}]
      else
        []
      end
    end)
  end

  # Direction marks go, the ends are trimmed as a name's are, and a topic with
  # nothing visible left (only spaces, zero-width or other format
  # characters, by the rule messages and names use) is no topic.
  defp normalize_topic(value) when is_binary(value) do
    if String.valid?(value) do
      trimmed = value |> Techat.Names.strip_direction_marks() |> Techat.Names.trim()
      if Techat.Text.visible?(trimmed), do: trimmed, else: nil
    else
      value
    end
  end

  defp normalize_topic(other), do: other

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
