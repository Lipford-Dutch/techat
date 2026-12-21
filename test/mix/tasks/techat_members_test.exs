defmodule Mix.Tasks.Techat.MembersTest do
  # `mix techat.reset_link`, `mix techat.invite` and `mix techat.members`
  # run the same code as `techatctl` (`Techat.Release`).
  use Techat.DataCase

  import ExUnit.CaptureIO

  alias Techat.Accounts.Member

  setup do
    %{owner: owner_fixture(%{name: "Olive", email: "olive@example.com"})}
  end

  test "reset_link prints the link and only the link", %{owner: owner} do
    output =
      capture_io(fn -> Mix.Tasks.Techat.ResetLink.run(~w(--email olive@example.com)) end)

    assert output =~ ~r{\A\S+/reset-password\?token=[A-Za-z0-9_-]+\n\z}
    token = output |> String.trim() |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    assert Techat.Accounts.get_member_by_reset_token(token["token"]).id == owner.id

    assert_raise Mix.Error, ~r/Usage/, fn -> Mix.Tasks.Techat.ResetLink.run([]) end
  end

  test "invite prints the link and only the link" do
    output = capture_io(fn -> Mix.Tasks.Techat.Invite.run([]) end)
    assert output =~ ~r{\A\S+/invite\?token=[A-Za-z0-9_-]+\n\z}
  end

  test "members lists people and changes owners by the same rules", %{owner: owner} do
    sam = member_fixture(%{name: "Sam", email: "sam@example.com"})

    output = capture_io(fn -> Mix.Tasks.Techat.Members.run(["list"]) end)
    assert output =~ "#{sam.id}\tSam\tsam@example.com\tmember\tactive"

    assert_raise Mix.Error, ~r/last active owner/, fn ->
      Mix.Tasks.Techat.Members.run(~w(member --email olive@example.com))
    end

    capture_io(fn -> Mix.Tasks.Techat.Members.run(~w(owner --email sam@example.com)) end)
    capture_io(fn -> Mix.Tasks.Techat.Members.run(~w(member --email olive@example.com)) end)
    assert Repo.get!(Member, sam.id).role == "owner"
    assert Repo.get!(Member, owner.id).role == "member"

    assert_raise Mix.Error, ~r/Usage/, fn -> Mix.Tasks.Techat.Members.run(["promote"]) end
  end
end
