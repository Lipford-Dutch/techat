defmodule Techat.Link.Delivery do
  @moduledoc false
  use Ecto.Schema

  schema "link_outbox_events" do
    field :connection_id, :integer
    field :event_id, :string
    field :event, :map
    field :attempts, :integer
    field :due, :integer
    field :error, :string
    field :attempted_at, :string
  end
end
