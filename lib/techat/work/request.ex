defmodule Techat.Work.Request do
  @moduledoc """
  A work request: a person asked an agent to start work on a message. It
  holds the agent, who asked, the room, the message and its thread, the
  text and title as they were when asked, and how far it got: `queued`
  (perhaps handed to a connector, with a claim), `started`, and one of the
  final states `finished`, `failed` or `cancelled`, with the exit status
  and a reason in words. The claim is stored only as its SHA-256 digest.
  While it runs it carries the machine whose connector took it and the
  latest progress line that connector reported, and how often that
  connector said it reports progress.
  """
  use Ecto.Schema

  @statuses ~w(queued started finished failed cancelled)
  @open ~w(queued started)

  schema "work_requests" do
    field :title, :string
    field :text, :string
    field :status, :string, default: "queued"
    field :claim_hash, :binary, redact: true
    field :hand_outs, :integer, default: 0
    field :handed_out_at, :utc_datetime
    field :started_at, :utc_datetime
    field :ended_at, :utc_datetime
    field :exit_status, :integer
    field :reason, :string
    field :machine, :string
    field :progress, :string
    field :progress_kind, :string
    field :progress_at, :utc_datetime
    field :silent_warned_at, :utc_datetime
    # How often its connector said it reports progress, in seconds; nil
    # when it said nothing (`Techat.Work.Timeouts` assumes 60).
    field :progress_interval_seconds, :integer
    # Set when shown: none of the agent owner's connectors checked in lately.
    field :connector_quiet?, :boolean, virtual: true, default: false
    belongs_to :agent, Techat.Accounts.Member
    belongs_to :requester, Techat.Accounts.Member
    belongs_to :room, Techat.Chat.Room
    belongs_to :message, Techat.Chat.Message
    belongs_to :thread, Techat.Chat.Message

    timestamps(type: :utc_datetime)
  end

  @doc "Every status, in order."
  def statuses, do: @statuses

  @doc "The statuses a request can still leave."
  def open_statuses, do: @open

  @doc "True while the request is queued or started."
  def open?(%__MODULE__{status: status}), do: status in @open

  @doc "True while a connector holds the request and has not reported it started."
  def handed_out?(%__MODULE__{status: "queued", handed_out_at: at}), do: not is_nil(at)
  def handed_out?(_request), do: false
end
