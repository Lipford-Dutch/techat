defmodule Techat.Webhooks.Delivery do
  @moduledoc """
  One outbound webhook delivery record: its `webhook-id` (`event_id`, reused
  on Retry so receivers de-duplicate), event name, status (`pending`,
  `delivered`, `failed`), HTTP status or short failure text, attempt count
  and timestamps. The JSON `payload` is kept only while a non-test delivery
  has not been delivered yet, so Retry can resend it without storing bodies
  for delivered or test rows.
  """
  use Ecto.Schema

  schema "webhook_deliveries" do
    field :event_id, :string
    field :event_type, :string
    field :status, :string
    field :http_status, :integer
    field :result_text, :string
    field :attempts, :integer, default: 0
    field :is_test, :boolean, default: false
    field :payload, :string
    field :attempted_at, :utc_datetime
    field :inserted_at, :utc_datetime

    belongs_to :webhook, Techat.Webhooks.Webhook
  end
end
