defmodule Techat.Webhooks.Webhook do
  @moduledoc """
  An owner-managed outbound webhook: a name, a URL, the events it is sent,
  the room they come from (nil for every open room; never a direct
  message), whether private addresses are allowed, and the Standard
  Webhooks signing secret, shown once when it is made. The last delivery's
  outcome is kept for the admin page.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @default_events ~w(message.created mention.created work.updated)
  @events ~w(message.created message.updated message.deleted mention.created work.updated)

  schema "webhooks" do
    field :name, :string
    field :url, :string
    field :secret, :string, redact: true
    field :events, Techat.Accounts.PersonalToken.Scopes
    field :allow_private, :boolean, default: false
    field :last_status, :integer
    field :last_error, :string
    field :last_attempt_at, :utc_datetime
    field :last_success_at, :utc_datetime
    field :broken_reason, :string, virtual: true
    field :deliveries, {:array, :map}, virtual: true, default: []
    belongs_to :room, Techat.Chat.Room
    belongs_to :created_by, Techat.Accounts.Member

    timestamps(type: :utc_datetime)
  end

  @doc "Every event a webhook can be sent."
  def events, do: @events

  @doc "Events ticked by default on the add form; edit and delete are opt-in."
  def default_events, do: @default_events

  @doc false
  def changeset(webhook, attrs) do
    webhook
    |> cast(attrs, [:name, :url, :events, :allow_private, :room_id])
    |> Techat.Names.validate(:name, max: 40)
    |> validate_required([:url])
    |> validate_length(:url, max: 2000)
    |> validate_required([:events], message: "Choose at least one.")
    |> validate_change(:events, fn :events, events ->
      cond do
        events == [] -> [events: "Choose at least one."]
        Enum.all?(events, &(&1 in @events)) -> []
        true -> [events: "Choose only from #{Enum.join(@events, ", ")}."]
      end
    end)
    |> update_change(:events, fn events -> Enum.filter(@events, &(&1 in events)) end)
  end
end
