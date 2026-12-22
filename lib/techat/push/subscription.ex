defmodule Techat.Push.Subscription do
  @moduledoc """
  One browser on one device that may be sent notifications: the push
  service's `endpoint`, the browser's public key (`p256dh`) and `auth`
  secret, a name the person can change, when it was added and last used,
  and the run of failed sends since `failing_since`.

  A device belongs to the session that turned it on (`session_token_id`):
  the database deletes it with that session, however the session ends.
  A device saved before sessions were kept here has none until its browser
  opens techat again and ties it to its session (`Techat.Push.adopt_device/3`).
  Until then it goes when its browser signs out, when it is removed on
  Profile, or when its member signs out everywhere else or every session ends.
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
    belongs_to :session_token, Techat.Accounts.MemberToken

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
