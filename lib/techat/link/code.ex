defmodule Techat.Link.Code do
  @moduledoc false
  use Ecto.Schema

  schema "link_pairing_codes" do
    field :digest, :binary, redact: true
    field :expires, :integer
    field :attempts, :integer
    field :private, :boolean
    field :scopes, :map
  end
end
