defmodule Techat.Link do
  @moduledoc "Link v1 pairing, direction-specific grants and connection lifecycle."
  import Ecto.Query
  alias Techat.{Base58Token, Instance, Repo}
  alias Techat.Link.{Code, Connection, Contract, Delivery, HTTP}
  alias Techat.Webhooks.{Signature, Target}

  def scopes, do: ~w(previews:read events:read events:write)
  def origin, do: TechatWeb.Endpoint.url()
  def now, do: DateTime.utc_now() |> DateTime.to_iso8601()

  def room_topic(room_id), do: "links:room:#{room_id}"
  def admin_topic, do: "links:admin"

  def identity,
    do: %{
      "app" => "techat",
      "version" => Techat.Release.version(),
      "instance_id" => Instance.instance_id()
    }

  def discovery,
    do:
      Map.merge(identity(), %{
        "protocol" => "link/v1",
        "endpoints" => %{"link" => "/api/link/v1", "mcp" => "/mcp"}
      })

  def errors do
    failed =
      Repo.all(
        from d in Delivery,
          where: not is_nil(d.error),
          order_by: d.id,
          select: {d.connection_id, d.id, d.error, d.attempted_at}
      )
      |> Enum.reduce(%{}, fn {cid, id, error, at}, acc ->
        Map.put(acc, cid, %{id: id, error: error, at: at})
      end)

    succeeded =
      Repo.all(
        from d in Delivery,
          where: is_nil(d.error) and is_nil(d.due) and d.attempts > 0,
          group_by: d.connection_id,
          select: {d.connection_id, max(d.id)}
      )
      |> Map.new()

    push_times =
      Repo.all(
        from c in Connection,
          where: not is_nil(c.last_push_at),
          select: {c.id, c.last_push_at}
      )
      |> Map.new()

    for {cid, %{id: fid, error: error, at: at}} <- failed,
        (succeeded[cid] || 0) < fid,
        newer_than_push?(at, push_times[cid]),
        into: %{} do
      {cid, %{error: error, at: at}}
    end
  end

  defp newer_than_push?(_at, nil), do: true
  defp newer_than_push?(nil, _push_at), do: false
  defp newer_than_push?(at, push_at), do: at > push_at

  def list, do: Repo.all(from c in Connection, where: c.status != "revoked")

  def changed(result) do
    Phoenix.PubSub.broadcast(Techat.PubSub, "links", :links_changed)
    result
  end

  def admin_changed(result) do
    Phoenix.PubSub.broadcast(Techat.PubSub, admin_topic(), :links_changed)
    result
  end

  def room_changed(room_id, result) do
    Phoenix.PubSub.broadcast(Techat.PubSub, room_topic(room_id), :links_changed)
    result
  end

  def room_refreshed(room_id, result) do
    Phoenix.PubSub.broadcast(Techat.PubSub, room_topic(room_id), :links_refreshed)
    result
  end

  defp pairing_code_used(digest) do
    Phoenix.PubSub.broadcast(Techat.PubSub, admin_topic(), {:pairing_code_used, digest})
  end

  def mint(private, grants) do
    Repo.delete_all(from p in Code, where: p.expires <= ^System.system_time(:second))
    code = "ldpair_" <> Base58Token.random(24)

    Repo.insert!(%Code{
      digest: Base58Token.digest(code),
      private: private,
      scopes: %{"to" => grants},
      expires: System.system_time(:second) + 600,
      attempts: 0
    })

    code
  end

  defp offer(grants) do
    %{
      "protocol" => "link/v1",
      "peer" =>
        Map.merge(identity(), %{"origin" => origin(), "receives_push" => "events:write" in grants}),
      "credentials" => %{
        "token" => "ldlink_" <> Base58Token.random(43),
        "signing_secret" => Signature.new_secret()
      },
      "scopes" => grants
    }
  end

  def pair(%{"code" => code} = request) when is_binary(code) do
    digest = Base58Token.digest(code)
    now = System.system_time(:second)
    query = from p in Code, where: p.digest == ^digest and p.expires > ^now and p.attempts < 5

    case Repo.one(query) do
      nil ->
        :pairing_code_invalid

      p ->
        with :ok <- validate(request, "pair-request", p.private),
             local = offer(p.scopes["to"]),
             true <- Contract.valid?("pair-request", Map.put(local, "code", code)) do
          Repo.transact(fn ->
            with {1, _} <-
                   Repo.delete_all(
                     from row in query, where: row.expires > ^System.system_time(:second)
                   ),
                 {:ok, c} <- save(local, request, p.private) do
              {:ok, Map.merge(local, %{"connection_id" => c.key, "created_at" => c.created_at})}
            else
              {0, _} -> {:error, :pairing_code_invalid}
              _ -> {:error, :invalid_request}
            end
          end)
          |> case do
            {:ok, _} = ok ->
              pairing_code_used(digest)
              changed(ok)

            {:error, e} ->
              e
          end
        else
          e ->
            Repo.update_all(query, inc: [attempts: 1])
            # The protocol has one code for a refused address.
            if e in [:address_not_allowed, :address_blocked],
              do: :address_not_allowed,
              else: :invalid_request
        end
    end
  end

  def pair(_), do: :pairing_code_invalid

  def connect(origin, code, private, grants) do
    origin = if is_binary(origin), do: String.trim(origin), else: origin
    code = if is_binary(code), do: String.trim(code), else: code
    local = Map.put(offer(grants), "code", code)

    with :ok <- check_origin(origin),
         :ok <- check_pair_request(local),
         {:ok, d} <- discover(origin, private),
         :ok <- check_not_connected(d["instance_id"]),
         {:ok, r} <- send_pair(origin, private, local),
         :ok <- validate_pair_response(r, d, origin, private),
         {:ok, c} <- save_connection(local, r, private) do
      if confirmed?(c) do
        changed(:ok)
      else
        change(c, "paused", "unconfirmed")
        {:error, :unconfirmed}
      end
    end
  end

  defp check_origin(origin) do
    if valid_origin?(origin), do: :ok, else: {:error, :invalid_address}
  end

  defp check_pair_request(local) do
    if Contract.valid?("pair-request", local), do: :ok, else: {:error, :pairing_code_invalid}
  end

  defp discover(origin, private) do
    case HTTP.request(origin, private, "GET", "/.well-known/lipford-dutch.json", [], nil) do
      {:ok, 200, d} ->
        if Contract.valid?("discovery", d), do: {:ok, d}, else: {:error, :invalid_address}

      {:error, reason} when reason in [:address_not_allowed, :address_blocked] ->
        {:error, reason}

      {:error, :unreachable} ->
        {:error, :unreachable}

      _ ->
        {:error, :invalid_address}
    end
  end

  defp check_not_connected(nil), do: :ok

  defp check_not_connected(instance_id) do
    if Repo.exists?(
         from c in Connection,
           where: c.instance_id == ^instance_id and c.status != "revoked"
       ) do
      {:error, :already_connected}
    else
      :ok
    end
  end

  defp send_pair(origin, private, local) do
    case HTTP.request(origin, private, "POST", "/api/link/v1/pair", [], Jason.encode!(local)) do
      {:ok, 201, r} ->
        {:ok, r}

      {:error, reason} when reason in [:address_not_allowed, :address_blocked] ->
        {:error, reason}

      {:error, :unreachable} ->
        {:error, :unreachable}

      # The other app refused this one's address; no setting here changes that.
      {:error, 403, %{code: "address_not_allowed"}} ->
        {:error, :peer_refused_address}

      {:error, _, %{code: "pairing_code_invalid"}} ->
        {:error, :pairing_code_invalid}

      {:error, n, _} when n in [400, 401, 403] ->
        {:error, :pairing_code_invalid}

      _ ->
        {:error, :unreachable}
    end
  end

  defp validate_pair_response(r, d, origin, private) do
    case validate(r, "pair-response", private) do
      :ok ->
        if r["peer"]["origin"] == origin and r["peer"]["app"] == d["app"] and
             d["instance_id"] in [nil, r["peer"]["instance_id"]] do
          :ok
        else
          {:error, :invalid_address}
        end

      :already_connected ->
        {:error, :already_connected}

      reason when reason in [:address_not_allowed, :address_blocked] ->
        {:error, reason}

      _ ->
        {:error, :invalid_request}
    end
  end

  defp save_connection(local, r, private) do
    case save(local, r, private) do
      {:ok, c} -> {:ok, c}
      {:error, _} -> {:error, :already_connected}
    end
  end

  defp valid_origin?(s) when is_binary(s),
    do:
      Regex.match?(
        ~r"\A(?:https://[a-z0-9.-]+|http://(?:localhost|127\.0\.0\.1|\[::1\]))(?::[0-9]{1,5})?\z",
        s
      )

  defp valid_origin?(_), do: false

  defp validate(r, schema, private) do
    with true <- Contract.valid?(schema, r),
         peer = r["peer"],
         true <- peer["instance_id"] != Instance.instance_id(),
         :ok <- check_not_connected(peer["instance_id"]),
         "whsec_" <> encoded <- r["credentials"]["signing_secret"],
         {:ok, key} when byte_size(key) in 24..64 <- Base.decode64(encoded),
         true <- valid_origin?(peer["origin"]) do
      checks =
        for origin <- [peer["origin"], peer["server_origin"]],
            origin,
            do: Target.check(origin, private)

      cond do
        {:error, :blocked_address} in checks -> :address_blocked
        not private and peer["server_origin"] != nil -> :address_not_allowed
        Enum.all?(checks, &match?({:ok, _}, &1)) -> :ok
        true -> :address_not_allowed
      end
    else
      {:error, :already_connected} -> :already_connected
      _ -> :invalid_request
    end
  end

  defp save(local, r, private) do
    creds = local["credentials"]
    key = "conn_" <> Base58Token.random(24)

    encrypted =
      Plug.Crypto.encrypt(
        TechatWeb.Endpoint.config(:secret_key_base),
        "link/v1/" <> key,
        {creds["signing_secret"], r["credentials"]}
      )

    %Connection{
      key: key,
      instance_id: r["peer"]["instance_id"],
      peer: r["peer"],
      private: private,
      granted: %{"granted_to_peer" => local["scopes"], "granted_by_peer" => r["scopes"]},
      digest: Base58Token.digest(creds["token"]),
      encrypted: encrypted,
      status: "active",
      created_at: now(),
      updated_at: now()
    }
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.unique_constraint(:instance_id)
    |> Repo.insert()
  end

  def secrets(c),
    do:
      Plug.Crypto.decrypt(
        TechatWeb.Endpoint.config(:secret_key_base),
        "link/v1/" <> c.key,
        c.encrypted,
        max_age: :infinity
      )

  def auth(header) do
    case Techat.Bearer.token(header) do
      {:ok, "ldlink_" <> _ = token} -> Repo.get_by(Connection, digest: Base58Token.digest(token))
      _ -> nil
    end
  end

  def granted?(c, scope), do: scope in c.granted["granted_by_peer"]

  def call(c, method, path, body \\ nil, headers \\ []) do
    # Recheck at dispatch, since an asynchronous refresh may hold an old snapshot.
    current = Repo.get!(Connection, c.id)

    lifecycle =
      path == "/api/link/v1/connection" and
        ((method == "GET" and current.status == "paused") or
           (method == "DELETE" and current.status == "revoked" and not is_nil(current.retry_at)))

    with true <- current.status == "active" or lifecycle,
         {:ok, {_, creds}} <- secrets(current) do
      HTTP.request(
        c.peer["server_origin"] || c.peer["origin"],
        c.private,
        method,
        path,
        [{"authorization", "Bearer " <> creds["token"]} | headers],
        body
      )
    end
  end

  def document(c) do
    wire_reason = if c.reason == "unconfirmed", do: "delivery_failures", else: c.reason

    %{
      "protocol" => "link/v1",
      "local" => identity(),
      "peer" => c.peer,
      "scopes" => c.granted,
      "id" => c.key,
      "status" => c.status,
      "status_reason" => wire_reason,
      "created_at" => c.created_at,
      "updated_at" => c.updated_at
    }
    |> Map.merge(
      case c.status do
        "paused" -> %{"paused_at" => c.paused_at}
        "revoked" -> %{"revoked_at" => c.updated_at}
        _ -> %{}
      end
    )
  end

  defp confirmed?(c) do
    with {:ok, 200, r} <- call(c, "GET", "/api/link/v1/connection"),
         true <- Contract.valid?("connection", r) do
      r["status"] in ["active", "paused"] and r["local"]["instance_id"] == c.instance_id and
        r["peer"]["instance_id"] == Instance.instance_id()
    else
      _ -> false
    end
  end

  def manage(key, action) do
    case {Repo.get_by(Connection, key: key), action} do
      {%{status: "active"} = c, "pause"} ->
        change(c, "paused", "owner")

      {%{status: "paused"} = c, "resume"} ->
        if confirmed?(c), do: change(c, "active", nil), else: :error

      {%{status: s} = c, a} when s != "revoked" and a in ["forget", "disconnect"] ->
        revoke(c, "owner", a == "disconnect")

      _ ->
        :error
    end
  end

  defp change(c, status, reason) do
    {n, _} =
      Repo.update_all(from(x in Connection, where: x.id == ^c.id and x.status == ^c.status),
        set: [
          status: status,
          reason: reason,
          updated_at: now(),
          paused_at: if(status == "paused", do: now())
        ]
      )

    if n == 1, do: changed(:ok), else: :error
  end

  def revoke(c, reason, notify \\ false) do
    time = System.system_time(:second)

    {_, [row]} =
      Repo.update_all(from(x in Connection, where: x.id == ^c.id, select: x),
        set: [
          status: "revoked",
          reason: reason,
          updated_at: now(),
          paused_at: nil,
          encrypted: if(notify, do: c.encrypted),
          retry_at: if(notify, do: time),
          retry_until: if(notify, do: time + 86400)
        ]
      )

    changed(row)
  end

  def pause_restored do
    Repo.update_all(from(c in Connection, where: c.status != "revoked"),
      set: [status: "paused", reason: "restore", paused_at: now(), updated_at: now()]
    )

    Repo.update_all(from(c in Connection, where: c.status == "revoked"),
      set: [encrypted: nil, retry_at: nil]
    )

    Repo.delete_all(Code)
  end
end
