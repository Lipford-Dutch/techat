defmodule Techat.Accounts.OwnerRaceTest do
  # Writes for real, outside the SQL sandbox, so each owner acts on its own
  # database connection, as two browser tabs on two machines would. The
  # sandbox shares one connection, which would line the requests up anyway.
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias Techat.Repo
  alias Techat.Accounts.{Admin, Member, Scope}

  @rounds 15

  test "two owners taking the role from each other at the same moment never leave none" do
    Sandbox.unboxed_run(Repo, fn ->
      refute Repo.exists?(Member), "this test needs an empty database"

      try do
        for _round <- 1..@rounds do
          a = Techat.AccountsFixtures.owner_fixture()
          b = Techat.AccountsFixtures.owner_fixture()

          results = at_once([{a, b}, {b, a}], &Admin.remove_owner(Scope.for_member(&1), &2.id))

          assert Enum.count(results, &match?({:ok, _}, &1)) == 1
          # The other was no longer an owner when its turn came, or was the last.
          assert Enum.count(results, &(&1 in [{:error, :not_found}, {:error, :last_owner}])) == 1
          assert [_] = active_owners()
          Repo.delete_all(Member)
        end
      after
        Repo.delete_all(Member)
      end
    end)
  end

  test "an owner deactivated while demoting the other never leaves none" do
    Sandbox.unboxed_run(Repo, fn ->
      refute Repo.exists?(Member), "this test needs an empty database"

      try do
        for _round <- 1..@rounds do
          a = Techat.AccountsFixtures.owner_fixture()
          b = Techat.AccountsFixtures.owner_fixture()

          at_once([{a, b}, {b, a}], fn
            ^a, target -> Admin.deactivate_member(Scope.for_member(a), target.id)
            ^b, target -> Admin.remove_owner(Scope.for_member(b), target.id)
          end)

          assert [_] = active_owners()
          Repo.delete_all(Member)
        end
      after
        Repo.delete_all(Member)
      end
    end)
  end

  test "two owners deactivating each other leave one active" do
    with_owners(2, fn [a, b] ->
      results = at_once([{a, b}, {b, a}], &Admin.deactivate_member(Scope.for_member(&1), &2.id))
      assert Enum.count(results, &match?({:ok, _}, &1)) == 1
      assert Enum.count(results, &(&1 == {:error, :not_found})) == 1
      assert [_] = active_owners()
    end)
  end

  test "three owners each demoting the next leave at least one active" do
    with_owners(3, fn [a, b, c] ->
      results =
        at_once([{a, b}, {b, c}, {c, a}], &Admin.remove_owner(Scope.for_member(&1), &2.id))

      demoted = Enum.count(results, &match?({:ok, %Member{role: "member"}}, &1))
      assert demoted in 1..2
      assert length(active_owners()) == 3 - demoted
    end)
  end

  defp with_owners(n, exercise) do
    Sandbox.unboxed_run(Repo, fn ->
      refute Repo.exists?(Member), "this test needs an empty database"

      try do
        exercise.(for _ <- 1..n, do: Techat.AccountsFixtures.owner_fixture())
      after
        Repo.delete_all(Member)
      end
    end)
  end

  # Runs `fun.(actor, target)` for each pair in its own process with its own
  # connection, released together.
  defp at_once(pairs, fun) do
    parent = self()

    tasks =
      for {actor, target} <- pairs do
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            send(parent, {:ready, self()})

            receive do
              :go -> fun.(actor, target)
            end
          end)
        end)
      end

    pids = for _ <- tasks, do: receive(do: ({:ready, pid} -> pid))
    Enum.each(pids, &send(&1, :go))
    Enum.map(tasks, &Task.await(&1, 15_000))
  end

  defp active_owners,
    do: Repo.all(from(m in Member, where: m.role == "owner" and is_nil(m.deactivated_at)))
end
