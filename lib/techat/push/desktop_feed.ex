defmodule Techat.Push.DesktopFeed do
  @moduledoc """
  What the desktop app shows as notifications: for a person, the messages
  since a cursor that Web Push would have notified them of, each with the
  title, body and address a push would carry, and their unread total for
  the app's badge (`GET /desktop/notifications`,
  `TechatWeb.DesktopNotificationsController`).

  One decision, two transports. Each message's targets come from
  `Techat.Push.Notifications.for_message/2`, the rules from
  `Techat.Push.Dispatch.reader/2` and `Techat.Push.Dispatch.wanted/2`
  (an active person who may read the room, its notification level, the
  kind's switch), and the words from `Techat.Push.Payload.fields/3`
  (with "show message text"). What belongs to Web Push alone is left out:
  a device to send to, the 30-second collapse per conversation, the pause
  after a restore (nothing leaves the install here: the app asks), and
  whether a window shows the room, which the app checks itself against the
  page it shows.

  The cursor is a message id. Ids are given in the order messages are
  saved (SQLite has one writer), so reading every message of the person's
  rooms above the cursor, up to the newest id read first, never repeats or
  skips one. Without a cursor the answer starts from now: no items, and
  the cursor to ask with next. A result holds at most 50 messages; the
  cursor then stops at the last one and the app asks again.

  Only what is new comes as an item: a message saved more than two
  minutes ago (longer than a missed ask or two, shorter than a computer's
  sleep) is never one. Web Push sent those when they happened; shown now
  they would be a replay. After a gap the answer moves the cursor to now
  and says how many were passed over (`"skipped"`, counted over at most
  200 messages, with `"skipped_more"` when there were more), and the app
  shows one notification for them all.

  The unread total is not here: the page already shows it, live, and
  hands it to the app itself.

  Work that ended is not in this feed yet: it has no ordered id to follow,
  and its thread's messages are.
  """

  import Ecto.Query, warn: false

  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat.{Membership, Message}
  alias Techat.Push.{Dispatch, Notifications, Payload, Subscriptions}

  @batch 50
  @window_seconds 120
  @skip_counted 200

  @doc "The most messages one answer holds."
  def batch, do: @batch

  @doc "How old, in seconds, a message may be and still come as an item."
  def window_seconds, do: @window_seconds

  @doc "The most passed-over messages one answer counts."
  def skip_counted, do: @skip_counted

  @doc """
  For the person in `scope`, what is new after `cursor` (a message id, or
  nil to start from now), as of `now`: `%{"items" => [...], "cursor" =>
  next, "skipped" => n, "skipped_more" => boolean}`. Each item has `"id"`
  (`"message-<id>"`), `"title"`, `"body"`, `"url"` (a path on this
  install), `"tag"`, `"room"` (the room's slug) and `"thread"` (the thread
  a person would be looking at, or nil). An agent, or a person no longer
  active, gets `:error`.
  """
  def since(scope, cursor, now \\ DateTime.utc_now())

  def since(%Scope{member: %Member{kind: "person", deactivated_at: nil} = member}, cursor, now) do
    newest = newest_id()

    answer =
      case cursor do
        after_id when is_integer(after_id) and after_id >= 0 and after_id < newest ->
          read(member, after_id, newest, now)

        _ ->
          %{"items" => [], "cursor" => newest, "skipped" => 0, "skipped_more" => false}
      end

    {:ok, answer}
  end

  def since(_scope, _cursor, _now), do: :error

  defp newest_id, do: Repo.one(from(m in Message, select: max(m.id))) || 0

  # The person's rooms' messages above the cursor and up to `newest`, the
  # newest id when this answer began: a message saved meanwhile waits for
  # the next call, so none is skipped. A cursor at or above `newest` (none
  # new, or a restored database) comes back as `newest`.
  defp read(member, after_id, newest, now) do
    cutoff = DateTime.add(now, -@window_seconds, :second)
    settings = Subscriptions.settings_for(member.id)

    old = member |> pending(after_id, newest) |> where([m], m.inserted_at < ^cutoff)
    old = old |> limit(^(@skip_counted + 1)) |> Repo.all()
    {counted, more} = Enum.split(old, @skip_counted)
    skipped = Enum.count(counted, &(item(member, settings, &1) != []))

    recent =
      member
      |> pending(after_id, newest)
      |> where([m], m.inserted_at >= ^cutoff)
      |> limit(@batch)
      |> Repo.all()

    next =
      if length(recent) == @batch,
        do: List.last(recent).id,
        else: newest

    %{
      "items" => Enum.flat_map(recent, &item(member, settings, &1)),
      "cursor" => next,
      "skipped" => skipped,
      "skipped_more" => more != []
    }
  end

  defp pending(member, after_id, newest) do
    from(m in Message,
      join: ms in Membership,
      on: ms.room_id == m.room_id and ms.member_id == ^member.id,
      where: m.id > ^after_id and m.id <= ^newest and m.author_id != ^member.id,
      where: is_nil(m.deleted_at),
      order_by: [asc: m.id],
      preload: [:room, :mentions, question: [], author: :owner]
    )
  end

  defp item(member, settings, message) do
    message = %{message | mention_ids: Enum.map(message.mentions, & &1.member_id)}

    with %{} = target <-
           Enum.find(
             Notifications.for_message(message.room, message),
             &(&1.member_id == member.id)
           ),
         :ok <- Dispatch.reader(member, target),
         :ok <- Dispatch.wanted(settings, target) do
      fields = Payload.fields(target, 1, settings.show_text)

      [
        fields
        |> Map.delete("icon")
        |> Map.merge(%{
          "id" => "message-#{message.id}",
          "room" => message.room.slug,
          "thread" => target.thread_id
        })
      ]
    else
      _ -> []
    end
  end
end
