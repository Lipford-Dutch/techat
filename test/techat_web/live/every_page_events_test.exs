defmodule TechatWeb.EveryPageEventsTest do
  # A hand-made event with an unknown name or a wrong shape changes nothing,
  # on every page (#153). This walks every LiveView the router mounts, so a
  # new page without the catch-all `handle_event/3` fails here.
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  # The pages for signed-out people, which a signed-in person is sent away from.
  @signed_out ["/sign-in", "/invite", "/reset-password"]

  defp live_routes do
    for %{path: path, metadata: %{phoenix_live_view: {module, _action, _, _}}} <-
          TechatWeb.Router.__routes__(),
        do: {path, module}
  end

  # Sends the event and checks the page took it and is still there.
  defp survives?(view) do
    render_hook(view, "no_such_event", %{})
    Process.alive?(view.pid) and is_binary(render(view))
  end

  test "the router mounts the pages this test knows how to open" do
    # A new page needs a way to open it below; this fails until it has one.
    known =
      ~w(/ /profile /agents /agents/:id /questions /work /mentions /direct/new /rooms
         /rooms/new /rooms/:slug /rooms/:slug/threads/:message_id /threads /search
         /settings/notifications /settings/tokens /members /admin /setup) ++ @signed_out

    assert Enum.sort(Enum.map(live_routes(), &elem(&1, 0))) == Enum.sort(known)
  end

  test "first run: /setup survives an unknown event", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/setup")
    assert survives?(view)
  end

  test "every signed-out page survives an unknown event", %{conn: conn} do
    _owner = owner_fixture()

    for path <- @signed_out do
      {:ok, view, _} = live(conn, path)
      assert survives?(view), path
    end
  end

  test "every signed-in page survives an unknown event", %{conn: conn} do
    owner = owner_fixture()
    owner_conn = sign_in_member(conn, owner)
    room = room_fixture(owner, %{"name" => "Events"})
    message = message_fixture(owner, room, "a thread")
    {agent, _token} = agent_fixture(owner)

    paths =
      for {path, module} <- live_routes(),
          path != "/",
          path not in @signed_out,
          path != "/setup" do
        concrete =
          path
          |> String.replace(":id", to_string(agent.id))
          |> String.replace(":slug", room.slug)
          |> String.replace(":message_id", to_string(message.id))

        {concrete, module}
      end

    for {path, module} <- paths do
      {:ok, view, _} = live(owner_conn, path)
      assert survives?(view), "#{inspect(module)} at #{path}"
    end

    # `/` sends anyone with a room on to it; a guest in no room stays.
    guest = guest_fixture([])
    {:ok, home, _} = live(sign_in_member(build_conn(), guest), ~p"/")
    assert has_element?(home, "#home")
    assert survives?(home), "TechatWeb.HomeLive at /"
  end
end
