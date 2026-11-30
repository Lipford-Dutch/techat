defmodule Techat.Push.Settings do
  @moduledoc """
  Which notifications a person wants: the four kinds (`mentions`,
  `direct_messages`, `questions`, `work`) and whether a direct message's or
  a private room's text is shown in one (`show_text`). Every one is on
  until the person turns it off.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @kinds [:mentions, :direct_messages, :questions, :work]

  schema "push_settings" do
    field :mentions, :boolean, default: true
    field :direct_messages, :boolean, default: true
    field :questions, :boolean, default: true
    field :work, :boolean, default: true
    field :show_text, :boolean, default: true
    belongs_to :member, Techat.Accounts.Member
  end

  @doc "The four kinds of notification, each a field."
  def kinds, do: @kinds

  @doc "A changeset for the settings form."
  def changeset(settings, attrs) do
    settings
    |> cast(attrs, @kinds ++ [:show_text])
    |> validate_required(@kinds ++ [:show_text])
  end
end
