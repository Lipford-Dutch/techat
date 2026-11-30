defmodule Techat.Chat do
  @moduledoc """
  Rooms, memberships, messages and threads. Every rule of the chat lives behind this
  module; LiveViews, and later the HTTP API and the MCP endpoint, call it and
  nothing below it. Each function that acts for someone takes their
  `%Techat.Accounts.Scope{}` and checks access through `Techat.Chat.Access`.

  The work is split into `Techat.Chat.Rooms`, `Techat.Chat.Memberships`,
  `Techat.Chat.Messages` and `Techat.Chat.Threads`; this module hands each
  call to the one that does it.
  """

  alias Techat.Chat.{Access, Events, Memberships, Messages, Rooms, Threads}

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

  ## Messages

  defdelegate list_messages(scope, room, opts \\ []), to: Messages
  defdelegate list_messages_after(scope, room, after_id), to: Messages
  defdelegate catch_up(scope, room, last_id), to: Messages
  defdelegate messages_page_size, to: Messages, as: :page_size
  defdelegate get_message(scope, id), to: Messages
  defdelegate previous_message(scope, message), to: Messages
  defdelegate change_message(attrs \\ %{}), to: Messages
  defdelegate create_message(scope, room, attrs), to: Messages
  defdelegate update_message(scope, id, attrs), to: Messages
  defdelegate delete_message(scope, id), to: Messages

  ## Threads

  defdelegate get_thread(scope, room, id), to: Threads
  defdelegate list_replies(scope, parent, opts \\ []), to: Threads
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
  def unsubscribe_room(room), do: Events.unsubscribe(Events.room_topic(room.id))

  @doc """
  Subscribes the calling process to the acting member's own topic, which says
  `:rooms_changed` when their room list may have changed.
  """
  def subscribe_my_rooms(%Techat.Accounts.Scope{member: member}) do
    Events.subscribe(Events.member_topic(member.id))
  end
end
