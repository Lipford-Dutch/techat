defmodule TechatWeb.MessageKeysTest do
  @moduledoc """
  The keyboard on the message lists (#96), as far as the server decides it:
  which message carries which key's button, that a key's event is refused
  where its button is not shown, and that a hand-sent event of any shape
  never takes the page down. The keys themselves are JavaScript
  (`assets/js/message_keys.js`); `scripts/browser_check.py` drives them.
  """
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest
  import Techat.ChatFixtures

  alias Techat.{Chat, Repo}
  alias Techat.Accounts.Scope
  alias TechatWeb.ShortcutsComponents

  setup %{conn: conn} do
    owner_fixture(%{"name" => "Olive Owner"})
    sam = member_fixture(%{"name" => "Sam Taylor"})
    rae = member_fixture(%{"name" => "Rae Lee"})
    {:ok, general} = Chat.get_room(Scope.for_member(sam), "general")
    mine = message_fixture(sam, general, "Sam's own words")
    theirs = message_fixture(rae, general, "Rae's words")

    %{
      conn: conn,
      sam: sam,
      rae: rae,
      general: general,
      mine: mine,
      theirs: theirs,
      sam_conn: sign_in_member(conn, sam)
    }
  end

  defp reply(member, room, parent, body) do
    {:ok, reply} =
      Chat.create_message(Scope.for_member(member), room, %{
        "body" => body,
        "parent_id" => parent.id
      })

    reply
  end

  describe "the room's list" do
    test "is a list of messages out of the Tab order, with its composer named", ctx do
      {:ok, view, _} = live(ctx.sam_conn, ~p"/rooms/general")

      assert has_element?(
               view,
               ~s(#message-scroller[data-message-keys="room"][data-composer="composer-body"])
             )

      assert has_element?(view, ~s(ol#messages > li#message-#{ctx.mine.id}[tabindex="-1"]))
      assert has_element?(view, ~s(ol#messages > li#message-#{ctx.theirs.id}[tabindex="-1"]))
    end

    test "E has a button only on your own message, R on every one, P for a member", ctx do
      {:ok, view, _} = live(ctx.sam_conn, ~p"/rooms/general")

      assert has_element?(view, ~s(#message-#{ctx.mine.id}[data-own="true"] [data-key-edit]))
      assert has_element?(view, ~s(#message-#{ctx.theirs.id}[data-own="false"]))
      refute has_element?(view, ~s(#message-#{ctx.theirs.id} [data-key-edit]))

      for message <- [ctx.mine, ctx.theirs] do
        assert has_element?(view, ~s(#message-#{message.id} [data-key-reply]))
        assert has_element?(view, ~s(#message-#{message.id} [data-key-pin]))
      end
    end

    test "E's event on someone else's message opens no edit box and changes nothing", ctx do
      {:ok, view, _} = live(ctx.sam_conn, ~p"/rooms/general")

      render_click(view, "edit", %{"id" => to_string(ctx.theirs.id)})
      refute has_element?(view, "#edit-body-#{ctx.theirs.id}")

      render_click(view, "edit", %{"id" => to_string(ctx.mine.id)})
      assert has_element?(view, "#edit-body-#{ctx.mine.id}")
    end

    test "a removed message of yours offers no E", ctx do
      {:ok, _} = Chat.delete_message(Scope.for_member(ctx.sam), ctx.mine.id)
      {:ok, view, _} = live(ctx.sam_conn, ~p"/rooms/general")

      assert has_element?(view, ~s(#message-#{ctx.mine.id}[data-removed]))
      refute has_element?(view, ~s(#message-#{ctx.mine.id} [data-key-edit]))
    end

    test "a hand-sent key event of the wrong shape never takes the page down", ctx do
      {:ok, view, _} = live(ctx.sam_conn, ~p"/rooms/general")

      shapes = [%{}, %{"id" => "abc"}, %{"id" => ""}, %{"id" => %{"a" => 1}}, %{"id" => [1, 2]}]

      for event <- ~w(edit cancel_edit pin unpin delete), params <- shapes do
        render_click(view, event, params)
      end

      for params <- shapes, event <- ~w(thread_edit thread_cancel_edit thread_delete) do
        render_click(view, event, params)
      end

      assert render(view) =~ "Sam&#39;s own words"
      assert Repo.reload!(ctx.mine).pinned_at == nil
      assert Repo.reload!(ctx.theirs).deleted_at == nil
    end
  end

  describe "a guest" do
    setup ctx do
      client = room_fixture(ctx.sam, %{"name" => "Client"})
      guest = guest_fixture([client], %{"name" => "Gail Guest"})
      welcome = message_fixture(ctx.sam, client, "Welcome")
      %{client: client, guest: guest, welcome: welcome}
    end

    test "has no P button, and the context refuses the pin P would send", ctx do
      conn = sign_in_member(Phoenix.ConnTest.build_conn(), ctx.guest)
      {:ok, view, _} = live(conn, ~p"/rooms/#{ctx.client.slug}")

      refute has_element?(view, "[data-key-pin]")
      assert has_element?(view, ~s(#message-#{ctx.welcome.id} [data-key-reply]))

      assert {:error, _} = Chat.pin_message(Scope.for_member(ctx.guest), ctx.welcome.id)
      render_click(view, "pin", %{"id" => to_string(ctx.welcome.id)})
      assert Repo.reload!(ctx.welcome).pinned_at == nil
    end
  end

  describe "the thread panel" do
    test "is one list of the parent and the replies, its composer named, E on yours only", ctx do
      own = reply(ctx.sam, ctx.general, ctx.theirs, "Sam replies")
      other = reply(ctx.rae, ctx.general, ctx.theirs, "Rae replies")
      {:ok, view, _} = live(ctx.sam_conn, ~p"/rooms/general/threads/#{ctx.theirs.id}")

      assert has_element?(
               view,
               ~s(#thread-scroller[data-message-keys="thread"][data-composer="thread-composer-body"])
             )

      assert has_element?(view, ~s(ol#thread-parent > li[tabindex="-1"]))
      assert has_element?(view, ~s(ol#thread-replies > li#thread-reply-#{own.id}[tabindex="-1"]))
      assert has_element?(view, ~s(#thread-reply-#{own.id}[data-own="true"] [data-key-edit]))
      refute has_element?(view, ~s(#thread-reply-#{other.id} [data-key-edit]))
      assert has_element?(view, ~s(#thread-parent-#{ctx.theirs.id} [data-key-pin]))

      render_click(view, "thread_edit", %{"id" => to_string(other.id)})
      refute has_element?(view, "#thread-edit-body-#{other.id}")
    end

    test "names no composer for someone who may not reply", ctx do
      {:ok, archived} =
        ctx.general
        |> Ecto.Changeset.change(archived_at: DateTime.utc_now(:second))
        |> Repo.update()

      {:ok, view, _} = live(ctx.sam_conn, ~p"/rooms/#{archived.slug}/threads/#{ctx.theirs.id}")
      assert has_element?(view, ~s(#thread-scroller[data-message-keys="thread"]))
      refute has_element?(view, "#thread-scroller[data-composer]")
    end
  end

  describe "the shortcuts list" do
    test "is in the page, reached from the account menu above Help, hidden on a phone", ctx do
      {:ok, view, html} = live(ctx.sam_conn, ~p"/rooms/general")

      assert has_element?(view, ~s(dialog#shortcuts-dialog[aria-labelledby="shortcuts-title"]))
      assert has_element?(view, "#shortcuts-title", "Keyboard shortcuts")

      for {group, rows} <- ShortcutsComponents.groups(), {_keys, action} <- rows do
        assert has_element?(view, "#shortcuts-dialog h3", group)
        assert has_element?(view, "#shortcuts-dialog dd", action)
      end

      assert has_element?(
               view,
               ~s(#account-menu li.hidden.sm\\:block > #shortcuts-link[data-open-shortcuts])
             )

      menu = html |> LazyHTML.from_document() |> LazyHTML.query("#account-menu li")
      items = Enum.map(menu, &LazyHTML.text/1)
      at = Enum.find_index(items, &(&1 =~ "Keyboard shortcuts"))
      help = Enum.find_index(items, &(&1 =~ "Help"))
      assert at
      if help, do: assert(at < help)
    end

    test "and the guide's keyboard page are the same list" do
      guide = File.read!(Path.join(File.cwd!(), "docs/guide/keyboard.md"))
      assert guide =~ ShortcutsComponents.markdown()
    end
  end

  describe "the theme toggle" do
    test "is a group of three buttons that say which is on", ctx do
      {:ok, view, _} = live(ctx.sam_conn, ~p"/rooms/general")

      assert has_element?(view, ~s(#theme-toggle[role="group"][aria-label="Theme"]))

      for theme <- ~w(system light dark) do
        assert has_element?(
                 view,
                 ~s(#theme-toggle button[data-phx-theme="#{theme}"][aria-pressed])
               )
      end

      {:ok, view, _} = live(Phoenix.ConnTest.build_conn(), ~p"/sign-in")
      assert has_element?(view, ~s(#theme-toggle[role="group"] button[aria-pressed]))
    end
  end
end
