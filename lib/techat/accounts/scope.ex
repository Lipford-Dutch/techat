defmodule Techat.Accounts.Scope do
  @moduledoc """
  Who is acting. Every context function that reads or writes on someone's
  behalf takes a scope and checks access from it. Agents (M6) act through a
  scope too.

  `token_scopes` is nil for a browser session and an agent token, which may
  do everything their member may. A person acting through a personal access
  token (`Techat.Accounts.PersonalTokens`) carries that token's scopes, and
  `allows?/2` says whether one of them is among them.

  `credential` names the bearer token a request under `/api` or `/mcp`
  came with (`{:agent, hash}` or `{:personal, hash}`, set by
  `TechatWeb.Api.AgentAuth`), so a file address made for it stops working
  when that token is revoked (`TechatWeb.Api.FileAddress`). Nil otherwise.
  """

  alias Techat.Accounts.Member

  defstruct member: nil, token_scopes: nil, credential: nil

  @doc "A scope for the member, or nil when there is none."
  def for_member(%Member{} = member), do: %__MODULE__{member: member}
  def for_member(nil), do: nil

  @doc """
  True when the scope may use `token_scope` (`"read"`, `"write"`,
  `"admin"` or `"start_agents"`): always without a personal access token, else when the
  token was given it.
  """
  def allows?(%__MODULE__{token_scopes: nil}, _token_scope), do: true
  def allows?(%__MODULE__{token_scopes: scopes}, token_scope), do: token_scope in scopes
  def allows?(_scope, _token_scope), do: false
end
