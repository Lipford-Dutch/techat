defmodule Techat.FakePush do
  @moduledoc """
  A push service for tests: a small Plug served by Bandit on a free
  loopback port. Every request it gets is sent to the test as
  `{:push_request, request}` (path, headers, body and the pid handling it);
  `respond/2` sets what it answers. Also plays the browser: `browser/0`
  makes a key pair and auth secret, `subscribe/3` saves a device for a
  member with them, `open/2` decrypts a request's payload.
  """
  @behaviour Plug

  import ExUnit.Callbacks, only: [start_supervised!: 1]
  import Plug.Conn

  alias Techat.Accounts.Scope

  @doc "Starts a service for the calling test; answers 201 until told otherwise."
  def start(name \\ :fake_push) do
    test = self()
    responder = start_supervised!({Agent, fn -> fn _request -> 201 end end} |> with_id(name))

    server =
      start_supervised!(
        {Bandit,
         plug: {__MODULE__, {test, responder}}, ip: :loopback, port: 0, startup_log: false}
        |> with_id({name, :server})
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    %{url: "http://127.0.0.1:#{port}", port: port, responder: responder}
  end

  defp with_id(spec, id), do: Supervisor.child_spec(spec, id: id)

  @doc "Sets the answer: a status, `{:redirect, url}`, or a function of the request."
  def respond(%{responder: responder}, answer) do
    fun = if is_function(answer, 1), do: answer, else: fn _request -> answer end
    Agent.update(responder, fn _ -> fun end)
  end

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, {test, responder}) do
    {:ok, body, conn} = read_body(conn)

    request = %{
      path: conn.request_path,
      headers: Map.new(conn.req_headers),
      body: body,
      pid: self()
    }

    send(test, {:push_request, request})

    case Agent.get(responder, & &1).(request) do
      {:redirect, location} ->
        conn |> put_resp_header("location", location) |> send_resp(301, "")

      status when is_integer(status) ->
        send_resp(conn, status, "")
    end
  end

  @doc "A browser's keys: `%{public: _, private: _, auth: _}`."
  def browser do
    {public, private} = :crypto.generate_key(:ecdh, :prime256v1)
    %{public: public, private: private, auth: :crypto.strong_rand_bytes(16)}
  end

  @doc "What a browser's push manager hands over, for an endpoint."
  def subscription_params(browser, endpoint, name \\ "Test phone") do
    %{
      "endpoint" => endpoint,
      "keys" => %{
        "p256dh" => Base.url_encode64(browser.public, padding: false),
        "auth" => Base.url_encode64(browser.auth, padding: false)
      },
      "name" => name,
      "key" => Techat.Push.public_key()
    }
  end

  @doc "Saves a device for `member` at the service, returning `{device, browser}`."
  def subscribe(service, member, path \\ nil) do
    browser = browser()
    path = path || "/push/#{System.unique_integer([:positive])}"

    {:ok, device} =
      Techat.Push.subscribe(
        Scope.for_member(member),
        subscription_params(browser, service.url <> path)
      )

    {device, browser}
  end

  @doc "Decrypts a request's payload as the browser and decodes its JSON."
  def open(request, browser) do
    {:ok, json} =
      Techat.Push.Encryption.decrypt(request.body, browser.private, browser.public, browser.auth)

    Jason.decode!(json)
  end
end
