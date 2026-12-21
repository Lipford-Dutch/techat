defmodule TechatWeb.SetupLiveTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.Accounts.Member
  alias Techat.Repo

  test "a fresh install sends every page to /setup", %{conn: conn} do
    for path <- ["/", "/sign-in", "/members", "/profile", "/invite?token=x", "/reset-password"] do
      assert redirected_to(get(conn, path)) == "/setup", "#{path} did not go to /setup"
    end

    assert redirected_to(
             post(conn, ~p"/sign-in", %{"member" => %{"email" => "a", "password" => "b"}})
           ) ==
             "/setup"
  end

  test "setup creates the owner and signs them in", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/setup")
    assert html =~ "Set up techat"
    refute html =~ ~s(id="sidebar")

    attrs = valid_member_attributes(%{"name" => "Sam Owner", "email" => "sam@example.com"})
    form = form(view, "#setup-form", member: attrs)
    render_submit(form)
    conn = follow_trigger_action(form, conn)

    assert redirected_to(conn) == "/"
    assert [%Member{role: "owner", name: "Sam Owner"}] = Repo.all(Member)

    # Lands in general, which every new person joins.
    conn = get(recycle(conn), ~p"/")
    assert redirected_to(conn) == "/rooms/general"
    html = html_response(get(recycle(conn), ~p"/rooms/general"), 200)
    assert html =~ "Sam Owner"
    assert html =~ ~s(id="composer")
  end

  test "keeps what was typed and says what to fix", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/setup")

    html =
      view
      |> form("#setup-form",
        member: %{"name" => "Sam", "email" => "sam@example.com", "password" => "short"}
      )
      |> render_submit()

    assert html =~ "Use at least 12 characters."
    assert html =~ ~s(value="sam@example.com")
    assert Repo.all(Member) == []
  end

  describe "a setup code, away from this machine" do
    setup do
      Techat.Accounts.SignInLimiter.reset()
      on_exit(fn -> TechatWeb.RemoteIp.configure("") end)
      :ok
    end

    defp from(conn, address), do: %{conn | remote_ip: address}

    defp code_field?(html), do: html =~ ~s(id="setup_code")

    test "the machine itself is asked for none", %{conn: conn} do
      {:ok, _view, html} = live(from(conn, {127, 0, 0, 1}), ~p"/setup")
      refute code_field?(html)
      {:ok, _view, html} = live(from(conn, {0, 0, 0, 0, 0, 0, 0, 1}), ~p"/setup")
      refute code_field?(html)
    end

    # A production server, which nobody opted in: a TCP forwarder on the
    # host (ssh -R, socat) connects from loopback with no header, so the
    # machine itself must give the code too.
    test "without TECHAT_LOCAL_SETUP the machine itself is asked for the code", %{conn: conn} do
      Application.put_env(:techat, :local_setup, false)
      on_exit(fn -> Application.put_env(:techat, :local_setup, true) end)
      code = Techat.Accounts.SetupCode.new!()

      for address <- [{127, 0, 0, 1}, {0, 0, 0, 0, 0, 0, 0, 1}] do
        {:ok, _view, html} = live(from(conn, address), ~p"/setup")
        assert code_field?(html)
        assert html =~ "techatctl owner"
      end

      conn = from(conn, {127, 0, 0, 1})
      {:ok, view, _html} = live(conn, ~p"/setup")
      attrs = valid_member_attributes(%{"name" => "Loop Owner", "email" => "loop@example.com"})

      assert view
             |> form("#setup-form", member: attrs, setup: %{"code" => ""})
             |> render_submit() =~ "That setup code is not right."

      assert Repo.all(Member) == []

      form = form(view, "#setup-form", member: attrs, setup: %{"code" => code})
      render_submit(form)
      follow_trigger_action(form, conn)
      assert [%Member{role: "owner", name: "Loop Owner"}] = Repo.all(Member)
    end

    test "another address must give the code the server printed", %{conn: conn} do
      code = Techat.Accounts.SetupCode.new!()
      conn = from(conn, {203, 0, 113, 9})
      {:ok, view, html} = live(conn, ~p"/setup")
      assert code_field?(html)
      assert html =~ "docker compose logs techat"

      attrs = valid_member_attributes(%{"name" => "Far Owner", "email" => "far@example.com"})

      html =
        view
        |> form("#setup-form", member: attrs, setup: %{"code" => "not the code"})
        |> render_submit()

      assert html =~ "That setup code is not right."
      assert Repo.all(Member) == []

      form = form(view, "#setup-form", member: attrs, setup: %{"code" => code})
      render_submit(form)
      follow_trigger_action(form, conn)
      assert [%Member{role: "owner", name: "Far Owner"}] = Repo.all(Member)
    end

    test "a request a trusted proxy forwards is judged by the forwarded address, so a tunnel on this machine is not local",
         %{conn: conn} do
      TechatWeb.RemoteIp.configure("127.0.0.1")

      conn =
        conn
        |> from({127, 0, 0, 1})
        |> put_req_header("x-forwarded-for", "203.0.113.9")

      {:ok, _view, html} = live(conn, ~p"/setup")
      assert code_field?(html)
    end

    test "a forwarded request from this machine still needs the code, proxy trusted or not, opted in or not",
         %{conn: conn} do
      on_exit(fn -> Application.put_env(:techat, :local_setup, true) end)

      for local_setup <- [true, false],
          header <- ["x-forwarded-for", "forwarded", "cf-connecting-ip", "x-real-ip"] do
        Application.put_env(:techat, :local_setup, local_setup)

        conn =
          build_conn()
          |> from({127, 0, 0, 1})
          |> put_req_header(header, "127.0.0.1")

        {:ok, _view, html} = live(conn, ~p"/setup")
        assert code_field?(html), header
      end

      _ = conn
    end

    test "a hand-made save with no code from far away creates nothing", %{conn: conn} do
      Techat.Accounts.SetupCode.new!()
      {:ok, view, _} = live(from(conn, {203, 0, 113, 9}), ~p"/setup")
      attrs = valid_member_attributes()
      render_hook(view, "save", %{"member" => attrs})
      render_hook(view, "save", %{"member" => attrs, "setup" => %{"code" => ["x"]}})
      assert Repo.all(Member) == []
      assert Process.alive?(view.pid)
    end
  end

  test "after setup, /setup answers 404", %{conn: conn} do
    owner_fixture()
    assert_error_sent 404, fn -> get(conn, ~p"/setup") end
  end

  test "two setups at once create one owner", %{conn: conn} do
    {:ok, first, _} = live(conn, ~p"/setup")
    {:ok, second, _} = live(conn, ~p"/setup")

    results =
      [first, second]
      |> Enum.map(fn view ->
        Task.async(fn ->
          view
          |> form("#setup-form", member: valid_member_attributes())
          |> render_submit()
        end)
      end)
      |> Enum.map(&Task.await/1)

    assert [%Member{role: "owner"}] = Repo.all(Member)
    assert Enum.count(results, &is_binary/1) == 1
    assert Enum.any?(results, &match?({:error, {:redirect, %{to: "/sign-in"}}}, &1))
  end
end
