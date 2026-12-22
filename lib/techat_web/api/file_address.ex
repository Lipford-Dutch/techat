defmodule TechatWeb.Api.FileAddress do
  @moduledoc """
  Short-lived addresses for an attachment, so an agent can hand a file to a
  tool that downloads with a plain `GET` and no `Authorization` header.

  An address is `/api/files/:id/download?token=...`. The token is
  encrypted and signed with the install's own secret (`Phoenix.Token`, the
  endpoint's `secret_key_base`) and names three things: the file, the
  member it was made for and the bearer token that asked for it (its stored
  hash, `Techat.Accounts.Scope`'s `credential`). It lasts
  #{div(300, 60)} minutes.

  The signature only says the server made the address. Whether it may be
  used is decided again when it is fetched: the bearer token must still
  exist (revoked or rotated, its addresses end with it; a personal access
  token must still have `read` and its person still be a full member), the
  member must be active and still able to read the file's room, and the
  message and file must still exist (`Techat.Uploads.get_attachment/2`).
  Anything else, a bad or expired token included, is the same 404 a
  missing file gets.

  Fetching an address and asking for a file's metadata
  (`GET /api/files/:id`, MCP `get_file`) count against the member's `file`
  limit in `Techat.Chat.ActionLimiter`. An address is counted only once its
  token is known to be live, so a dead address is always the 404 and never
  uses up the member's limit.
  """

  import Ecto.Query, warn: false

  alias Techat.Repo
  alias Techat.Accounts.{AgentToken, Member, PersonalToken, Scope}
  alias Techat.Chat.{Access, ActionLimiter}
  alias Techat.Uploads

  @salt "api file address"
  @thumbnail_salt "api file thumbnail address"
  @max_age 300

  @doc "How long an address lasts, in seconds."
  def max_age, do: @max_age

  @doc """
  The address of `upload_id` for the scope, or nil when the scope came
  with no bearer token (a page or a test). `:signed_at` (seconds) is for
  tests.
  """
  def url(upload_id, scope, opts \\ [])

  def url(
        upload_id,
        %Scope{member: %Member{id: member_id}, credential: {_, _} = credential},
        opts
      )
      when is_integer(upload_id) do
    token =
      Phoenix.Token.encrypt(
        TechatWeb.Endpoint,
        @salt,
        {upload_id, member_id, credential},
        Keyword.take(opts, [:signed_at]) ++ [max_age: @max_age]
      )

    TechatWeb.Endpoint.url() <>
      "/api/files/#{upload_id}/download?" <> URI.encode_query(%{"token" => token})
  end

  def url(_upload_id, _scope, _opts), do: nil

  @doc """
  The address of `upload_id`'s thumbnail (`/api/files/:id/thumbnail`), made
  and checked as `url/3`'s, under its own salt so neither address opens the
  other; nil as `url/3` is.
  """
  def thumbnail_url(upload_id, scope, opts \\ [])

  def thumbnail_url(
        upload_id,
        %Scope{member: %Member{id: member_id}, credential: {_, _} = credential},
        opts
      )
      when is_integer(upload_id) do
    token =
      Phoenix.Token.encrypt(
        TechatWeb.Endpoint,
        @thumbnail_salt,
        {upload_id, member_id, credential},
        Keyword.take(opts, [:signed_at]) ++ [max_age: @max_age]
      )

    TechatWeb.Endpoint.url() <>
      "/api/files/#{upload_id}/thumbnail?" <> URI.encode_query(%{"token" => token})
  end

  def thumbnail_url(_upload_id, _scope, _opts), do: nil

  @doc """
  The attachment an address names (`:file`, or `:thumbnail` for a
  `thumbnail_url/3`), as `{:ok, upload}`, when everything in the moduledoc
  holds now. `{:error, :too_fast}` past the member's limit;
  `{:error, :not_found}` for anything else.
  """
  def fetch(id, token, kind \\ :file) do
    salt = if kind == :thumbnail, do: @thumbnail_salt, else: @salt

    with {:ok, id} <- Techat.Accounts.parse_id(id),
         true <- is_binary(token) and byte_size(token) <= 2_000,
         {:ok, {^id, member_id, credential}} <-
           Phoenix.Token.decrypt(TechatWeb.Endpoint, salt, token, max_age: @max_age),
         %Member{} = member <- holder(credential, member_id),
         :ok <- limit(member_id) do
      Uploads.get_attachment(Scope.for_member(member), id)
    else
      {:error, :too_fast} -> {:error, :too_fast}
      _ -> {:error, :not_found}
    end
  end

  @doc "Counts one file fetch or lookup by the member: `:ok` or `{:error, :too_fast}`."
  def limit(member_id), do: ActionLimiter.hit(:file, member_id)

  # The member the address was made for, while the token that asked for it
  # still acts as them; nil otherwise.
  defp holder({:agent, hash}, member_id) when is_binary(hash) do
    case Repo.one(AgentToken.lookup(hash)) do
      {_token, %Member{id: ^member_id} = agent} ->
        if Access.active?(Scope.for_member(agent)), do: agent

      _ ->
        nil
    end
  end

  defp holder({:personal, hash}, member_id) when is_binary(hash) do
    query = from(t in PersonalToken, where: t.token_hash == ^hash, preload: :member)

    with %PersonalToken{member: %Member{id: ^member_id, kind: "person"} = person} = record <-
           Repo.one(query),
         true <- "read" in (record.scopes || []),
         true <- Access.full_member?(Scope.for_member(person)) do
      person
    else
      _ -> nil
    end
  end

  defp holder(_credential, _member_id), do: nil
end
