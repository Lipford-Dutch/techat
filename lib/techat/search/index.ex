defmodule Techat.Search.Index do
  @moduledoc """
  The search index: an FTS5 table, `messages_fts`, whose rowid is the
  message's id and whose one column is the message's plain text
  (`Techat.Search.PlainText`). It is a cache the messages can always rebuild.

  `Techat.Chat.Messages` calls `put/1` and `delete/1` in the same transaction
  as the write to the message, so the index never disagrees with the table.
  There are no database triggers: the rule is here, in Elixir, where it can
  be read.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Chat.Message
  alias Techat.Search.PlainText

  @batch 250

  # Keep in step with priv/repo/migrations/*_create_message_search.exs.
  @create "CREATE VIRTUAL TABLE messages_fts USING fts5(body, tokenize = 'unicode61 remove_diacritics 2')"
  @secure_delete "INSERT INTO messages_fts(messages_fts, rank) VALUES ('secure-delete', 1)"

  @doc """
  Makes the index hold the message's current text: a new message is added,
  an edited one replaced, a removed one dropped.
  """
  def put(%Message{} = message) do
    if indexable?(message) do
      write([message])
    else
      delete(message.id)
    end
  end

  defp indexable?(message), do: is_binary(message.body) and is_nil(message.deleted_at)

  defp write(messages) do
    {sql, params} = upsert_statement(messages)
    Repo.query!(sql, params)
    :ok
  end

  @doc false
  # The one statement that puts messages in the index, as `{sql, params}`:
  # their plain text, any number of them (at most 16,000 a statement). `OR
  # REPLACE` swaps the row of a message that is already there, so an edit is
  # one write and a message indexed twice is never doubled. The migration
  # that created the index uses it too, to index the messages already there.
  # Each message needs an `id` and a `body`.
  def upsert_statement(messages) do
    rows = for m <- messages, do: [m.id, PlainText.from_markdown(m.body)]
    values = Enum.map_join(rows, ", ", fn _ -> "(?, ?)" end)

    {"INSERT OR REPLACE INTO messages_fts(rowid, body) VALUES " <> values, List.flatten(rows)}
  end

  @doc "Takes a message out of the index."
  def delete(message_id) when is_integer(message_id) do
    Repo.query!("DELETE FROM messages_fts WHERE rowid = ?", [message_id])
    :ok
  end

  @doc """
  Drops the index and builds it again from the messages, #{@batch} at a time,
  each batch in its own transaction so the chat keeps working. Returns
  `{:ok, count}`, the number of messages indexed.
  """
  def rebuild do
    {:ok, _} =
      Repo.transact(fn ->
        Repo.query!("DROP TABLE IF EXISTS messages_fts")
        Repo.query!(@create)
        Repo.query!(@secure_delete)
        {:ok, :created}
      end)

    {:ok, index_from(0, 0)}
  end

  # A batch reads the messages as they are now and writes them in one
  # transaction. A message written meanwhile through `put/1` is replaced, not
  # doubled.
  defp index_from(after_id, count) do
    batch =
      from(m in Message,
        where: m.id > ^after_id and is_nil(m.deleted_at) and not is_nil(m.body),
        order_by: m.id,
        limit: ^@batch
      )
      |> Repo.all()

    case List.last(batch) do
      nil ->
        count

      last ->
        {:ok, :ok} = Repo.transact(fn -> {:ok, write(batch)} end)
        index_from(last.id, count + length(batch))
    end
  end
end
