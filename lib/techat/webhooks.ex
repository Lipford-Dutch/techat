defmodule Techat.Webhooks do
  @moduledoc """
  Outbound webhooks, Standard Webhooks 1.0 (`Techat.Webhooks.Signature`).
  Off until an owner adds one on `/admin`; techat needs no other service.

  The chat calls `message_created/2`, `message_updated/2`,
  `message_deleted/2` and `work_changed/1` after the event is saved and
  broadcast. Matching webhooks are each sent in their own task under
  `Techat.Webhooks.Tasks`, so a slow receiver never delays a post: at most
  three tries (a network error, a 429 or a 5xx is tried again after 2 and
  then 10 seconds), nothing queued across a restart. Nothing at all is
  sent while outbound deliveries are paused
  (`Techat.Instance.outbound_paused?/0`), which a restore turns on.

  Delivery rows store only the event id, event type, subject reference
  (`subject_type`, `subject_id`), and for `work.updated` the status word
  that triggered the event (`subject_status`) — never message text at rest.
  Every try (initial, automatic retry, or manual Retry) rebuilds the JSON
  body from the current database state and re-checks room access and
  deletion rules.
  """

  import Ecto.Query, warn: false

  alias Techat.Repo
  alias Techat.Accounts.{Admin, Member, Scope}
  alias Techat.Chat.{Access, ActionLimiter, Membership, Mention, Message, Room}
  alias Techat.Webhooks.{Delivery, Sender, Signature, Target, Webhook}
  alias Techat.Work.Request, as: WorkRequest

  @max_webhooks 20
  @default_delays [2_000, 10_000]
  @recent_limit 5
  @topic "webhooks:admin"
  @message_body_events ~w(message.created message.updated mention.created)

  @doc "PubSub topic for admin delivery updates."
  def topic, do: @topic

  @doc "How many recent deliveries are shown per webhook on Connections."
  def recent_limit, do: @recent_limit

  ## Managing

  @doc "Every webhook, newest first, with its newest #{@recent_limit} deliveries, for an active owner; else `[]`."
  def list_webhooks(scope) do
    if Admin.owner?(scope) do
      webhooks =
        from(w in Webhook, order_by: [desc: w.id], preload: [:room, :created_by])
        |> Repo.all()

      memberships = load_private_memberships(scope.member.id, webhooks)
      by_webhook = recent_deliveries(Enum.map(webhooks, & &1.id))
      subject_state = load_subject_state(by_webhook)

      Enum.map(webhooks, fn w ->
        creator_ok? = webhook_creator_can_read?(w, memberships)
        viewer_ok? = webhook_viewer_can_read?(w, scope.member.id, memberships)
        broken = broken_reason(w, creator_ok?)

        deliveries =
          by_webhook
          |> Map.get(w.id, [])
          |> Enum.map(&decorate_delivery(&1, w, creator_ok?, viewer_ok?, subject_state))

        %{w | broken_reason: broken, deliveries: deliveries}
      end)
    else
      []
    end
  end

  defp load_private_memberships(viewer_id, webhooks) do
    private_room_ids =
      for w <- webhooks, w.room && w.room.kind == "private", uniq: true, do: w.room.id

    if private_room_ids == [] do
      MapSet.new()
    else
      member_ids =
        [viewer_id | Enum.map(webhooks, & &1.created_by_id)]
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()

      from(m in Membership,
        where: m.room_id in ^private_room_ids and m.member_id in ^member_ids,
        select: {m.room_id, m.member_id}
      )
      |> Repo.all()
      |> MapSet.new()
    end
  end

  defp webhook_creator_can_read?(%Webhook{room: %Room{kind: "private"} = room} = w, memberships) do
    match?(%Member{deactivated_at: nil}, w.created_by) and
      MapSet.member?(memberships, {room.id, w.created_by.id})
  end

  defp webhook_creator_can_read?(_webhook, _memberships), do: true

  defp webhook_viewer_can_read?(
         %Webhook{room: %Room{kind: "private"} = room},
         viewer_id,
         memberships
       ) do
    MapSet.member?(memberships, {room.id, viewer_id})
  end

  defp webhook_viewer_can_read?(_webhook, _viewer_id, _memberships), do: true

  defp recent_deliveries([]), do: %{}

  defp recent_deliveries(ids) do
    ranked =
      from(d in Delivery,
        where: d.webhook_id in ^ids,
        select: %{
          id: d.id,
          rn: over(row_number(), partition_by: d.webhook_id, order_by: [desc: d.id])
        }
      )

    from(d in Delivery,
      join: r in subquery(ranked),
      on: r.id == d.id,
      where: r.rn <= ^@recent_limit,
      order_by: [desc: d.id]
    )
    |> Repo.all()
    |> Enum.group_by(& &1.webhook_id)
  end

  defp load_subject_state(by_webhook) do
    deliveries = by_webhook |> Map.values() |> List.flatten()

    msg_ids =
      for d <- deliveries,
          d.status == "failed" and not d.is_test and d.subject_type == "message" and
            is_integer(d.subject_id),
          uniq: true,
          do: d.subject_id

    mention_msg_ids =
      for d <- deliveries,
          d.status == "failed" and not d.is_test and d.event_type == "mention.created" and
            d.subject_type == "message" and is_integer(d.subject_id),
          uniq: true,
          do: d.subject_id

    work_ids =
      for d <- deliveries,
          d.status == "failed" and not d.is_test and d.subject_type == "work_request" and
            is_integer(d.subject_id),
          uniq: true,
          do: d.subject_id

    messages =
      if msg_ids == [] do
        %{}
      else
        from(m in Message,
          join: r in Room,
          on: r.id == m.room_id,
          where: m.id in ^msg_ids,
          select: {m.id, %{deleted?: not is_nil(m.deleted_at), room_id: r.id, room_kind: r.kind}}
        )
        |> Repo.all()
        |> Map.new()
      end

    has_mentions =
      if mention_msg_ids == [] do
        MapSet.new()
      else
        from(m in Mention,
          where: m.message_id in ^mention_msg_ids,
          select: m.message_id,
          distinct: true
        )
        |> Repo.all()
        |> MapSet.new()
      end

    works =
      if work_ids == [] do
        %{}
      else
        from(w in WorkRequest,
          join: r in Room,
          on: r.id == w.room_id,
          where: w.id in ^work_ids,
          select: {w.id, %{room_id: r.id, room_kind: r.kind}}
        )
        |> Repo.all()
        |> Map.new()
      end

    %{messages: messages, has_mentions: has_mentions, works: works}
  end

  defp decorate_delivery(%Delivery{} = d, _webhook, _creator_ok?, false = _viewer_ok?, _state) do
    # An owner who cannot read this private room must not learn subject details
    # (such as whether a message was removed) and may not retry it.
    safe_result =
      if d.result_text in [
           reason_sentence(:message_removed),
           reason_sentence(:no_mentions),
           reason_sentence(:subject_missing)
         ],
         do: "skipped",
         else: d.result_text

    %{d | result_text: safe_result, retryable: false, retry_note: nil}
  end

  defp decorate_delivery(
         %Delivery{status: "failed", is_test: false} = d,
         webhook,
         creator_ok?,
         true = _viewer_ok?,
         state
       ) do
    case delivery_eligibility(d, webhook, creator_ok?, state) do
      :ok ->
        %{d | retryable: true, retry_note: nil}

      {:error, reason} ->
        note = reason_sentence(reason)
        # Avoid repeating the exact sentence if result_text already states it.
        retry_note = if d.result_text == note, do: nil, else: note
        %{d | retryable: false, retry_note: retry_note}
    end
  end

  defp decorate_delivery(%Delivery{} = d, _webhook, _creator_ok?, _viewer_ok?, _state),
    do: %{d | retryable: false, retry_note: nil}

  # Single decision rule for whether a failed delivery may be sent now, and why not.
  defp delivery_eligibility(%Delivery{subject_type: nil}, _w, _creator_ok?, _state),
    do: {:error, :subject_missing}

  defp delivery_eligibility(%Delivery{subject_id: nil}, _w, _creator_ok?, _state),
    do: {:error, :subject_missing}

  defp delivery_eligibility(
         %Delivery{subject_type: "message"} = d,
         webhook,
         creator_ok?,
         state
       ) do
    case Map.get(state.messages, d.subject_id) do
      nil ->
        {:error, :message_removed}

      %{deleted?: true} when d.event_type in @message_body_events ->
        {:error, :message_removed}

      %{room_id: room_id, room_kind: room_kind} ->
        cond do
          not room_exportable?(webhook, room_id, room_kind, creator_ok?) ->
            {:error, :room_inaccessible}

          d.event_type == "mention.created" and
              not MapSet.member?(state.has_mentions, d.subject_id) ->
            {:error, :no_mentions}

          true ->
            :ok
        end
    end
  end

  defp delivery_eligibility(
         %Delivery{subject_type: "work_request"} = d,
         webhook,
         creator_ok?,
         state
       ) do
    case Map.get(state.works, d.subject_id) do
      nil ->
        {:error, :subject_missing}

      %{room_id: room_id, room_kind: room_kind} ->
        if room_exportable?(webhook, room_id, room_kind, creator_ok?),
          do: :ok,
          else: {:error, :room_inaccessible}
    end
  end

  defp delivery_eligibility(_d, _webhook, _creator_ok?, _state), do: {:error, :subject_missing}

  defp room_exportable?(_webhook, _room_id, "direct", _creator_ok?), do: false

  defp room_exportable?(%Webhook{room_id: nil}, _room_id, "open", _creator_ok?), do: true

  defp room_exportable?(%Webhook{room_id: rid}, rid, _kind, creator_ok?), do: creator_ok?

  defp room_exportable?(_webhook, _room_id, _kind, _creator_ok?), do: false

  @doc "Human-readable sentence for why a delivery was skipped or refused."
  def reason_sentence(:message_removed), do: "Its message was removed."
  def reason_sentence(:room_inaccessible), do: "This webhook may no longer send from that room."
  def reason_sentence(:paused), do: "Sending is paused."
  def reason_sentence(:no_mentions), do: "The message no longer mentions anyone."
  def reason_sentence(:subject_missing), do: "Its subject is no longer available."

  def reason_sentence(:overloaded),
    do: "Too many deliveries are in progress. Try again in a moment."

  def reason_sentence(_), do: "This delivery cannot be retried."

  @doc "Why this webhook is skipped right now (for `/admin`), or nil when healthy."
  def broken_reason(%Webhook{room: %Room{kind: "private"} = room} = webhook) do
    broken_reason(webhook, creator_can_read?(webhook, room))
  end

  def broken_reason(_webhook), do: nil

  defp broken_reason(%Webhook{room: %Room{kind: "private"}}, false),
    do:
      "The owner who made this webhook can no longer read this private room, so nothing is sent. Remove it or rejoin the room."

  defp broken_reason(_webhook, _creator_ok?), do: nil

  @doc "A changeset for the add form. Edit and delete events are off unless ticked."
  def change_webhook(attrs \\ %{}) do
    attrs = Map.put_new(attrs, "events", Webhook.default_events())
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

    with true <- owner_session?(scope) || {:error, :not_found},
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
    with true <- owner_session?(scope) || {:error, :not_found},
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

    with true <- owner_session?(scope) || {:error, :not_found},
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

  @doc """
  Sends one signed `webhook.test` event synchronously to the webhook, as an
  active owner. Refused with `{:error, :paused}` while outbound deliveries
  are paused, `{:error, :too_fast}` past the owner's rate limit, or
  `{:error, :not_found}` for anyone else or an unknown webhook. Never retried
  and never updates the webhook's failure state.
  """
  def send_test_event(scope, id) do
    with true <- owner_session?(scope) || {:error, :not_found},
         true <- not Techat.Instance.outbound_paused?() || {:error, :paused},
         {:ok, id} <- Techat.Accounts.parse_id(id),
         %Webhook{} = webhook <- Repo.get(Webhook, id) || {:error, :not_found},
         :ok <- ActionLimiter.hit(:webhook_test, scope.member.id) do
      now = DateTime.utc_now(:second)
      event_id = Signature.new_id()

      body =
        encode("webhook.test", %{
          "webhook" => %{"id" => webhook.id, "name" => webhook.name},
          "sent_at" => DateTime.to_iso8601(now)
        })

      result = send_one(webhook, event_id, body)
      finished_at = DateTime.utc_now(:second)

      delivery =
        Repo.insert!(%Delivery{
          webhook_id: webhook.id,
          event_id: event_id,
          event_type: "webhook.test",
          subject_type: nil,
          subject_id: nil,
          status: if(ok_2xx?(result), do: "delivered", else: "failed"),
          http_status: http_status(result),
          result_text: delivery_result_text(result),
          attempts: 1,
          is_test: true,
          attempted_at: finished_at,
          inserted_at: now
        })

      broadcast_changed()
      {:ok, delivery}
    end
  end

  @doc """
  Queues a failed non-test delivery again with the same `event_id` so
  receivers de-duplicate on it. Rebuilds the payload from current database
  state and re-checks every access and deletion rule (including that the
  acting owner can read a private room) before queuing.
  """
  def retry_delivery(scope, id) do
    with true <- owner_session?(scope) || {:error, :not_found},
         true <- not Techat.Instance.outbound_paused?() || {:error, :paused},
         {:ok, id} <- Techat.Accounts.parse_id(id),
         %Delivery{} = delivery <-
           Repo.one(
             from(d in Delivery,
               where:
                 d.id == ^id and d.status == "failed" and d.is_test == false and
                   not is_nil(d.subject_type) and not is_nil(d.subject_id)
             )
           ) || {:error, :not_found},
         %Webhook{} = webhook <-
           Repo.get(Webhook, delivery.webhook_id) |> Repo.preload([:room, :created_by]) ||
             {:error, :not_found},
         :ok <- check_viewer_access(scope, webhook),
         {:ok, _body} <- build_payload(webhook, delivery),
         :ok <- ActionLimiter.hit(:webhook_retry, scope.member.id),
         {1, _} <-
           Repo.update_all(
             from(d in Delivery, where: d.id == ^delivery.id and d.status == "failed"),
             set: [status: "pending"]
           ) do
      broadcast_changed()

      case run_delivery(delivery.webhook_id, delivery.id, delivery.event_id) do
        {:error, :overloaded} -> {:error, :overloaded}
        _ -> :ok
      end
    else
      {0, _} -> {:error, :not_found}
      error -> error
    end
  end

  # An owner who is not in a private room may not retry its deliveries
  # (nor learn whether a message in it was removed).
  defp check_viewer_access(scope, %Webhook{room: %Room{kind: "private"} = room}) do
    if Access.can_read?(scope, room), do: :ok, else: {:error, :not_found}
  end

  defp check_viewer_access(_scope, _webhook), do: :ok

  @doc """
  Marks any deliveries left `pending` by a server restart as failed so an
  owner can see and retry them. Called once at server startup before
  `Techat.Webhooks.Tasks` starts.
  """
  def fail_interrupted_deliveries do
    now = DateTime.utc_now(:second)

    {count, _} =
      Repo.update_all(
        from(d in Delivery, where: d.status == "pending"),
        set: [
          status: "failed",
          result_text: "interrupted by a restart",
          attempted_at: now
        ]
      )

    count
  end

  @doc false
  # One-shot supervisor step at server boot; returns :ignore so no process
  # stays running and nothing can restart it while deliveries are in flight.
  # A database not yet migrated (a contributor's, after a pull: dev does not
  # migrate at start) has no deliveries table: nothing to do, and the
  # server starts so Phoenix's page can say to run the migrations.
  def fail_interrupted_deliveries_on_boot do
    if deliveries_table?(), do: fail_interrupted_deliveries()
    :ignore
  end

  defp deliveries_table? do
    {:ok, %{rows: rows}} =
      Repo.query("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", [
        Delivery.__schema__(:source)
      ])

    rows != []
  end

  defp owner_session?(%Scope{} = scope), do: Admin.owner?(scope) and is_nil(scope.token_scopes)
  defp owner_session?(_), do: false

  ## Events

  @doc "A message was saved: `message.created`, and `mention.created` when it mentions anyone."
  def message_created(%Room{} = room, %Message{} = message) do
    if room.kind != "direct" and webhooks?() do
      emit("message.created", room, "message", message.id)

      if (message.mention_ids || []) != [] do
        emit("mention.created", room, "message", message.id)
      end
    end

    :ok
  end

  @doc "A message was edited: `message.updated`."
  def message_updated(%Room{} = room, %Message{} = message) do
    if room.kind != "direct" and webhooks?() do
      emit("message.updated", room, "message", message.id)
    end

    :ok
  end

  @doc "A message was removed: `message.deleted` (never includes the removed body)."
  def message_deleted(%Room{} = room, %Message{} = message) do
    if room.kind != "direct" and webhooks?() do
      emit("message.deleted", room, "message", message.id)
    end

    :ok
  end

  @doc "A work request was made or changed: `work.updated`."
  def work_changed(request) do
    if webhooks?() do
      request = Repo.preload(request, [:room])
      room = request.room

      if room && room.kind != "direct" do
        emit("work.updated", room, "work_request", request.id, request.status)
      end
    end

    :ok
  end

  defp webhooks?, do: Repo.exists?(Webhook)

  defp emit(type, %Room{} = room, subject_type, subject_id, subject_status \\ nil) do
    if Techat.Instance.outbound_paused?() do
      :paused
    else
      for webhook <- matching(type, room) do
        deliver(webhook.id, type, subject_type, subject_id, subject_status)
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

  defp exportable?(_webhook, %Room{kind: "direct"}), do: false

  defp exportable?(%Webhook{room_id: nil} = webhook, %Room{kind: "open"} = room),
    do: creator_can_read?(webhook, room)

  defp exportable?(%Webhook{room_id: rid} = webhook, %Room{id: rid} = room),
    do: creator_can_read?(webhook, room)

  defp exportable?(_webhook, _room), do: false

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

  defp deliver(webhook_id, event_type, subject_type, subject_id, subject_status) do
    id = Signature.new_id()
    now = DateTime.utc_now(:second)

    delivery =
      Repo.insert!(%Delivery{
        webhook_id: webhook_id,
        event_id: id,
        event_type: event_type,
        subject_type: subject_type,
        subject_id: subject_id,
        subject_status: subject_status,
        status: "pending",
        attempts: 0,
        is_test: false,
        inserted_at: now
      })

    run_delivery(webhook_id, delivery.id, id)
  end

  defp run_delivery(webhook_id, delivery_id, id) do
    run = fn -> attempt_delivery(webhook_id, delivery_id, id, delays()) end

    if config()[:inline] do
      run.()
    else
      case start_task(run) do
        {:ok, _pid} ->
          :ok

        {:error, _reason} ->
          Repo.update_all(
            from(d in Delivery, where: d.id == ^delivery_id and d.status == "pending"),
            set: [
              status: "failed",
              result_text: "not started: too many deliveries in progress",
              attempted_at: DateTime.utc_now(:second)
            ]
          )

          broadcast_changed()
          {:error, :overloaded}
      end
    end
  end

  defp start_task(fun) do
    case Keyword.get(config(), :start_task_fn) do
      starter when is_function(starter, 1) -> starter.(fun)
      _ -> Task.Supervisor.start_child(Techat.Webhooks.Tasks, fun)
    end
  end

  @doc false
  # Rebuilds the payload from current DB state before every try so a removed
  # message or a room the webhook may no longer export is never sent on a
  # retry. Paused, removed webhook, or failed re-check stops it with a clear
  # reason.
  def attempt_delivery(webhook_id, delivery_id, id, delays) do
    with false <- Techat.Instance.outbound_paused?(),
         %Delivery{} = delivery <- Repo.get(Delivery, delivery_id),
         %Webhook{} = webhook <-
           Repo.get(Webhook, webhook_id) |> Repo.preload(:created_by) do
      case build_payload(webhook, delivery) do
        {:ok, body} ->
          result = send_one(webhook, id, body)
          record(webhook, result)

          retrying? = retry?(result) and delays != []
          record_delivery(delivery_id, result, retrying?)
          broadcast_changed()

          case {retrying?, delays} do
            {true, [delay | rest]} ->
              wait(delay)
              attempt_delivery(webhook_id, delivery_id, id, rest)

            _ ->
              result
          end

        {:error, reason} ->
          mark_skipped(delivery_id, reason)
          broadcast_changed()
          :skipped
      end
    else
      true ->
        mark_skipped(delivery_id, :paused)
        broadcast_changed()
        :skipped

      _ ->
        :skipped
    end
  end

  defp mark_skipped(delivery_id, reason) do
    Repo.update_all(
      from(d in Delivery, where: d.id == ^delivery_id),
      set: [
        status: "failed",
        result_text: reason_sentence(reason),
        attempted_at: DateTime.utc_now(:second)
      ]
    )
  end

  defp build_payload(webhook, %Delivery{
         event_type: "message.created",
         subject_type: "message",
         subject_id: message_id
       }) do
    with %Message{} = message <- fetch_message(message_id),
         true <- not Message.deleted?(message) || {:error, :message_removed},
         true <- exportable?(webhook, message.room) || {:error, :room_inaccessible} do
      {:ok, encode("message.created", message_data(message.room, message))}
    else
      nil -> {:error, :message_removed}
      error -> error
    end
  end

  defp build_payload(webhook, %Delivery{
         event_type: "mention.created",
         subject_type: "message",
         subject_id: message_id
       }) do
    with %Message{} = message <- fetch_message(message_id, [:room, :author, :mentions]),
         true <- not Message.deleted?(message) || {:error, :message_removed},
         true <- exportable?(webhook, message.room) || {:error, :room_inaccessible},
         ids when ids != [] <- Enum.map(message.mentions, & &1.member_id) do
      base = message_data(message.room, message)
      {:ok, encode("mention.created", Map.put(base, "mentioned", mentioned(ids)))}
    else
      nil -> {:error, :message_removed}
      [] -> {:error, :no_mentions}
      error -> error
    end
  end

  defp build_payload(webhook, %Delivery{
         event_type: "message.updated",
         subject_type: "message",
         subject_id: message_id
       }) do
    with %Message{} = message <- fetch_message(message_id),
         true <- not Message.deleted?(message) || {:error, :message_removed},
         true <- exportable?(webhook, message.room) || {:error, :room_inaccessible} do
      {:ok, encode("message.updated", message_updated_data(message.room, message))}
    else
      nil -> {:error, :message_removed}
      error -> error
    end
  end

  defp build_payload(webhook, %Delivery{
         event_type: "message.deleted",
         subject_type: "message",
         subject_id: message_id
       }) do
    with %Message{} = message <- fetch_message(message_id, [:room]),
         true <- exportable?(webhook, message.room) || {:error, :room_inaccessible} do
      {:ok, encode("message.deleted", message_deleted_data(message.room, message))}
    else
      nil -> {:error, :message_removed}
      error -> error
    end
  end

  defp build_payload(webhook, %Delivery{
         event_type: "work.updated",
         subject_type: "work_request",
         subject_id: request_id,
         subject_status: status
       }) do
    with %WorkRequest{room: %Room{} = room} = request <-
           Repo.get(WorkRequest, request_id) |> Repo.preload([:agent, :room, :message]),
         true <- exportable?(webhook, room) || {:error, :room_inaccessible} do
      {:ok,
       encode("work.updated", %{
         "work" => %{
           "id" => request.id,
           "status" => status || request.status,
           "title" => request.title,
           "agent" => member(request.agent),
           "message_id" => request.message_id
         },
         "room" => room_data(room),
         "url" => url(room, request.message)
       })}
    else
      nil -> {:error, :subject_missing}
      %WorkRequest{room: nil} -> {:error, :subject_missing}
      error -> error
    end
  end

  defp build_payload(_webhook, _delivery), do: {:error, :subject_missing}

  defp fetch_message(id, preloads \\ [:room, :author]) do
    case Repo.get(Message, id) do
      %Message{} = m -> Repo.preload(m, preloads)
      nil -> nil
    end
  end

  defp wait(delay) do
    case Keyword.get(config(), :wait_fn) do
      fun when is_function(fun, 1) -> fun.(delay)
      _ -> if delay > 0, do: Process.sleep(delay)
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

  defp ok_2xx?({:ok, status}) when status in 200..299, do: true
  defp ok_2xx?(_), do: false

  defp http_status({:ok, status}), do: status
  defp http_status(_), do: nil

  defp retry?({:ok, status}) when status in 200..299, do: false
  defp retry?({:ok, status}) when status == 429 or status >= 500, do: true
  defp retry?({:ok, _status}), do: false

  defp retry?({:error, reason}) when reason in [:invalid, :private_address, :blocked_address],
    do: false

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

  defp record_delivery(delivery_id, result, retrying?) do
    now = DateTime.utc_now(:second)

    status =
      cond do
        ok_2xx?(result) -> "delivered"
        retrying? -> "pending"
        true -> "failed"
      end

    Repo.update_all(
      from(d in Delivery, where: d.id == ^delivery_id),
      set: [
        status: status,
        http_status: http_status(result),
        result_text: delivery_result_text(result),
        attempted_at: now
      ],
      inc: [attempts: 1]
    )
  end

  @doc false
  def delivery_result_text({:ok, status}) when status in 200..299, do: Integer.to_string(status)

  def delivery_result_text({:ok, status}) when status in 300..399,
    do: "answered #{status}: techat does not follow redirects; give the final address"

  def delivery_result_text({:ok, status}), do: "answered #{status}"
  def delivery_result_text({:error, :timeout}), do: "timed out"
  def delivery_result_text({:error, :econnrefused}), do: "refused the connection"
  def delivery_result_text({:error, :closed}), do: "connection closed"
  def delivery_result_text({:error, :bad_response}), do: "bad response"

  def delivery_result_text({:error, reason})
      when reason in [:invalid, :unresolved, :private_address, :blocked_address],
      do: Target.refusal(reason)

  def delivery_result_text({:error, reason}),
    do: "failed (#{inspect(reason) |> String.slice(0, 60)})"

  defp error_text(reason)
       when reason in [:invalid, :unresolved, :private_address, :blocked_address],
       do: Target.refusal(reason)

  defp error_text(:timeout), do: "The receiver did not answer in time."
  defp error_text(:econnrefused), do: "The receiver refused the connection."
  defp error_text(reason), do: "Could not deliver (#{inspect(reason) |> String.slice(0, 80)})."

  defp broadcast_changed do
    Phoenix.PubSub.broadcast(Techat.PubSub, @topic, :webhooks_changed)
  end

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

  defp message_updated_data(room, message) do
    base = message_data(room, message)
    edited_at = message.edited_at && DateTime.to_iso8601(message.edited_at)
    put_in(base, ["message", "edited_at"], edited_at)
  end

  defp message_deleted_data(room, message) do
    %{
      "message" => %{
        "id" => message.id,
        "parent_id" => message.parent_id,
        "deleted_at" => message.deleted_at && DateTime.to_iso8601(message.deleted_at)
      },
      "room" => room_data(room)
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
