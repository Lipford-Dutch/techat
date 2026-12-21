defmodule Techat.Work.Events do
  @moduledoc """
  What changes in a work request are announced on: the message's room (its
  status line, by sending the message again), the member topics of whoever
  asked and of the agent's owner (their Work page), and the owner's queue
  topic, which a connector waiting for work listens on.
  """

  alias Techat.Repo
  alias Techat.Accounts.Member
  alias Techat.Work.Request

  @pubsub Techat.PubSub

  @doc false
  def queue_topic(owner_id), do: "work_queue:#{owner_id}"

  @doc false
  def subscribe_queue(owner_id), do: Phoenix.PubSub.subscribe(@pubsub, queue_topic(owner_id))

  @doc false
  def unsubscribe_queue(owner_id),
    do: Phoenix.PubSub.unsubscribe(@pubsub, queue_topic(owner_id))

  @doc """
  Tells a person's waiting connectors that their connectors changed (one
  was revoked, or the person deactivated), so each checks it may still
  take work.
  """
  def connectors_changed(owner_id),
    do: Phoenix.PubSub.broadcast(@pubsub, queue_topic(owner_id), :connectors_changed)

  @doc """
  Tells everyone concerned that these requests were made or changed. Pass
  `webhook?: false` when `status` did not change (hand-out, requeue,
  progress heartbeat) so `work.updated` webhooks only fire on real status
  changes.
  """
  def announce(requests, opts \\ []) do
    webhook? = Keyword.get(opts, :webhook?, true)

    for %Request{} = r <- List.wrap(requests) do
      owner_id = owner_id(r)

      for id <- Enum.uniq([r.requester_id, owner_id]), id do
        Phoenix.PubSub.broadcast(
          @pubsub,
          Techat.Chat.Events.member_topic(id),
          {:work_changed, r.id}
        )
      end

      if r.status == "queued" and is_nil(r.handed_out_at) and owner_id do
        Phoenix.PubSub.broadcast(@pubsub, queue_topic(owner_id), :work_queued)
      end

      Techat.Chat.Messages.reannounce(r.message_id)
      if webhook?, do: Techat.Webhooks.work_changed(r)
    end

    :ok
  end

  defp owner_id(%Request{agent: %Member{owner_id: owner_id}}), do: owner_id

  defp owner_id(%Request{agent_id: agent_id}) do
    case Repo.get(Member, agent_id) do
      %Member{owner_id: owner_id} -> owner_id
      nil -> nil
    end
  end
end
