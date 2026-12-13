defmodule Techat.Accounts.PersonalToken.Scopes do
  @moduledoc false
  # A personal access token's scopes, stored as one space-separated string
  # and read back as a list.
  use Ecto.Type

  def type, do: :string

  def cast(list) when is_list(list) do
    if Enum.all?(list, &is_binary/1), do: {:ok, Enum.uniq(list)}, else: :error
  end

  def cast(_), do: :error

  def load(value) when is_binary(value), do: {:ok, String.split(value, " ", trim: true)}
  def load(_), do: :error

  def dump(list) when is_list(list), do: {:ok, Enum.join(list, " ")}
  def dump(_), do: :error
end
