defmodule TechatWeb.AccessWatchTest do
  # A change `techatctl` makes runs in another OS process, so nothing it
  # broadcasts reaches this server: these tests change the rows the way it
  # does, with no broadcast, and the server's own access watch
  # (`Techat.Accounts.AccessWatch`, started here with a short interval)
  # must close the pages.
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest
  import Ecto.Query

  alias Techat.Accounts.{AccessWatch, Member, MemberToken}
  alias Techat.Repo

  @every 50
  # How long a page may take to close once it knows; long enough for a
  # loaded machine, and a page that closes sooner ends the wait sooner.
  @close_wait 5_000

  # Only the tests tagged `:watch` run a watch. A page that hears the watch
  # rechecks its member and may close on its own; the stale page tests below
  # must see a page close only because of the event they send (#126).
  setup tags do
    if tags[:watch], do: start_supervised!({AccessWatch, name: :access_watch_test, every: @every})
    :ok
  end

  # As `Admin.deactivate_member/2` writes it, without telling anyone: in one
  # transaction, as it does, so a watch looking between the two writes
  # cannot find a deactivated person who still has a session (#126).
  defp deactivate_quietly(member) do
    now = DateTime.utc_now(:second)

    Repo.transact(fn ->
      Repo.update_all(from(m in Member, where: m.id == ^member.id),
        set: [deactivated_at: now, updated_at: now]
      )

      Repo.delete_all(
        from(t in MemberToken, where: t.member_id == ^member.id and t.context == "session")
      )

      {:ok, :done}
    end)
  end

  # As `Admin.remove_owner/2` writes it, without telling anyone.
  defp demote_quietly(member) do
    now = DateTime.utc_now(:second)

    Repo.update_all(from(m in Member, where: m.id == ^member.id),
      set: [role: "member", updated_at: now]
    )
  end

  @tag :watch
  test "a person deactivated from the terminal loses their open room page" do
    owner = owner_fixture()
    member = member_fixture()
    room = room_fixture(owner, %{"name" => "secret plans", "kind" => "private"})
    :ok = Techat.Chat.Memberships.insert_membership(room.id, member.id)

    conn = sign_in_member(build_conn(), member)
    {:ok, view, _} = live(conn, ~p"/rooms/#{room.slug}")
    message_fixture(owner, room, "before")
    assert render(view) =~ "before"

    deactivate_quietly(member)

    # The page closes. It goes to sign-in, or to `/` when a look the watch
    # made before the change is still being read as the change lands (the
    # page found the person active, then the room no longer readable); `/`
    # sends them to sign-in too.
    {to, _flash} = assert_redirect(view, @close_wait)
    assert to in ["/sign-in", "/"]
    assert redirected_to(get(conn, ~p"/")) == "/sign-in"
  end

  @tag :watch
  test "an owner demoted from the terminal loses their open Members and Connections pages" do
    _other = owner_fixture()
    owner = owner_fixture()
    conn = sign_in_member(build_conn(), owner)
    {:ok, members, _} = live(conn, ~p"/members")
    {:ok, admin, _} = live(conn, ~p"/admin")
    {:ok, home, _} = live(conn, ~p"/profile")

    demote_quietly(owner)

    assert_redirect(members, "/", @close_wait)
    assert_redirect(admin, "/", @close_wait)
    # A page every member may see stays open.
    Process.sleep(@every * 4)
    assert Process.alive?(home.pid)
    assert render(home)
  end

  @tag :watch
  test "an unrelated change leaves the pages open" do
    owner = owner_fixture()
    conn = sign_in_member(build_conn(), owner)
    {:ok, members, _} = live(conn, ~p"/members")

    Repo.update_all(from(m in Member, where: m.id == ^owner.id),
      set: [name: "Renamed", updated_at: DateTime.utc_now(:second)]
    )

    Process.sleep(@every * 4)
    assert render(members) =~ "Members"
  end

  # A page that a watch (or anything else) has told to recheck closes on its
  # own. If that lands while the test sends an event, LiveViewTest's proxy
  # finds the page gone, takes its exit and drops the redirect it had sent,
  # so `assert_redirect` sees none however long it waits: seen under load
  # when these tests stopped a running watch whose last look was still in
  # the page's mailbox (#126). These pages run with no watch at all, so
  # only the event can close them.
  describe "a stale owner page" do
    # The page under test closes by redirecting, and its process exits right
    # after; the test traps exits so that exit cannot take the test with it.
    setup do
      Process.flag(:trap_exit, true)
      :ok
    end

    test "Members and Connections refuse every event and close" do
      _other = owner_fixture()
      owner = owner_fixture()
      member = member_fixture()
      conn = sign_in_member(build_conn(), owner)
      {:ok, members, _} = live(conn, ~p"/members")
      {:ok, admin, _} = live(conn, ~p"/admin")

      # Demoted with no broadcast and no watch to notice.
      demote_quietly(owner)

      assert {:error, {:redirect, %{to: "/"}}} = render_hook(admin, "pause_outbound", %{})
      assert_redirect(admin, "/", @close_wait)
      refute Techat.Instance.outbound_status().paused

      assert {:error, {:redirect, %{to: "/"}}} =
               render_hook(members, "make_owner", %{"id" => "#{member.id}"})

      assert_redirect(members, "/", @close_wait)
      assert Repo.get!(Member, member.id).role == "member"
    end

    test "resume on Connections is refused too" do
      _other = owner_fixture()
      owner = owner_fixture()
      Techat.Instance.pause_outbound("manual")
      on_exit(fn -> Techat.Instance.resume_outbound() end)
      {:ok, admin, _} = live(sign_in_member(build_conn(), owner), ~p"/admin")

      demote_quietly(owner)

      assert {:error, {:redirect, %{to: "/"}}} = render_hook(admin, "resume_outbound", %{})
      assert_redirect(admin, "/", @close_wait)
      assert Techat.Instance.outbound_status().paused
    end
  end
end
