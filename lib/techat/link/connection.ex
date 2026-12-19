defmodule Techat.Link.Connection do
  @moduledoc false
  use Ecto.Schema

  schema "link_connections" do
    field :key, :string
    field :instance_id, :string
    field :peer, :map
    field :granted, :map
    field :digest, :binary, redact: true
    field :encrypted, :binary, redact: true
    field :private, :boolean
    field :status, :string
    field :reason, :string
    field :paused_at, :string
    field :created_at, :string
    field :updated_at, :string
    field :retry_until, :integer
    field :retry_at, :integer
    field :cursor, :string
  end
end
