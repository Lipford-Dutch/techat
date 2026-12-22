defmodule Techat.Link.Activity do
  @moduledoc false
  use Ecto.Schema

  schema "link_activities" do
    field :room_id, :integer
    field :event_id, :string
    field :entry, :map
    field :inserted_at, :utc_datetime
  end
end
