defmodule Techat.Push.Notifications do
  @moduledoc """
  Who an event should notify, and what each notification says, before the
  rules of the moment are applied (`Techat.Push.Dispatch` checks those when
  it sends). Four kinds: a mention, a direct message, a question from an
  agent waiting on you, and work you asked for that finished or failed
  (and work for your agent that failed). A fifth, `:everything`, is any
  other message in a room's list for those who put that room on Every
  message; it has no switch of its own, the room's level decides. Each target is a map: the member,
  the kind, the conversation it belongs to (for collapsing), the room and
  the thread a person would be looking at, the title, the text, whether
  that text is the room's private words, the address to open and the tag.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.Member
  alias Techat.Chat.{Membership, Message, Room}
  alias Techat.Work.Request

  @doc """
  False when a message can notify nobody: not in a direct message, not a
  question, mentioning no one, and in a room nobody has on Every message
  (or a reply only in its thread). Mostly answered from the message alone;
  the last check is one indexed query.
  """
  def anyone?(%Room{kind: "direct"}, _message), do: true
  def anyone?(_room, %Message{question: %{status: "waiting"}}), do: true
  def anyone?(_room, %Message{mention_ids: [_ | _]}), do: true

  def anyone?(%Room{id: room_id}, message) do
    in_list?(message) and
      Repo.exists?(
        from(m in Membership,
          where: m.room_id == ^room_id and m.notification_level == "everything"
        )
      )
  end

  @doc "The targets of a new message: a question, a direct message, mentions."
  def for_message(%Room{} = room, %Message{} = message) do
    author = message.author
    question = waiting_question(message)
    asked = if question, do: [question_target(room, message, question)], else: []
    taken = MapSet.new([message.author_id | Enum.map(asked, & &1.member_id)])

    direct =
      if room.kind == "direct" do
        for id <- people_in(room.id),
            not MapSet.member?(taken, id),
            do: message_target(:direct_messages, id, room, message, author)
      else
        []
      end

    taken = MapSet.union(taken, MapSet.new(direct, & &1.member_id))

    mentions =
      for id <- Enum.uniq(message.mention_ids || []),
          not MapSet.member?(taken, id),
          do: message_target(:mentions, id, room, message, author)

    taken = MapSet.union(taken, MapSet.new(mentions, & &1.member_id))

    everything =
      if room.kind != "direct" and in_list?(message) do
        for id <- on_everything(room.id),
            not MapSet.member?(taken, id),
            do: message_target(:everything, id, room, message, author)
      else
        []
      end

    asked ++ direct ++ mentions ++ everything
  end

  # A message in the room's list: not a reply that is only in its thread.
  defp in_list?(%Message{parent_id: nil}), do: true
  defp in_list?(%Message{also_in_room: true}), do: true
  defp in_list?(_message), do: false

  defp on_everything(room_id) do
    from(m in Membership,
      join: p in Member,
      on: p.id == m.member_id,
      where:
        m.room_id == ^room_id and m.notification_level == "everything" and
          p.kind == "person" and is_nil(p.deactivated_at),
      select: p.id
    )
    |> Repo.all()
  end

  @doc "The targets of a work request that ended: whoever asked, and the owner when it failed."
  def for_work(%Request{status: status} = request) when status in ["finished", "failed"] do
    request = Repo.preload(request, [:room, agent: :owner], force: true)
    owner_id = request.agent && request.agent.owner_id
    recipients = [request.requester_id | if(status == "failed", do: [owner_id], else: [])]

    for id <- Enum.uniq(recipients), id do
      %{
        member_id: id,
        kind: :work,
        asked?: id == request.requester_id,
        conversation: {:work, request.id},
        room: request.room,
        thread_id: nil,
        title: "Work request for #{label(request.agent)}: #{status}",
        text: request.title,
        suffix: if(status == "failed" and request.reason, do: request.reason),
        url: "/rooms/#{request.room.slug}/threads/#{request.thread_id}",
        tag: "work-#{request.id}"
      }
    end
  end

  def for_work(_request), do: []

  defp waiting_question(%Message{question: %{status: "waiting"} = question}), do: question
  defp waiting_question(_message), do: nil

  defp question_target(room, message, question) do
    agent = message.author

    %{
      member_id: question.asked_id,
      kind: :questions,
      conversation: {:question, question.id},
      room: room,
      thread_id: nil,
      title: "#{label(agent)} is waiting on you",
      in_list?: room.kind != "direct" and in_list?(message),
      text: message.body,
      suffix: nil,
      url: "/rooms/#{room.slug}/threads/#{message.id}",
      tag: "question-#{question.id}"
    }
  end

  # A message in the room's list opens the room at it; a reply only in its
  # thread opens the thread, and only someone with that thread open is
  # looking at it.
  defp message_target(kind, member_id, room, message, author) do
    {conversation, thread_id, url} =
      cond do
        message.parent_id == nil ->
          {{:room, room.id}, nil, "/rooms/#{room.slug}?at=#{message.id}"}

        message.also_in_room ->
          {{:room, room.id}, nil,
           "/rooms/#{room.slug}/threads/#{message.parent_id}?at=#{message.id}"}

        true ->
          {{:thread, message.parent_id}, message.parent_id,
           "/rooms/#{room.slug}/threads/#{message.parent_id}?at=#{message.id}"}
      end

    where = if room.kind == "direct", do: "a direct message", else: "##{room.name}"

    %{
      member_id: member_id,
      kind: kind,
      mentioned?: member_id in (message.mention_ids || []),
      in_list?: room.kind != "direct" and in_list?(message),
      conversation: conversation,
      room: room,
      thread_id: thread_id,
      title: "#{label(author)} in #{where}",
      text: message.body,
      suffix: nil,
      url: url,
      tag: tag(conversation)
    }
  end

  defp tag({:room, id}), do: "room-#{id}"
  defp tag({:thread, id}), do: "thread-#{id}"

  defp people_in(room_id) do
    from(m in Membership,
      join: p in Member,
      on: p.id == m.member_id,
      where: m.room_id == ^room_id and p.kind == "person",
      select: p.id
    )
    |> Repo.all()
  end

  @doc "How a member is named in a notification: \"Claude · Sam\" for an agent."
  def label(%Member{kind: "agent", name: name, owner: %Member{name: owner}}),
    do: "#{name} · #{owner}"

  def label(%Member{kind: "agent", name: name}), do: "#{name} · agent"
  def label(%Member{name: name}), do: name
  def label(_), do: "Someone"
end
