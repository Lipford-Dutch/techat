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
  the cursor to ask with next. A result reads at most 50 messages;
  the cursor then stops at the last one read and the app asks again.

  Work that ended is not in this feed yet: it has no ordered id to follow,
  and its thread's messages are.
  """

  import Ecto.Query, warn: false

  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat.{Membership, Message}
  alias Techat.Push.{Delivery, Dispatch, Notifications, Payload, Subscriptions}

  @batch 50

  @doc "The most messages one answer reads."
  def batch, do: @batch

  @doc """
  For the person in `scope`, the items after `cursor` (a message id, or nil
  to start from now): `%{"items" => [...], "cursor" => next, "unread" =>
  total}`. Each item has `"id"` (`"message-<id>"`), `"title"`, `"body"`,
  `"url"` (a path on this install), `"tag"`, `"room"` (the room's slug)
  and `"thread"` (the thread a person would be looking at, or nil). An
  agent, or a person no longer active, gets `:error`.
  """
  def since(%Scope{member: %Member{kind: "person", deactivated_at: nil} = member}, cursor) do
    newest = newest_id()

    {items, next} =
      case cursor do
        after_id when is_integer(after_id) and after_id >= 0 ->
          read(member, after_id, newest)

        _ ->
          {[], newest}
      end

    {:ok,
     %{"items" => items, "cursor" => next, "unread" => Delivery.unread_total(member.id) || 0}}
  end

  def since(_scope, _cursor), do: :error

  defp newest_id, do: Repo.one(from(m in Message, select: max(m.id))) || 0

  # The person's rooms' messages above the cursor and up to `newest`, the
  # newest id when this answer began: a message saved meanwhile waits for
  # the next call, so none is skipped. A cursor above `newest` (a restored
  # database) comes back as `newest`.
  defp read(member, after_id, newest) do
    messages =
      from(m in Message,
        join: ms in Membership,
        on: ms.room_id == m.room_id and ms.member_id == ^member.id,
        where: m.id > ^after_id and m.id <= ^newest and m.author_id != ^member.id,
        where: is_nil(m.deleted_at),
        order_by: [asc: m.id],
        limit: @batch,
        preload: [:room, :mentions, question: [], author: :owner]
      )
      |> Repo.all()

    next =
      if length(messages) == @batch,
        do: List.last(messages).id,
        else: newest

    settings = Subscriptions.settings_for(member.id)
    {Enum.flat_map(messages, &item(member, settings, &1)), next}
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
