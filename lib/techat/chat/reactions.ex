defmodule Techat.Chat.Reactions do
  @moduledoc """
  Reactions: a small fixed palette of six, by stable key, that a member may
  put on a message and take off again. No custom emoji and no picker beyond
  the six (`docs/DESIGN.md` section 6, "Reactions").

  A member reacts only where they may post (`Techat.Chat.Access.check_post/2`),
  only to a message that is not removed, and at most as often as
  `Techat.Chat.ActionLimiter` allows (`react`). Each change is sent on the
  room's topic as `{:reactions_changed, message}`, the message reloaded with
  everything a page shows. Reached through `Techat.Chat`.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Chat.{Access, Events, Message, Reaction}

  # Key and the word a screen reader and the tooltip use. The order here is the
  # order on screen. Keys are stored: never rename one. Icons live in
  # `TechatWeb.ReactionComponents` so Tailwind scans their class names.
  @palette [
    {"check", "Done"},
    {"thumbs_up", "Agree"},
    {"eyes", "Looking"},
    {"heart", "Thanks"},
    {"celebrate", "Celebrate"},
    {"question", "Question"}
  ]

  @keys Enum.map(@palette, &elem(&1, 0))

  @doc "The palette, in order, as `%{key, label}` maps."
  def palette,
    do: Enum.map(@palette, fn {key, label} -> %{key: key, label: label} end)

  @doc "The stored keys, in palette order."
  def keys, do: @keys

  @doc """
  Puts the acting member's `key` reaction on the message, or takes it off
  when it is there. `{:ok, :added | :removed, message}` with the message
  reloaded; `{:error, :unknown_reaction}` for a key not in the palette,
  `{:error, :not_found}` for a message they may not read or one removed,
  `{:error, :not_joined}` or `{:error, :archived}` where they may not post,
  and `{:error, :too_fast}` past the limit.
  """
  def toggle_reaction(scope, message_id, key) do
    with true <- key in @keys || {:error, :unknown_reaction},
         {:ok, message} <- Techat.Chat.Messages.get_message(scope, message_id),
         true <- not Message.deleted?(message) || {:error, :not_found},
         :ok <- Access.check_post(scope, message.room),
         :ok <- Techat.Chat.ActionLimiter.hit(:react, scope.member.id),
         {:ok, change} <- Repo.transact(fn -> toggle(scope, message.id, key) end) do
      message = reload(message.id)
      Events.to_room(message.room_id, {:reactions_changed, message})
      {:ok, change, message}
    end
  end

  @doc """
  Sets the acting member's `key` reaction on the message (`on? == true`) or
  removes it (`on? == false`), idempotently. Returns `{:ok, message}` with
  the message reloaded (including `:room`). Enforces the same access,
  removal and rate-limit rules as `toggle_reaction/3`.
  """
  def set_reaction(scope, message_id, key, on?) when is_boolean(on?) do
    with true <- key in @keys || {:error, :unknown_reaction},
         {:ok, message} <- Techat.Chat.Messages.get_message(scope, message_id),
         true <- not Message.deleted?(message) || {:error, :not_found},
         :ok <- Access.check_post(scope, message.room),
         :ok <- Techat.Chat.ActionLimiter.hit(:react, scope.member.id),
         {:ok, change} <- Repo.transact(fn -> apply_reaction(scope, message.id, key, on?) end) do
      message = reload(message.id)

      if change != :unchanged do
        Events.to_room(message.room_id, {:reactions_changed, message})
      end

      {:ok, message}
    end
  end

  defp apply_reaction(scope, message_id, key, on?) do
    me = scope.member.id

    with %Message{deleted_at: nil} = message <-
           Repo.get(Message, message_id) || {:error, :not_found},
         message = Repo.preload(message, :room),
         :ok <- Access.check_post(scope, message.room) do
      if on? do
        case Repo.insert_all(
               Reaction,
               [
                 %{
                   message_id: message_id,
                   member_id: me,
                   reaction: key,
                   inserted_at: DateTime.utc_now(:second)
                 }
               ],
               on_conflict: :nothing,
               conflict_target: [:message_id, :member_id, :reaction]
             ) do
          {1, _} -> {:ok, :added}
          {0, _} -> {:ok, :unchanged}
        end
      else
        case Repo.delete_all(
               from(r in Reaction,
                 where: r.message_id == ^message_id and r.member_id == ^me and r.reaction == ^key
               )
             ) do
          {0, _} -> {:ok, :unchanged}
          {_, _} -> {:ok, :removed}
        end
      end
    else
      %Message{} -> {:error, :not_found}
      error -> error
    end
  end

  # Checked again under the write lock: a message removed or a room left a
  # moment ago refuses it.
  defp toggle(scope, message_id, key) do
    me = scope.member.id
    mine = from(r in Reaction, where: r.message_id == ^message_id and r.member_id == ^me)

    with %Message{deleted_at: nil} = message <-
           Repo.get(Message, message_id) || {:error, :not_found},
         message = Repo.preload(message, :room),
         :ok <- Access.check_post(scope, message.room) do
      case Repo.delete_all(where(mine, [r], r.reaction == ^key)) do
        {0, _} ->
          %Reaction{message_id: message_id, member_id: me, reaction: key}
          |> Repo.insert(on_conflict: :nothing)

          {:ok, :added}

        {_, _} ->
          {:ok, :removed}
      end
    else
      %Message{} -> {:error, :not_found}
      error -> error
    end
  end

  defp reload(message_id),
    do: Message |> Repo.get!(message_id) |> Repo.preload([:room | Message.shown()])

  @doc false
  # The preload function `Message.shown/0` names: the reactions on these
  # messages with who made them, oldest first.
  def for_messages(message_ids) do
    from(r in Reaction,
      where: r.message_id in ^message_ids,
      order_by: [asc: r.id],
      preload: [member: :owner]
    )
    |> Repo.all()
  end

  @doc "Preloads reactions onto a list of messages (for queries that do not use `Message.shown/0`)."
  def preload(messages), do: Repo.preload(messages, reactions: &for_messages/1)

  @doc false
  # Takes every reaction off a message being removed. Runs inside its
  # transaction.
  def delete_for_message(message_id),
    do: Repo.delete_all(from(r in Reaction, where: r.message_id == ^message_id))

  @doc """
  What to draw under a message: one entry per palette key someone used, in
  palette order, as `%{key, label, count, mine?, members}`. `members`
  are who reacted, oldest first.
  """
  def summary(%Message{reactions: reactions}, viewer_id) when is_list(reactions) do
    by_key = Enum.group_by(reactions, & &1.reaction)

    for %{key: key} = item <- palette(), list = by_key[key], list not in [nil, []] do
      Map.merge(item, %{
        count: length(list),
        mine?: Enum.any?(list, &(&1.member_id == viewer_id)),
        members: Enum.map(list, & &1.member)
      })
    end
  end

  def summary(_message, _viewer_id), do: []
end
