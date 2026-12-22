defmodule Techat.Push.SessionsTest do
  # A push device belongs to the session that turned it on (#88).
  use Techat.DataCase

  alias Techat.{Accounts, FakePush, Push}
  alias Techat.Accounts.{Admin, Scope}
  alias Techat.Push.Subscription

  setup do
    owner = owner_fixture(%{name: "Olive"})
    sam = member_fixture(%{name: "Sam"})
    %{owner: owner, sam: sam}
  end

  defp device(member, session) do
    params =
      FakePush.subscription_params(
        FakePush.browser(),
        "http://127.0.0.1:9/push/#{System.unique_integer([:positive])}"
      )

    put_push_allow_loopback()
    {:ok, device} = Push.subscribe(Scope.for_member(member), params, session)
    device
  end

  defp put_push_allow_loopback do
    previous = Application.get_env(:techat, Techat.Push)
    Application.put_env(:techat, Techat.Push, Keyword.merge(previous || [], allow_loopback: true))
    on_exit(fn -> Application.put_env(:techat, Techat.Push, previous) end)
  end

  defp exists?(device), do: Repo.get(Subscription, device.id) != nil

  test "ending one session removes only that session's device", %{sam: sam} do
    phone = Accounts.generate_session_token(sam)
    laptop = Accounts.generate_session_token(sam)
    on_phone = device(sam, phone)
    on_laptop = device(sam, laptop)

    Accounts.delete_session_token(phone)

    refute exists?(on_phone)
    assert exists?(on_laptop)
  end

  test "a session that has ended cannot turn notifications on", %{sam: sam} do
    token = Accounts.generate_session_token(sam)
    Accounts.delete_session_token(token)
    params = FakePush.subscription_params(FakePush.browser(), "http://127.0.0.1:9/push/ended")
    put_push_allow_loopback()
    assert Push.subscribe(Scope.for_member(sam), params, token) == {:error, :not_found}
  end

  test "a password change removes the other sessions' devices and keeps this one's", %{sam: sam} do
    here = Accounts.generate_session_token(sam)
    there = Accounts.generate_session_token(sam)
    kept = device(sam, here)
    gone = device(sam, there)
    old = device(sam, nil)

    {:ok, _} =
      Accounts.update_password(Scope.for_member(sam), here, %{
        "current_password" => valid_member_password(),
        "password" => "a brand new password"
      })

    assert exists?(kept)
    refute exists?(gone)
    # A device saved before devices had a session goes too: only this
    # session's browser may still be notified (#155).
    refute exists?(old)
  end

  test "a reset by link and a deactivation remove every device", %{owner: owner, sam: sam} do
    first = device(sam, Accounts.generate_session_token(sam))
    old = device(sam, nil)
    {:ok, encoded} = Admin.create_reset_token(Scope.for_member(owner), sam.id)
    {:ok, _} = Accounts.reset_password(encoded, %{"password" => "a brand new password"})
    refute exists?(first)
    refute exists?(old)

    second = device(sam, Accounts.generate_session_token(sam))
    {:ok, _} = Admin.deactivate_member(Scope.for_member(owner), sam.id)
    refute exists?(second)
  end
end
