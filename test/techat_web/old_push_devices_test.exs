defmodule TechatWeb.OldPushDevicesTest do
  @moduledoc """
  Push devices saved before devices belonged to a session (`session_token_id`
  NULL, from installs upgraded past v1.1): the browser that holds one ties it
  to its session, Profile lists any left, and Sign out everywhere else
  removes them (#155).
  """
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest
  import Ecto.Query, only: [from: 2]

  alias Techat.{Accounts, FakePush, Push, Repo}
  alias Techat.Accounts.{MemberToken, Scope}
  alias Techat.Push.Subscription

  @iphone "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1"

  setup :register_and_sign_in_member

  setup do
    previous = Application.get_env(:techat, Techat.Push)
    Application.put_env(:techat, Techat.Push, Keyword.merge(previous || [], allow_loopback: true))
    on_exit(fn -> Application.put_env(:techat, Techat.Push, previous) end)
    :ok
  end

  defp current_token(conn), do: get_session(conn, :member_token)

  defp session_id(token),
    do: Repo.one(from(t in MemberToken, where: t.token == ^token, select: t.id))

  # A device as one saved before the migration that tied devices to sessions.
  defp old_device(member, path, name \\ "Firefox on Android") do
    browser = FakePush.browser()
    params = FakePush.subscription_params(browser, "http://127.0.0.1:9/push/#{path}", name)
    {:ok, device} = Push.subscribe(Scope.for_member(member), params, nil)
    assert device.session_token_id == nil
    {device, params}
  end

  defp adopt(conn, body, origin \\ TechatWeb.Endpoint.url()) do
    conn
    |> put_req_header("origin", origin)
    |> put_req_header("content-type", "application/json")
    |> post(~p"/push/adopt", Jason.encode!(Map.take(body, ["endpoint", "keys"])))
  end

  describe "the browser that holds an old device" do
    test "ties it to this session when it sends the same endpoint and keys",
         %{conn: conn, member: member} do
      {device, params} = old_device(member, "old")

      assert response(adopt(conn, params), 204)

      assert Repo.get!(Subscription, device.id).session_token_id ==
               session_id(current_token(conn))
    end

    test "adopts nothing with other keys, another person's device, or one with a session",
         %{conn: conn, member: member, owner: owner} do
      {mine, params} = old_device(member, "mine")
      other_keys = FakePush.subscription_params(FakePush.browser(), params["endpoint"])
      assert response(adopt(conn, other_keys), 204)
      assert Repo.get!(Subscription, mine.id).session_token_id == nil

      {theirs, their_params} = old_device(owner, "theirs")
      assert response(adopt(conn, their_params), 204)
      assert Repo.get!(Subscription, theirs.id).session_token_id == nil
      assert Repo.get!(Subscription, theirs.id).member_id == owner.id

      phone = Accounts.generate_session_token(member, @iphone)
      phone_params = FakePush.subscription_params(FakePush.browser(), "http://127.0.0.1:9/p/ph")
      {:ok, on_phone} = Push.subscribe(Scope.for_member(member), phone_params, phone)
      assert response(adopt(conn, phone_params), 204)
      assert Repo.get!(Subscription, on_phone.id).session_token_id == session_id(phone)
    end

    test "is refused without this install's Origin, a JSON body or a session",
         %{conn: conn, member: member} do
      {device, params} = old_device(member, "guarded")

      assert response(adopt(conn, params, "https://evil.example"), 403)

      form =
        conn
        |> put_req_header("origin", TechatWeb.Endpoint.url())
        |> put_req_header("content-type", "application/x-www-form-urlencoded")
        |> post(~p"/push/adopt", "endpoint=x")

      assert response(form, 415)
      assert response(adopt(build_conn(), params), 404)
      assert response(adopt(conn, %{"endpoint" => "x", "keys" => %{}}), 400)
      assert Repo.get!(Subscription, device.id).session_token_id == nil
    end
  end

  describe "Profile" do
    test "lists a device with no session as one from before this version, with Remove",
         %{conn: conn, member: member, owner: owner} do
      {device, _} = old_device(member, "listed")
      {theirs, _} = old_device(owner, "not-mine")
      {:ok, view, _} = live(conn, ~p"/profile")

      assert has_element?(view, "#old-device-#{device.id}", "A device from before this version")
      assert has_element?(view, "#old-device-#{device.id}", "Firefox on Android")
      refute has_element?(view, "#old-device-#{theirs.id}")
      # It can be removed everywhere else at once too.
      assert has_element?(view, "#sign-out-others")

      # A hand-sent Remove of someone else's device changes nothing.
      render_hook(view, "remove_old_device", %{"id" => to_string(theirs.id)})
      render_hook(view, "remove_old_device", %{"id" => %{"x" => 1}})
      assert Repo.get(Subscription, theirs.id)

      view |> element("#old-device-#{device.id} button", "Remove") |> render_click()
      refute Repo.get(Subscription, device.id)
      refute has_element?(view, "#old-device-#{device.id}")
      assert render(view) =~ "That device is removed."
    end
  end

  describe "Sign out everywhere else" do
    test "removes every device but this browser's, those with no session too",
         %{conn: conn, member: member} do
      scope = Scope.for_member(member)
      {old, _} = old_device(member, "stale")

      # This browser's own old device, adopted when it loaded the app.
      {kept, kept_params} = old_device(member, "this-browser", "Chrome on macOS")
      assert response(adopt(conn, kept_params), 204)

      phone = Accounts.generate_session_token(member, @iphone)

      phone_params =
        FakePush.subscription_params(FakePush.browser(), "http://127.0.0.1:9/p/phone")

      {:ok, on_phone} = Push.subscribe(scope, phone_params, phone)

      {:ok, view, _} = live(conn, ~p"/profile")

      assert has_element?(
               view,
               ~s(#sign-out-others[data-confirm="Sign out everywhere else? Only this device stays signed in and gets notifications. Every other device's pages close and they stop getting notifications."])
             )

      view |> element("#sign-out-others") |> render_click()

      refute Repo.get(Subscription, old.id)
      refute Repo.get(Subscription, on_phone.id)
      assert Repo.get(Subscription, kept.id)
      assert Enum.map(Push.Subscriptions.for_member(member.id), & &1.id) == [kept.id]
      refute has_element?(view, "#old-device-#{old.id}")
      refute has_element?(view, "#sign-out-others")
    end

    test "a password change, which signs out everywhere else, removes old devices too",
         %{member: member} do
      {old, _} = old_device(member, "pw")
      keep = Accounts.generate_session_token(member)
      {:ok, _} = Repo.transaction(fn -> Accounts.end_sessions(member.id, keep) end)
      refute Repo.get(Subscription, old.id)
    end
  end
end
