defmodule Techat.Chat do
  @moduledoc """
  Rooms, memberships, messages, reactions, threads, unread state, mentions
  and direct messages. Every rule of the chat lives behind this
  module; LiveViews, and later the HTTP API and the MCP endpoint, call it and
  nothing below it. Each function that acts for someone takes their
  `%Techat.Accounts.Scope{}` and checks access through `Techat.Chat.Access`.

  The work is split into `Techat.Chat.Rooms`, `Memberships`, `Messages`,
  `Reactions`, `Threads`, `Unread`, `Mentions` and `Direct`; this module hands each call
  to the one that does it.
  """

  alias Techat.Chat.{
    Access,
    Direct,
    Events,
    Mentions,
    Memberships,
    Messages,
    Reactions,
    Rooms,
    Threads,
    Unread
  }

  defdelegate notification_levels(scope), to: Memberships
  defdelegate set_notification_level(scope, room, level), to: Memberships
  defdelegate list_pins(scope, room), to: Techat.Chat.Pins
  def pin_message(scope, id), do: Techat.Chat.Pins.change(scope, id, true)
  def unpin_message(scope, id), do: Techat.Chat.Pins.change(scope, id, false)

  ## Access

  defdelegate check_read(scope, room), to: Access
  defdelegate check_post(scope, room), to: Access
  defdelegate can_read?(scope, room), to: Access
  defdelegate can_post?(scope, room), to: Access

  ## Rooms

  defdelegate get_room(scope, slug), to: Rooms
  defdelegate get_room_by_id(scope, id), to: Rooms
  defdelegate list_my_rooms(scope), to: Rooms
  defdelegate list_open_rooms(scope, page \\ 1), to: Rooms
  defdelegate list_archived_rooms(scope), to: Rooms
  defdelegate rooms_page_size, to: Rooms, as: :page_size
  defdelegate change_room(attrs \\ %{}), to: Rooms
  defdelegate create_room(scope, attrs), to: Rooms
  defdelegate can_manage?(scope, room), to: Rooms
  defdelegate change_rename(room, attrs \\ %{}), to: Rooms
  defdelegate rename_room(scope, room_id, attrs), to: Rooms
  defdelegate archive_room(scope, room_id), to: Rooms
  defdelegate unarchive_room(scope, room_id), to: Rooms

  ## Memberships

  defdelegate member?(scope, room), to: Memberships
  defdelegate join_room(scope, room_id), to: Memberships
  defdelegate leave_room(scope, room_id), to: Memberships
  defdelegate add_member(scope, room_id, member_id), to: Memberships
  defdelegate list_addable_members(scope, room), to: Memberships
  defdelegate mark_viewed(scope, room), to: Memberships
  defdelegate landing_room(scope), to: Memberships
  defdelegate list_room_members(scope, room), to: Memberships
  defdelegate search_room_members(scope, room, prefix), to: Memberships

  ## Direct messages

  defdelegate start_direct(scope, member_ids), to: Direct
  defdelegate list_my_direct(scope), to: Direct
  defdelegate close_direct(scope, room_id), to: Direct
  defdelegate list_direct_choices(scope), to: Direct
  defdelegate room_label(scope, room), to: Direct
  defdelegate direct_max_members, to: Direct, as: :max_members

  ## Unread state

  defdelegate unread_counts(scope, opts \\ []), to: Unread, as: :counts
  defdelegate last_read_id(scope, room), to: Unread
  defdelegate mark_read(scope, room, message_id), to: Unread
  defdelegate first_unread_id(scope, room, last_read), to: Unread
  defdelegate new_line(scope, room, sent), to: Unread
  defdelegate subscribe_activity(scope, room_ids), to: Unread, as: :subscribe
  defdelegate unsubscribe_activity(room_ids), to: Unread, as: :unsubscribe

  ## Mentions

  defdelegate list_mentions(scope, opts \\ []), to: Mentions
  defdelegate list_mentions_after(scope, after_cursor, limit \\ 20), to: Mentions
  defdelegate get_mention(scope, id), to: Mentions
  defdelegate unread_mention_ids(scope, ids), to: Mentions, as: :unread_ids
  defdelegate mark_mentions_read(scope), to: Mentions, as: :mark_all_read
  defdelegate mark_mention_read(scope, id), to: Mentions, as: :mark_read
  defdelegate max_mentions, to: Mentions
  defdelegate mentions_page_size, to: Mentions, as: :page_size

  ## Messages

  defdelegate list_messages(scope, room, opts \\ []), to: Messages
  defdelegate list_messages_after(scope, room, after_id, opts \\ []), to: Messages
  defdelegate list_messages_around(scope, room, id), to: Messages
  defdelegate catch_up(scope, room, last_id), to: Messages
  defdelegate messages_page_size, to: Messages, as: :page_size
  defdelegate get_message(scope, id), to: Messages
  defdelegate previous_message(scope, message), to: Messages
  defdelegate change_message(attrs \\ %{}), to: Messages
  defdelegate create_message(scope, room, attrs, files \\ [], after_insert \\ nil), to: Messages
  defdelegate edit_agent_message(scope, id, body), to: Messages
  defdelegate update_message(scope, id, attrs), to: Messages
  defdelegate delete_message(scope, id), to: Messages
  defdelegate delete_message_idempotent(scope, id), to: Messages

  ## Reactions

  defdelegate toggle_reaction(scope, message_id, key), to: Reactions
  defdelegate set_reaction(scope, message_id, key, on?), to: Reactions
  defdelegate reaction_palette, to: Reactions, as: :palette
  defdelegate reaction_summary(message, viewer_id), to: Reactions, as: :summary

  ## Threads

  defdelegate get_thread(scope, room, id), to: Threads
  defdelegate list_replies(scope, parent, opts \\ []), to: Threads
  defdelegate list_replies_around(scope, parent, id), to: Threads
  defdelegate list_replies_after(scope, parent, after_id), to: Threads
  defdelegate replies_page_size, to: Threads, as: :page_size
  defdelegate follow_thread(scope, message_id), to: Threads
  defdelegate unfollow_thread(scope, message_id), to: Threads
  defdelegate following?(scope, parent), to: Threads
  defdelegate mark_thread_read(scope, parent), to: Threads
  defdelegate list_followed_threads(scope, page \\ 1), to: Threads
  defdelegate unread_thread_count(scope), to: Threads

  ## Live updates

  @doc """
  Subscribes the calling process to a room's messages and changes, after
  checking that the member may read it. Returns `{:error, :not_found}`
  without subscribing otherwise.
  """
  def subscribe_room(scope, room) do
    with :ok <- Access.check_read(scope, room) do
      Events.subscribe(Events.room_topic(room.id))
    end
  end

  @doc "Stops the calling process hearing about a room."
  def unsubscribe_room(room) do
    Events.unsubscribe(Events.room_topic(room.id))
    Events.unsubscribe(Events.typing_topic(room.id))
  end

  @doc """
  Subscribes the calling process to who is typing in a room, after checking
  that the member may read it.
  """
  def subscribe_typing(scope, room) do
    with :ok <- Access.check_read(scope, room) do
      Events.subscribe(Events.typing_topic(room.id))
    end
  end

  @doc """
  Tells everyone else with the room open that the acting member is typing:
  in the room, or with `parent`, a thread of the room, a reply. Nothing is
  stored. Only someone who may post there can, and at most as often as
  `Techat.Chat.ActionLimiter` allows.
  """
  def typing(scope, room, parent \\ nil)

  def typing(scope, room, nil) do
    with :ok <- Access.check_post(scope, room),
         :ok <- Techat.Chat.ActionLimiter.hit(:typing, scope.member.id) do
      Events.typing(room.id, scope.member)
    end
  end

  def typing(scope, room, %Techat.Chat.Message{id: parent_id, room_id: room_id, parent_id: nil})
      when room_id == room.id do
    with :ok <- Access.check_post(scope, room),
         :ok <- Techat.Chat.ActionLimiter.hit(:typing, scope.member.id) do
      Events.typing(room.id, scope.member, parent_id)
    end
  end

  def typing(_scope, _room, _parent), do: {:error, :not_found}

  @doc """
  Subscribes the calling process to the acting member's own topic, which says
  `:rooms_changed` when their room list may have changed.
  """
  def subscribe_my_rooms(%Techat.Accounts.Scope{member: member}) do
    Events.subscribe(Events.member_topic(member.id))
  end
end
