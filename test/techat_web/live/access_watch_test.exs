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

  setup do
    start_supervised!({AccessWatch, name: :access_watch_test, every: @every})
    :ok
  end

  # As `Admin.deactivate_member/2` writes it, without telling anyone.
  defp deactivate_quietly(member) do
    now = DateTime.utc_now(:second)

    Repo.update_all(from(m in Member, where: m.id == ^member.id),
      set: [deactivated_at: now, updated_at: now]
    )

    Repo.delete_all(
      from(t in MemberToken, where: t.member_id == ^member.id and t.context == "session")
    )
  end

  # As `Admin.remove_owner/2` writes it, without telling anyone.
  defp demote_quietly(member) do
    now = DateTime.utc_now(:second)

    Repo.update_all(from(m in Member, where: m.id == ^member.id),
      set: [role: "member", updated_at: now]
    )
  end

  test "a person deactivated from the terminal loses their open room page" do
    owner = owner_fixture()
    member = member_fixture()
    room = room_fixture(owner, %{"name" => "secret plans", "kind" => "private"})
    :ok = Techat.Chat.Memberships.insert_membership(room.id, member.id)

    {:ok, view, _} = live(sign_in_member(build_conn(), member), ~p"/rooms/#{room.slug}")
    message_fixture(owner, room, "before")
    assert render(view) =~ "before"

    deactivate_quietly(member)

    assert_redirect(view, "/sign-in", @close_wait)
  end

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

  describe "a stale owner page" do
    # The page under test closes by redirecting. Under load its process can
    # exit before the test proxy has unlinked the test, so the test traps
    # exits and judges by `assert_redirect` (seen once on macOS CI).
    setup do
      Process.flag(:trap_exit, true)
      :ok
    end

    test "Members and Connections refuse every event and close", %{} do
      _other = owner_fixture()
      owner = owner_fixture()
      member = member_fixture()
      conn = sign_in_member(build_conn(), owner)
      {:ok, members, _} = live(conn, ~p"/members")
      {:ok, admin, _} = live(conn, ~p"/admin")

      # Demoted with no broadcast and before the watch looks again.
      stop_supervised!(AccessWatch)
      demote_quietly(owner)

      render_hook(admin, "pause_outbound", %{})
      assert_redirect(admin, "/", @close_wait)
      refute Techat.Instance.outbound_status().paused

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

      stop_supervised!(AccessWatch)
      demote_quietly(owner)

      render_hook(admin, "resume_outbound", %{})
      assert_redirect(admin, "/", @close_wait)
      assert Techat.Instance.outbound_status().paused
    end
  end
end
