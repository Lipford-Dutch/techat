defmodule Techat.Link.Project do
  @moduledoc false
  use Ecto.Schema

  schema "link_external_links" do
    field :connection_id, :integer
    field :room_id, :integer
    field :project_id, :string
    field :url, :string
    field :preview, :map
    field :fetched, :integer
    field :archived, :boolean
  end
end
