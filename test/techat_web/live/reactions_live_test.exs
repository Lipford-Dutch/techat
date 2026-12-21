defmodule TechatWeb.ReactionsLiveTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.{Chat, Repo}
  alias Techat.Chat.Reaction
  alias Techat.Accounts.Scope

  setup %{conn: conn} do
    _owner = owner_fixture(%{"name" => "Olive Owner"})
    sam = member_fixture(%{"name" => "Sam Taylor"})
    rae = member_fixture(%{"name" => "Rae Lee"})
    {:ok, general} = Chat.get_room(Scope.for_member(sam), "general")

    %{
      sam: sam,
      rae: rae,
      general: general,
      sam_conn: sign_in_member(conn, sam),
      rae_conn: sign_in_member(Phoenix.ConnTest.build_conn(), rae)
    }
  end

  defp scope(member), do: Scope.for_member(member)

  test "every reaction palette key has a Heroicon class in the web layer" do
    icons = TechatWeb.ReactionComponents.icons()
    keys = Techat.Chat.Reactions.keys()

    assert MapSet.new(Map.keys(icons)) == MapSet.new(keys)

    for key <- keys do
      icon = TechatWeb.ReactionComponents.icon_name(key)
      assert String.starts_with?(icon, "hero-")
    end
  end

  test "the palette offers six labelled choices on each message",
       %{sam_conn: sam_conn, sam: sam, general: general} do
    message = message_fixture(sam, general, "Shipped")
    {:ok, view, _} = live(sam_conn, ~p"/rooms/general")

    assert has_element?(view, ~s(#react-#{message.id} summary[aria-label="Add a reaction"]))

    for label <- ~w(Done Agree Looking Thanks Celebrate Question) do
      assert has_element?(view, ~s(#react-#{message.id} button[aria-label="#{label}"]))
    end

    refute has_element?(view, "#reactions-#{message.id}")
  end

  test "choosing one adds a pill live for everyone; clicking the pill takes it off",
       %{sam_conn: sam_conn, rae_conn: rae_conn, sam: sam, general: general} do
    message = message_fixture(sam, general, "Shipped")
    {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general")
    {:ok, rae_view, _} = live(rae_conn, ~p"/rooms/general")

    rae_view |> element("#react-#{message.id}-check") |> render_click()

    pill = "#reaction-#{message.id}-check"
    assert has_element?(rae_view, ~s(#{pill}[aria-pressed="true"]), "1")
    assert has_element?(rae_view, ~s(#{pill}[title="Done: You"]))

    # Sam sees it without a reload, with Rae's name and not pressed.
    assert has_element?(sam_view, ~s(#{pill}[aria-pressed="false"][title="Done: Rae Lee"]))

    sam_view |> element(pill) |> render_click()
    assert has_element?(rae_view, ~s(#{pill}[title="Done: You and Sam Taylor"]), "2")

    rae_view |> element(pill) |> render_click()
    sam_view |> element(pill) |> render_click()
    refute has_element?(sam_view, "#reactions-#{message.id}")
    refute has_element?(rae_view, "#reactions-#{message.id}")
    assert Repo.aggregate(Reaction, :count) == 0
  end

  test "a hand-made event with an unknown key or another room's message changes nothing",
       %{sam_conn: sam_conn, sam: sam, rae: rae} do
    private = room_fixture(rae, kind: "private", name: "Rae only")
    secret = message_fixture(rae, private, "Secret")
    {:ok, general} = Chat.get_room(scope(sam), "general")
    message = message_fixture(sam, general)
    {:ok, view, _} = live(sam_conn, ~p"/rooms/general")

    render_hook(view, "react", %{"id" => message.id, "key" => "party_parrot"})
    render_hook(view, "react", %{"id" => secret.id, "key" => "check"})
    render_hook(view, "react", %{"id" => message.id})

    assert Repo.aggregate(Reaction, :count) == 0
    refute has_element?(view, "#reactions-#{message.id}")
  end

  test "a removed message shows no pills and no picker",
       %{sam_conn: sam_conn, rae: rae, sam: sam, general: general} do
    message = message_fixture(sam, general)
    {:ok, :added, _} = Chat.toggle_reaction(scope(rae), message.id, "heart")
    {:ok, view, _} = live(sam_conn, ~p"/rooms/general")
    assert has_element?(view, "#reaction-#{message.id}-heart")

    view
    |> element(~s(#message-#{message.id} button[aria-label="Remove this message"]))
    |> render_click()

    refute has_element?(view, "#reactions-#{message.id}")
    refute has_element?(view, "#react-#{message.id}")
  end

  test "someone who has not joined an open room sees pills but cannot react",
       %{rae_conn: rae_conn, sam: sam} do
    room = room_fixture(sam, name: "Ops")
    message = message_fixture(sam, room)
    {:ok, :added, _} = Chat.toggle_reaction(scope(sam), message.id, "eyes")

    {:ok, view, _} = live(rae_conn, ~p"/rooms/#{room.slug}")
    assert has_element?(view, ~s(span#reaction-#{message.id}-eyes[title="Looking: Sam Taylor"]))
    refute has_element?(view, "button#reaction-#{message.id}-eyes")
    refute has_element?(view, "#react-#{message.id}")

    render_hook(view, "react", %{"id" => message.id, "key" => "eyes"})
    assert Repo.aggregate(Reaction, :count) == 1
  end

  test "an edit in progress keeps its form when someone reacts",
       %{sam_conn: sam_conn, rae: rae, sam: sam, general: general} do
    message = message_fixture(sam, general, "Draft")
    {:ok, view, _} = live(sam_conn, ~p"/rooms/general")

    view
    |> element(~s(#message-#{message.id} button[aria-label="Edit this message"]))
    |> render_click()

    assert has_element?(view, "#edit-form-#{message.id}")

    {:ok, :added, _} = Chat.toggle_reaction(scope(rae), message.id, "check")
    assert has_element?(view, "#edit-form-#{message.id}")
  end

  test "reactions work in the thread panel and reach the room live",
       %{sam_conn: sam_conn, rae_conn: rae_conn, sam: sam, rae: rae, general: general} do
    parent = message_fixture(sam, general, "Shall we ship?")

    {:ok, reply} =
      Chat.create_message(scope(rae), general, %{"body" => "Yes", "parent_id" => parent.id})

    {:ok, sam_room, _} = live(sam_conn, ~p"/rooms/general")
    {:ok, rae_thread, _} = live(rae_conn, ~p"/rooms/general/threads/#{parent.id}")

    rae_thread |> element("#thread-react-#{reply.id}-thumbs_up") |> render_click()

    assert has_element?(
             rae_thread,
             ~s(#thread-reaction-#{reply.id}-thumbs_up[aria-pressed="true"])
           )

    rae_thread |> element("#thread-react-#{parent.id}-celebrate") |> render_click()
    assert has_element?(rae_thread, "#thread-reaction-#{parent.id}-celebrate", "1")

    assert has_element?(
             sam_room,
             ~s(#reaction-#{parent.id}-celebrate[title="Celebrate: Rae Lee"])
           )

    # A reply only in its thread is not in the room's list.
    refute has_element?(sam_room, "#reactions-#{reply.id}")
  end
end
