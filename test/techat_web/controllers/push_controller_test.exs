defmodule TechatWeb.PushControllerTest do
  # A browser renews its push subscription (`pushsubscriptionchange`): the
  # service worker sends the new one here and the device row is swapped.
  use TechatWeb.ConnCase

  alias Techat.{FakePush, Push, Repo}
  alias Techat.Accounts.Scope
  alias Techat.Push.Subscription

  setup %{conn: conn} do
    previous = Application.get_env(:techat, Techat.Push)
    Application.put_env(:techat, Techat.Push, Keyword.merge(previous || [], allow_loopback: true))
    on_exit(fn -> Application.put_env(:techat, Techat.Push, previous) end)

    owner_fixture()
    sam = member_fixture()
    conn = sign_in_member(conn, sam)
    token = get_session(conn, :member_token)

    old =
      FakePush.subscription_params(FakePush.browser(), "http://127.0.0.1:9/push/old", "Phone")

    {:ok, device} = Push.subscribe(Scope.for_member(sam), old, token)
    %{conn: conn, sam: sam, device: device}
  end

  defp origin, do: TechatWeb.Endpoint.url()

  defp renew(conn, body, origin \\ origin()) do
    conn
    |> put_req_header("origin", origin)
    |> put_req_header("content-type", "application/json")
    |> post(~p"/push/renew", Jason.encode!(body))
  end

  defp fresh(extra \\ %{}) do
    FakePush.browser()
    |> FakePush.subscription_params("http://127.0.0.1:9/push/new")
    |> Map.delete("name")
    |> Map.merge(extra)
  end

  test "swaps the device's subscription and keeps its name and session",
       %{conn: conn, device: device} do
    conn = renew(conn, fresh(%{"old_endpoint" => device.endpoint}))
    assert response(conn, 204)

    renewed = Repo.get!(Subscription, device.id)
    assert renewed.endpoint == "http://127.0.0.1:9/push/new"
    assert renewed.name == "Phone"
    assert renewed.session_token_id == device.session_token_id
    refute renewed.p256dh == device.p256dh
  end

  test "without the old endpoint, renews the device this session turned on",
       %{conn: conn, device: device} do
    assert response(renew(conn, fresh()), 204)
    assert Repo.get!(Subscription, device.id).endpoint == "http://127.0.0.1:9/push/new"
  end

  test "refuses a body that is not JSON, which another site could send without asking",
       %{conn: conn, device: device} do
    body = fresh(%{"old_endpoint" => device.endpoint})

    form =
      conn
      |> put_req_header("origin", origin())
      |> put_req_header("content-type", "application/x-www-form-urlencoded")
      |> post(~p"/push/renew", Plug.Conn.Query.encode(body))

    assert response(form, 415)

    for type <- ["text/plain", "multipart/form-data; boundary=x", "application/jsonx"] do
      conn =
        build_conn()
        |> Plug.Test.init_test_session(member_token: get_session(conn, :member_token))
        |> put_req_header("origin", origin())
        |> put_req_header("content-type", type)
        |> post(~p"/push/renew", Jason.encode!(body))

      assert response(conn, 415), type
    end

    assert Repo.get!(Subscription, device.id).endpoint == device.endpoint
  end

  test "refuses another origin, a signed-out browser, someone else's device and a bad body",
       %{conn: conn, device: device} do
    assert response(renew(conn, fresh(), "https://evil.example.com"), 403)

    other = member_fixture()

    {:ok, theirs} =
      Push.subscribe(
        Scope.for_member(other),
        FakePush.subscription_params(FakePush.browser(), "http://127.0.0.1:9/push/theirs"),
        nil
      )

    assert response(renew(conn, fresh(%{"old_endpoint" => theirs.endpoint})), 404)
    assert Repo.get!(Subscription, theirs.id).endpoint == theirs.endpoint

    assert response(renew(conn, %{"old_endpoint" => device.endpoint, "endpoint" => 7}), 400)

    assert response(renew(build_conn(), fresh(%{"old_endpoint" => device.endpoint})), 404)
    assert Repo.get!(Subscription, device.id).endpoint == device.endpoint
  end

  test "refuses a new endpoint that is someone else's device, and leaves that device alone",
       %{conn: conn, device: device} do
    other = member_fixture()

    {:ok, theirs} =
      Push.subscribe(
        Scope.for_member(other),
        FakePush.subscription_params(FakePush.browser(), "http://127.0.0.1:9/push/theirs"),
        nil
      )

    taken = fresh(%{"old_endpoint" => device.endpoint, "endpoint" => theirs.endpoint})
    assert response(renew(conn, taken), 409)

    assert Repo.get!(Subscription, theirs.id).member_id == other.id
    assert Repo.get!(Subscription, theirs.id).p256dh == theirs.p256dh
    assert Repo.get!(Subscription, device.id).endpoint == device.endpoint
  end
end
