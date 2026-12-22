defmodule Techat.Accounts.SetupCodeTest do
  # First run from anywhere but this machine asks for a one-time setup code (#88).
  use Techat.DataCase

  alias Techat.{Accounts, Release, Repo}
  alias Techat.Accounts.{Member, SetupCode, SignInLimiter}

  setup do
    SignInLimiter.reset()
    :ok
  end

  defp stored_hash do
    Repo.one(from(s in "instance_settings", where: s.key == "setup_code_hash", select: s.value))
  end

  defp attrs, do: valid_member_attributes(%{"name" => "First Owner"})

  test "a code is random, at least 128 bits, and kept only as a hash" do
    code = SetupCode.new!()
    other = SetupCode.new!()
    plain = String.replace(code, "-", "")

    assert byte_size(plain) == 24
    assert plain =~ ~r/\A[1-9A-HJ-NP-Za-km-z]+\z/
    assert code != other
    refute stored_hash() =~ plain

    assert stored_hash() ==
             Base.encode16(:crypto.hash(:sha256, String.replace(other, "-", "")), case: :lower)

    # A new code replaces the last one.
    refute SetupCode.valid?(code)
    assert SetupCode.valid?(other)
  end

  test "away from this machine the owner needs the code, which is gone once the owner exists" do
    code = SetupCode.new!()

    assert {:error, :setup_code} =
             Accounts.create_first_owner(attrs(), {:code, "wrong", "203.0.113.9"})

    assert {:error, :setup_code} =
             Accounts.create_first_owner(attrs(), {:code, nil, "203.0.113.9"})

    assert Repo.all(Member) == []

    # Typed with spaces, dashes or in pieces, the code still counts.
    spaced = code |> String.replace("-", " ") |> then(&(" " <> &1 <> " "))
    assert {:ok, _owner} = Accounts.create_first_owner(attrs(), {:code, spaced, "203.0.113.9"})
    assert stored_hash() == nil
    refute SetupCode.valid?(code)
  end

  test "with no code made, no code is right" do
    assert {:error, :setup_code} =
             Accounts.create_first_owner(attrs(), {:code, "", "203.0.113.9"})
  end

  test "guesses are limited per address, through the sign-in limiter" do
    code = SetupCode.new!()

    for _ <- 1..10 do
      assert {:error, :setup_code} =
               Accounts.create_first_owner(attrs(), {:code, "guess", "203.0.113.9"})
    end

    assert {:error, :rate_limited} =
             Accounts.create_first_owner(attrs(), {:code, code, "203.0.113.9"})

    # Another address is counted on its own.
    assert {:ok, _} = Accounts.create_first_owner(attrs(), {:code, code, "198.51.100.7"})
  end

  test "this machine needs no code" do
    SetupCode.new!()
    assert {:ok, _} = Accounts.create_first_owner(attrs(), :local)
    assert stored_hash() == nil
  end

  test "techatctl setup-code prints a new code while there is no owner, and refuses after" do
    first_line = fn text -> text |> String.split("\n") |> hd() end

    assert {0, :stdio, text} = Release.outcome(["setup-code"])
    assert SetupCode.valid?(first_line.(text))
    # It says how long the code lasts: until the server next starts.
    assert text =~ "works until the server next starts"
    assert text =~ "the server prints a new one to its log at each start while there is no owner"

    assert {0, :stdio, again} = Release.outcome(["setup-code"])
    refute SetupCode.valid?(first_line.(text))
    assert SetupCode.valid?(first_line.(again))

    owner_fixture()
    assert {1, :stderr, refusal} = Release.outcome(["setup-code"])
    assert refusal =~ "already has an owner"
  end

  test "at start, a server with no owner logs a new code; with an owner it logs nothing" do
    log = ExUnit.CaptureLog.capture_log(fn -> SetupCode.announce(false) end)
    [_, code] = Regex.run(~r/setup code: ([1-9A-Za-z-]+)/, log)
    assert SetupCode.valid?(code)
    assert log =~ "techatctl setup-code"

    owner_fixture()
    assert ExUnit.CaptureLog.capture_log(fn -> SetupCode.announce(false) end) == ""
  end

  test "a server only this computer can reach, asking it no code, makes none and says so" do
    log = ExUnit.CaptureLog.capture_log(fn -> SetupCode.announce(true) end)
    assert log =~ "techat has no owner yet. Open techat on this computer."
    refute log =~ "setup code"
    assert stored_hash() == nil
  end

  test "only local setup on a loopback address counts as this computer only" do
    endpoint = Application.get_env(:techat, TechatWeb.Endpoint)
    local_setup = Application.get_env(:techat, :local_setup)

    on_exit(fn ->
      Application.put_env(:techat, TechatWeb.Endpoint, endpoint)
      Application.put_env(:techat, :local_setup, local_setup)
    end)

    for {local_setup, ip, expected} <- [
          {true, {127, 0, 0, 1}, true},
          {true, {0, 0, 0, 0, 0, 0, 0, 1}, true},
          {true, {0, 0, 0, 0, 0, 0, 0, 0}, false},
          {true, {192, 168, 1, 4}, false},
          {false, {127, 0, 0, 1}, false}
        ] do
      Application.put_env(:techat, :local_setup, local_setup)

      Application.put_env(
        :techat,
        TechatWeb.Endpoint,
        Keyword.put(endpoint, :http, Keyword.put(endpoint[:http] || [], :ip, ip))
      )

      assert SetupCode.local_only?() == expected, inspect({local_setup, ip})
    end
  end
end
