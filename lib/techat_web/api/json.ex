defmodule TechatWeb.Api.JSON do
  @moduledoc """
  How rooms, messages, questions and work requests look in the API. A message carries its
  body as Markdown text (what was typed, `@Name` for a mention) and the ids
  it mentions beside it, never the rendered HTML. Times are ISO 8601 in UTC.
  """

  alias Techat.Accounts.Member
  alias Techat.Chat.Message
  alias Techat.Questions.Question

  @doc "A room."
  def room(room) do
    %{
      slug: room.slug,
      name: room.name,
      topic: room.topic,
      kind: room.kind,
      archived: not is_nil(room.archived_at)
    }
  end

  @doc """
  A message, with its room's slug and reactions. `viewer` is the scope
  reading it (or just a member id): reactions say `mine` for them, and
  each file carries a signed address made for them
  (`TechatWeb.Api.FileAddress`) when the scope came with a bearer token.
  A removed message carries no files.
  """
  def message(%Message{} = message, room_slug, viewer \\ nil) do
    viewer_id = viewer_id(viewer)

    %{
      id: message.id,
      room: room_slug,
      author: author(message.author),
      body: message.body || "",
      mentions: mention_ids(message),
      thread: message.parent_id,
      also_in_room: message.also_in_room,
      reply_count: message.reply_count,
      work_label: message.work_label,
      question: question_ref(message.question),
      files: if(Message.deleted?(message), do: [], else: files(message.uploads, viewer)),
      reactions: reactions(message, viewer_id),
      created_at: iso(message.inserted_at),
      edited_at: iso(message.edited_at),
      deleted: Message.deleted?(message),
      url: url(message, room_slug)
    }
  end

  @doc "A pinned message: the full message shape plus its plain-text first-line `preview`."
  def pin(%Message{} = message, room_slug, viewer \\ nil) do
    message
    |> message(room_slug, viewer)
    |> Map.put(:preview, Techat.Chat.Pins.preview(message))
  end

  defp reactions(%Message{} = message, viewer_id) do
    for r <- Techat.Chat.Reactions.summary(message, viewer_id) do
      %{key: r.key, label: r.label, count: r.count, mine: r.mine?}
    end
  end

  @doc "A member in a room's member list; never includes an email address."
  def member(%Member{kind: "agent"} = m) do
    owner =
      case m.owner do
        %Member{id: id, name: name} -> %{id: id, name: name}
        _ -> nil
      end

    %{id: m.id, name: m.name, kind: "agent", owner: owner}
  end

  def member(%Member{} = m) do
    base = %{id: m.id, name: m.name, kind: m.kind}
    if m.role == "guest", do: Map.put(base, :role, "guest"), else: base
  end

  # Where a person opens the message: the room at it, or its thread.
  defp url(%Message{parent_id: nil, id: id}, slug),
    do: TechatWeb.Endpoint.url() <> "/rooms/#{slug}?at=#{id}"

  defp url(%Message{parent_id: parent_id}, slug),
    do: TechatWeb.Endpoint.url() <> "/rooms/#{slug}/threads/#{parent_id}"

  @doc "A question, with the answer once there is one."
  def question(%Question{} = q) do
    %{
      id: q.id,
      status: q.status,
      choices: if(q.room_available, do: q.choices || [], else: []),
      room: q.room.slug,
      message_id: q.message_id,
      asked: asked(q.asked),
      asked_at: iso(q.inserted_at),
      closed_at: iso(q.closed_at),
      withdrawn_reason: q.withdrawn_reason,
      room_available: q.room_available,
      answer: answer(q)
    }
  end

  # The agent may no longer read the room: the answer's time stays, its
  # text and author do not.
  defp answer(%Question{status: "answered", room_available: false, answer: %Message{} = a}) do
    %{
      message_id: a.id,
      body: nil,
      deleted: Message.deleted?(a),
      author: nil,
      created_at: iso(a.inserted_at)
    }
  end

  # An answer removed later keeps the question answered; its text is gone.
  defp answer(%Question{status: "answered", answer: %Message{} = answer}) do
    deleted? = Message.deleted?(answer)

    %{
      message_id: answer.id,
      body: if(deleted?, do: nil, else: answer.body),
      deleted: deleted?,
      author: author(answer.author),
      created_at: iso(answer.inserted_at)
    }
  end

  defp answer(_question), do: nil

  defp asked(%Member{role: "guest"} = m), do: %{id: m.id, name: m.name, guest: true}
  defp asked(m), do: %{id: m.id, name: m.name}

  defp author(%Member{kind: "agent"} = member) do
    %{
      id: member.id,
      name: member.name,
      kind: "agent",
      owner: owner_name(member)
    }
  end

  # A guest is marked, so an agent knows who is reading (#98).
  defp author(%Member{role: "guest"} = member),
    do: %{id: member.id, name: member.name, kind: member.kind, guest: true}

  defp author(%Member{} = member), do: %{id: member.id, name: member.name, kind: member.kind}

  @doc "A work request: its id, status, agent, message, thread, progress, its connector's progress interval and machine."
  def work_request(request) do
    %{
      id: request.id,
      status: request.status,
      agent: %{id: request.agent.id, name: request.agent.name},
      message_id: request.message_id,
      thread_id: request.thread_id,
      title: request.title,
      reason: request.reason,
      progress: request.progress,
      progress_interval_seconds: request.progress_interval_seconds,
      machine: request.machine,
      created_at: iso(request.inserted_at)
    }
  end

  defp owner_name(%Member{owner: %Member{name: name}}), do: name
  defp owner_name(_), do: nil

  defp mention_ids(%Message{mentions: mentions}) when is_list(mentions),
    do: mentions |> Enum.map(& &1.member_id) |> Enum.sort()

  defp mention_ids(_), do: []

  defp question_ref(%Question{} = q), do: %{id: q.id, status: q.status}
  defp question_ref(_), do: nil

  defp files(uploads, viewer) when is_list(uploads), do: Enum.map(uploads, &file(&1, viewer))
  defp files(_, _viewer), do: []

  @doc """
  A file on a message: its id, name, type (`content_type`, and `type`, the
  older name for it), size in bytes, width and height for an image, and a
  signed `url` for the viewer that lasts five minutes, or nil without one,
  and for an image with a thumbnail a `thumbnail_url` signed the same way
  (nil when it has none, or no `url`).
  """
  def file(upload, viewer) do
    %{
      id: upload.id,
      name: upload.original_name,
      content_type: upload.content_type,
      type: upload.content_type,
      size: upload.size,
      width: upload.width,
      height: upload.height,
      url: TechatWeb.Api.FileAddress.url(upload.id, viewer),
      thumbnail_url:
        if(Techat.Uploads.Upload.thumbnail?(upload),
          do: TechatWeb.Api.FileAddress.thumbnail_url(upload.id, viewer)
        )
    }
  end

  defp viewer_id(%Techat.Accounts.Scope{member: %Member{id: id}}), do: id
  defp viewer_id(id), do: id

  defp iso(nil), do: nil

  defp iso(%DateTime{} = dt),
    do:
      dt |> DateTime.shift_zone!("Etc/UTC") |> DateTime.truncate(:second) |> DateTime.to_iso8601()
end
