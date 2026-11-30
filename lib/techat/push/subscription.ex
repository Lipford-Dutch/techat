defmodule Techat.Push.Subscription do
  @moduledoc """
  One browser on one device that may be sent notifications: the push
  service's `endpoint`, the browser's public key (`p256dh`) and `auth`
  secret, a name the person can change, when it was added and last used,
  and the run of failed sends since `failing_since`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @endpoint_max_bytes 2_048

  schema "push_subscriptions" do
    field :endpoint, :string, redact: true
    field :p256dh, :binary, redact: true
    field :auth, :binary, redact: true
    field :name, :string
    field :last_used_at, :utc_datetime
    field :failing_since, :utc_datetime
    field :failures, :integer, default: 0
    belongs_to :member, Techat.Accounts.Member

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc "The longest endpoint accepted, in bytes."
  def endpoint_max_bytes, do: @endpoint_max_bytes

  @doc "A changeset for the name of a device."
  def name_changeset(subscription, attrs) do
    subscription
    |> cast(attrs, [:name])
    |> Techat.Names.validate(:name, max: 40)
  end
end
