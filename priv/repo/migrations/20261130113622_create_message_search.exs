defmodule Techat.Repo.Migrations.CreateMessageSearch do
  use Ecto.Migration

  # The search index: an FTS5 table whose rowid is the message's id and whose
  # one column holds the message's plain text. Ecto has no helpers for virtual
  # tables, so it is plain SQL. `Techat.Search.Index` keeps it in step with the
  # messages and can rebuild it; its table definition must stay the same as
  # this one (a test compares them). The messages already there are indexed
  # by this migration, with the app's own plain-text rule.
  #
  # `unicode61 remove_diacritics 2` ignores case and accents. `secure-delete`
  # makes SQLite overwrite the words of a removed message in the index, as
  # `secure_delete` does for the table (docs/PLAN.md decision 39).
  def up do
    execute """
    CREATE VIRTUAL TABLE messages_fts USING fts5(body, tokenize = 'unicode61 remove_diacritics 2')
    """

    execute "INSERT INTO messages_fts(messages_fts, rank) VALUES ('secure-delete', 1)"

    # Messages from before this migration, indexed the way the app indexes
    # them from now on (their plain text, through the same statement), in
    # batches.
    flush()
    backfill(0)
  end

  defp backfill(after_id) do
    %{rows: rows} =
      repo().query!(
        """
        SELECT id, body FROM messages
        WHERE id > ? AND deleted_at IS NULL AND body IS NOT NULL
        ORDER BY id LIMIT 250
        """,
        [after_id],
        log: false
      )

    if rows != [] do
      {sql, params} =
        rows
        |> Enum.map(fn [id, body] -> %{id: id, body: body} end)
        |> Techat.Search.Index.upsert_statement()

      repo().query!(sql, params, log: false)
      backfill(rows |> List.last() |> hd())
    end
  end

  def down do
    execute "DROP TABLE messages_fts"
  end
end
