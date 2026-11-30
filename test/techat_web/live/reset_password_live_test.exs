defmodule TechatWeb.ResetPasswordLiveTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.Accounts
  alias Techat.Accounts.{Admin, MemberToken, Scope}

  setup do
    owner = owner_fixture()
    member = member_fixture()
    {:ok, token} = Admin.create_reset_token(Scope.for_member(owner), member.id)
    %{member: member, token: token}
  end

  test "a reset link sets a new password, ends other sessions and signs in",
       %{conn: conn, member: member, token: token} do
    other = Accounts.generate_session_token(member)
    TechatWeb.Endpoint.subscribe(Accounts.session_topic(other))

    {:ok, view, html} = live(conn, ~p"/reset-password?token=#{token}")
    assert html =~ member.name

    # The test client merges form data shallowly, so name the hidden email too.
    form =
      form(view, "#reset-form",
        member: %{"email" => member.email, "password" => "a brand new password"}
      )

    render_submit(form)
    assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}
    assert Accounts.get_member_by_session_token(other) == nil

    conn = follow_trigger_action(form, conn)
    assert redirected_to(conn) == "/"
  end

  test "works only once", %{conn: conn, token: token} do
    {:ok, _} = Accounts.reset_password(token, %{"password" => "a brand new password"})
    {:ok, view, _html} = live(conn, ~p"/reset-password?token=#{token}")
    assert has_element?(view, "#reset-invalid")
  end

  test "does not work after 24 hours", %{conn: conn, token: token} do
    {:ok, raw} = MemberToken.decode(token)
    age_token(MemberToken.hash(raw), 25, :hour)

    {:ok, view, _html} = live(conn, ~p"/reset-password?token=#{token}")
    assert has_element?(view, "#reset-invalid", "24 hours")
  end
end
