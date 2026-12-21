defmodule Techat.Webhooks do
  @moduledoc """
  Outbound webhooks, Standard Webhooks 1.0 (`Techat.Webhooks.Signature`).
  Off until an owner adds one on `/admin`; techat needs no other service.

  The chat calls `message_created/2` and `work_changed/1` after the event is
  saved and broadcast. Matching webhooks are each sent in their own task
  under `Techat.Webhooks.Tasks`, so a slow receiver never delays a post:
  at most three tries (a network error, a 429 or a 5xx is tried again
  after 2 and then 10 seconds), nothing kept across a restart. Nothing at
  all is sent while outbound deliveries are paused
  (`Techat.Instance.outbound_paused?/0`), which a restore turns on.

  Every request carries `webhook-id`, `webhook-timestamp` and
  `webhook-signature`, and a JSON body `{type, timestamp, instance_id,
  data}`. Only events from the webhook's room (or any open room) are sent;
  never a direct message.
  """

  import Ecto.Query, warn: false

  alias Techat.Repo
  alias Techat.Accounts.{Admin, Member, Scope}
  alias Techat.Chat.{Access, Message, Room}
  alias Techat.Webhooks.{Sender, Signature, Target, Webhook}

  @max_webhooks 20
  @default_delays [2_000, 10_000]

  ## Managing

  @doc "Every webhook, newest first, for an active owner; else `[]`."
  def list_webhooks(scope) do
    if Admin.owner?(scope) do
      from(w in Webhook, order_by: [desc: w.id], preload: [:room, :created_by])
      |> Repo.all()
      |> Enum.map(&%{&1 | broken_reason: broken_reason(&1)})
    else
      []
    end
  end

  @doc "Why this webhook is skipped right now (for `/admin`), or nil when healthy."
  def broken_reason(%Webhook{room: %Room{kind: "private"} = room} = webhook) do
    if creator_can_read?(webhook, room),
      do: nil,
      else:
        "The owner who made this webhook can no longer read this private room, so nothing is sent. Remove it or rejoin the room."
  end

  def broken_reason(_webhook), do: nil

  @doc "A changeset for the add form."
  def change_webhook(attrs \\ %{}) do
    attrs = Map.put_new(attrs, "events", Webhook.events())
    Webhook.changeset(%Webhook{}, attrs)
  end

  @doc """
  Adds a webhook as an active owner: `{:ok, webhook, secret}`, the secret
  shown once. `{:error, changeset}` when a field is wrong or the URL is
  refused (`Techat.Webhooks.Target`), `{:error, :too_many}` past
  #{@max_webhooks}, `{:error, :not_found}` for anyone else or a room the
  owner cannot read.
  """
  def add_webhook(%Scope{} = scope, attrs) when is_map(attrs) do
    attrs = attrs |> Map.put_new("events", []) |> blank_room()
    changeset = Webhook.changeset(%Webhook{created_by_id: scope.member.id}, attrs)

    with true <- (Admin.owner?(scope) and is_nil(scope.token_scopes)) || {:error, :not_found},
         :ok <- check_room(scope, Ecto.Changeset.get_field(changeset, :room_id)),
         {:ok, changeset} <- check_url(changeset),
         true <- Repo.aggregate(Webhook, :count) < @max_webhooks || {:error, :too_many} do
      secret = Signature.new_secret()

      with {:ok, webhook} <-
             changeset |> Ecto.Changeset.put_change(:secret, secret) |> Repo.insert() do
        {:ok, Repo.preload(webhook, :room), secret}
      end
    end
  end

  def add_webhook(_scope, _attrs), do: {:error, :not_found}

  defp blank_room(%{"room_id" => ""} = attrs), do: Map.put(attrs, "room_id", nil)
  defp blank_room(attrs), do: attrs

  defp check_room(_scope, nil), do: :ok

  defp check_room(scope, room_id) do
    case Techat.Chat.get_room_by_id(scope, room_id) do
      {:ok, %Room{kind: kind}} when kind != "direct" -> :ok
      _ -> {:error, :not_found}
    end
  end

  defp check_url(%Ecto.Changeset{valid?: false} = cs), do: {:error, Map.put(cs, :action, :insert)}

  defp check_url(changeset) do
    url = Ecto.Changeset.get_field(changeset, :url)
    allow = Ecto.Changeset.get_field(changeset, :allow_private) == true

    case Target.check(url, allow) do
      {:ok, _} ->
        {:ok, changeset}

      {:error, reason} ->
        {:error,
         changeset
         |> Ecto.Changeset.add_error(:url, Target.refusal(reason))
         |> Map.put(:action, :insert)}
    end
  end

  @doc "Removes a webhook as an active owner."
  def remove_webhook(scope, id) do
    with true <- (Admin.owner?(scope) and is_nil(scope.token_scopes)) || {:error, :not_found},
         {:ok, id} <- Techat.Accounts.parse_id(id),
         {1, _} <- Repo.delete_all(from(w in Webhook, where: w.id == ^id)) do
      :ok
    else
      {0, _} -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  Makes a new signing secret for a webhook as an active owner: `{:ok,
  secret}`, shown once; the old one stops being used at once.
  """
  def rotate_secret(scope, id) do
    secret = Signature.new_secret()

    with true <- (Admin.owner?(scope) and is_nil(scope.token_scopes)) || {:error, :not_found},
         {:ok, id} <- Techat.Accounts.parse_id(id),
         {1, _} <-
           Repo.update_all(from(w in Webhook, where: w.id == ^id),
             set: [secret: secret, updated_at: DateTime.utc_now(:second)]
           ) do
      {:ok, secret}
    else
      {0, _} -> {:error, :not_found}
      error -> error
    end
  end

  ## Events

  @doc "A message was saved: `message.created`, and `mention.created` when it mentions anyone."
  def message_created(%Room{} = room, %Message{} = message) do
    if room.kind != "direct" and webhooks?() do
      base = message_data(room, message)
      emit("message.created", room, base)

      if (message.mention_ids || []) != [] do
        emit("mention.created", room, Map.put(base, "mentioned", mentioned(message.mention_ids)))
      end
    end

    :ok
  end

  @doc "A work request was made or changed: `work.updated`."
  def work_changed(request) do
    if webhooks?() do
      request = Repo.preload(request, [:agent, :room, :message])
      room = request.room

      if room && room.kind != "direct" do
        emit("work.updated", room, %{
          "work" => %{
            "id" => request.id,
            "status" => request.status,
            "title" => request.title,
            "agent" => member(request.agent),
            "message_id" => request.message_id
          },
          "room" => room_data(room),
          "url" => url(room, request.message)
        })
      end
    end

    :ok
  end

  defp webhooks?, do: Repo.exists?(Webhook)

  defp emit(type, %Room{} = room, data) do
    if Techat.Instance.outbound_paused?() do
      :paused
    else
      for webhook <- matching(type, room) do
        body = encode(type, data)
        deliver(webhook.id, body)
      end

      :ok
    end
  end

  # Webhooks for this event and room: the room itself, or any open room.
  # A webhook for a private room stops sending when its creator loses access.
  defp matching(type, room) do
    from(w in Webhook,
      where: w.room_id == ^room.id or (is_nil(w.room_id) and ^(room.kind == "open")),
      preload: [:created_by]
    )
    |> Repo.all()
    |> Enum.filter(&(type in &1.events and creator_can_read?(&1, room)))
  end

  defp creator_can_read?(_webhook, %Room{kind: "open"}), do: true

  defp creator_can_read?(%Webhook{created_by: %Member{} = creator}, %Room{kind: "private"} = room) do
    Access.check_read(Scope.for_member(creator), room) == :ok
  end

  defp creator_can_read?(_webhook, _room), do: false

  @doc false
  def encode(type, data) do
    Jason.encode!(%{
      "type" => type,
      "timestamp" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "instance_id" => Techat.Instance.instance_id(),
      "data" => data
    })
  end

  defp deliver(webhook_id, body) do
    id = Signature.new_id()
    run = fn -> attempt(webhook_id, id, body, delays()) end

    if config()[:inline],
      do: run.(),
      else: Task.Supervisor.start_child(Techat.Webhooks.Tasks, run)
  end

  @doc false
  # One try, then the next after its delay while tries are left. Paused, or
  # the webhook removed, stops it.
  def attempt(webhook_id, id, body, delays) do
    with false <- Techat.Instance.outbound_paused?(),
         %Webhook{} = webhook <- Repo.get(Webhook, webhook_id) do
      result = send_one(webhook, id, body)
      record(webhook, result)

      case {retry?(result), delays} do
        {true, [delay | rest]} ->
          if delay > 0, do: Process.sleep(delay)
          attempt(webhook_id, id, body, rest)

        _ ->
          result
      end
    else
      _ -> :skipped
    end
  end

  @doc false
  def send_one(%Webhook{} = webhook, id, body) do
    with {:ok, target} <- Target.check(webhook.url, webhook.allow_private) do
      headers =
        [
          {"content-type", "application/json"},
          {"user-agent", "techat-webhooks/#{Techat.Release.version()}"}
        ] ++ Signature.headers(webhook.secret, id, System.system_time(:second), body)

      Sender.post(target, headers, body)
    end
  rescue
    error -> {:error, Exception.message(error)}
  end

  defp retry?({:ok, status}) when status in 200..299, do: false
  defp retry?({:ok, status}) when status == 429 or status >= 500, do: true
  defp retry?({:ok, _status}), do: false
  defp retry?({:error, reason}) when reason in [:invalid, :private_address], do: false
  defp retry?({:error, _}), do: true

  defp record(webhook, result) do
    now = DateTime.utc_now(:second)

    changes =
      case result do
        {:ok, status} when status in 200..299 ->
          [last_status: status, last_error: nil, last_attempt_at: now, last_success_at: now]

        {:ok, status} ->
          [last_status: status, last_error: "HTTP #{status}", last_attempt_at: now]

        {:error, reason} ->
          [last_status: nil, last_error: error_text(reason), last_attempt_at: now]
      end

    Repo.update_all(from(w in Webhook, where: w.id == ^webhook.id), set: changes)
  end

  defp error_text(reason) when reason in [:invalid, :unresolved, :private_address],
    do: Target.refusal(reason)

  defp error_text(:timeout), do: "The receiver did not answer in time."
  defp error_text(:econnrefused), do: "The receiver refused the connection."
  defp error_text(reason), do: "Could not deliver (#{inspect(reason) |> String.slice(0, 80)})."

  defp delays, do: Keyword.get(config(), :retry_delays_ms, @default_delays)
  defp config, do: Application.get_env(:techat, __MODULE__, [])

  ## Payloads

  defp message_data(room, message) do
    %{
      "message" => %{
        "id" => message.id,
        "body" => message.body,
        "parent_id" => message.parent_id,
        "author" => member(loaded(message.author)),
        "inserted_at" => message.inserted_at && DateTime.to_iso8601(message.inserted_at)
      },
      "room" => room_data(room),
      "url" => url(room, message)
    }
  end

  defp room_data(room), do: %{"id" => room.id, "slug" => room.slug, "name" => room.name}

  defp member(%Member{} = m), do: %{"id" => m.id, "name" => m.name, "kind" => m.kind}
  defp member(_), do: nil

  defp loaded(%Ecto.Association.NotLoaded{}), do: nil
  defp loaded(value), do: value

  defp mentioned(ids) do
    from(m in Member, where: m.id in ^ids, order_by: m.id)
    |> Repo.all()
    |> Enum.map(&member/1)
  end

  defp url(room, %Message{parent_id: nil, id: id}),
    do: TechatWeb.Endpoint.url() <> "/rooms/#{room.slug}#message-#{id}"

  defp url(room, %Message{parent_id: parent}),
    do: TechatWeb.Endpoint.url() <> "/rooms/#{room.slug}/threads/#{parent}"

  defp url(room, _), do: TechatWeb.Endpoint.url() <> "/rooms/#{room.slug}"

  @doc false
  # Readable by the owner? Used by the admin page to list rooms to choose from.
  def choosable_rooms(scope) do
    from(r in Access.readable_rooms(scope),
      where: r.kind != "direct" and is_nil(r.archived_at),
      order_by: r.name
    )
    |> Repo.all()
  end
end
