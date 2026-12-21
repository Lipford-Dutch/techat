defmodule TechatWeb.ProfilePhotoTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.Repo
  alias Techat.Accounts.Member

  setup :register_and_sign_in_member

  defp save_photo(view, name, content) do
    input = file_input(view, "#photo-form", :photo, [%{name: name, content: content}])
    render_upload(input, name)
    view |> form("#photo-form") |> render_submit()
  end

  test "set, replace (the old file goes) and remove a photo", %{conn: conn, member: member} do
    {:ok, view, _} = live(conn, ~p"/profile")
    refute has_element?(view, "#remove-photo")

    assert save_photo(view, "me.png", png()) =~ "Photo saved."
    first = Repo.get!(Member, member.id).photo_id
    assert first
    assert has_element?(view, ~s(#signed-in-member img[src="/photos/#{first}"]))
    [first_file] = stored_files()

    save_photo(view, "me.jpg", jpeg())
    second = Repo.get!(Member, member.id).photo_id
    assert second != first
    refute File.exists?(first_file)
    assert [_] = stored_files()
    assert has_element?(view, ~s(img[src="/photos/#{second}"]))

    assert view |> element("#remove-photo") |> render_click() =~ "Photo removed."
    assert Repo.get!(Member, member.id).photo_id == nil
    assert stored_files() == []
    refute has_element?(view, ~s(img[src^="/photos/"]))
  end

  test "a GIF, an HEIC, an SVG and an oversize image are refused, saying why", %{
    conn: conn,
    member: member
  } do
    put_upload_config(max_photo_mb: 1)
    {:ok, view, _} = live(conn, ~p"/profile")

    assert save_photo(view, "a.gif", gif()) =~
             "A GIF cannot be a photo. Use a PNG, JPEG or WebP image."

    assert save_photo(view, "IMG_0001.heic", heic()) =~
             "iPhone photos in HEIC are not taken yet. Send it as a JPEG."

    # Named as something else, it is still refused by its bytes.
    assert save_photo(view, "photo.jpg", heic()) =~
             "iPhone photos in HEIC are not taken yet. Send it as a JPEG."

    assert save_photo(view, "a.svg", svg_with_script()) =~
             "This file is not a PNG, JPEG or WebP image. Choose one of those."

    input =
      file_input(view, "#photo-form", :photo, [
        %{name: "big.png", content: png() <> :binary.copy(<<0>>, 1_000_001)}
      ])

    render_upload(input, "big.png")
    assert render(view) =~ "Photo is over 1 MB. Try a smaller image."

    assert Repo.get!(Member, member.id).photo_id == nil
    assert stored_files() == []
  end

  test "hand-made photo events with a wrong shape leave the page alive", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/profile")
    render_hook(view, "save_photo", %{"photo" => ["x"]})
    render_hook(view, "remove_photo", %{"id" => %{"a" => 1}})
    render_hook(view, "validate_photo", %{"photo" => "x"})
    assert Process.alive?(view.pid)
  end
end
