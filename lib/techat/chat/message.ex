defmodule Techat.Chat.Message do
  @moduledoc """
  A message in a room. The body is Markdown; `body_html` is its safe HTML,
  rendered once when the message is saved. A removed message keeps its place
  with both cleared.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @body_max 10_000

  schema "messages" do
    field :body, :string
    field :body_html, :string
    field :edited_at, :utc_datetime
    field :deleted_at, :utc_datetime
    belongs_to :room, Techat.Chat.Room
    belongs_to :author, Techat.Accounts.Member

    timestamps(type: :utc_datetime_usec)
  end

  @doc "The longest body accepted, in characters."
  def body_max, do: @body_max

  @doc "A changeset for a body, new or edited. Renders the HTML when the body is valid."
  def body_changeset(message, attrs) do
    message
    |> cast(attrs, [:body], empty_values: [])
    |> validate_body()
    |> render_html()
  end

  defp validate_body(changeset) do
    validate_change(changeset, :body, fn :body, body ->
      cond do
        not String.valid?(body) or String.contains?(body, <<0>>) ->
          [body: "This message has characters that cannot be saved. Remove them and try again."]

        String.trim(body) == "" ->
          [body: "Write something before sending."]

        String.length(body) > @body_max ->
          [
            body:
              "This message is #{format_count(String.length(body))} characters. " <>
                "Shorten it to #{format_count(@body_max)} or fewer and try again."
          ]

        true ->
          []
      end
    end)
    |> validate_required([:body], message: "Write something before sending.")
  end

  defp render_html(%{valid?: true} = changeset) do
    case fetch_change(changeset, :body) do
      {:ok, body} -> put_change(changeset, :body_html, Techat.Chat.Markdown.to_html(body))
      :error -> changeset
    end
  end

  defp render_html(changeset), do: changeset

  defp format_count(n) do
    n
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end

  @doc "True when the message has been removed."
  def deleted?(%__MODULE__{deleted_at: nil}), do: false
  def deleted?(%__MODULE__{}), do: true
end
