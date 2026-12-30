defmodule Techat.ReleaseTest do
  # What `techatctl` prints, where, and its exit status (`Techat.Release.outcome/1`).
  use Techat.DataCase

  alias Techat.Release

  @usage_cases [
    [],
    ["--help"],
    ["-h"],
    ["bogus"],
    ["agent"],
    ["agent", "--help"],
    ["agent", "add"],
    ["agent", "add", "--owner", "a@example.com"],
    ["agent", "add", "--owner", "a@example.com", "--name", "X", "--extra", "y"],
    ["agent", "revoke"],
    ["agent", "list", "extra"],
    ["owner"],
    ["owner", "--name", "Sam"],
    ["search"],
    ["push-keys", "--rotat"],
    ["backup"],
    ["backup", ""],
    ["backup", "a", "b"],
    ["restore"],
    ["restore", "file", "--forc"],
    ["restore", "file", "--force", "--force"],
    ["restore", "file", "--keep"],
    ["outbound"],
    ["outbound", "stop"],
    ["token"],
    ["token", "add", "--owner", "a@example.com"],
    ["token", "list"],
    ["token", "revoke", "1"],
    ["connector"],
    ["connector", "add", "--owner", "a@example.com"],
    ["connector", "add", "--name", "laptop"],
    ["connector", "add", "--owner", "a@example.com", "--name", "laptop", "--scopes", "read"],
    ["connector", "list"],
    ["connector", "list", "--owner", "a@example.com", "extra"],
    ["connector", "revoke", "--owner", "a@example.com"],
    ["connector", "revoke", "1"],
    ["restore", "--force", "file"],
    ["migrate", "now"],
    ["reset-link"],
    ["reset-link", "--email"],
    ["reset-link", "a@example.com"],
    ["reset-link", "--email", "a@example.com", "--name", "X"],
    ["invite", "extra"],
    ["invite", "--rooms", "general"],
    ["invite", "--guest", "--rooms"],
    ["members", "guest"],
    ["members"],
    ["members", "list", "extra"],
    ["members", "deactivate"],
    ["members", "owner", "a@example.com"],
    ["members", "promote", "--email", "a@example.com"],
    ["members", "member", "--email", "a@example.com", "--email", "b@example.com", "x"]
  ]

  for args <- @usage_cases do
    test "#{inspect(args)} prints the usage on standard error and exits 2" do
      assert {2, :stderr, text} = Release.outcome(unquote(args))
      assert text =~ "Usage: techatctl COMMAND"
    end
  end

  test "a failure on a full disk is said to be that, and otherwise what it was" do
    message = "no match of right hand side value:\n\n    {:error, :what}\n"

    assert Release.failure(message, fn _ -> true end) ==
             "The command failed: the disk that holds #{Techat.Data.dir!()} is full. " <>
               "Free some space, then try again."

    assert Release.failure("the database is odd\nmore", fn _ -> false end) ==
             "The command failed: the database is odd"
  end

  test "help prints the usage on standard output and exits 0" do
    assert {0, :stdio, "Usage: techatctl COMMAND" <> _} = Release.outcome(["help"])
  end

  test "version prints the VERSION file's version, the one mix.exs and backups use" do
    version = File.read!("VERSION") |> String.trim()
    assert version =~ ~r/\A\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?\z/
    assert {0, :stdio, ^version} = Release.outcome(["version"])
    assert Mix.Project.config()[:version] == version
    assert Techat.Backup.Manifest.build([], %{}, 0)["version"] == version
    refute version == "0.1.0"
  end

  # As `migrate` does: Ecto runs migrations in a process of their own.
  test "a failure in a process the command is linked to says what it was" do
    ExUnit.CaptureLog.capture_log(fn ->
      work = fn -> Task.await(Task.async(fn -> raise "the database is odd\nmore" end)) end

      assert Release.stoppable(work, ["migrate"]) ==
               {1, :stderr, "The command failed: the database is odd"}
    end)
  end

  # The last two names read as patterns.
  for name <- ["plain", "a[b]c", "q{x,y}"] do
    test "looking whether the disk is full leaves nothing in a folder named #{name}" do
      root = Path.join(System.tmp_dir!(), "techat-space-#{System.unique_integer([:positive])}")
      dir = Path.join(root, unquote(name))
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(root) end)
      File.write!(Path.join(dir, ".space-0011223344556677"), "x")
      File.write!(Path.join(dir, "kept"), "x")
      refute Techat.Disk.full?(dir)
      assert File.ls!(dir) == ["kept"]
    end
  end

  test "a failure is one plain sentence on standard error, exit 1" do
    for args <- [
          ["agent", "revoke", "abc"],
          ["agent", "revoke", "99999999999999999999999"],
          ["agent", "add", "--owner", "nobody@example.com", "--name", "X"],
          ["restore", "/nonexistent/backup.tar.gz"],
          ["backup", "/nonexistent/folder/backup.tar.gz"]
        ] do
      assert {1, :stderr, text} = Release.outcome(args), inspect(args)
      refute text =~ "\n", inspect(args)
      refute text =~ "**", inspect(args)
      assert String.ends_with?(text, "."), inspect(args)
    end
  end

  test "success prints only what the guide says" do
    owner_fixture(%{email: "sam@example.com"})

    assert {0, :stdio, "tca_" <> _ = token} =
             Release.outcome(~w(agent add --owner sam@example.com --name Claude))

    refute token =~ "\n"
    assert {0, :stdio, line} = Release.outcome(["agent", "list"])
    assert line =~ ~r/\A\d+\tClaude\tsam@example.com\tactive\z/
    assert {0, :stdio, "Indexed 0 messages."} = Release.outcome(["search", "rebuild"])
    assert {0, :stdio, key} = Release.outcome(["push-keys"])
    assert byte_size(key) == 87
  end

  test "an exception becomes one sentence, never a stack trace" do
    # A backup over a file that is a folder fails deep in the file system.
    dir =
      Path.join(System.tmp_dir!(), "techat-release-test-#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    assert {1, :stderr, text} = Release.outcome(["backup", dir])
    refute text =~ "\n"
  end

  describe "people from the terminal" do
    setup do
      %{owner: owner_fixture(%{name: "Sam Owner", email: "sam@example.com"})}
    end

    test "reset-link prints only a one-time link that works once", %{owner: owner} do
      assert {0, :stdio, link} = Release.outcome(~w(reset-link --email sam@example.com))
      assert link =~ ~r{\Ahttps?://[^/\s]+/reset-password\?token=[A-Za-z0-9_-]+\z}
      token = URI.decode_query(URI.parse(link).query)["token"]

      assert Techat.Accounts.get_member_by_reset_token(token).id == owner.id

      # A second link replaces the first.
      assert {0, :stdio, second} = Release.outcome(~w(reset-link --email sam@example.com))
      assert Techat.Accounts.get_member_by_reset_token(token) == nil
      second_token = URI.decode_query(URI.parse(second).query)["token"]

      assert {:ok, _} =
               Techat.Accounts.reset_password(second_token, %{
                 "password" => "a brand new password"
               })

      assert {:error, :invalid_link} =
               Techat.Accounts.reset_password(second_token, %{"password" => "another password!!"})
    end

    test "reset-link refuses an unknown or deactivated person", %{owner: _owner} do
      member = member_fixture(%{email: "kai@example.com"})
      {:ok, _} = Techat.Accounts.Admin.deactivate_member(:operator, member.id)

      for email <- ["nobody@example.com", "kai@example.com"] do
        assert {1, :stderr, text} = Release.outcome(~w(reset-link --email #{email}))
        refute text =~ "\n"
        assert String.ends_with?(text, ".")
      end
    end

    test "invite prints only a one-time invite link someone can join with" do
      assert {0, :stdio, link} = Release.outcome(["invite"])
      assert link =~ ~r{\Ahttps?://[^/\s]+/invite\?token=[A-Za-z0-9_-]+\z}
      token = URI.decode_query(URI.parse(link).query)["token"]

      assert {:ok, %{role: "member"}} =
               Techat.Accounts.Invites.accept_invite(token, %{
                 "name" => "Kai",
                 "email" => "kai@example.com",
                 "password" => valid_member_password()
               })

      assert Techat.Accounts.Invites.get_pending(token) == nil
    end

    test "members list prints id, name, email, role and state", %{owner: owner} do
      member = member_fixture(%{name: "Kai Moss", email: "kai@example.com"})
      {agent, _} = agent_fixture(owner)
      {:ok, _} = Techat.Accounts.Admin.deactivate_member(:operator, member.id)

      assert {0, :stdio, text} = Release.outcome(~w(members list))

      assert String.split(text, "\n") == [
               "#{member.id}\tKai Moss\tkai@example.com\tmember\tdeactivated",
               "#{owner.id}\tSam Owner\tsam@example.com\towner\tactive"
             ]

      refute text =~ agent.name
    end

    test "members deactivate, reactivate, owner and member", %{owner: owner} do
      member = member_fixture(%{email: "kai@example.com"})
      {_record, pat} = pat_fixture(member)

      assert {0, :stdio, text} = Release.outcome(~w(members deactivate --email kai@example.com))
      assert text =~ "Deactivated"
      assert text =~ "close within 30 seconds"
      refute text =~ "signed out"
      assert Repo.get!(Techat.Accounts.Member, member.id).deactivated_at
      assert :error = Techat.Accounts.PersonalTokens.authenticate(pat)

      # Already deactivated is fine.
      assert {0, :stdio, _} = Release.outcome(~w(members deactivate --email kai@example.com))

      assert {0, :stdio, text} = Release.outcome(~w(members reactivate --email kai@example.com))
      assert text =~ "make new ones"
      refute Repo.get!(Techat.Accounts.Member, member.id).deactivated_at

      assert {0, :stdio, _} = Release.outcome(~w(members owner --email kai@example.com))
      assert Repo.get!(Techat.Accounts.Member, member.id).role == "owner"

      assert {0, :stdio, _} = Release.outcome(~w(members member --email sam@example.com))
      assert Repo.get!(Techat.Accounts.Member, owner.id).role == "member"
    end

    test "invite --guest --rooms makes a guest of those rooms only", %{owner: owner} do
      client = Techat.ChatFixtures.room_fixture(owner, %{"name" => "Client"})

      assert {0, :stdio, link} = Release.outcome(~w(invite --guest --rooms #{client.slug}))
      assert link =~ ~r{\Ahttps?://[^/\s]+/invite\?token=[A-Za-z0-9_-]+\z}
      token = URI.decode_query(URI.parse(link).query)["token"]

      assert {:ok, %{role: "guest"} = guest} =
               Techat.Accounts.Invites.accept_invite(token, %{
                 "name" => "Cleo",
                 "email" => "cleo@example.com",
                 "password" => valid_member_password()
               })

      assert Enum.map(Techat.Chat.list_my_rooms(Techat.Accounts.Scope.for_member(guest)), & &1.id) ==
               [client.id]

      assert {1, :stderr, text} =
               Release.outcome(~w(invite --guest --rooms nowhere,#{client.slug}))

      assert text =~ "nowhere"
      refute text =~ "\n"

      # With no --rooms it says what is missing, not the whole usage.
      assert {1, :stderr, "A guest invite needs --rooms with at least one room."} =
               Release.outcome(~w(invite --guest))
    end

    test "members guest and member", %{owner: owner} do
      member = member_fixture(%{email: "kai@example.com"})
      {_record, pat} = pat_fixture(member)

      assert {0, :stdio, text} = Release.outcome(~w(members guest --email kai@example.com))
      assert text =~ "is a guest"
      assert Repo.get!(Techat.Accounts.Member, member.id).role == "guest"
      assert :error = Techat.Accounts.PersonalTokens.authenticate(pat)

      assert {0, :stdio, list} = Release.outcome(~w(members list))
      assert list =~ "kai@example.com\tguest\tactive"

      assert {1, :stderr, text} = Release.outcome(~w(members owner --email kai@example.com))
      assert text =~ "make them a member first"

      assert {0, :stdio, text} = Release.outcome(~w(members member --email kai@example.com))
      assert text =~ "not a guest"
      assert Repo.get!(Techat.Accounts.Member, member.id).role == "member"

      # Someone with agents is not made a guest, and an owner is not either.
      agent_fixture(Repo.get!(Techat.Accounts.Member, member.id))
      assert {1, :stderr, text} = Release.outcome(~w(members guest --email kai@example.com))
      assert text =~ "revoke their agents first"
      assert {1, :stderr, _} = Release.outcome(~w(members guest --email #{owner.email}))

      # An owner who has agents hears the first thing to do: stop being an owner.
      agent_fixture(owner)
      assert {1, :stderr, text} = Release.outcome(~w(members guest --email #{owner.email}))
      assert text =~ "is an owner, so nothing was changed; make them a member first."
      refute text =~ "agents"
    end

    test "the last active owner is never deactivated or made a member", %{owner: owner} do
      for action <- ["deactivate", "member"] do
        assert {1, :stderr, text} = Release.outcome(~w(members #{action} --email sam@example.com))
        assert text =~ "last active owner"
        refute text =~ "\n"
        assert String.ends_with?(text, ".")
      end

      owner = Repo.get!(Techat.Accounts.Member, owner.id)
      assert owner.role == "owner" and is_nil(owner.deactivated_at)
    end

    test "connector add prints only a connector token that works, list and revoke", %{
      owner: owner
    } do
      assert {0, :stdio, token} =
               Release.outcome(~w(connector add --owner sam@example.com --name laptop))

      assert token =~ ~r/\Atcc_[A-Za-z0-9_-]+\z/
      assert {0, :stdio, list} = Release.outcome(~w(connector list --owner sam@example.com))
      assert {:ok, connector} = Techat.Work.Connectors.authenticate(token, "studio")
      assert connector.member_id == owner.id and connector.name == "laptop"
      assert list == "#{connector.id}\tlaptop\tnever\t-"

      assert {0, :stdio, list} = Release.outcome(~w(connector list --owner sam@example.com))
      assert list =~ ~r/\A#{connector.id}\tlaptop\t\d{4}-\d\d-\d\dT[^\t]+Z\tstudio\z/

      assert {0, :stdio, "Connector revoked."} =
               Release.outcome(~w(connector revoke #{connector.id} --owner sam@example.com))

      assert Techat.Work.Connectors.authenticate(token) == :error
      assert {0, :stdio, ""} = Release.outcome(~w(connector list --owner sam@example.com))

      assert {1, :stderr, text} =
               Release.outcome(~w(connector revoke #{connector.id} --owner sam@example.com))

      assert text == "No connector #{connector.id} belongs to sam@example.com."
    end

    test "connector add refuses a guest, a bad name and an unknown or deactivated person" do
      guest = member_fixture(%{email: "gus@example.com"})
      {0, :stdio, _} = Release.outcome(~w(members guest --email gus@example.com))
      member_fixture(%{email: "kai@example.com"})
      {0, :stdio, _} = Release.outcome(~w(members deactivate --email kai@example.com))

      for email <- ["gus@example.com", "kai@example.com", "nobody@example.com"] do
        assert {1, :stderr, text} =
                 Release.outcome(~w(connector add --owner #{email} --name laptop))

        refute text =~ "\n"
        assert String.ends_with?(text, ".")
      end

      assert Techat.Repo.aggregate(Techat.Work.Connector, :count) == 0
      assert guest.id

      assert {1, :stderr, text} =
               Release.outcome(["connector", "add", "--owner", "sam@example.com", "--name", " "])

      assert text =~ "The connector was not made"
      refute text =~ "\n"

      # Another person's connector is not theirs to revoke.
      {0, :stdio, token} = Release.outcome(~w(connector add --owner sam@example.com --name a))
      {:ok, connector} = Techat.Work.Connectors.authenticate(token)
      member_fixture(%{email: "lee@example.com"})

      assert {1, :stderr, _} =
               Release.outcome(~w(connector revoke #{connector.id} --owner lee@example.com))

      assert {:ok, _} = Techat.Work.Connectors.authenticate(token)
    end

    test "a deactivated person is not made an owner, and an unknown email changes nothing" do
      member_fixture(%{email: "kai@example.com"})
      {0, :stdio, _} = Release.outcome(~w(members deactivate --email kai@example.com))

      assert {1, :stderr, text} = Release.outcome(~w(members owner --email kai@example.com))
      assert text =~ "deactivated"

      assert {1, :stderr, text} = Release.outcome(~w(members owner --email nobody@example.com))
      assert text =~ "No person"
    end
  end

  test "invite needs an owner first" do
    assert {1, :stderr, text} = Release.outcome(["invite"])
    assert text =~ "no active owner"
  end
end
