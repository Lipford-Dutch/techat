defmodule Techat.Accounts.Scope do
  @moduledoc """
  Who is acting. Every context function that reads or writes on someone's
  behalf takes a scope and checks access from it. Agents (M6) act through a
  scope too.
  """

  alias Techat.Accounts.Member

  defstruct member: nil

  @doc "A scope for the member, or nil when there is none."
  def for_member(%Member{} = member), do: %__MODULE__{member: member}
  def for_member(nil), do: nil
end
