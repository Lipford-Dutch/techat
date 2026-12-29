defmodule TechatWeb.FirstHourTest do
  @moduledoc """
  The first hour (#92): the getting-started strip in general, the "Connect
  <name>" panel, empty states that link to their action, named invites,
  one click to a one-to-one direct message, and signed-out refusals shown
  at the form.
  """
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.{Chat, Repo}
  alias Techat.Accounts.{Admin, GettingStarted, Invites, Member, MemberToken, Scope}
  alias Techat.Push.Subscription

  defp scope(member), do: Scope.for_member(member)

  defp session_token(conn), do: Plug.Conn.get_session(conn, :member_token)

  # A push device turned on by the session behind `conn`.
  defp device!(member, conn) do
    token = session_token(conn)
    %MemberToken{id: id} = Repo.get_by!(MemberToken, token: token, context: "session")

    Repo.insert!(%Subscription{
      member_id: member.id,
      endpoint: "https://push.example.com/#{System.unique_integer([:positive])}",
      p256dh: "p",
      auth: "a",
      name: "Firefox on Linux",
      session_token_id: id
    })

    GettingStarted.changed(member.id)
  end

  # The sentence comes right before the submit button, read out at once.
  defp above_button?(html, id),
    do: html =~ ~r/<p[^>]*id="#{id}"[^>]*role="alert"[^>]*>.*?<\/p>\s*<button/s

  defp count(view), do: view |> element("#getting-started-count") |> render()

  defp done?(view, key),
    do: has_element?(view, ~s(#getting-started-#{key}[data-done="true"]))

  describe "the getting-started strip" do
    test "an owner sees four steps, each ticked live as it becomes true", %{conn: conn} do
      owner = owner_fixture(%{"name" => "Olive"})
      conn = sign_in_member(conn, owner)
      {:ok, view, html} = live(conn, ~p"/rooms/general")

      # In the first paint, collapsed to one line.
      assert html =~ ~s(id="getting-started")
      assert count(view) =~ "0 of 4 done"
      assert has_element?(view, "#getting-started-steps.hidden")
      assert has_element?(view, ~s(#getting-started-toggle[aria-expanded="false"]), "Show")

      view |> element("#getting-started-toggle") |> render_click()
      refute has_element?(view, "#getting-started-steps.hidden")
      assert has_element?(view, ~s(#getting-started-invite a[href="/members"]), "Invite someone")

      assert has_element?(
               view,
               ~s(#getting-started-agent a[href="/agents?add=1"]),
               "Add an agent"
             )

      assert has_element?(
               view,
               ~s(#getting-started-notifications a[href="/settings/notifications#this-device"]),
               "Turn on notifications on this device"
             )

      assert has_element?(
               view,
               ~s(#getting-started-install a[href="/settings/notifications#install"]),
               "Install the app"
             )

      {:ok, _invite, _} = Invites.create_invite(scope(owner))
      assert count(view) =~ "1 of 4 done"
      assert done?(view, "invite")

      agent_fixture(owner, %{name: "Claude"})
      assert count(view) =~ "2 of 4 done"
      assert done?(view, "agent")

      device!(owner, conn)
      assert count(view) =~ "3 of 4 done"
      assert done?(view, "notifications")

      # Only the browser knows it runs installed. All done, the strip stays
      # on this page (nothing moves) and is gone for good after.
      render_hook(view, "getting_started_installed", %{})
      assert count(view) =~ "4 of 4 done"
      assert Repo.get!(Member, owner.id).getting_started_done_at

      {:ok, view, _} = live(conn, ~p"/rooms/general")
      refute has_element?(view, "#getting-started")
    end

    test "in the desktop app an owner sees two steps and can finish; a member one", %{conn: conn} do
      owner = owner_fixture()
      conn = sign_in_member(conn, owner)
      {:ok, view, _} = live(conn, ~p"/rooms/general")
      assert has_element?(view, ~s(#getting-started [phx-hook="DesktopApp"]))
      assert count(view) =~ "0 of 4 done"

      # The page says, once, that it runs in the desktop app.
      render_hook(view, "desktop_app", %{})
      assert count(view) =~ "0 of 2 done"
      assert has_element?(view, "#getting-started-invite")
      assert has_element?(view, "#getting-started-agent")
      refute has_element?(view, "#getting-started-notifications")
      refute has_element?(view, "#getting-started-install")

      {:ok, _invite, _} = Invites.create_invite(scope(owner))
      assert count(view) =~ "1 of 2 done"
      agent_fixture(owner, %{name: "Claude"})
      assert count(view) =~ "2 of 2 done"
      assert Repo.get!(Member, owner.id).getting_started_done_at

      member = member_fixture()

      {:ok, view, _} =
        live(sign_in_member(Phoenix.ConnTest.build_conn(), member), ~p"/rooms/general")

      render_hook(view, "desktop_app", %{})
      assert count(view) =~ "0 of 1 done"
      assert has_element?(view, "#getting-started-agent")
    end

    test "steps/3 takes in what the page said of itself" do
      owner = owner_fixture()

      keys = fn page ->
        owner |> scope() |> GettingStarted.steps(nil, page) |> Enum.map(& &1.key)
      end

      assert keys.(%{}) == [:invite, :agent, :notifications, :install]
      assert keys.(%{desktop_app?: true}) == [:invite, :agent]
      assert keys.(%{desktop_app?: true, installed?: true}) == [:invite, :agent]

      [_, _, _, install] = GettingStarted.steps(scope(owner), nil, %{installed?: true})
      assert install.done?
    end

    test "another active person counts as invited, and a revoked invite unticks", %{conn: conn} do
      owner = owner_fixture()
      conn = sign_in_member(conn, owner)
      {:ok, invite, _} = Invites.create_invite(scope(owner))
      {:ok, view, _} = live(conn, ~p"/rooms/general")
      assert done?(view, "invite")

      :ok = Invites.revoke_invite(scope(owner), invite.id)
      refute done?(view, "invite")

      member_fixture()
      {:ok, view, _} = live(conn, ~p"/rooms/general")
      assert done?(view, "invite")
    end

    test "a device of another session does not tick this one", %{conn: conn} do
      member = member_fixture()
      other = sign_in_member(Phoenix.ConnTest.build_conn(), member)
      device!(member, other)

      {:ok, view, _} = live(sign_in_member(conn, member), ~p"/rooms/general")
      refute done?(view, "notifications")
    end

    test "a member sees the last three steps", %{conn: conn} do
      owner_fixture()
      member = member_fixture()
      {:ok, view, _} = live(sign_in_member(conn, member), ~p"/rooms/general")

      assert count(view) =~ "0 of 3 done"
      refute has_element?(view, "#getting-started-invite")
      assert has_element?(view, "#getting-started-agent")
      assert has_element?(view, "#getting-started-notifications")
      assert has_element?(view, "#getting-started-install")
    end

    test "dismissed, it is gone for good", %{conn: conn} do
      owner = owner_fixture()
      conn = sign_in_member(conn, owner)
      {:ok, view, _} = live(conn, ~p"/rooms/general")

      assert has_element?(view, "#getting-started-dismiss[data-confirm]")
      view |> element("#getting-started-dismiss") |> render_click()
      refute has_element?(view, "#getting-started")
      assert Repo.get!(Member, owner.id).getting_started_done_at

      {:ok, _view, html} = live(conn, ~p"/rooms/general")
      refute html =~ "getting-started"
    end

    test "a guest's page does not have it, nor does any other room", %{conn: conn} do
      owner = owner_fixture()
      {:ok, general} = Chat.get_room(scope(owner), "general")
      room = room_fixture(owner, %{name: "Builds"})
      guest = guest_fixture([general])

      {:ok, _view, html} = live(sign_in_member(conn, guest), ~p"/rooms/general")
      refute html =~ "getting-started"
      refute html =~ "Getting started"

      {:ok, _view, html} =
        live(sign_in_member(Phoenix.ConnTest.build_conn(), owner), ~p"/rooms/#{room.slug}")

      refute html =~ "getting-started"

      # Hand-sent strip events on a page without it change nothing.
      {:ok, view, _} =
        live(sign_in_member(Phoenix.ConnTest.build_conn(), guest), ~p"/rooms/general")

      for event <-
            ~w(getting_started_toggle getting_started_dismiss getting_started_installed desktop_app) do
        render_hook(view, event, %{})
      end

      refute has_element?(view, "#getting-started")
      assert {:error, :not_found} = GettingStarted.finish(scope(guest))
      refute Repo.get!(Member, guest.id).getting_started_done_at
    end
  end

  describe "the connect panel" do
    setup %{conn: conn} do
      owner = owner_fixture()
      sam = member_fixture(%{"name" => "Sam"})
      builds = room_fixture(sam, %{name: "Builds"})
      %{owner: owner, sam: sam, builds: builds, conn: sign_in_member(conn, sam)}
    end

    test "after adding an agent: its rooms, then each client's command with the token",
         %{conn: conn, builds: builds} do
      {:ok, view, _} = live(conn, ~p"/agents")
      view |> form("#add-agent-form", agent: %{name: "Claude"}) |> render_submit()

      token =
        view |> element("#new-token-value") |> render() |> then(&Regex.run(~r/tca_[\w-]+/, &1))

      [token] = token
      agent = Repo.get_by!(Member, name: "Claude", kind: "agent")
      mcp = TechatWeb.Endpoint.url() <> "/mcp"

      assert has_element?(view, "#connect-panel h2", "Connect Claude")

      for {tab, expected} <- [
            {"claude", "claude mcp add --transport http techat #{mcp}"},
            {"codex", "codex mcp add techat --url #{mcp}"},
            {"curl", ~s(curl -sS -X POST &quot;#{mcp}&quot;)}
          ] do
        view |> element("#connect-tab-#{tab}") |> render_click()
        assert has_element?(view, ~s(#connect-tab-#{tab}[aria-pressed="true"]))
        snippet = view |> element("#connect-snippet-#{tab}") |> render()
        assert snippet =~ expected
        assert snippet =~ token
        refute snippet =~ "YOUR_TOKEN"
        assert has_element?(view, "#connect-copy")
      end

      # Ticking a room adds the agent at once; unticking asks first.
      refute has_element?(view, "#connect-room-#{builds.id} input[checked]")
      view |> element("#connect-room-#{builds.id} input") |> render_click()
      assert has_element?(view, "#connect-room-#{builds.id} input[checked][data-confirm]")
      assert {:ok, _} = Chat.get_room(scope(agent), builds.slug)

      view |> element("#connect-room-#{builds.id} input") |> render_click()
      refute has_element?(view, "#connect-room-#{builds.id} input[checked]")
      assert {:error, :not_found} = Chat.get_room(scope(agent), builds.slug)
    end

    test "on the agent's page the command says YOUR_TOKEN until a new token is on screen",
         %{conn: conn, sam: sam, builds: builds} do
      {agent, token} = agent_fixture(sam, %{name: "Codex", rooms: [builds]})
      {:ok, view, _} = live(conn, ~p"/agents/#{agent.id}")

      assert has_element?(view, "#connect-panel h2", "Connect Codex")
      assert has_element?(view, "#connect-room-#{builds.id} input[checked]")
      snippet = view |> element("#connect-snippet-claude") |> render()
      assert snippet =~ "YOUR_TOKEN"
      refute snippet =~ token

      assert has_element?(
               view,
               ~s(#connect-token-note a[href="/agents/#{agent.id}#agent-tokens"]),
               "Tokens and access"
             )

      view |> form("#add-token", %{"name" => "laptop"}) |> render_submit()
      [new] = Regex.run(~r/tca_[\w-]+/, view |> element("#new-token-value") |> render())
      assert view |> element("#connect-snippet-claude") |> render() =~ new
    end

    test "is not on someone else's agent, nor a revoked one", %{owner: owner, sam: sam} do
      {agent, _} = agent_fixture(sam, %{name: "Claude"})
      owner_conn = sign_in_member(Phoenix.ConnTest.build_conn(), owner)
      {:ok, view, _} = live(owner_conn, ~p"/agents/#{agent.id}")
      refute has_element?(view, "#connect-panel")

      {:ok, _} = Techat.Accounts.Agents.revoke_agent(scope(sam), agent.id)
      sam_conn = sign_in_member(Phoenix.ConnTest.build_conn(), sam)
      {:ok, view, _} = live(sam_conn, ~p"/agents/#{agent.id}")
      refute has_element?(view, "#connect-panel")
    end

    test "hand-sent panel events cannot grant a private room or select an unknown tab",
         %{conn: conn, owner: owner, builds: builds} do
      theirs = room_fixture(owner, %{name: "Owners only", kind: "private"})
      {:ok, view, _} = live(conn, ~p"/agents")
      view |> form("#add-agent-form", agent: %{name: "Claude"}) |> render_submit()
      agent = Repo.get_by!(Member, name: "Claude", kind: "agent")
      view |> element("#connect-room-#{builds.id} input") |> render_click()
      view |> element("#connect-tab-codex") |> render_click()

      render_hook(view, "add_room", %{"room_id" => to_string(theirs.id)})
      assert {:error, :not_found} = Chat.get_room(scope(agent), theirs.slug)
      render_hook(view, "remove_room", %{"room_id" => to_string(theirs.id)})
      # The agent's own page says so when this fails; the panel here does not.
      refute render(view) =~ "Could not remove Claude"
      assert {:ok, _} = Chat.get_room(scope(agent), builds.slug)
      assert has_element?(view, "#connect-room-#{builds.id} input[checked]")
      refute has_element?(view, "#connect-room-#{theirs.id}")

      for params <- [%{"tab" => "invalid"}, %{}] do
        render_hook(view, "panel_tab", params)
        assert has_element?(view, ~s(#connect-tab-codex[aria-pressed="true"]))
      end
    end

    test "/llms.txt says where each kind of token is made", %{conn: conn} do
      body = conn |> get(~p"/llms.txt") |> response(200)
      assert body =~ "/agents"
      assert body =~ "/settings/tokens"
    end
  end

  describe "empty states" do
    test "Questions and Work link to adding an agent; Threads and Mentions to rooms",
         %{conn: conn} do
      owner_fixture()
      sam = member_fixture()
      conn = sign_in_member(conn, sam)

      {:ok, view, _} = live(conn, ~p"/questions")
      assert has_element?(view, ~s(#no-questions a[href="/agents?add=1"]), "Add an agent")
      {:ok, view, _} = live(conn, ~p"/work")
      assert has_element?(view, ~s(#no-work a[href="/agents?add=1"]), "Add an agent")
      {:ok, view, _} = live(conn, ~p"/threads")
      assert has_element?(view, ~s(#threads-empty a[href="/rooms"]), "Browse rooms")
      {:ok, view, _} = live(conn, ~p"/mentions")
      assert has_element?(view, ~s(#no-mentions a[href="/rooms"]), "Browse rooms")

      # With an agent of your own, Questions and Work say only what shows there.
      agent_fixture(sam)
      {:ok, view, _} = live(conn, ~p"/questions")
      refute has_element?(view, "#no-questions a")
    end

    test "a guest sees no link they cannot follow", %{conn: conn} do
      owner = owner_fixture()
      {:ok, general} = Chat.get_room(scope(owner), "general")
      guest = guest_fixture([general])
      conn = sign_in_member(conn, guest)

      for path <- ["/questions", "/threads", "/mentions"] do
        {:ok, _view, html} = live(conn, path)
        refute html =~ ~s(href="/agents?add=1"), path
        refute html =~ "Browse rooms</a>", path
      end
    end

    test "New direct message with nobody else links an owner to inviting someone",
         %{conn: conn} do
      owner = owner_fixture()
      {:ok, view, _} = live(sign_in_member(conn, owner), ~p"/direct/new")
      assert has_element?(view, ~s(#no-choices a[href="/members"]), "Invite someone")
    end
  end

  describe "named invites" do
    setup %{conn: conn} do
      owner = owner_fixture(%{"name" => "Keith"})
      %{owner: owner, conn: sign_in_member(conn, owner)}
    end

    test "Who is it for shows in Pending invites, the link and on the invite page",
         %{conn: conn, owner: owner} do
      {:ok, view, _} = live(conn, ~p"/members")
      assert has_element?(view, ~s(#invite-for[maxlength="80"]))

      view
      |> form("#invite-form", %{"role" => "member", "for_name" => "  Sam  "})
      |> render_submit()

      assert has_element?(view, "#new-link", "Invite link for Sam")
      [invite] = Repo.all(Techat.Accounts.Invite)
      assert invite.for_name == "Sam"
      assert has_element?(view, "#invite-#{invite.id}", "For Sam ·")
      assert has_element?(view, "#invite-#{invite.id}", "Member ·")
      assert has_element?(view, "#invite-#{invite.id}", "works until")
      assert has_element?(view, ~s(#invite-for[value=""]))

      [url] = Regex.run(~r{/invite\?token=[\w-]+}, view |> element("#new-link") |> render())
      {:ok, page, html} = live(Phoenix.ConnTest.build_conn(), url)
      assert has_element?(page, "#invite-greeting", "Keith invited you, Sam.")
      assert html =~ ~s(value="Sam")
      _ = owner
    end

    test "without a name it is as before; a name that cannot be one is refused at the field",
         %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/members")
      view |> form("#invite-form", %{"role" => "member", "for_name" => ""}) |> render_submit()
      [invite] = Repo.all(Techat.Accounts.Invite)
      assert is_nil(invite.for_name)
      refute has_element?(view, "#invite-#{invite.id}", "For ")

      view
      |> form("#invite-form", %{"role" => "member", "for_name" => String.duplicate("a", 81)})
      |> render_submit()

      assert has_element?(view, "#invite-for-error", "Use 80 characters or fewer.")
      assert Repo.aggregate(Techat.Accounts.Invite, :count) == 1

      [_, token] =
        Regex.run(~r{/invite\?token=([\w-]+)}, view |> element("#new-link") |> render())

      {:ok, page, _} = live(Phoenix.ConnTest.build_conn(), ~p"/invite?token=#{token}")
      assert has_element?(page, "#invite-greeting", "Keith invited you.")
    end
  end

  describe "one click opens a direct message" do
    setup %{conn: conn} do
      owner = owner_fixture(%{"name" => "Olive"})
      sam = member_fixture(%{"name" => "Sam"})
      rae = member_fixture(%{"name" => "Rae"})
      %{owner: owner, sam: sam, rae: rae, conn: sign_in_member(conn, sam)}
    end

    test "Message opens the one-to-one conversation, the same one each time",
         %{conn: conn, rae: rae} do
      {:ok, view, _} = live(conn, ~p"/direct/new")
      refute has_element?(view, "#new-direct-form")

      assert {:error, {:live_redirect, %{to: "/rooms/" <> slug}}} =
               view |> element("#person-#{rae.id} button", "Message") |> render_click()

      room = Repo.get_by!(Techat.Chat.Room, slug: slug)
      assert room.kind == "direct"

      {:ok, view, _} = live(conn, ~p"/direct/new")

      assert {:error, {:live_redirect, %{to: "/rooms/" <> ^slug}}} =
               view |> element("#person-#{rae.id} button") |> render_click()
    end

    test "Start a group shows the checkboxes and opens a group message",
         %{conn: conn, rae: rae, owner: owner} do
      {:ok, view, _} = live(conn, ~p"/direct/new")
      view |> element("#start-group") |> render_click()
      assert has_element?(view, "#new-direct-form button", "Open group message")

      assert {:error, {:live_redirect, %{to: "/rooms/" <> _}}} =
               view
               |> form("#new-direct-form", %{
                 "member_ids" => [to_string(rae.id), to_string(owner.id)]
               })
               |> render_submit()

      # Hand-sent events of the wrong shape change nothing.
      {:ok, view, _} = live(conn, ~p"/direct/new")

      for params <- [%{}, %{"id" => ["1"]}, %{"id" => "nope"}] do
        render_hook(view, "message", params)
      end

      assert render(view) =~ "New direct message"
    end
  end

  describe "a refusal shows at the form" do
    setup do
      owner = owner_fixture()
      %{owner: owner, member: member_fixture(%{"email" => "sam@example.com"})}
    end

    test "sign in: a wrong password, with the email kept and no toast", %{conn: conn} do
      conn =
        post(conn, ~p"/sign-in", %{
          "member" => %{"email" => "sam@example.com", "password" => "not it"}
        })

      {:ok, view, html} = live(recycle(conn), ~p"/sign-in")
      assert above_button?(html, "sign-in-refusal")
      assert has_element?(view, "#sign-in-refusal", "That email and password do not match.")
      refute has_element?(view, "#flash-group #flash-error")
      assert html =~ ~s(value="sam@example.com")
    end

    test "the invite page", %{conn: conn, owner: owner} do
      {_invite, token} = invite_fixture(owner)
      {:ok, view, _} = live(conn, ~p"/invite?token=#{token}")

      html =
        view
        |> form("#invite-form",
          member: %{"name" => "New", "email" => "sam@example.com", "password" => "short"}
        )
        |> render_submit()

      assert above_button?(html, "invite-refusal")
    end

    test "the reset page", %{conn: conn, owner: owner, member: member} do
      {:ok, token} = Admin.create_reset_token(scope(owner), member.id)
      {:ok, view, _} = live(conn, ~p"/reset-password?token=#{token}")

      html =
        view
        |> form("#reset-form", member: %{"email" => member.email, "password" => "short"})
        |> render_submit()

      assert above_button?(html, "reset-refusal")
    end
  end

  test "setup from another machine: a wrong code shows above the button", %{conn: conn} do
    Techat.Accounts.SetupCode.new!()
    conn = %{conn | remote_ip: {203, 0, 113, 9}}
    {:ok, view, _} = live(conn, ~p"/setup")
    attrs = valid_member_attributes(%{"name" => "Far", "email" => "far@example.com"})

    html =
      view
      |> form("#setup-form", member: attrs, setup: %{"code" => "not the code"})
      |> render_submit()

    assert above_button?(html, "setup-refusal")
    assert has_element?(view, "#setup-refusal", "That setup code is not right.")
  end
end
