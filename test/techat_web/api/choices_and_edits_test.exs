defmodule TechatWeb.Api.ChoicesAndEditsTest do
  use TechatWeb.ApiCase
  import TechatWeb.McpCase
  import Phoenix.LiveViewTest
  alias Techat.{Chat, Questions, Search}

  defp edit(token, id, body) do
    api_conn(token, [{"content-type", "application/json"}])
    |> patch("/api/v1/messages/#{id}", Jason.encode!(%{body: body}))
  end

  test "choices are optional, trimmed, distinct and bounded on every transport", %{
    agent: agent,
    general: room,
    token: token
  } do
    scope = Scope.for_member(agent)
    path = "/api/v1/rooms/general/questions"
    attrs = %{"body" => "Which?", "room" => "general"}
    assert {:ok, %{choices: []}} = Questions.ask(scope, room, attrs)
    max = String.duplicate("a", 80)
    valid = Map.put(attrs, "choices", [" Yes ", "Yes", max])
    assert %{"choices" => ["Yes", ^max]} = post_json(token, path, valid) |> json!(201)

    assert {_, %{"choices" => ["Yes", ^max]}} =
             call_tool(token, "ask_question", valid) |> tool_ok!()

    for choices <- ["x", [nil], [""], ["  "], ["\nYes"], [max <> "a"], List.duplicate("x", 7)] do
      bad = Map.put(attrs, "choices", choices)
      assert {:error, %Ecto.Changeset{errors: [choices: _]}} = Questions.ask(scope, room, bad)
      assert "invalid_choices" == error!(post_json(token, path, bad), 422)
      assert tool_error!(call_tool(token, "ask_question", bad)) =~ "choices"
    end
  end

  test "room and Questions cards escape labels and only accept one stored choice from the asked person",
       %{sam: sam, agent: agent, general: room, owner: owner} do
    for path <- ["/rooms/general", "/questions"] do
      {:ok, q} =
        Questions.ask(Scope.for_member(agent), room, %{
          "body" => "Ready?",
          "choices" => ["<script>alert(1)</script>", "Yes"]
        })

      {:ok, view, html} = live(sign_in_member(build_conn(), sam), path)
      assert html =~ "&lt;script&gt;"
      refute html =~ "<script>alert(1)</script>"
      assert {:error, _} = Questions.choose(Scope.for_member(owner), q.message_id, "Yes")
      assert {:error, _} = Questions.choose(Scope.for_member(sam), q.message_id, "No")
      view |> element(".question-choice", "Yes") |> render_click()
      refute has_element?(view, ".question-choice")
      assert {:error, _} = Questions.choose(Scope.for_member(sam), q.message_id, "Yes")

      assert {:ok, %{answer: %{body: "Yes", author_id: author}}} =
               Questions.get_question(Scope.for_member(agent), q.id)

      assert author == sam.id
      assert {:ok, %{reply_count: 1}} = Chat.get_message(Scope.for_member(sam), q.message_id)
    end
  end

  test "agent edits refresh mentions, search and the open room", %{
    agent: agent,
    general: room,
    token: token,
    sam: sam
  } do
    scope = Scope.for_member(agent)
    {:ok, msg} = Chat.create_message(scope, room, %{"body" => "oldword @Olive"})
    {:ok, view, _} = live(sign_in_member(build_conn(), sam), "/rooms/general")
    body = "newword @Sam"
    edited = edit(token, msg.id, body) |> json!(200)
    assert edited["mentions"] == [sam.id]
    assert edited["edited_at"]
    assert render(view) =~ "newword"
    assert render(view) =~ "edited"
    assert {:ok, %{results: []}} = Search.search(scope, "oldword")
    assert {:ok, %{results: [%{body: ^body}]}} = Search.search(scope, "newword")

    assert {_, ^edited} =
             call_tool(token, "edit_message", %{message_id: msg.id, body: body}) |> tool_ok!()

    assert {_, %{"body" => "Done", "mentions" => []}} =
             call_tool(token, "edit_message", %{message_id: msg.id, body: "Done"}) |> tool_ok!()

    assert error!(edit(token, msg.id, "  "), 422) == "invalid_body"
  end

  test "agent edits cannot cross the direct message boundary", %{
    sam: sam,
    owner: owner,
    token: token
  } do
    scope = Scope.for_member(sam)
    {:ok, direct} = Chat.start_direct(scope, [owner.id])
    {:ok, message} = Chat.create_message(scope, direct, %{"body" => "Private"})
    error!(edit(token, message.id, "No"), 404)
    tool_error!(call_tool(token, "edit_message", %{message_id: message.id, body: "No"}))
  end

  test "foreign, removed and inaccessible messages cannot be edited", %{
    agent: agent,
    general: room,
    token: token,
    sam: sam
  } do
    scope = Scope.for_member(agent)
    {other, _} = agent_fixture(sam, %{name: "Other", rooms: [room]})
    {:ok, removed} = Chat.create_message(scope, room, %{"body" => "Removed"})
    {:ok, _} = Chat.delete_message(scope, removed.id)
    {:ok, human} = Chat.create_message(Scope.for_member(sam), room, %{"body" => "Human"})
    {:ok, foreign} = Chat.create_message(Scope.for_member(other), room, %{"body" => "Other"})
    assert {:error, :not_found} = Chat.edit_agent_message(Scope.for_member(sam), human.id, "No")

    {_, pat} = pat_fixture(sam)
    assert %{"body" => "Edited by PAT"} = edit(pat, human.id, "Edited by PAT") |> json!(200)

    assert {_, %{"body" => "Edited by MCP PAT"}} =
             call_tool(pat, "edit_message", %{message_id: human.id, body: "Edited by MCP PAT"})
             |> tool_ok!()

    error!(edit(pat, foreign.id, "No"), 404)
    tool_error!(call_tool(pat, "edit_message", %{message_id: foreign.id, body: "No"}))

    for msg <- [removed, human, foreign] do
      assert {:error, :not_found} = Chat.edit_agent_message(scope, msg.id, "No")
      error!(edit(token, msg.id, "No"), 404)
      tool_error!(call_tool(token, "edit_message", %{message_id: msg.id, body: "No"}))
    end

    {:ok, mine} = Chat.create_message(scope, room, %{"body" => "Mine"})
    Techat.Accounts.Agents.remove_from_room(Scope.for_member(sam), agent.id, room.id)
    error!(edit(token, mine.id, "No"), 404)
  end
end
