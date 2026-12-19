defmodule Techat.Chat.Message do
  @moduledoc """
  A message in a room. The body is Markdown; `body_html` is its safe HTML,
  rendered once when the message is saved. A removed message keeps its place
  with both cleared.

  A reply has a `parent`, the top-level message of its thread, and shows in
  the room's list too when `also_in_room` is set. A parent keeps its
  `reply_count`, `last_reply_at` and `last_replier`, updated with each reply.

  An agent's message may carry a `work_label` (what it is working on) and
  may be a `question` (`Techat.Questions`). Any message may carry work
  requests (`Techat.Work`), shown under it as a status line, and reactions
  from a small palette (`Techat.Chat.Reactions`).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @body_max 10_000
  # One character can be many bytes (a letter under a pile of combining
  # marks), so bytes are capped too.
  @body_max_bytes 40_000
  # Rendering deeply nested quotes costs time and HTML out of all proportion
  # to the text; see docs/PLAN.md section 9.
  @quote_depth_max 50
  @html_max_bytes 200_000
  @too_nested "This message has too much nested formatting. Simplify it and send again."
  @work_label_max 40

  # What every message shown comes with: its author (and an agent's owner),
  # the latest replier of its thread, who it mentions, its files and, for an
  # agent's question, the question and who was asked, and the work
  # requests made on it (`Techat.Work.Requests.for_messages/1`) and its
  # reactions (`Techat.Chat.Reactions.for_messages/1`).
  @shown [
    author: :owner,
    last_replier: :owner,
    uploads: [],
    mentions: :member,
    question: :asked,
    work_requests: &Techat.Work.Requests.for_messages/1,
    reactions: &Techat.Chat.Reactions.for_messages/1
  ]

  schema "messages" do
    field :body, :string
    field :body_html, :string
    field :edited_at, :utc_datetime
    field :pinned_at, :utc_datetime_usec
    belongs_to :pinned_by, Techat.Accounts.Member
    field :deleted_at, :utc_datetime
    # The member ids the body mentions, found when it is rendered.
    field :mention_ids, {:array, :integer}, virtual: true, default: []
    # True when the body had more mentions than one message makes.
    field :mentions_capped, :boolean, virtual: true, default: false
    belongs_to :room, Techat.Chat.Room
    belongs_to :author, Techat.Accounts.Member
    belongs_to :parent, __MODULE__
    field :also_in_room, :boolean, default: false
    field :work_label, :string
    field :reply_count, :integer, default: 0
    field :last_reply_at, :utc_datetime_usec
    belongs_to :last_replier, Techat.Accounts.Member
    has_many :mentions, Techat.Chat.Mention
    has_many :uploads, Techat.Uploads.Upload, preload_order: [asc: :id]
    has_one :question, Techat.Questions.Question
    has_many :work_requests, Techat.Work.Request
    has_many :reactions, Techat.Chat.Reaction, preload_order: [asc: :id]

    timestamps(type: :utc_datetime_usec)
  end

  @doc "What to preload on a message that is shown or sent out."
  def shown, do: @shown

  @doc "The longest work label accepted, in characters."
  def work_label_max, do: @work_label_max

  @doc """
  Adds an agent's work label from `attrs` (`"work_label"`): none when it is
  missing, nil or blank, else the name rule (`Techat.Names`) with at most
  #{@work_label_max} characters. A label that is not text is refused.
  """
  def work_label_changeset(changeset, attrs) do
    case Map.get(attrs, "work_label", Map.get(attrs, :work_label)) do
      nil ->
        changeset

      label when is_binary(label) ->
        if Techat.Names.trim(label) == "" do
          changeset
        else
          changeset
          |> cast(%{"work_label" => label}, [:work_label])
          |> Techat.Names.validate(:work_label, max: @work_label_max)
        end

      _ ->
        add_error(changeset, :work_label, "Use text for the work label.")
    end
  end

  @doc "The longest body accepted, in characters."
  def body_max, do: @body_max

  @doc """
  A changeset for a body, new or edited. Renders the HTML when the body is
  valid, marking `@name` mentions of the candidates and putting their ids
  in `mention_ids`. `candidates` is a function from the body to the
  `{id, name}` of the members it may mention, called only for a valid body.
  With `files?: true` in `opts` (the message carries files) a blank body is
  allowed and saved as empty, mentioning no one.
  """
  def body_changeset(message, attrs, candidates \\ fn _body -> [] end, opts \\ []) do
    changeset =
      message
      |> cast(attrs, [:body], empty_values: [])
      |> update_change(:body, &strip_marks/1)

    if opts[:files?] && not Techat.Text.visible?(get_field(changeset, :body)) do
      changeset
      |> put_change(:body, "")
      |> put_change(:body_html, "")
      |> put_change(:mention_ids, [])
    else
      changeset |> validate_body() |> render_html(candidates)
    end
  end

  # The private-use characters that mark a mention while Markdown is parsed
  # (`Techat.Chat.Mentions`) never stay in a stored body, whoever typed them.
  defp strip_marks(body) when is_binary(body) do
    if String.valid?(body), do: Techat.Chat.Mentions.strip_marks(body), else: body
  end

  defp strip_marks(body), do: body

  defp validate_body(changeset) do
    validate_change(changeset, :body, fn :body, body ->
      cond do
        not String.valid?(body) or String.contains?(body, <<0>>) ->
          [body: "This message has characters that cannot be saved. Remove them and try again."]

        byte_size(body) > @body_max_bytes ->
          [
            body:
              "This message is too large to save (over #{format_count(@body_max_bytes)} bytes). " <>
                "Shorten it and try again."
          ]

        not Techat.Text.visible?(body) ->
          [body: "Write something before sending."]

        String.length(body) > @body_max ->
          [
            body:
              "This message is #{format_count(String.length(body))} characters. " <>
                "Shorten it to #{format_count(@body_max)} or fewer and try again."
          ]

        quote_depth(body) > @quote_depth_max ->
          [body: @too_nested]

        true ->
          []
      end
    end)
    |> validate_required([:body], message: "Write something before sending.")
  end

  defp render_html(%{valid?: true} = changeset, candidates) do
    case fetch_change(changeset, :body) do
      {:ok, body} ->
        {html, ids, capped?} = Techat.Chat.Markdown.render(body, candidates.(body))

        if byte_size(html) > @html_max_bytes do
          add_error(changeset, :body, @too_nested)
        else
          changeset
          |> put_change(:body_html, html)
          |> put_change(:mention_ids, ids)
          |> put_change(:mentions_capped, capped?)
        end

      :error ->
        changeset
    end
  end

  defp render_html(changeset, _candidates), do: changeset

  # The deepest run of quote markers (`>`, with spaces between) at the start of a line.
  defp quote_depth(body) do
    ~r/^[ \t]*((?:>[ \t]*)+)/m
    |> Regex.scan(body, capture: :all_but_first)
    |> Enum.map(fn [markers] -> markers |> String.graphemes() |> Enum.count(&(&1 == ">")) end)
    |> Enum.max(fn -> 0 end)
  end

  defp format_count(n) do
    n
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end

  @doc "True when the message is a thread reply."
  def reply?(%__MODULE__{parent_id: nil}), do: false
  def reply?(%__MODULE__{}), do: true

  @doc "True when the message has been removed."
  def deleted?(%__MODULE__{deleted_at: nil}), do: false
  def deleted?(%__MODULE__{}), do: true
end
