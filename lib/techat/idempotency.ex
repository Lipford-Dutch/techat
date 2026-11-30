defmodule Techat.Idempotency do
  @moduledoc """
  `Idempotency-Key` for an agent's creating requests: the same key from the
  same agent within a day returns the first result instead of doing the
  work twice, also when two requests with it arrive at once.

  The first request claims the key by inserting a row (a unique index on
  agent and key hash makes only one claim succeed), does the work, then
  writes the result's id into the row. A request that finds the key claimed
  waits a few seconds for that id. If the work fails, raises or exits, the
  claim is removed so a retry can try again; a claim still without a
  result after 30 seconds (its request died with the node) is taken
  over. Keys are stored as a SHA-256 hash.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}

  @keep_seconds 24 * 60 * 60
  @key_max 200
  @wait_steps 100
  @wait_step_ms 50
  @stale_seconds 30

  defmodule Key do
    @moduledoc false
    use Ecto.Schema

    schema "idempotency_keys" do
      field :agent_id, :integer
      field :key_hash, :binary
      field :kind, :string
      field :result_id, :integer
      timestamps(type: :utc_datetime, updated_at: false)
    end
  end

  @doc """
  Runs `fun` (which answers `{:ok, %{id: id}}` or `{:error, _}`) at most
  once per agent and `key` within a day. With no key it simply runs.
  Returns `{:ok, result}` the first time, `{:replay, id}` for a repeat,
  `{:error, :bad_key}` for a key that is not 1 to #{@key_max} printable
  ASCII characters, `{:error, :key_reused}` for a key first used for
  another `kind` of request, `{:error, :in_progress}` when the first
  request is still working after a few seconds, or `fun`'s own error.
  """
  def run(_scope, nil, _kind, fun), do: fun.()

  def run(%Scope{member: %Member{id: agent_id}}, key, kind, fun) when is_binary(kind) do
    if valid_key?(key) do
      hash = :crypto.hash(:sha256, key)
      forget_old(agent_id)
      claim_or_wait(agent_id, hash, kind, fun, 2)
    else
      {:error, :bad_key}
    end
  end

  defp claim_or_wait(_agent_id, _hash, _kind, _fun, 0), do: {:error, :in_progress}

  defp claim_or_wait(agent_id, hash, kind, fun, tries) do
    case claim(agent_id, hash, kind) do
      {:ok, id} ->
        run_claimed(id, fun)

      :taken ->
        case wait_for_result(agent_id, hash, @wait_steps) do
          {:done, ^kind, result_id} -> {:replay, result_id}
          {:done, _other, _} -> {:error, :key_reused}
          :gone -> claim_or_wait(agent_id, hash, kind, fun, tries - 1)
          :waiting -> {:error, :in_progress}
        end
    end
  end

  # Does the work for a claim. Anything but success removes the claim,
  # also when the work raises or exits (then the failure goes on up).
  defp run_claimed(id, fun) do
    result =
      try do
        fun.()
      catch
        kind, reason ->
          release(id)
          :erlang.raise(kind, reason, __STACKTRACE__)
      end

    case result do
      {:ok, %{id: result_id}} = ok ->
        Repo.update_all(from(k in Key, where: k.id == ^id), set: [result_id: result_id])
        ok

      error ->
        release(id)
        error
    end
  end

  defp release(id),
    do: Repo.delete_all(from(k in Key, where: k.id == ^id and is_nil(k.result_id)))

  defp claim(agent_id, hash, kind) do
    now = DateTime.utc_now(:second)

    case Repo.insert_all(
           Key,
           [%{agent_id: agent_id, key_hash: hash, kind: kind, inserted_at: now}],
           on_conflict: :nothing,
           conflict_target: [:agent_id, :key_hash],
           returning: [:id]
         ) do
      {1, [%{id: id}]} -> {:ok, id}
      {0, _} -> :taken
    end
  end

  defp wait_for_result(_agent_id, _hash, 0), do: :waiting

  defp wait_for_result(agent_id, hash, steps) do
    case Repo.one(from(k in Key, where: k.agent_id == ^agent_id and k.key_hash == ^hash)) do
      nil ->
        :gone

      %Key{result_id: id, kind: kind} when is_integer(id) ->
        {:done, kind, id}

      %Key{id: id} = key when steps == @wait_steps ->
        # A claim left with no result long ago is taken over.
        if stale?(key) do
          release(id)
          :gone
        else
          Process.sleep(@wait_step_ms)
          wait_for_result(agent_id, hash, steps - 1)
        end

      %Key{} ->
        Process.sleep(@wait_step_ms)
        wait_for_result(agent_id, hash, steps - 1)
    end
  end

  defp stale?(%Key{inserted_at: at}),
    do: DateTime.diff(DateTime.utc_now(), at) > @stale_seconds

  defp forget_old(agent_id) do
    cutoff = DateTime.add(DateTime.utc_now(:second), -@keep_seconds, :second)
    Repo.delete_all(from(k in Key, where: k.agent_id == ^agent_id and k.inserted_at < ^cutoff))
  end

  defp valid_key?(key) when is_binary(key) and byte_size(key) in 1..@key_max,
    do: key =~ ~r/\A[\x21-\x7E]+\z/

  defp valid_key?(_), do: false
end
