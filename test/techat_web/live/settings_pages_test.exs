defmodule TechatWeb.SettingsPagesTest do
  @moduledoc """
  One label style and one empty-state size across Profile, Connectors and
  tokens, Agents, Connections and Notifications (docs/DESIGN.md §6, "Field
  labels and empty states"), and the account menu's Help, Install the app
  and version.
  """
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  setup :register_and_sign_in_owner

  # Every page of the five, opened with as many of its forms showing as a
  # fresh install allows.
  defp pages(conn, owner) do
    {agent, _token} = agent_fixture(owner, %{"name" => "Helper"})
    room_fixture(owner, %{"name" => "ops"})
    member_fixture(%{"name" => "Sam"})

    {:ok, admin, _} = live(conn, ~p"/admin")
    admin |> element("#add-webhook-toggle") |> render_click()
    admin |> element("#add-hook-toggle") |> render_click()

    {:ok, tokens, _} = live(conn, ~p"/settings/tokens")
    tokens |> form("#connector-form", connector: %{name: "Laptop"}) |> render_submit()
    tokens |> form("#pat-form", pat: %{"name" => "CI", "scopes" => ["read"]}) |> render_submit()

    {:ok, agents, _} = live(conn, ~p"/agents")
    agents |> form("#add-agent-form", agent: %{name: "Fresh"}) |> render_submit()

    for {path, view} <- [
          {"/profile", nil},
          {"/settings/tokens", tokens},
          {"/agents", agents},
          {"/agents/#{agent.id}", nil},
          {"/admin", admin},
          {"/settings/notifications", nil}
        ] do
      view =
        view ||
          (fn ->
             {:ok, view, _} = live(conn, path)
             view
           end).()

      {path, view |> element("main") |> render() |> LazyHTML.from_fragment()}
    end
  end

  defp classes(node), do: node |> LazyHTML.attribute("class") |> Enum.join(" ")
  defp any?(node, selector), do: Enum.count(LazyHTML.query(node, selector)) > 0

  test "every field label has the label class, and every checkbox group a labelled legend", %{
    conn: conn,
    owner: owner
  } do
    for {path, doc} <- pages(conn, owner) do
      labels = LazyHTML.query(doc, "label")
      assert Enum.count(labels) > 0, path

      for label <- labels do
        # A field's label, or the label of one checkbox among options (its
        # text in `body`, like the token scopes).
        assert classes(label) =~ "field-label" or any?(label, ".field-label") or
                 any?(label, "input[type=checkbox]"),
               "#{path}: #{LazyHTML.to_html(label)}"
      end

      for fieldset <- LazyHTML.query(doc, "fieldset") do
        [legend] = Enum.to_list(LazyHTML.query(fieldset, "legend"))
        assert classes(legend) =~ "field-label", "#{path}: #{LazyHTML.to_html(legend)}"
      end
    end
  end

  test "every empty-state sentence is one size", %{conn: conn, owner: owner} do
    {:ok, view, _} = live(conn, ~p"/agents")
    html = view |> element("main") |> render() |> LazyHTML.from_fragment()
    assert any?(html, "#no-agents")

    seen =
      for {path, doc} <- [{"/agents", html} | pages(conn, owner)],
          node <- LazyHTML.query(doc, "[id^='no-']") do
        assert classes(node) =~ "empty-state text-body text-ink-muted",
               "#{path}: #{LazyHTML.to_html(node)}"

        refute classes(node) =~ "text-meta"
        node
      end

    assert length(seen) >= 4
  end

  describe "the account menu" do
    test "Help opens the documentation in a new tab when an address is set", %{conn: conn} do
      previous = Application.get_env(:techat, :help_url)
      on_exit(fn -> Application.put_env(:techat, :help_url, previous) end)

      Application.put_env(:techat, :help_url, nil)
      {:ok, view, _} = live(conn, ~p"/profile")
      # mkdocs.yml has no site_url, so with no setting there is no Help.
      refute has_element?(view, "#help-link")

      Application.put_env(:techat, :help_url, "https://docs.example.com/techat/")
      {:ok, view, _} = live(conn, ~p"/profile")

      assert has_element?(
               view,
               ~s(#account-menu a#help-link[href="https://docs.example.com/techat/"][target=_blank][rel~=noopener]),
               "Help"
             )
    end

    test "Install the app goes to Notifications' install section; the version is at the foot",
         %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/profile")
      menu = view |> element("#account-menu") |> render()

      assert has_element?(
               view,
               "#install-item.\\[\\@media\\(display-mode\\:standalone\\)\\]\\:hidden"
             )

      assert has_element?(view, "#install-link[href='/settings/notifications#install']")

      assert has_element?(
               view,
               "#techat-version.text-meta",
               "techat #{Techat.Release.version()}"
             )

      # After the other items and before Theme; the version last.
      at = fn text -> elem(:binary.match(menu, text), 0) end
      assert at.("admin-link") < at.("install-link")
      assert at.("install-link") < at.(">Theme<")
      assert at.("sign-out") < at.("techat-version")

      {:ok, notifications, _} = live(conn, ~p"/settings/notifications")
      assert has_element?(notifications, "section#install h2", "Install the app")
    end
  end
end
