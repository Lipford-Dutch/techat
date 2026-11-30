defmodule TechatWeb.ReviewRound1UITest do
  @moduledoc "Review round 1, on screen: huge ids in events, the badge's mark, names with a middle dot, marks in a typed body, a removed or withdrawn question."
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest
  import Ecto.Query, only: [from: 2]

  alias Techat.{Accounts, Chat, Questions}
  alias Techat.Accounts.{Agents, Scope}

  defp scope(member), do: Scope.for_member(member)

  setup %{conn: conn} do
    _owner = owner_fixture(%{"name" => "Olive"})
    sam = member_fixture(%{"name" => "Sam"})
    lee = member_fixture(%{"name" => "Lee"})
    {:ok, general} = Chat.get_room(scope(sam), "general")
    {agent, _} = agent_fixture(sam, %{name: "Claude", rooms: [general]})

    %{
      sam: sam,
      lee: lee,
      agent: agent,
      general: general,
      sam_conn: sign_in_member(conn, sam),
      lee_conn: sign_in_member(Phoenix.ConnTest.build_conn(), lee)
    }
  end

  test "hand-sent events with ids past 2^63 leave the agents page alive", %{
    sam_conn: conn,
    agent: agent
  } do
    {:ok, view, _} = live(conn, ~p"/agents/#{agent.id}")

    for big <- [Integer.pow(2, 63), Integer.pow(10, 23)] do
      render_hook(view, "revoke", %{"id" => big})
      render_hook(view, "revoke", %{"id" => Integer.to_string(big)})
      render_hook(view, "add_room", %{"room_id" => big})
      render_hook(view, "remove_room", %{"room-id" => Integer.to_string(big)})
    end

    assert render(view) =~ "Claude"
    {:ok, index, _} = live(conn, ~p"/agents")
    render_hook(index, "revoke", %{"id" => Integer.pow(2, 64)})
    assert render(index) =~ "Your agents"
  end

  test "the badge carries an icon and the word agent, not only color",
       %{lee_conn: conn, agent: agent, general: g} do
    m = message_fixture(agent, g, "Hello")
    {:ok, view, _} = live(conn, ~p"/rooms/general")
    assert has_element?(view, "#message-#{m.id} .agent-badge .hero-cpu-chip-micro")
    assert has_element?(view, "#message-#{m.id} .agent-badge .sr-only", "Agent:")
    assert has_element?(view, "#room-member-#{agent.id}", "agent")
    refute has_element?(view, "#room-member-#{Map.get(agent, :owner_id)}", "agent")
  end

  test "mention completion says agent in text" do
    source = File.read!("lib/techat_web/components/composer_components.ex")
    assert source =~ ~s(word.textContent = "agent")
  end

  test "no name may hold a middle dot or a look-alike", %{sam: sam} do
    for dot <- ["·", "•", "∙", "⋅", "・", "･"] do
      assert {:error, cs} = Accounts.update_name(scope(sam), %{"name" => "Claude #{dot} Sam"})
      assert [msg] = Techat.DataCase.errors_on(cs).name
      assert msg =~ "middle dot"

      assert {:error, _} = Agents.add_agent(scope(sam), %{"name" => "A#{dot}B"})
      assert {:error, _} = Chat.create_room(scope(sam), %{"name" => "R#{dot}S", "kind" => "open"})
    end
  end

  test "a name that already has one is left alone until it is saved again", %{sam: sam} do
    Techat.Repo.update_all(
      from(m in Techat.Accounts.Member, where: m.id == ^sam.id),
      set: [name: "Sam · Old"]
    )

    sam = Techat.Repo.get!(Techat.Accounts.Member, sam.id)
    # Saving it unchanged changes nothing and is allowed; a new name with a
    # dot is refused.
    assert {:ok, %{name: "Sam · Old"}} =
             Accounts.update_name(scope(sam), %{"name" => "Sam · Old"})

    assert {:error, _} = Accounts.update_name(scope(sam), %{"name" => "Sam · New"})
    assert {:ok, %{name: "Sam"}} = Accounts.update_name(scope(sam), %{"name" => "Sam"})
  end

  test "marks typed in the composer are not stored", %{sam_conn: conn, sam: sam, general: g} do
    {:ok, view, _} = live(conn, ~p"/rooms/general")
    view |> form("#composer", message: %{body: "x" <> "0y"}) |> render_submit()
    {:ok, messages, _} = Chat.list_messages(scope(sam), g)
    assert List.last(messages).body == "x0y"
  end

  test "a removed question keeps its label and reads as removed",
       %{lee_conn: conn, agent: agent, general: g, sam: sam} do
    {:ok, q} = Questions.ask(scope(agent), g, %{"body" => "Removed soon?"})

    {:ok, _} =
      Chat.create_message(scope(sam), g, %{"body" => "Yes", "parent_id" => q.message_id})

    {:ok, _} = Chat.delete_message(scope(agent), q.message_id)
    {:ok, view, _} = live(conn, ~p"/rooms/general")
    assert has_element?(view, "#question-#{q.message_id}", "Answered")
    assert has_element?(view, "#question-#{q.message_id}", "This message was removed.")
    refute render(view) =~ "Removed soon?"
  end

  test "a question withdrawn for the agent shows why", %{
    lee_conn: conn,
    sam: sam,
    lee: lee,
    agent: agent,
    general: g
  } do
    {:ok, q} = Questions.ask(scope(agent), g, %{"body" => "Lee?", "to" => lee.id})
    {:ok, view, _} = live(conn, ~p"/rooms/general")
    {:ok, _} = Agents.remove_from_room(scope(sam), agent.id, g.id)
    assert has_element?(view, "#question-#{q.message_id}", "Withdrawn")

    assert has_element?(
             view,
             "#question-#{q.message_id} .question__reason",
             "taken out of the room"
           )
  end
end
