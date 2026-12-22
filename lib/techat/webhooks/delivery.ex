defmodule Techat.Webhooks.Delivery do
  @moduledoc """
  One outbound webhook delivery record: its `webhook-id` (`event_id`, reused
  on Retry so receivers de-duplicate), event name, subject reference
  (`subject_type`, `subject_id` — never any message body at rest), status
  (`pending`, `delivered`, `failed`), HTTP status or short failure text,
  attempt count and timestamps. Every try and manual Retry rebuilds the
  payload from the current database state so removed messages and rooms a
  webhook may no longer export are never sent.
  """
  use Ecto.Schema

  schema "webhook_deliveries" do
    field :event_id, :string
    field :event_type, :string
    field :subject_type, :string
    field :subject_id, :integer
    field :subject_status, :string
    field :status, :string
    field :http_status, :integer
    field :result_text, :string
    field :attempts, :integer, default: 0
    field :is_test, :boolean, default: false
    field :attempted_at, :utc_datetime
    field :inserted_at, :utc_datetime
    field :retryable, :boolean, virtual: true, default: false
    field :retry_note, :string, virtual: true

    belongs_to :webhook, Techat.Webhooks.Webhook
  end
end
