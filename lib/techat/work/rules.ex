defmodule Techat.Work.Rules do
  @moduledoc """
  Who may ask an agent to start work, and whether a request may go on.

  By default only the agent's owner may ask; the owner can allow other
  members by name (`Techat.Work.Starter`). Whoever asks must be an active
  person who may post in the room, and the agent must be active and in the
  room. A request that was allowed when asked can lose that later:
  `stop_reason/1` reads the database as it is now and names what changed,
  in the words a connector and the thread show.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat.{Access, Membership, Message, Room}
  alias Techat.Work.{Request, Starter}

  @doc """
  `:ok` when the acting person may ask `agent` to start work in `room`.
  Otherwise `{:error, reason}`: `:not_found` (not an active person, or an
  agent that is not active), any refusal of
  `Techat.Chat.Access.check_post/2`, `:agent_not_in_room`, or
  `{:not_allowed, agent}` with the agent's owner preloaded.
  """
  def check_start(%Scope{} = scope, %Room{} = room, %Member{kind: "agent"} = agent) do
    # A guest asks no agent to start work.
    with true <- Access.full_member?(scope) || {:error, :not_found},
         true <- not Room.direct?(room) || {:error, :not_found},
         :ok <- Access.check_post(scope, room),
         true <- Access.active?(Scope.for_member(agent)) || {:error, :not_found},
         true <- agent_in_room?(agent, room.id) || {:error, :agent_not_in_room},
         true <- may_start?(scope.member.id, agent) || {:error, {:not_allowed, agent}} do
      :ok
    end
  end

  def check_start(_scope, _room, _agent), do: {:error, :not_found}

  @doc "True when the member owns the agent or is on its allow-list."
  def may_start?(member_id, %Member{id: agent_id, owner_id: owner_id}) do
    member_id == owner_id or
      Repo.exists?(
        from(s in Starter, where: s.agent_id == ^agent_id and s.member_id == ^member_id)
      )
  end

  @doc """
  Why an open request must stop now, in words, or nil when it may go on.
  Read from the database each time, never from the struct passed in.
  """
  def stop_reason(%Request{} = r) do
    agent = Repo.get(Member, r.agent_id)
    requester = Repo.get(Member, r.requester_id)
    room = Repo.get(Room, r.room_id)
    message = Repo.get(Message, r.message_id)

    cond do
      is_nil(agent) or not Access.active?(Scope.for_member(agent)) ->
        "its agent was revoked"

      is_nil(room) or not is_nil(room.archived_at) ->
        "its room was archived"

      not agent_in_room?(agent, room.id) ->
        "its agent is no longer in the room"

      is_nil(requester) or not Access.active?(Scope.for_member(requester)) ->
        "whoever asked was removed"

      requester.role == "guest" ->
        "whoever asked may no longer start its agent"

      not in_room?(requester.id, room.id) ->
        "whoever asked is no longer in the room"

      not may_start?(requester.id, agent) ->
        "whoever asked may no longer start its agent"

      is_nil(message) or Message.deleted?(message) ->
        "its message was removed"

      true ->
        nil
    end
  end

  # An agent is in a room only while its own owner is (M6).
  defp agent_in_room?(agent, room_id),
    do: in_room?(agent.id, room_id) and in_room?(agent.owner_id, room_id)

  defp in_room?(nil, _room_id), do: false

  defp in_room?(member_id, room_id),
    do:
      Repo.exists?(
        from(m in Membership, where: m.room_id == ^room_id and m.member_id == ^member_id)
      )
end
