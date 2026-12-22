defmodule Techat.AccountsTest do
  use Techat.DataCase

  alias Techat.Accounts
  alias Techat.Accounts.{Member, MemberToken, Scope, SignInLimiter}
  alias Techat.Accounts.Admin

  # The password hashing a call does, as `{digest, rounds, length}` for each
  # PBKDF2 hash it computes, read by tracing the one function every hash
  # goes through. Two calls that hash alike take as long, whatever the
  # machine is doing: no clock is compared (#126, #157).
  defp hash_work(fun) do
    Code.ensure_loaded!(Pbkdf2.Base)
    tracer = spawn_link(fn -> collect_hashes([]) end)
    :erlang.trace_pattern({Pbkdf2.Base, :create_hash, 5}, true, [:local])
    :erlang.trace(self(), true, [:call, {:tracer, tracer}])

    try do
      fun.()
    after
      :erlang.trace(self(), false, [:call])
    end

    # Sent after the trace messages, from the same process: it arrives last.
    send(tracer, {:done, self()})
    assert_receive {:hashes, hashes}
    hashes
  end

  defp collect_hashes(acc) do
    receive do
      {:trace, _, :call, {Pbkdf2.Base, :create_hash, [_password, _salt, digest, rounds, length]}} ->
        collect_hashes([{digest, rounds, length} | acc])

      {:done, test} ->
        send(test, {:hashes, Enum.reverse(acc)})
    end
  end

  describe "first run" do
    test "an install with no members needs setup, and the first owner ends it" do
      assert Accounts.setup_needed?()

      assert {:ok, %Member{role: "owner", kind: "person"} = owner} =
               Accounts.create_first_owner(valid_member_attributes(%{"name" => " Sam "}), :local)

      assert owner.name == "Sam"
      refute Accounts.setup_needed?()
    end

    test "once any member exists, no second owner is made" do
      member_fixture()

      assert {:error, :already_set_up} =
               Accounts.create_first_owner(valid_member_attributes(), :local)
    end

    test "checks name, email and a password of at least 12 characters" do
      assert {:error, changeset} =
               Accounts.create_first_owner(
                 %{
                   "name" => "",
                   "email" => "nope",
                   "password" => "short"
                 },
                 :local
               )

      assert %{
               name: ["Enter a name."],
               email: ["Use an email with an @ sign and no spaces."],
               password: ["Use at least 12 characters."]
             } = errors_on(changeset)

      assert Accounts.setup_needed?()
    end

    test "refuses control characters such as a null byte" do
      assert {:error, changeset} =
               Accounts.create_first_owner(valid_member_attributes(%{"name" => "Sam\0"}), :local)

      assert "Remove the control characters." in errors_on(changeset).name
    end

    test "a person needs a password: the database refuses one without" do
      assert_raise Ecto.ConstraintError, ~r/members_person_signs_in/, fn ->
        Repo.insert!(%Member{name: "No password", email: "np@example.com", kind: "person"})
      end
    end
  end

  describe "sign_in/3" do
    setup do
      %{member: member_fixture(%{"email" => "Sam@Example.com"})}
    end

    test "accepts the right email and password, in any case", %{member: member} do
      assert {:ok, %Member{id: id}} =
               Accounts.sign_in("sam@example.com", valid_member_password(), "127.0.0.1")

      assert id == member.id
    end

    test "a wrong password and an unknown email give the same answer" do
      assert {:error, :invalid} =
               Accounts.sign_in("sam@example.com", "wrong password!", "1.1.1.1")

      assert {:error, :invalid} =
               Accounts.sign_in("nobody@example.com", "wrong password!", "1.1.1.2")
    end

    test "a wrong email does the same hashing as a wrong password" do
      # Rounds other than the tests' one, so a dummy hash at another cost
      # than the stored one would show.
      Application.put_env(:pbkdf2_elixir, :rounds, 7)
      on_exit(fn -> Application.put_env(:pbkdf2_elixir, :rounds, 1) end)
      member_fixture(%{"email" => "slow@example.com"})

      known = hash_work(fn -> Accounts.sign_in("slow@example.com", "x", "1.1.1.3") end)
      unknown = hash_work(fn -> Accounts.sign_in("no@example.com", "x", "1.1.1.4") end)

      assert [{_digest, 7, _length}] = known
      assert unknown == known
    end

    test "a deactivated member with the right password gets the generic answer", %{member: member} do
      Repo.update_all(from(m in Member, where: m.id == ^member.id),
        set: [deactivated_at: DateTime.utc_now(:second)]
      )

      assert {:error, :invalid} =
               Accounts.sign_in("sam@example.com", valid_member_password(), "127.0.0.1")
    end

    test "a deactivated account does the same hashing as a wrong password" do
      Application.put_env(:pbkdf2_elixir, :rounds, 7)
      on_exit(fn -> Application.put_env(:pbkdf2_elixir, :rounds, 1) end)
      member = member_fixture(%{"email" => "gone@example.com"})
      member_fixture(%{"email" => "here@example.com"})

      Repo.update_all(from(m in Member, where: m.id == ^member.id),
        set: [deactivated_at: DateTime.utc_now(:second)]
      )

      gone =
        hash_work(fn ->
          Accounts.sign_in("gone@example.com", valid_member_password(), "1.1.2.1")
        end)

      wrong = hash_work(fn -> Accounts.sign_in("here@example.com", "wrong", "1.1.2.2") end)
      assert [{_digest, 7, _length}] = wrong
      assert gone == wrong
    end

    test "failures for one email from one address are limited there only" do
      for _ <- 1..11 do
        assert {:error, _} = Accounts.sign_in("sam@example.com", "nope", "10.0.0.1")
      end

      assert {:error, :rate_limited} =
               Accounts.sign_in("sam@example.com", valid_member_password(), "10.0.0.1")

      # A stranger's guesses do not lock the member out from their own address.
      assert {:ok, _} = Accounts.sign_in("SAM@example.com", valid_member_password(), "10.0.0.2")
    end

    test "wrong guesses made at once cannot pass the limit" do
      guess = fn i ->
        Task.async(fn -> Accounts.sign_in("sam@example.com", "wrong #{i}", "10.0.1.1") end)
      end

      slowly(fn ->
        results = 1..60 |> Enum.map(guess) |> Task.await_many(60_000)

        assert Enum.frequencies(results) == %{
                 {:error, :invalid} => 10,
                 {:error, :rate_limited} => 50
               }
      end)

      # What was refused was not counted, and the right password waits too.
      key = SignInLimiter.address_key("10.0.1.1")
      assert Techat.Limiter.count(SignInLimiter, key, SignInLimiter.window_seconds()) == 10

      assert {:error, :rate_limited} =
               Accounts.sign_in("sam@example.com", valid_member_password(), "10.0.1.1")
    end

    test "guesses at many emails at once cannot pass the address's limit" do
      slowly(fn ->
        results =
          1..80
          |> Enum.map(fn i ->
            Task.async(fn -> Accounts.sign_in("x#{i}@example.com", "nope", "10.0.1.2") end)
          end)
          |> Task.await_many(60_000)

        assert Enum.frequencies(results) == %{
                 {:error, :invalid} => 50,
                 {:error, :rate_limited} => 30
               }
      end)

      # An address at its limit adds no row for each email it tries.
      assert SignInLimiter.size() == 51
    end

    test "right passwords at once use up nothing of the address's limit" do
      for _ <- 1..15 do
        1..8
        |> Enum.map(fn _ ->
          Task.async(fn ->
            Accounts.sign_in("sam@example.com", valid_member_password(), "10.0.1.3")
          end)
        end)
        |> Task.await_many(60_000)
        |> Enum.each(&assert {:ok, _} = &1)
      end

      assert SignInLimiter.size() == 0
    end

    # Password checks that take long enough to overlap, as in production.
    defp slowly(fun) do
      Application.put_env(:pbkdf2_elixir, :rounds, 5_000)
      fun.()
    after
      Application.put_env(:pbkdf2_elixir, :rounds, 1)
    end

    test "only failures count, and a success clears that email's count from that address" do
      for _ <- 1..9, do: Accounts.sign_in("sam@example.com", "nope", "10.0.0.3")
      assert {:ok, _} = Accounts.sign_in("sam@example.com", valid_member_password(), "10.0.0.3")

      for _ <- 1..9, do: Accounts.sign_in("sam@example.com", "nope", "10.0.0.3")
      assert {:ok, _} = Accounts.sign_in("sam@example.com", valid_member_password(), "10.0.0.3")

      for _ <- 1..20 do
        assert {:ok, _} = Accounts.sign_in("sam@example.com", valid_member_password(), "10.0.0.4")
      end
    end

    test "a huge email is refused at once and stores no large term" do
      huge = String.duplicate("a", 900_000) <> "@example.com"
      assert {:error, :invalid} = Accounts.sign_in(huge, "x", "10.0.0.5")

      assert SignInLimiter.size() > 0

      for row <- :ets.tab2list(SignInLimiter) do
        assert :erlang.external_size(row) < 200
      end
    end

    test "the limiter table cannot pass its cap and its allowance" do
      Application.put_env(:techat, SignInLimiter, max_rows: 5, reserve_rows: 4)
      on_exit(fn -> Application.delete_env(:techat, SignInLimiter) end)

      results = for i <- 1..20, do: Accounts.sign_in("x#{i}@example.com", "nope", "10.1.0.#{i}")

      assert SignInLimiter.size() <= 9
      assert {:error, :rate_limited} in results
    end

    test "a full table: a pair that never failed still signs in, from a new address too" do
      Application.put_env(:techat, SignInLimiter, max_rows: 6, reserve_rows: 4)
      on_exit(fn -> Application.delete_env(:techat, SignInLimiter) end)

      # Someone fills the table in this window with failures from many places.
      for i <- 1..3, do: Accounts.sign_in("x#{i}@example.com", "nope", "10.2.0.#{i}")
      assert SignInLimiter.size() == 6

      # Nothing can be evicted (every row is this window's): a new address
      # with no account behind its guess is refused...
      assert {:error, :rate_limited} =
               Accounts.sign_in(String.duplicate("a", 200), "x", "10.2.9.9")

      # ...but a pair that has never failed is not, and its failure is counted.
      assert {:error, :invalid} = Accounts.sign_in("sam@example.com", "nope", "10.2.1.1")
      assert SignInLimiter.size() == 8
      assert {:ok, _} = Accounts.sign_in("sam@example.com", valid_member_password(), "10.2.1.2")
    end

    test "a full table evicts the oldest window's rows before refusing anyone" do
      Application.put_env(:techat, SignInLimiter, max_rows: 5, reserve_rows: 0)
      on_exit(fn -> Application.delete_env(:techat, SignInLimiter) end)

      # Five rows from the window before this one.
      previous = div(System.system_time(:second), SignInLimiter.window_seconds()) - 1

      for i <- 1..5,
          do:
            :ets.insert(SignInLimiter, {{SignInLimiter.address_key("10.3.0.#{i}"), previous}, 3})

      assert SignInLimiter.size() == 5

      assert {:error, :invalid} =
               Accounts.sign_in(String.duplicate("a", 200), "x", "10.3.9.9")

      assert SignInLimiter.size() == 1
      assert [{{{:address, "10.3.9.9"}, _}, 1}] = :ets.tab2list(SignInLimiter)
    end

    test "IPv6 addresses count by their /64; IPv4 by the single address" do
      for i <- 1..50 do
        host = Integer.to_string(i, 16)

        assert {:error, :invalid} =
                 Accounts.sign_in("x#{i}@example.com", "nope", "2001:db8:1:2::#{host}")
      end

      # Another address in the same /64 is over the limit; the next /64 is not.
      assert {:error, :rate_limited} =
               Accounts.sign_in(
                 "sam@example.com",
                 valid_member_password(),
                 "2001:db8:1:2:ffff::9"
               )

      assert {:ok, _} =
               Accounts.sign_in("sam@example.com", valid_member_password(), "2001:db8:1:3::1")

      assert SignInLimiter.address_key("2001:db8:1:2:aaaa:bbbb:cccc:dddd") ==
               SignInLimiter.address_key("2001:0db8:0001:0002::1")

      assert SignInLimiter.address_key("10.0.0.1") != SignInLimiter.address_key("10.0.0.2")
      # An IPv4 address written as IPv6 is that IPv4 address.
      assert SignInLimiter.address_key("::ffff:10.0.0.1") == SignInLimiter.address_key("10.0.0.1")
    end

    test "is limited per address, across emails" do
      for i <- 1..50 do
        assert {:error, :invalid} = Accounts.sign_in("x#{i}@example.com", "nope", "10.9.9.9")
      end

      assert {:error, :rate_limited} =
               Accounts.sign_in("sam@example.com", valid_member_password(), "10.9.9.9")

      assert {:ok, _} = Accounts.sign_in("sam@example.com", valid_member_password(), "10.9.9.8")
    end

    test "odd input is refused, not crashed on" do
      assert {:error, :invalid} = Accounts.sign_in(<<0xFF, 0xFE>>, "x", "1.2.3.4")
      assert {:error, :invalid} = Accounts.sign_in("a\0b@example.com", "x", "1.2.3.4")
      assert {:error, :invalid} = Accounts.sign_in(String.duplicate("a", 10_000), "x", "1.2.3.5")

      assert {:error, :invalid} =
               Accounts.sign_in("sam@example.com", String.duplicate("a", 10_000), "1.2.3.6")

      assert {:error, :invalid} = Accounts.sign_in(%{}, [], "1.2.3.7")
    end
  end

  describe "sessions" do
    test "a session lasts 30 days without use, and use keeps it alive" do
      member = member_fixture()
      token = Accounts.generate_session_token(member)
      assert {%Member{}, _} = Accounts.get_member_by_session_token(token)

      age_token(token, 29, :day)
      assert {%Member{}, _} = Accounts.get_member_by_session_token(token)
      Accounts.touch_session_token(token)

      age_token(token, 31, :day)
      assert nil == Accounts.get_member_by_session_token(token)
    end

    test "a deactivated member's session finds no one" do
      owner = owner_fixture()
      member = member_fixture()
      token = Accounts.generate_session_token(member)

      assert {:ok, _} = Admin.deactivate_member(Scope.for_member(owner), member.id)
      assert nil == Accounts.get_member_by_session_token(token)
    end
  end

  describe "own profile" do
    setup do
      member = member_fixture()
      %{member: member, scope: Scope.for_member(member)}
    end

    test "changes the name", %{scope: scope} do
      assert {:ok, %Member{name: "New Name"}} =
               Accounts.update_name(scope, %{"name" => "New Name"})

      assert {:error, changeset} = Accounts.update_name(scope, %{"name" => " "})
      assert "Enter a name." in errors_on(changeset).name
    end

    test "a name cannot hide or reorder text", %{scope: scope} do
      assert {:error, cs} = Accounts.update_name(scope, %{"name" => "\u200B\u200B"})
      assert "Enter a name." in errors_on(cs).name

      assert {:error, cs} = Accounts.update_name(scope, %{"name" => "\u202Eowner5 ecnalab"})
      assert "Remove the invisible direction marks." in errors_on(cs).name

      for mark <- ["\u202A", "\u2066", "\u2069", "\u200E", "\u200F", "\u061C"] do
        assert {:error, _} = Accounts.update_name(scope, %{"name" => "Sam#{mark}x"})
      end

      assert {:error, cs} = Accounts.update_name(scope, %{"name" => "\u200D\u200C"})
      assert errors_on(cs).name != []

      assert {:error, cs} = Accounts.update_name(scope, %{"name" => "..."})
      assert "Use at least one letter, digit or emoji." in errors_on(cs).name
    end

    test "zero-width characters are trimmed at the ends and kept inside", %{scope: scope} do
      assert {:ok, %{name: "Sam"}} =
               Accounts.update_name(scope, %{"name" => "\uFEFF\u200BSam\u200D\u200C"})

      family = "👨\u200D👩\u200D👧"
      assert {:ok, %{name: ^family}} = Accounts.update_name(scope, %{"name" => family})

      for name <- ["عبد\u200Cالله", "می\u200Cخواهم"] do
        assert {:ok, %{name: ^name}} = Accounts.update_name(scope, %{"name" => name})
      end
    end

    test "a new password needs the current one", %{scope: scope} do
      assert {:error, changeset} =
               Accounts.update_password(scope, nil, %{
                 "current_password" => "not my password",
                 "password" => "another long password"
               })

      assert "That is not your current password." in errors_on(changeset).current_password
    end

    test "a current password over 200 bytes is refused before it is hashed", %{
      member: member,
      scope: scope
    } do
      long = String.duplicate("é", 101)
      hash = Pbkdf2.hash_pwd_salt(long)
      member = Repo.update!(Ecto.Changeset.change(member, hashed_password: hash))

      for current <- [long, String.duplicate("a", 1_000_000)] do
        assert {:error, changeset} =
                 Accounts.update_password(%{scope | member: member}, nil, %{
                   "current_password" => current,
                   "password" => "another long password"
                 })

        assert "That is not your current password." in errors_on(changeset).current_password
      end
    end

    test "changing the password ends the other sessions, not this one", %{
      member: member,
      scope: scope
    } do
      this = Accounts.generate_session_token(member)
      other = Accounts.generate_session_token(member)
      Phoenix.PubSub.subscribe(Techat.PubSub, Accounts.session_topic(other))

      assert {:ok, _} =
               Accounts.update_password(scope, this, %{
                 "current_password" => valid_member_password(),
                 "password" => "another long password"
               })

      assert session_tokens(member) == [this]
      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}
      assert {:ok, _} = Accounts.sign_in(member.email, "another long password", "127.0.0.1")
    end
  end

  describe "password reset links" do
    setup do
      owner = owner_fixture()
      member = member_fixture()
      {:ok, token} = Admin.create_reset_token(Scope.for_member(owner), member.id)
      %{member: member, token: token}
    end

    test "only the hash is stored", %{member: member, token: token} do
      [stored] = Repo.all(from(t in MemberToken, where: t.member_id == ^member.id))
      {:ok, raw} = MemberToken.decode(token)
      assert stored.token == MemberToken.hash(raw)
      refute stored.token == raw
    end

    test "works once and ends every session", %{member: member, token: token} do
      session = Accounts.generate_session_token(member)
      Phoenix.PubSub.subscribe(Techat.PubSub, Accounts.session_topic(session))

      assert Accounts.get_member_by_reset_token(token).id == member.id
      assert {:ok, _} = Accounts.reset_password(token, %{"password" => "a brand new password"})
      assert session_tokens(member) == []
      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}

      assert {:error, :invalid_link} =
               Accounts.reset_password(token, %{"password" => "yet another password"})

      assert {:ok, _} = Accounts.sign_in(member.email, "a brand new password", "127.0.0.1")
    end

    test "stops working after 24 hours", %{token: token} do
      {:ok, raw} = MemberToken.decode(token)
      age_token(MemberToken.hash(raw), 25, :hour)

      assert nil == Accounts.get_member_by_reset_token(token)

      assert {:error, :invalid_link} =
               Accounts.reset_password(token, %{"password" => "a brand new password"})
    end

    test "a short password keeps the link usable", %{token: token} do
      assert {:error, %Ecto.Changeset{}} =
               Accounts.reset_password(token, %{"password" => "short"})

      assert {:ok, _} = Accounts.reset_password(token, %{"password" => "a brand new password"})
    end

    test "nonsense tokens are refused" do
      for bad <- [nil, "", "abc", "%%%", String.duplicate("A", 5000), 42] do
        assert nil == Accounts.get_member_by_reset_token(bad)
      end
    end
  end

  test "no code path sends email: there is no mailer" do
    refute Code.ensure_loaded?(Swoosh.Mailer)
    refute Code.ensure_loaded?(Techat.Mailer)

    sources = Path.wildcard("lib/**/*.{ex,heex}") |> Enum.map(&File.read!/1) |> Enum.join("\n")
    refute sources =~ ~r/Swoosh|Mailer|deliver_/
  end
end
