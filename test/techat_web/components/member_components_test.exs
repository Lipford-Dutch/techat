defmodule TechatWeb.MemberComponentsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest
  import TechatWeb.MemberComponents

  alias Techat.Accounts.Member

  test "initials take the first letter of up to two words" do
    assert initials("Sam") == "S"
    assert initials("sam taylor") == "ST"
    assert initials("Mary Ann Smith") == "MA"
    assert initials("  Jean-Luc  ") == "JL"
    assert initials("李小龙") == "李"
    assert initials("Ольга Петрова") == "ОП"
    assert initials("") == "?"
  end

  test "with no photo the avatar is the initials, and no image is asked for" do
    html = render_component(&avatar/1, member: %Member{id: 3, name: "Rae Lee", photo_id: nil})
    assert html =~ "RL"
    refute html =~ "<img"
  end

  test "with a photo the image covers the circle, over the initials it falls back to" do
    html = render_component(&avatar/1, member: %Member{id: 3, name: "Rae Lee", photo_id: 42})
    assert html =~ ~s(src="/photos/42")
    assert html =~ "object-cover"
    assert html =~ "rounded-full"
    # app.js removes it if it fails; an inline onerror would be blocked by
    # the Content-Security-Policy, so there is none.
    assert html =~ "data-avatar-photo"
    refute html =~ ~r/<img[^>]* on[a-z]+=/
    # The initials stay underneath for when the photo fails to load.
    assert html =~ "RL"
  end

  test "renders initials on a stable tint, labelled with the name" do
    member = %Member{id: 7, name: "Sam Taylor"}
    html = render_component(&avatar/1, member: member, size: "sidebar")

    assert html =~ ~s(role="img")
    assert html =~ ~s(aria-label="Sam Taylor")
    assert html =~ "ST"
    assert html =~ "rounded-full"
    assert html =~ tint(7)
    assert render_component(&avatar/1, member: member) =~ tint(7)
  end

  test "one-word, two-word and non-Latin names in every size" do
    for {name, initials} <- [{"Sam", "S"}, {"Sam Taylor", "ST"}, {"李小龙", "李"}],
        size <- ["sidebar", "message", "profile"] do
      html = render_component(&avatar/1, member: %Member{id: 1, name: name}, size: size)
      assert html =~ ~s(data-initials="#{initials}")
    end
  end

  test "tints come from the theme's avatar tokens and spread over ids" do
    tints = for id <- 1..6, do: tint(id)
    assert length(Enum.uniq(tints)) == 6
    assert Enum.all?(tints, &(&1 =~ ~r/^bg-avatar-[1-6]$/))

    css = File.read!("assets/css/app.css")
    for i <- 1..6, do: assert(css =~ "--color-avatar-#{i}:")
  end
end
