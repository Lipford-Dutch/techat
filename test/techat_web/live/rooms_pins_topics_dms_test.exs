defmodule TechatWeb.RoomsPinsTopicsDmsTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.Accounts.{Agents, Scope}
  alias Techat.Chat

  setup do
    owner = owner_fixture(%{"name" => "Ada Owner"})
    sam = member_fixture(%{"name" => "Sam Taylor"})
    rae = member_fixture(%{"name" => "Rae Lee"})
    general = Techat.Repo.get_by!(Chat.Room, slug: "general")
    {:ok, _} = Chat.join_room(Scope.for_member(sam), general.id)
    {:ok, _} = Chat.join_room(Scope.for_member(rae), general.id)

    %{
      owner: owner,
      sam: sam,
      rae: rae,
      general: general,
      owner_conn: sign_in_member(build_conn(), owner),
      sam_conn: sign_in_member(build_conn(), sam),
      rae_conn: sign_in_member(build_conn(), rae)
    }
  end

  test "pinned label shows in room and thread panel, Pinned list uses plain text, and parent can be pinned from thread panel",
       %{sam_conn: sam_conn, sam: sam, general: general} do
    msg = message_fixture(sam, general, "**Bold headline** with [a link](https://example.test)")
    {:ok, view, _} = live(sam_conn, ~p"/rooms/general/threads/#{msg.id}")

    refute has_element?(view, "#message-#{msg.id} .pinned-label")
    refute has_element?(view, "#thread-parent-#{msg.id} .pinned-label")

    # Pin from the thread panel's toolbar.
    view |> element("#thread-pin-#{msg.id}") |> render_click()

    assert has_element?(view, "#message-#{msg.id} .pinned-label", "Pinned")
    assert has_element?(view, "#thread-parent-#{msg.id} .pinned-label", "Pinned")
    assert has_element?(view, ~s(#thread-pin-#{msg.id}[aria-label="Unpin"]))

    # Pinned popover lists plain first line (no raw Markdown), author, and date.
    pin_link_html =
      view |> element("#room-pins a[href='/rooms/general?at=#{msg.id}']") |> render()

    pin_text = pin_link_html |> LazyHTML.from_fragment() |> LazyHTML.text()
    assert pin_text =~ "Bold headline with a link"
    refute pin_text =~ "**"
    refute pin_text =~ "["
    assert pin_text =~ "Sam Taylor"

    # Unpin from the thread panel's toolbar.
    view |> element("#thread-pin-#{msg.id}") |> render_click()
    refute has_element?(view, "#message-#{msg.id} .pinned-label")
    refute has_element?(view, "#thread-parent-#{msg.id} .pinned-label")
    refute has_element?(view, "#room-pins")
  end

  test "topic can be edited in Room settings with accurate flashes, and shows in header and Browse rooms",
       %{owner_conn: owner_conn, sam_conn: sam_conn, general: general} do
    {:ok, view, _} = live(owner_conn, ~p"/rooms/general")
    refute has_element?(view, "#room-topic")

    # Saving only the topic flashes "Topic saved." (not "Room renamed.").
    html =
      view
      |> form("#rename-form", room: %{name: "general", topic: "Release coordination"})
      |> render_submit()

    assert html =~ "Topic saved."
    refute html =~ "Room renamed."

    assert has_element?(
             view,
             ~s(#room-topic[title="Release coordination"]),
             "Release coordination"
           )

    {:ok, browse, _} = live(sam_conn, ~p"/rooms")
    assert has_element?(browse, "#open-room-#{general.id}", "Release coordination")

    # Clearing the topic flashes "Topic removed.".
    html =
      view
      |> form("#rename-form", room: %{name: "general", topic: ""})
      |> render_submit()

    assert html =~ "Topic removed."
    refute has_element?(view, "#room-topic")

    # Changing both name and topic flashes one combined sentence.
    html =
      view
      |> form("#rename-form", room: %{name: "General Chat", topic: "Daily standups"})
      |> render_submit()

    assert html =~ "Room name and topic saved."
  end

  test "Members popover ends with Add people, open-room copy link, Add one of your agents, and inline errors",
       %{sam_conn: sam_conn, sam: sam, rae: rae, general: general} do
    sam_scope = Scope.for_member(sam)
    {:ok, agent, _token} = Agents.add_agent(sam_scope, %{"name" => "Claude"})

    # Open room: open-room note + Copy link + Add one of your agents.
    {:ok, open_view, _} = live(sam_conn, ~p"/rooms/general")

    assert has_element?(
             open_view,
             "#room-members #open-room-join-note",
             "Anyone can join from Browse rooms."
           )

    assert has_element?(
             open_view,
             ~s(#room-members #copy-room-link[data-copy-link="/rooms/general"]),
             "Copy link"
           )

    assert has_element?(open_view, "#room-members #add-agent-form", "Add one of your agents")

    # Add agent from the Members popover.
    open_view |> element("#add-agent-form") |> render_submit(%{"agent_id" => agent.id})
    assert has_element?(open_view, "#room-member-#{agent.id}", "Claude")
    refute has_element?(open_view, "#add-agent-form")

    # Hand-sent invalid agent_id shows error sentence in popover.
    render_hook(open_view, "add_agent", %{"agent_id" => "999999"})
    assert has_element?(open_view, "#members-popover-error", "cannot be added")

    # Private room: Add people (in Members popover, not Room settings) + Add one of your agents.
    priv = room_fixture(sam, name: "Secret", kind: "private")
    {:ok, priv_view, _} = live(sam_conn, ~p"/rooms/#{priv.slug}")
    assert has_element?(priv_view, "#room-members #add-member-form", "Add people")
    refute has_element?(priv_view, "#room-settings #add-member-form")
    refute has_element?(priv_view, "#room-members #open-room-join-note")
    assert has_element?(priv_view, "#room-members #add-agent-form", "Add one of your agents")

    # Hand-sent invalid member_id shows error sentence in popover.
    render_hook(priv_view, "add_member", %{"member_id" => "999999"})
    assert has_element?(priv_view, "#members-popover-error", "Choose someone from the list.")

    # Valid add_member adds Rae and clears the error.
    priv_view |> element("#add-member-form") |> render_submit(%{"member_id" => rae.id})
    assert has_element?(priv_view, "#room-member-#{rae.id}", "Rae Lee")
    refute has_element?(priv_view, "#members-popover-error")
    _ = general
  end

  test "confirmations and visible errors in Browse rooms and Agents page",
       %{owner_conn: owner_conn, sam_conn: sam_conn, sam: sam, general: general} do
    sam_scope = Scope.for_member(sam)
    ops = room_fixture(sam, name: "ops")
    {:ok, agent, _token} = Agents.add_agent(sam_scope, %{"name" => "Claude"})
    {:ok, _} = Agents.add_to_room(sam_scope, agent.id, ops.id)

    # Browse rooms: Leave asks first and shows an error on refusal.
    {:ok, browse, _} = live(sam_conn, ~p"/rooms")

    assert has_element?(
             browse,
             ~s(#open-room-#{general.id} button[phx-click="leave"][data-confirm="Leave this room?"])
           )

    render_click(browse, "leave", %{"id" => "999999"})
    assert render(browse) =~ "Could not leave that room."

    # Install owner viewing another member's agent sees Remove with confirmation,
    # and refusals from remove_room and revoke show an error.
    {:ok, agent_view, _} = live(owner_conn, ~p"/agents/#{agent.id}")

    assert has_element?(
             agent_view,
             ~s(#agent-room-#{ops.id} button[phx-click="remove_room"][data-confirm="Claude leaves #ops, and its waiting questions there are withdrawn."])
           )

    render_click(agent_view, "remove_room", %{"room-id" => "999999"})
    assert render(agent_view) =~ "Could not remove Claude from that room."

    render_click(agent_view, "revoke", %{"id" => "999999"})
    assert render(agent_view) =~ "Could not revoke that agent."
  end

  test "closing a direct message hides it from the sidebar and a new message or New direct message brings it back",
       %{sam_conn: sam_conn, sam: sam, rae: rae} do
    {:ok, dm} = Chat.start_direct(Scope.for_member(sam), [rae.id])
    {:ok, view, _} = live(sam_conn, ~p"/rooms/general")

    assert has_element?(view, "#direct-link-#{dm.id}")
    assert has_element?(view, ~s(#close-direct-#{dm.id}[aria-label="Close this conversation"]))

    view |> element("#close-direct-#{dm.id}") |> render_click()
    refute has_element?(view, "#direct-link-#{dm.id}")

    # Rae posts a new message -> DM comes back live.
    message_fixture(rae, dm, "hello again")
    assert has_element?(view, "#direct-link-#{dm.id}")

    # Close again and reopen via New direct message's Message button.
    view |> element("#close-direct-#{dm.id}") |> render_click()
    refute has_element?(view, "#direct-link-#{dm.id}")

    {:ok, new_dm, _} = live(sam_conn, ~p"/direct/new")
    new_dm |> element(~s(button[phx-click="message"][phx-value-id="#{rae.id}"])) |> render_click()
    assert Enum.any?(Chat.list_my_direct(Scope.for_member(sam)), &(&1.id == dm.id))

    # Close again and reopen via opening the DM's own address.
    view |> element("#close-direct-#{dm.id}") |> render_click()
    refute has_element?(view, "#direct-link-#{dm.id}")

    {:ok, dm_view, _} = live(sam_conn, ~p"/rooms/#{dm.slug}")
    assert has_element?(dm_view, "#direct-link-#{dm.id}")
  end

  test "a guest sees no add controls, open-room Browse note or thread pin button, and archived open rooms hide the note",
       %{sam: sam, sam_conn: sam_conn, rae: rae, general: general} do
    sam_scope = Scope.for_member(sam)
    {:ok, agent, _token} = Agents.add_agent(sam_scope, %{"name" => "Claude"})
    guest = guest_fixture([general], %{"name" => "Gus Guest"})
    guest_scope = Scope.for_member(guest)
    guest_conn = sign_in_member(build_conn(), guest)
    msg = message_fixture(sam, general, "Hello guest")

    {:ok, view, _} = live(guest_conn, ~p"/rooms/general/threads/#{msg.id}")
    refute has_element?(view, "#room-members #add-member-form")
    refute has_element?(view, "#room-members #add-agent-form")
    refute has_element?(view, "#room-members #open-room-join-note")
    refute has_element?(view, "#room-members #copy-room-link")
    refute has_element?(view, "#thread-pin-#{msg.id}")

    # Hand-sent events from a guest never add anyone and never crash.
    render_hook(view, "add_member", %{"member_id" => to_string(rae.id)})
    assert has_element?(view, "#members-popover-error")

    render_hook(view, "add_agent", %{"agent_id" => to_string(agent.id)})
    assert has_element?(view, "#members-popover-error")

    # Context functions refuse guests directly.
    priv = room_fixture(sam, name: "Priv", kind: "private")
    {:ok, _} = Chat.add_member(sam_scope, priv.id, guest.id)
    assert {:error, :not_found} = Chat.add_member(guest_scope, priv.id, rae.id)
    assert {:error, :not_found} = Agents.add_to_room(guest_scope, agent.id, general.id)

    # Archived open room hides the Browse rooms note and Copy link even for full members.
    archived = room_fixture(sam, name: "Old Open")
    {:ok, _} = Chat.archive_room(sam_scope, archived.id)
    {:ok, arch_view, _} = live(sam_conn, ~p"/rooms/#{archived.slug}")
    refute has_element?(arch_view, "#room-members #open-room-join-note")
    refute has_element?(arch_view, "#room-members #copy-room-link")
  end

  test "every browser route renders with expected status and a single #sidebar-open when 200",
       %{owner: owner, sam: sam, general: general} do
    {:ok, agent, _token} = Agents.add_agent(Scope.for_member(owner), %{"name" => "RouteBot"})
    msg = message_fixture(sam, general, "Route check message")
    guest = guest_fixture([general], %{"name" => "Route Guest"})

    # Signed-out pages: public ones render 200, signed-in ones redirect 302.
    for path <- [~p"/sign-in", ~p"/invite", ~p"/reset-password"] do
      conn = get(build_conn(), path)
      assert conn.status == 200, "signed_out GET #{path} returned #{conn.status}"
    end

    for path <- [~p"/", ~p"/profile", ~p"/rooms/general", ~p"/work", ~p"/members", ~p"/admin"] do
      conn = get(build_conn(), path)
      assert conn.status == 302, "signed_out GET #{path} returned #{conn.status}"
    end

    # Signed-in pages: fresh signed-in conn per request so the session is real.
    expectations = [
      {~p"/profile", %{owner: 200, member: 200, guest: 200}},
      {~p"/agents", %{owner: 200, member: 200, guest: 404}},
      {~p"/agents/#{agent.id}", %{owner: 200, member: 404, guest: 404}},
      {~p"/questions", %{owner: 200, member: 200, guest: 200}},
      {~p"/work", %{owner: 200, member: 200, guest: 404}},
      {~p"/mentions", %{owner: 200, member: 200, guest: 200}},
      {~p"/direct/new", %{owner: 200, member: 200, guest: 200}},
      {~p"/rooms", %{owner: 200, member: 200, guest: 404}},
      {~p"/rooms/new", %{owner: 200, member: 200, guest: 404}},
      {~p"/rooms/general", %{owner: 200, member: 200, guest: 200}},
      {~p"/rooms/general/threads/#{msg.id}", %{owner: 200, member: 200, guest: 200}},
      {~p"/threads", %{owner: 200, member: 200, guest: 200}},
      {~p"/search", %{owner: 200, member: 200, guest: 200}},
      {~p"/settings/notifications", %{owner: 200, member: 200, guest: 200}},
      {~p"/settings/tokens", %{owner: 200, member: 200, guest: 404}},
      {~p"/members", %{owner: 200, member: 404, guest: 404}},
      {~p"/admin", %{owner: 200, member: 404, guest: 404}}
    ]

    for {role, actor} <- [{:owner, owner}, {:member, sam}, {:guest, guest}],
        {path, expected_by_role} <- expectations do
      expected = Map.fetch!(expected_by_role, role)

      if expected == 404 do
        assert_error_sent 404, fn ->
          build_conn() |> sign_in_member(actor) |> get(path)
        end
      else
        conn = build_conn() |> sign_in_member(actor) |> get(path)

        assert conn.status == expected,
               "#{role} GET #{path} returned #{conn.status}, expected #{expected}"

        if conn.status == 200 do
          doc = LazyHTML.from_document(conn.resp_body)
          buttons = doc |> LazyHTML.query("#sidebar-open") |> Enum.count()
          assert buttons == 1, "#{role} GET #{path} had #{buttons} #sidebar-open buttons"
        end
      end
    end
  end

  test "room and Work pages each render a single phone menu button", %{sam_conn: sam_conn} do
    for path <- [~p"/rooms/general", ~p"/work", ~p"/rooms"] do
      {:ok, view, _} = live(sam_conn, path)
      assert has_element?(view, ~s(button#sidebar-open[aria-controls="sidebar"]))
    end
  end
end
