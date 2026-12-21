defmodule Techat.Chat.Pins do
  @moduledoc """
  Up to five top-level messages, shared by everyone who can read the room.
  Anyone who may post there pins and unpins, except a guest.
  """
  import Ecto.Query
  alias Techat.Chat.{Access, ActionLimiter, Events, Message, Messages}
  alias Techat.Repo

  @limit 5
  @preview_max 80

  defp pins(room_id) do
    from m in Message,
      where: m.room_id == ^room_id and not is_nil(m.pinned_at) and is_nil(m.deleted_at)
  end

  def list_pins(scope, room) do
    from(m in pins(room.id),
      join: r in subquery(Access.readable_rooms(scope)),
      on: r.id == m.room_id,
      order_by: [desc: m.pinned_at],
      preload: [:uploads, author: :owner]
    )
    |> Repo.all()
  end

  @doc """
  The plain-text first line of a pinned message for the Pinned popover:
  stripped of Markdown through `Techat.Search.PlainText` and cut to about
  #{@preview_max} characters. A files-only message lists its file names.
  """
  def preview(%Message{} = message) do
    if Message.deleted?(message) do
      "This message was removed."
    else
      text =
        case first_plain_line(message.body) do
          "" ->
            if is_list(message.uploads) and message.uploads != [] do
              Enum.map_join(message.uploads, ", ", & &1.original_name)
            else
              "Pinned message"
            end

          line ->
            line
        end

      if String.length(text) > @preview_max do
        String.slice(text, 0, @preview_max - 1) <> "…"
      else
        text
      end
    end
  end

  defp first_plain_line(body) when is_binary(body) and body != "" do
    body
    |> String.split(~r/\R/u)
    |> Enum.find_value("", fn line ->
      trimmed = String.trim(line)

      cond do
        trimmed == "" ->
          nil

        Regex.match?(~r/^(```|~~~)/, trimmed) ->
          nil

        Regex.match?(~r/^\|.*\|$/, trimmed) ->
          cells =
            trimmed
            |> String.trim("|")
            |> String.split("|")
            |> Enum.map(&(&1 |> Techat.Search.PlainText.from_markdown() |> String.trim()))
            |> Enum.reject(&(&1 == "" or Regex.match?(~r/^:?-{3,}:?$/, &1)))

          if cells == [], do: nil, else: Enum.join(cells, " ")

        true ->
          case Techat.Search.PlainText.from_markdown(trimmed) do
            "" -> nil
            text -> text
          end
      end
    end)
  end

  defp first_plain_line(_), do: ""

  def change(scope, id, pin?) do
    with {:ok, id} <- Techat.Accounts.parse_id(id),
         :ok <- ActionLimiter.hit(:pin, scope.member.id),
         {:ok, message} <- Repo.transact(fn -> update_pin(scope, id, pin?) end) do
      Events.to_room(message.room_id, {:pins_changed, message.id})
      {:ok, message}
    end
  end

  defp update_pin(scope, id, pin?) do
    with {:ok, message} <- Messages.get_message(scope, id),
         :ok <- Access.check_post(scope, message.room),
         # A guest reads the pins but does not change them.
         true <- Access.full_member?(scope) || {:error, :not_found} do
      cond do
        message.deleted_at || message.parent_id ->
          {:error, :not_found}

        pin? == not is_nil(message.pinned_at) ->
          {:ok, message}

        pin? and Repo.aggregate(pins(message.room_id), :count) >= @limit ->
          {:error, :pin_limit}

        true ->
          message
          |> Ecto.Changeset.change(
            pinned_at: if(pin?, do: DateTime.utc_now(:microsecond)),
            pinned_by_id: if(pin?, do: scope.member.id)
          )
          |> Repo.update()
      end
    end
  end
end
