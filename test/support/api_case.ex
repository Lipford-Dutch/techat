defmodule TechatWeb.ApiCase do
  @moduledoc """
  The case for HTTP API tests: a connection case with an owner, a person
  (Sam) and Sam's agent in `general`, and helpers to call the API with the
  agent's token.
  """
  use ExUnit.CaseTemplate

  using do
    quote do
      @endpoint TechatWeb.Endpoint
      use TechatWeb, :verified_routes
      import Plug.Conn
      import Phoenix.ConnTest
      import TechatWeb.ConnCase, only: [eventually: 3, sign_in_member: 2]
      import TechatWeb.ApiCase
      import Techat.AccountsFixtures
      import Techat.ChatFixtures
      import Techat.UploadsFixtures
      import Techat.WorkFixtures
      alias Techat.Accounts.Scope
    end
  end

  setup tags do
    wait_out_the_minute_edge()
    {:ok, _} = TechatWeb.ConnCase.setup_case(tags)
    owner = Techat.AccountsFixtures.owner_fixture(%{name: "Olive"})
    sam = Techat.AccountsFixtures.member_fixture(%{name: "Sam"})
    {:ok, general} = Techat.Chat.get_room(Techat.Accounts.Scope.for_member(sam), "general")

    {agent, token} =
      Techat.AccountsFixtures.agent_fixture(sam, %{name: "Claude", rooms: [general]})

    %{owner: owner, sam: sam, general: general, agent: agent, token: token}
  end

  # Wait for the long poll to finish its initial read and park in receive.
  # An empty mailbox also rules out a previous wakeup still in the queue.
  def assert_waiting(task, function, attempts \\ 200) do
    case Process.info(task.pid, [:status, :current_function, :message_queue_len]) do
      [status: :waiting, current_function: ^function, message_queue_len: 0] ->
        :ok

      info when is_nil(info) or attempts == 0 ->
        ExUnit.Assertions.flunk("expected a waiter in #{inspect(function)}, got #{inspect(info)}")

      _ ->
        Process.sleep(10)
        assert_waiting(task, function, attempts - 1)
    end
  end

  @doc "A connection carrying the agent's token, and any extra headers."
  def api_conn(token, headers \\ []) do
    conn =
      Phoenix.ConnTest.build_conn()
      |> Plug.Conn.put_req_header("accept", "application/json")

    conn =
      if token,
        do: Plug.Conn.put_req_header(conn, "authorization", "Bearer " <> token),
        else: conn

    Enum.reduce(headers, conn, fn {k, v}, c -> Plug.Conn.put_req_header(c, k, v) end)
  end

  @doc "Sends a JSON body (a map, or raw text) with the token."
  def post_json(token, path, body, headers \\ []) do
    raw = if is_binary(body), do: body, else: Jason.encode!(body)

    token
    |> api_conn([{"content-type", "application/json"} | headers])
    |> Phoenix.ConnTest.dispatch(TechatWeb.Endpoint, :post, path, raw)
  end

  @doc "A GET with the token."
  def get_api(token, path),
    do: Phoenix.ConnTest.dispatch(api_conn(token), TechatWeb.Endpoint, :get, path)

  @doc "A DELETE with the token."
  def delete_api(token, path),
    do: Phoenix.ConnTest.dispatch(api_conn(token), TechatWeb.Endpoint, :delete, path)

  @doc "A PUT with the token and no body."
  def put_api(token, path),
    do: Phoenix.ConnTest.dispatch(api_conn(token), TechatWeb.Endpoint, :put, path)

  @doc "Sends a JSON body as a PATCH with the token."
  def patch_json(token, path, body) do
    token
    |> api_conn([{"content-type", "application/json"}])
    |> Phoenix.ConnTest.dispatch(TechatWeb.Endpoint, :patch, path, Jason.encode!(body))
  end

  @doc "The token of an agent of `person`'s that was in `room` and is now revoked."
  def revoked_agent_token(person, room) do
    {agent, token} =
      Techat.AccountsFixtures.agent_fixture(person, %{name: "Revoked", rooms: [room]})

    {:ok, _} =
      Techat.Accounts.Agents.revoke_agent(Techat.Accounts.Scope.for_member(person), agent.id)

    token
  end

  @doc "The decoded JSON body, asserting the status and that it is JSON."
  def json!(conn, status) do
    assert conn.status == status,
           "expected #{status}, got #{conn.status}: #{conn.resp_body}"

    assert [type | _] = Plug.Conn.get_resp_header(conn, "content-type")
    assert type =~ "application/json"
    Jason.decode!(conn.resp_body)
  end

  @doc "Asserts the API's error shape with this status, and returns the code."
  def error!(conn, status) do
    assert %{"error" => %{"code" => code, "message" => message}} = json!(conn, status)
    assert is_binary(code) and is_binary(message)
    code
  end

  # The per-minute limits count in fixed windows on the clock. A test that
  # fills a limit and expects the next request refused would fail if the
  # minute turned over partway, so a test that would start in a minute's last
  # five seconds waits for the next one. At most one short wait per run.
  defp wait_out_the_minute_edge do
    left = 60 - rem(System.system_time(:second), 60)
    if left <= 5, do: Process.sleep(left * 1000 + 100)
  end
end
