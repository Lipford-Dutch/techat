defmodule Techat.Work do
  @moduledoc """
  Work requests: a person asks an agent to start work on a message, and
  the agent owner's connector, a program on their own machine, takes the
  request and starts a session there (`docs/CONNECTOR-API.md`). A plain
  mention never starts anything; asking is always explicit.

  The parts: `Techat.Work.Rules` (who may ask, and when a request must
  stop), `Techat.Work.Requests` (asking, cancelling, the Work page),
  `Techat.Work.Starters` (an agent's allow-list),
  `Techat.Work.Connectors` (connector tokens), `Techat.Work.Queue` (the
  connector's routes) and `Techat.Work.Timeouts` (the time limits).
  Every function takes the member acting, or for the queue the connector,
  and checks it.
  """

  import Ecto.Query, warn: false
  alias Techat.Work.{Connectors, Queue, Request, Requests, Rules, Starters, Timeouts}

  ## Asking and cancelling

  defdelegate ask_to_start(scope, message_id, agent_id), to: Requests
  defdelegate post_and_ask(scope, room, attrs, files \\ []), to: Requests
  defdelegate startable_agents(scope, room), to: Requests
  defdelegate get_request(scope, id), to: Requests
  defdelegate cancel(scope, id), to: Requests
  defdelegate retry(scope, id), to: Requests
  defdelegate list_requests(scope, page \\ 1), to: Requests
  defdelegate tab_counts(scope, opts \\ []), to: Requests
  defdelegate list_tab(scope, tab, opts \\ []), to: Requests
  defdelegate filter_agent(scope, id), to: Requests
  defdelegate page_size, to: Requests
  defdelegate done_page_size, to: Requests

  @doc "True when the member owns the agent or is on its allow-list."
  def may_start?(%Techat.Accounts.Scope{member: member}, agent),
    do: Rules.may_start?(member.id, agent)

  ## The allow-list

  defdelegate list_starters(scope, agent), to: Starters
  defdelegate starter_choices(scope, agent), to: Starters
  defdelegate allow_starter(scope, agent_id, member_id), to: Starters, as: :allow
  defdelegate remove_starter(scope, agent_id, member_id), to: Starters, as: :remove

  ## Connectors

  defdelegate change_connector(attrs \\ %{}), to: Connectors
  defdelegate list_connectors(scope), to: Connectors
  defdelegate add_connector(scope, attrs), to: Connectors
  defdelegate revoke_connector(scope, id), to: Connectors
  defdelegate authenticate_connector(token, machine \\ nil), to: Connectors, as: :authenticate

  ## The connector's routes

  defdelegate take(connector, wait, agent_ids \\ nil), to: Queue

  defdelegate report_started(connector, id, claim, progress_interval \\ nil),
    to: Queue,
    as: :started

  defdelegate progress_interval_range, to: Timeouts
  defdelegate report_finished(connector, id, claim, exit_status), to: Queue, as: :finished
  defdelegate report_declined(connector, id, claim, code), to: Queue, as: :declined
  defdelegate report_progress(connector, id, claim, kind, message), to: Queue, as: :progress
  defdelegate progress_kinds, to: Queue
  defdelegate progress_max, to: Queue
  defdelegate get_for_connector(connector, id), to: Queue, as: :get
  defdelegate decline_codes, to: Queue
  defdelegate max_wait_seconds, to: Queue

  ## Keeping requests honest

  defdelegate sweep(now \\ DateTime.utc_now(:second)), to: Timeouts

  @doc false
  # After something that can stop work (an agent revoked or taken out of a
  # room, a room archived or left, a message removed): the open requests
  # it touches are checked again at once rather than at the next sweep.
  def recheck(field, id) when field in [:agent_id, :room_id, :message_id, :requester_id] do
    Requests.recheck(from(r in Request, where: field(r, ^field) == ^id))
  end

  @doc false
  # After a member is deactivated: every open request is checked again.
  def recheck_all, do: Requests.recheck(Request)

  @doc """
  Subscribes the calling process to `{:work_changed, id}` for the acting
  person's requests and their agents' requests, on their member topic.
  """
  def subscribe_mine(scope), do: Techat.Chat.subscribe_my_rooms(scope)
end
