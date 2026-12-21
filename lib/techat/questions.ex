defmodule Techat.Questions do
  @moduledoc """
  Ask and answer. An agent asks a named person in a room: that posts a
  message flagged as a question, in the same transaction as the question
  itself. The first reply from that person in the question's thread is the
  answer and closes it, in the transaction that saves the reply. The agent
  checks back for the answer, waiting a bounded time on the question's
  PubSub topic, never holding a database connection while it waits.

  Every function takes the member acting and checks it: an agent reads and
  withdraws only its own questions; a person sees the questions waiting on
  them.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat
  alias Techat.Chat.{Access, Membership, Message, Room}
  alias Techat.Questions.Question

  @max_wait_seconds 25
  @page_size 50

  @doc "The longest `?wait=` accepted, in seconds."
  def max_wait_seconds, do: @max_wait_seconds

  @doc "How many questions the questions page lists at once."
  def page_size, do: @page_size

  ## Asking

  @doc """
  Asks a question in `room` as the acting agent. `attrs` holds `"body"`,
  optionally `"choices"` (up to six short answers), `"to"` (the member id of the person asked) and
  `"work_label"`. With no `"to"` the agent's owner is asked. Returns
  `{:ok, question}` with its message, or `{:error, reason}`: `:not_found`
  when the acting member is not an agent that may post here,
  `:not_in_room` when the person named is not an active person in the room,
  `:owner_not_in_room` when nobody is named and the owner is not in it, any
  refusal of `Techat.Chat.create_message/4`, or a changeset.
  """
  def ask(%Scope{member: %Member{kind: "agent"} = agent} = scope, %Room{} = room, attrs) do
    with :ok <- Access.check_post(scope, room),
         {:ok, choices} <- normalize_choices(attrs["choices"]),
         {:ok, asked_id} <- asked(agent, room, Map.get(attrs, "to")) do
      message_attrs = Map.take(attrs, ["body", "work_label"])

      insert = fn message ->
        %Question{
          message_id: message.id,
          room_id: room.id,
          agent_id: agent.id,
          choices: choices,
          asked_id: asked_id
        }
        |> Repo.insert()
      end

      with {:ok, message} <- Chat.create_message(scope, room, message_attrs, [], insert) do
        announce([message.question])
        {:ok, %{message.question | message: message}}
      end
    end
  end

  def ask(_scope, _room, _attrs), do: {:error, :not_found}

  defp normalize_choices(nil), do: {:ok, []}

  defp normalize_choices(values) when is_list(values) and length(values) <= 6 do
    if Enum.all?(values, &valid_choice?/1) do
      {:ok, values |> Enum.map(&String.trim/1) |> Enum.uniq()}
    else
      invalid_choices()
    end
  end

  defp normalize_choices(_), do: invalid_choices()

  defp valid_choice?(value) do
    Techat.Text.visible?(value) and String.length(String.trim(value)) <= 80 and
      not Regex.match?(~r/[[:cntrl:]]/u, value)
  end

  defp invalid_choices do
    {:error,
     Ecto.Changeset.add_error(
       Ecto.Changeset.change(%Question{}),
       :choices,
       "Send up to six nonblank, single-line answers of at most 80 characters each."
     )}
  end

  defp asked(agent, room, nil) do
    if active_person_in_room?(agent.owner_id, room.id),
      do: {:ok, agent.owner_id},
      else: {:error, :owner_not_in_room}
  end

  defp asked(_agent, room, to) do
    with {:ok, id} <- Techat.Accounts.parse_id(to),
         true <- active_person_in_room?(id, room.id) do
      {:ok, id}
    else
      _ -> {:error, :not_in_room}
    end
  end

  defp active_person_in_room?(member_id, room_id) do
    Repo.exists?(
      from(m in Member,
        join: ms in Membership,
        on: ms.member_id == m.id and ms.room_id == ^room_id,
        where: m.id == ^member_id and m.kind == "person" and is_nil(m.deactivated_at)
      )
    )
  end

  ## Answering

  @doc "Posts a stored choice as the asked person's ordinary thread reply."
  def choose(scope, message_id, choice) do
    with {:ok, %{question: %Question{} = q} = message} <- Chat.get_message(scope, message_id),
         true <- q.asked_id == scope.member.id and Question.waiting?(q),
         true <- not Message.deleted?(message) and choice in (q.choices || []) do
      # Roll back the entire reply if another answer or withdrawal won the race.
      confirm = fn reply ->
        if Repo.get_by(Question, id: q.id, answer_id: reply.id),
          do: {:ok, reply},
          else: {:error, :closed}
      end

      Chat.create_message(
        scope,
        message.room,
        %{"body" => choice, "parent_id" => message.id},
        [],
        confirm
      )
    else
      _ -> {:error, :not_found}
    end
  end

  @doc false
  # Called inside the transaction that saves a reply: when the reply's
  # author is the person a waiting question under this parent asked, the
  # question closes with this reply as its answer. The update is
  # conditional on `waiting`, and the write lock the transaction holds
  # makes two replies at once close it once.
  def answer_if_asked(%Message{id: parent_id}, %Message{} = reply) do
    now = DateTime.utc_now()

    Repo.update_all(
      from(q in Question,
        where: q.message_id == ^parent_id and q.asked_id == ^reply.author_id,
        where: q.status == "waiting"
      ),
      set: [status: "answered", answer_id: reply.id, closed_at: now, updated_at: now]
    )

    :ok
  end

  @doc false
  # After a reply is saved: tells everyone concerned if it answered a question.
  def after_reply(%Message{id: reply_id, parent_id: parent_id}) when is_integer(parent_id) do
    case Repo.get_by(Question, message_id: parent_id, answer_id: reply_id) do
      %Question{} = question -> announce([question])
      nil -> :ok
    end
  end

  def after_reply(_message), do: :ok

  ## Withdrawing

  @doc """
  Withdraws the acting agent's own waiting question. Anyone else's, or one
  that does not exist, is `{:error, :not_found}`; one already answered or
  withdrawn is `{:error, :closed}`.
  """
  def withdraw(scope, id) do
    with {:ok, question} <- get_own(scope, id) do
      now = DateTime.utc_now()

      case Repo.update_all(
             from(q in Question, where: q.id == ^question.id and q.status == "waiting"),
             set: [status: "withdrawn", closed_at: now, updated_at: now]
           ) do
        {1, _} ->
          announce([%{question | status: "withdrawn"}])
          get_question(scope, question.id)

        {0, _} ->
          {:error, :closed}
      end
    end
  end

  @doc false
  # Withdraws every waiting question that matches, for a `reason` from
  # `Question.withdrawn_reasons/0`. Filters: `agent_ids:`, `asked_id:`,
  # `room_id:`, `message_id:`. Runs in the caller's transaction and returns
  # the questions for `announce/1` after it commits.
  def withdraw_for(filters, reason) when is_binary(reason) do
    now = DateTime.utc_now()

    query =
      Enum.reduce(filters, from(q in Question, where: q.status == "waiting", select: q), fn
        {:agent_ids, ids}, q -> where(q, [x], x.agent_id in ^ids)
        {:asked_id, id}, q -> where(q, [x], x.asked_id == ^id)
        {:room_id, id}, q -> where(q, [x], x.room_id == ^id)
        {:message_id, id}, q -> where(q, [x], x.message_id == ^id)
      end)

    {_, questions} =
      Repo.update_all(query,
        set: [status: "withdrawn", closed_at: now, updated_at: now, withdrawn_reason: reason]
      )

    questions
  end

  @doc false
  # Withdraws every waiting question of a revoked agent; see `withdraw_for/2`.
  def withdraw_all(agent_id), do: withdraw_for([agent_ids: [agent_id]], "agent_revoked")

  ## Reading

  @doc """
  The acting agent's own question, with its message, the person asked and,
  once answered, the answer and its author. Anyone else's is
  `{:error, :not_found}`. An agent always reads the status, times and
  withdrawn reason of its own question; once it may no longer read the
  room, `room_available` is false and the texts and the answer's author are
  not loaded (see `TechatWeb.Api.JSON.question/1`).
  """
  def get_question(scope, id) do
    with {:ok, question} <- get_own(scope, id) do
      if readable?(scope, question) do
        {:ok, Repo.preload(question, [:asked, :room, message: :author, answer: [author: :owner]])}
      else
        {:ok, %{Repo.preload(question, [:asked, :room, :answer]) | room_available: false}}
      end
    end
  end

  defp readable?(scope, %Question{room_id: room_id}) do
    case Repo.get(Room, room_id) do
      %Room{} = room -> Access.check_read(scope, room) == :ok
      nil -> false
    end
  end

  @doc """
  Like `get_question/2`, but while the question is waiting it waits up to
  `seconds` (at most #{@max_wait_seconds}) for it to close, listening on the
  question's PubSub topic. No database connection is held while waiting:
  it subscribes, reads once, waits for a message, then reads again.
  """
  def await_question(scope, id, seconds) when is_integer(seconds) and seconds >= 0 do
    with {:ok, question} <- get_own(scope, id) do
      if Question.waiting?(question) and seconds > 0 do
        topic = topic(question.id)
        Phoenix.PubSub.subscribe(Techat.PubSub, topic)

        try do
          # Read again after subscribing: an answer saved between the first
          # read and the subscribe would otherwise be missed.
          with {:ok, %Question{status: "waiting"}} <- get_own(scope, question.id) do
            wait_closed(question.id, min(seconds, @max_wait_seconds) * 1000)
          end
        after
          Phoenix.PubSub.unsubscribe(Techat.PubSub, topic)
          flush_closed(question.id)
        end
      end

      get_question(scope, question.id)
    end
  end

  # Waits for the question's topic to say it closed, or for the time to run out.
  defp wait_closed(id, ms) do
    receive do
      {:question_closed, ^id} -> :closed
    after
      ms -> :timeout
    end
  end

  defp flush_closed(id) do
    receive do
      {:question_closed, ^id} -> flush_closed(id)
    after
      0 -> :ok
    end
  end

  # The agent's own question, whether or not it may still read the room:
  # it must be able to learn that its question ended (decision 140).
  defp get_own(%Scope{member: %Member{kind: "agent", id: me}}, id) do
    with {:ok, id} <- Techat.Accounts.parse_id(id),
         %Question{} = question <-
           Repo.one(from(q in Question, where: q.id == ^id and q.agent_id == ^me)) ||
             {:error, :not_found} do
      {:ok, question}
    end
  end

  defp get_own(_scope, _id), do: {:error, :not_found}

  @doc """
  One page of the questions waiting on the acting person, oldest first, as
  `{questions, more?}`, each with its message (and the message's author)
  and room. Only from rooms they may still read. Pages start at 1.
  """
  def list_waiting_on_me(%Scope{} = scope, page \\ 1) when is_integer(page) and page > 0 do
    rows =
      waiting_on_me(scope)
      |> order_by([q], asc: q.id)
      |> offset(^((page - 1) * @page_size))
      |> limit(^(@page_size + 1))
      |> preload([:room, :asked, message: ^Message.shown()])
      |> Repo.all()

    {Enum.take(rows, @page_size), length(rows) > @page_size}
  end

  @doc "How many questions are waiting on the acting person."
  def count_waiting_on_me(%Scope{} = scope) do
    waiting_on_me(scope) |> select([q], count(q.id)) |> Repo.one()
  end

  def count_waiting_on_me(_scope), do: 0

  defp waiting_on_me(%Scope{member: %Member{id: me}} = scope) do
    readable = from(r in Access.readable_rooms(scope), select: r.id)

    from(q in Question,
      where: q.asked_id == ^me and q.status == "waiting",
      where: q.room_id in subquery(readable)
    )
  end

  ## Live updates

  @doc false
  def topic(question_id), do: "question:#{question_id}"

  @doc """
  Subscribes the calling process to the acting person's question count:
  `:questions_changed` arrives on their member topic (see
  `Techat.Chat.subscribe_my_rooms/1`), so nothing more is needed.
  """
  def subscribe_mine(scope), do: Chat.subscribe_my_rooms(scope)

  @doc false
  # Tells everyone concerned that these questions were asked or closed: an
  # agent waiting on the question's topic, the asked person's pages (their
  # count and questions page) and the room, whose question card changes.
  def announce(questions) do
    for %Question{} = q <- questions do
      if q.status != "waiting" do
        Phoenix.PubSub.broadcast(Techat.PubSub, topic(q.id), {:question_closed, q.id})
      end

      owner_id =
        case Repo.get(Member, q.agent_id) do
          %Member{owner_id: id} -> id
          _ -> nil
        end

      for id <- Enum.uniq([q.asked_id, owner_id]), id do
        Phoenix.PubSub.broadcast(
          Techat.PubSub,
          Techat.Chat.Events.member_topic(id),
          :questions_changed
        )
      end

      if q.status != "waiting", do: Techat.Chat.Messages.reannounce(q.message_id)
    end

    :ok
  end
end
