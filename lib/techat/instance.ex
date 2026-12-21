defmodule Techat.Instance do
  @moduledoc """
  Install-wide settings kept in SQLite (`instance_settings`, one row per
  key), so they travel with a backup and survive restarts:

    * `instance_id`: a durable random id (`inst_` and 24 base58
      characters), made by the migration that added the table. It names this
      install to sibling apps (`/.well-known/techat.json`) and in every
      outbound webhook, and says nothing about anyone.
    * `outbound_paused`: when `"true"`, techat sends no outbound webhooks
      and no push notifications. `techatctl restore` sets it, so a restored
      or staging copy never fires live webhooks into the apps the original
      talks to, nor notifies the original's devices, until an owner resumes
      them on `/admin` or with `techatctl outbound resume`.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo

  @doc "This install's durable id, `inst_...`; made once if it is missing."
  def instance_id do
    case get("instance_id") do
      nil ->
        put("instance_id", "inst_" <> Techat.Base58Token.random(24), on_conflict: :nothing)
        get("instance_id")

      id ->
        id
    end
  end

  @doc "True while outbound deliveries are paused."
  def outbound_paused?, do: get("outbound_paused") == "true"

  @doc """
  Why and since when outbound deliveries are paused, as
  `%{paused: boolean, reason: string | nil, since: DateTime | nil}`.
  """
  def outbound_status do
    rows =
      Repo.all(
        from(s in "instance_settings",
          where: s.key in ["outbound_paused", "outbound_paused_reason"],
          select: {s.key, s.value, type(s.updated_at, :utc_datetime)}
        )
      )
      |> Map.new(fn {k, v, at} -> {k, {v, at}} end)

    case rows do
      %{"outbound_paused" => {"true", at}} ->
        %{
          paused: true,
          reason: rows |> Map.get("outbound_paused_reason", {nil, nil}) |> elem(0),
          since: at
        }

      _ ->
        %{paused: false, reason: nil, since: nil}
    end
  end

  @doc "Pauses outbound deliveries; `reason` is `\"restore\"` or `\"manual\"`."
  def pause_outbound(reason \\ "manual") when reason in ["restore", "manual"] do
    Repo.transact(fn ->
      put("outbound_paused", "true")
      put("outbound_paused_reason", reason)
      {:ok, :paused}
    end)

    broadcast()
    :ok
  end

  @doc "Resumes outbound deliveries."
  def resume_outbound do
    Repo.delete_all(
      from(s in "instance_settings",
        where: s.key in ["outbound_paused", "outbound_paused_reason"]
      )
    )

    broadcast()
    :ok
  end

  @doc false
  def topic, do: "instance"

  defp broadcast do
    if Process.whereis(Techat.PubSub),
      do: Phoenix.PubSub.broadcast(Techat.PubSub, topic(), :outbound_changed)
  end

  defp get(key) do
    Repo.one(from(s in "instance_settings", where: s.key == ^key, select: s.value))
  end

  defp put(key, value, opts \\ []) do
    conflict = Keyword.get(opts, :on_conflict, {:replace, [:value, :updated_at]})

    Repo.insert_all(
      "instance_settings",
      [%{key: key, value: value, updated_at: DateTime.utc_now(:second)}],
      on_conflict: conflict,
      conflict_target: :key
    )
  end
end
