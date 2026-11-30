defmodule Techat.WorkFixtures do
  @moduledoc "Connectors and work requests for tests, made through the context."

  alias Techat.Accounts.Scope
  alias Techat.Work

  @doc "A connector for `person`, as `{connector, token}`."
  def connector_fixture(person, name \\ "Laptop") do
    {:ok, connector, token} = Work.add_connector(Scope.for_member(person), %{"name" => name})
    {connector, token}
  end

  @doc "A message by `person` in `room` and a request for `agent` to start work on it."
  def request_fixture(person, room, agent, body \\ nil) do
    message = Techat.ChatFixtures.message_fixture(person, room, body)
    {:ok, request} = Work.ask_to_start(Scope.for_member(person), message.id, agent.id)
    request
  end
end
