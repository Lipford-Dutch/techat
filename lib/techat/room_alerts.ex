defmodule Techat.RoomAlerts do
  @moduledoc """
  Inbound room alerts: a sibling app (onq, rapport, datum, penciled, or
  anything that speaks Standard Webhooks) posts a small structured alert to
  `POST /hooks/alerts/:id` and it appears in the room as a calm message.
  Off until an owner makes an endpoint for a room on `/admin`.

  Each endpoint posts as its own agent member of the room, made with it and
  owned by the owner who made it, so an alert goes through the same rules
  and room access as any message, and removing the endpoint revokes the
  agent. A request is accepted when it carries a valid Standard Webhooks
  signature (`webhook-id`, `webhook-timestamp` within five minutes,
  `webhook-signature`) made with the endpoint's secret, or the endpoint's
  `tch_` token as `Authorization: Bearer`. A `webhook-id` seen before for
  the same endpoint is accepted again without posting twice.

  The JSON body is an alert, or a Standard Webhooks envelope with the alert
  under `data`:

      {"source": "onq", "title": "Deploy failed", "severity": "warning",
       "body": "Stopped at step 3.", "url": "https://onq.example/runs/42",
       "fields": {"Service": "api"}}

  Only `title` is required.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Admin, Agents, Member, Scope}
  alias Techat.Chat.Room
  alias Techat.RoomAlerts.Hook
  alias Techat.Webhooks.Signature

  @max_hooks 50
  @severities %{
    "info" => "Note",
    "warning" => "Warning",
    "critical" => "Critical",
    "resolved" => "Resolved"
  }
  @known_sources ~w(onq rapport datum penciled)

  @doc "The sources techat names in an alert's link; others are shown as sent."
  def known_sources, do: @known_sources

  @doc "Every endpoint, newest first, for an active owner; else `[]`."
  def list_hooks(scope) do
    if Admin.owner?(scope) do
      from(h in Hook, order_by: [desc: h.id], preload: [:room, agent: :owner])
      |> Repo.all()
      |> Enum.map(&%{&1 | broken_reason: broken_reason(&1)})
    else
      []
    end
  end

  @doc "Map of `agent_id => hook` (with `:room` preloaded) for the given agent ids."
  def hooks_by_agent_ids([]), do: %{}

  def hooks_by_agent_ids(agent_ids) when is_list(agent_ids) do
    from(h in Hook, where: h.agent_id in ^agent_ids, preload: [:room])
    |> Repo.all()
    |> Map.new(&{&1.agent_id, &1})
  end

  @doc "The room alert hook owned by `agent_id` (with `:room` preloaded), or nil."
  def hook_for_agent(agent_id) do
    from(h in Hook, where: h.agent_id == ^agent_id, preload: [:room])
    |> Repo.one()
  end

  @doc "Why this endpoint cannot post alerts right now (for `/admin`), or nil when healthy."
  def broken_reason(%Hook{} = hook) do
    case health_error(hook) do
      nil ->
        nil

      :agent_revoked ->
        "This endpoint's agent was revoked. Remove this endpoint and make a new one."

      :room_archived ->
        "This room is archived, so alerts cannot be posted."

      :owner_deactivated ->
        "The owner who made this endpoint was deactivated. Remove it and make a new one."

      :not_in_room ->
        "This endpoint's agent is no longer in the room. Remove this endpoint and make a new one."

      {:owner_not_in_room, name} ->
        "This endpoint's agent is no longer in the room, because its owner, #{name}, is not in it. " <>
          "Remove this endpoint and make a new one."
    end
  end

  defp api_broken_reason(%Hook{} = hook) do
    case health_error(hook) do
      nil -> nil
      :agent_revoked -> "This endpoint's agent was revoked."
      :room_archived -> "This room is archived, so alerts cannot be posted."
      :owner_deactivated -> "The owner who made this endpoint was deactivated."
      :not_in_room -> "This endpoint's agent is no longer in the room."
      {:owner_not_in_room, _} -> "This endpoint's agent is no longer in the room."
    end
  end

  defp health_error(%Hook{agent: agent, room: room}) do
    cond do
      is_nil(agent) or not is_nil(agent.deactivated_at) ->
        :agent_revoked

      is_nil(room) or not is_nil(room.archived_at) ->
        :room_archived

      is_nil(agent.owner) or not is_nil(agent.owner.deactivated_at) ->
        :owner_deactivated

      Techat.Chat.Access.check_post(Scope.for_member(agent), room) == :ok ->
        nil

      # Its owner is not in the room: they left it, or the endpoint passed
      # to them with the owner role (`Techat.Accounts.Admin`).
      not Repo.exists?(
        from(m in Techat.Chat.Membership,
          where: m.room_id == ^room.id and m.member_id == ^agent.owner.id
        )
      ) ->
        {:owner_not_in_room, agent.owner.name}

      true ->
        :not_in_room
    end
  end

  @doc """
  Makes an endpoint for a room as an active owner who may post there:
  `{:ok, hook, %{token: token, secret: secret}}`, both shown once.
  `{:error, :not_found}` for anyone else or a room they cannot post in,
  `{:error, :too_many}` past #{@max_hooks}, or the agent's changeset when the
  name is refused.
  """
  def add_hook(%Scope{token_scopes: nil} = scope, %{"name" => name, "room_id" => room_id})
      when is_binary(name) do
    with true <- Admin.owner?(scope) || {:error, :not_found},
         {:ok, room} <- Techat.Chat.get_room_by_id(scope, room_id),
         true <- not Room.direct?(room) || {:error, :not_found},
         :ok <- Techat.Chat.Access.check_post(scope, room),
         true <- Repo.aggregate(Hook, :count) < @max_hooks || {:error, :too_many},
         {:ok, agent, _token} <- Agents.add_agent(scope, %{"name" => name}) do
      # The agent never uses a token of its own: alerts come through the hook.
      {:ok, tokens} = Agents.list_tokens(scope, agent.id)
      Enum.each(tokens, &Agents.revoke_token(scope, agent.id, &1.id))

      with {:ok, _room} <- Agents.add_to_room(scope, agent.id, room.id) do
        {token, digest} = Hook.build_token()
        secret = Signature.new_secret()

        hook =
          Repo.insert!(%Hook{
            name: agent.name,
            room_id: room.id,
            agent_id: agent.id,
            token_hash: digest,
            secret: secret,
            created_by_id: scope.member.id
          })

        {:ok, Repo.preload(hook, [:room, :agent]), %{token: token, secret: secret}}
      else
        error ->
          Agents.revoke_agent(scope, agent.id)
          error
      end
    end
  end

  def add_hook(_scope, _attrs), do: {:error, :not_found}

  @doc "Removes an endpoint as an active owner; its agent is revoked."
  def remove_hook(%Scope{token_scopes: nil} = scope, id) do
    with true <- Admin.owner?(scope) || {:error, :not_found},
         {:ok, id} <- Techat.Accounts.parse_id(id),
         %Hook{} = hook <- Repo.get(Hook, id) || {:error, :not_found} do
      Repo.delete!(hook)
      Agents.revoke_agent(scope, hook.agent_id)
      :ok
    end
  end

  def remove_hook(_scope, _id), do: {:error, :not_found}

  @doc """
  Receives one alert for the endpoint `id`. `headers` is a map of lower-case
  header names. Returns `{:ok, message}`, `{:ok, :duplicate}`, or
  `{:error, reason}`: `:unauthorized`, `:invalid` (with a sentence),
  `:too_fast` or whatever posting refused.
  """
  def receive_alert(id, headers, raw_body) when is_map(headers) and is_binary(raw_body) do
    with {:ok, id} <- Techat.Accounts.parse_id(id),
         %Hook{} = hook <- Repo.get(Hook, id) |> Repo.preload([:room, agent: :owner]),
         :ok <- authenticate(hook, headers, raw_body) do
      receive_authenticated(hook, headers["webhook-id"], raw_body)
    else
      {:error, {:invalid, _}} = error -> error
      {:error, {:broken, _}} = error -> error
      _ -> {:error, :unauthorized}
    end
  end

  defp receive_authenticated(hook, webhook_id, raw_body) do
    with :ok <- validate_webhook_id(webhook_id),
         {:ok, alert} <- parse(raw_body),
         :ok <- check_healthy(hook),
         %Member{} = agent <- hook.agent,
         :ok <- rate_limit(agent),
         :ok <- claim_receipt(hook, webhook_id) do
      scope = Scope.for_member(agent)

      case Techat.Chat.create_message(scope, hook.room, %{"body" => format(alert)}) do
        {:ok, message} ->
          touch(hook)
          {:ok, message}

        error ->
          release_receipt(hook, webhook_id)
          error
      end
    end
  end

  defp validate_webhook_id(nil), do: :ok

  defp validate_webhook_id(id) when is_binary(id) do
    if String.length(id) <= 200,
      do: :ok,
      else: invalid("Keep webhook-id to 200 characters or fewer.")
  end

  defp validate_webhook_id(_), do: invalid("Keep webhook-id to 200 characters or fewer.")

  defp check_healthy(hook) do
    case api_broken_reason(hook) do
      nil -> :ok
      sentence -> {:error, {:broken, sentence}}
    end
  end

  defp rate_limit(agent) do
    case Techat.Accounts.AgentLimiter.hit(:post, agent.id) do
      :ok -> :ok
      {:error, _seconds} -> {:error, :too_fast}
    end
  end

  # The bearer token when one is sent; else the signature.
  defp authenticate(hook, headers, body) do
    case headers["authorization"] do
      header when is_binary(header) ->
        with [scheme, token] <- String.split(header, " ", parts: 2),
             "bearer" <- String.downcase(scheme),
             {:ok, digest} <- Hook.hash_token(token),
             true <- Plug.Crypto.secure_compare(digest, hook.token_hash) do
          :ok
        else
          _ -> {:error, :unauthorized}
        end

      nil ->
        Signature.verify(
          hook.secret,
          headers["webhook-id"],
          headers["webhook-timestamp"],
          headers["webhook-signature"],
          body
        )

      _ ->
        {:error, :unauthorized}
    end
  end

  # Receipts are inserted before posting so concurrent retries post once,
  # and kept a day: far past the five minutes a signature lasts.
  defp claim_receipt(_hook, nil), do: :ok

  defp claim_receipt(hook, webhook_id) do
    now = DateTime.utc_now(:second)

    {inserted, _} =
      Repo.insert_all(
        "room_alert_receipts",
        [%{hook_id: hook.id, webhook_id: webhook_id, inserted_at: now}],
        on_conflict: :nothing
      )

    Repo.delete_all(
      from(r in "room_alert_receipts", where: r.inserted_at < ^DateTime.add(now, -86_400))
    )

    if inserted == 1, do: :ok, else: {:ok, :duplicate}
  end

  defp release_receipt(_hook, nil), do: :ok

  defp release_receipt(hook, webhook_id) do
    Repo.delete_all(
      from(r in "room_alert_receipts",
        where: r.hook_id == ^hook.id and r.webhook_id == ^webhook_id
      )
    )

    :ok
  end

  defp touch(hook) do
    Repo.update_all(from(h in Hook, where: h.id == ^hook.id),
      set: [last_used_at: DateTime.utc_now(:second)]
    )
  end

  ## The alert

  @doc false
  # The alert from a JSON body: `{:ok, map}` or `{:error, {:invalid, sentence}}`.
  def parse(raw_body) do
    case Jason.decode(raw_body) do
      {:ok, %{"data" => %{} = data}} -> validate(data)
      {:ok, %{} = alert} -> validate(alert)
      _ -> invalid("Send a JSON object with at least a title.")
    end
  end

  defp validate(alert) do
    with {:ok, title} <- text(alert["title"], 200, "title", true),
         {:ok, body} <- text(alert["body"], 4_000, "body", false),
         {:ok, source} <- source(alert["source"]),
         {:ok, severity} <- severity(alert["severity"]),
         {:ok, url} <- link(alert["url"]),
         {:ok, fields} <- fields(alert["fields"]) do
      {:ok,
       %{title: title, body: body, source: source, severity: severity, url: url, fields: fields}}
    end
  end

  defp text(nil, _max, name, true), do: invalid("Give a #{name}.")
  defp text(nil, _max, _name, false), do: {:ok, nil}

  defp text(value, max, name, required) when is_binary(value) do
    value = String.trim(value)

    cond do
      not String.valid?(value) -> invalid("The #{name} is not valid UTF-8.")
      value == "" and required -> invalid("Give a #{name}.")
      value == "" -> {:ok, nil}
      String.length(value) > max -> invalid("Keep the #{name} under #{max} characters.")
      true -> {:ok, value}
    end
  end

  defp text(_value, _max, name, _required), do: invalid("The #{name} must be text.")

  defp source(nil), do: {:ok, nil}

  defp source(value) when is_binary(value) do
    if value =~ ~r/\A[a-z0-9][a-z0-9_-]{0,39}\z/i,
      do: {:ok, String.downcase(value)},
      else: invalid("Name the source in letters, digits, - or _.")
  end

  defp source(_), do: invalid("Name the source in letters, digits, - or _.")

  defp severity(nil), do: {:ok, "info"}

  defp severity(value) when is_binary(value) do
    value = String.downcase(value)

    if Map.has_key?(@severities, value),
      do: {:ok, value},
      else: invalid("Use a severity of info, warning, critical or resolved.")
  end

  defp severity(_), do: invalid("Use a severity of info, warning, critical or resolved.")

  defp link(nil), do: {:ok, nil}

  defp link(value) when is_binary(value) and byte_size(value) <= 2000 do
    case URI.new(value) do
      {:ok, %URI{scheme: scheme, host: host}}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        if String.contains?(value, [" ", "(", ")", "<", ">"]),
          do: invalid("Send the url percent-escaped."),
          else: {:ok, value}

      _ ->
        invalid("The url must be an http or https address.")
    end
  end

  defp link(_), do: invalid("The url must be an http or https address.")

  defp fields(nil), do: {:ok, []}

  defp fields(%{} = map) when map_size(map) <= 10 do
    map
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.reduce_while({:ok, []}, fn {k, v}, {:ok, acc} ->
      v = if is_number(v) or is_boolean(v), do: to_string(v), else: v

      with {:ok, k} when is_binary(k) <- text(k, 40, "field name", true),
           {:ok, v} when is_binary(v) <- text(v, 200, "field value", true) do
        {:cont, {:ok, acc ++ [{k, v}]}}
      else
        error -> {:halt, error}
      end
    end)
  end

  defp fields(_), do: invalid("Send at most 10 fields, as an object of short text values.")

  defp invalid(sentence), do: {:error, {:invalid, sentence}}

  @doc false
  # The message an alert becomes: severity and title in bold, then the
  # body, the fields, and a link back to where it came from. Everything the
  # sender wrote is escaped, so it reads as text and never as markup.
  def format(alert) do
    head = "**#{@severities[alert.severity]} · #{escape(alert.title)}**"

    fields =
      if alert.fields == [],
        do: nil,
        else: Enum.map_join(alert.fields, "\n", fn {k, v} -> "- #{escape(k)}: #{escape(v)}" end)

    where = alert.source && "from #{escape(alert.source)}"

    link =
      case {alert.url, alert.source} do
        {nil, _} -> where
        {url, nil} -> "[Open](#{url})"
        {url, source} -> "[Open in #{escape(source)}](#{url})"
      end

    [head, alert.body && escape(alert.body), fields, link]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  @markdown ~r/([\\`*_{}\[\]<>()#+!|~>-])/
  defp escape(text), do: Regex.replace(@markdown, text, "\\\\\\1")
end
