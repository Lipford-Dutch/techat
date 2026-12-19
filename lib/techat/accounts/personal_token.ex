defmodule Techat.Accounts.PersonalToken do
  @moduledoc """
  A person's personal access token: `tcp_` and 43 random base58
  characters (`Techat.Base58Token`), shown once and stored only as the
  SHA-256 digest of the whole value, with a name, the scopes it was given
  and when it was last used.

  Scopes:

    * `read`: the reading calls of `/api` and MCP's reading tools.
    * `write`: posting through `/api` and MCP's `post_message`.
    * `admin`: the owner's calls under `/api/admin` (outbound webhook
      status, pause and resume). Only an owner's token may have it, and it
      is off unless chosen.
    * `start_agents`: asking an agent to start work
      (`POST /api/messages/:id/work`). Off unless chosen.

  A token never does more than its person may do in the browser; scopes
  only take away.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Techat.Base58Token

  @prefix "tcp_"
  @length 43
  @scopes ~w(read write admin start_agents)
  @default_scopes ~w(read write)

  schema "personal_tokens" do
    field :name, :string
    field :token_hash, :binary, redact: true
    field :scopes, Techat.Accounts.PersonalToken.Scopes
    field :last_used_at, :utc_datetime
    belongs_to :member, Techat.Accounts.Member

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc "Every scope, in the order the profile page shows them."
  def scopes, do: @scopes

  @doc "The scopes a new token starts with: `read` and `write`, never `admin` or `start_agents`."
  def default_scopes, do: @default_scopes

  @doc "The prefix every personal access token starts with."
  def prefix, do: @prefix

  @doc """
  A changeset for a new token: a name, and scopes from `#{Enum.join(@scopes, "`, `")}`,
  at least one, kept in the fixed order.
  """
  def changeset(token, attrs) do
    token
    |> cast(attrs, [:name, :scopes])
    |> Techat.Names.validate(:name, max: 40)
    |> validate_required([:scopes], message: "Choose at least one.")
    |> validate_change(:scopes, fn :scopes, scopes ->
      cond do
        scopes == [] -> [scopes: "Choose at least one."]
        Enum.all?(scopes, &(&1 in @scopes)) -> []
        true -> [scopes: "Choose only from #{Enum.join(@scopes, ", ")}."]
      end
    end)
    |> update_change(:scopes, fn scopes -> Enum.filter(@scopes, &(&1 in scopes)) end)
  end

  @doc "A new token: the value to show once and its digest to store."
  def build do
    token = @prefix <> Base58Token.random(@length)
    {token, Base58Token.digest(token)}
  end

  @doc """
  The digest a presented token is looked up by, or `:error` when the value
  cannot be a personal access token.
  """
  def hash_token(token), do: Base58Token.hash_token(@prefix, @length, token)
end
