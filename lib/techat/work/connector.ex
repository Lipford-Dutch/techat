defmodule Techat.Work.Connector do
  @moduledoc """
  A person's connector: its name, the SHA-256 digest of its token, when
  it last checked in (any request made with the token) and the machine it
  last named in `X-Connector-Machine`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "connectors" do
    field :name, :string
    field :token_hash, :binary, redact: true
    field :last_seen_at, :utc_datetime
    field :machine, :string
    belongs_to :member, Techat.Accounts.Member

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc "A changeset for the name a person gives a new connector."
  def changeset(connector, attrs) do
    connector
    |> cast(attrs, [:name])
    |> Techat.Names.validate(:name, max: 40)
  end
end
