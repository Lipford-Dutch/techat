defmodule Techat.Link.Receipt do
  @moduledoc false
  use Ecto.Schema

  schema "link_received_events" do
    field :connection_id, :integer
    field :event_id, :string
  end
end
