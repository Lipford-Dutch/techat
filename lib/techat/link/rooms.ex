defmodule Techat.Link.Rooms do
  @moduledoc "Room links, minimal previews and explicit person-initiated commands."
  import Ecto.Query
  alias Techat.{Accounts, Chat, Instance, Link, Repo}
  alias Techat.Chat.{Message, Room}
  alias Techat.Link.{Activity, Connection, Contract, Delivery, Project}

  def room_url(room), do: Link.origin() <> "/rooms/" <> room.slug
  defp thread_url(room, id), do: room_url(room) <> "/threads/#{id}"

  defp safe?(s),
    do:
      is_binary(s) and Techat.LogRedact.redact(s) == s and
        not String.contains?(s, ["whsec_", "ldlink_", "ldpair_"])

  defp title(room), do: if(safe?(room.name), do: room.name, else: "Room")

  def state(%Room{kind: "direct"}), do: %{active: [], projects: [], items: [], activity: []}

  def state(room) do
    if Repo.exists?(Connection),
      do: load_state(room),
      else: %{active: [], projects: [], items: [], activity: []}
  end

  defp load_state(room) do
    active =
      Repo.all(from c in Connection, where: c.status == "active")
      |> Enum.filter(&(&1.peer["app"] == "cairn"))

    projects = Repo.all(from p in Project, where: p.room_id == ^room.id)

    items =
      Enum.filter(projects, fn p ->
        !p.archived and
          Enum.any?(active, &(&1.id == p.connection_id and Link.granted?(&1, "items:write")))
      end)

    activity =
      Repo.all(
        from a in Activity,
          where: a.room_id == ^room.id,
          order_by: [desc: a.id],
          limit: 20,
          select: a.entry
      )

    %{active: active, projects: projects, items: items, activity: activity}
  end

  defp eligible?(scope, room),
    do: Chat.Access.full_member?(scope) and not Room.direct?(room) and Chat.can_post?(scope, room)

  def edit(scope, room, key, raw_project_id, action)
      when is_binary(raw_project_id) and action in ["link.created", "link.deleted"] do
    result =
      Repo.transact(fn ->
        with true <- eligible?(scope, room),
             %Connection{peer: %{"app" => "cairn"}} = c <-
               Repo.get_by(Connection, key: key, status: "active"),
             {:ok, project_id} <- parse_project_id(raw_project_id, c.peer["origin"]),
             true <- Regex.match?(~r/\A[A-Za-z0-9_-]{1,64}\z/, project_id) and safe?(project_id) do
          url = c.peer["origin"] <> "/projects/" <> project_id

          if mirror(c, room, project_id, url, action) do
            event = %{
              "protocol" => "link/v1",
              "id" => "evt_" <> Techat.Base58Token.random(26),
              "type" => action,
              "occurred_at" => Link.now(),
              "source" => Map.take(Link.identity(), ["app", "instance_id"]),
              "subject" => %{
                "app" => "techat",
                "type" => "room",
                "id" => to_string(room.id),
                "url" => room_url(room),
                "title" => title(room)
              },
              "actor" => nil,
              "links" => [
                %{
                  "app" => "cairn",
                  "type" => "project",
                  "id" => project_id,
                  "url" => url,
                  "instance_id" => c.instance_id
                }
              ],
              "cause" => nil,
              "data" => %{}
            }

            unless Contract.valid?("cairn-techat-events", event), do: Repo.rollback(:invalid)

            due =
              if c.peer["receives_push"] && Link.granted?(c, "events:write"),
                do: System.system_time(:second)

            Repo.insert!(%Delivery{
              connection_id: c.id,
              event_id: event["id"],
              event: event,
              due: due,
              attempts: 0
            })
          end

          {:ok, :ok}
        else
          _ -> {:error, :invalid}
        end
      end)

    if result == {:ok, :ok}, do: Link.room_changed(room.id, :ok), else: :error
  end

  def edit(_, _, _, _, _), do: :error

  defp parse_project_id(raw, origin) do
    trimmed = String.trim(raw)
    prefix = origin <> "/projects/"

    cond do
      String.starts_with?(trimmed, prefix) ->
        id =
          trimmed
          |> String.replace_prefix(prefix, "")
          |> String.split(["/", "?", "#"], parts: 2)
          |> hd()

        if id != "", do: {:ok, id}, else: :error

      String.contains?(trimmed, "://") ->
        :error

      true ->
        {:ok, trimmed}
    end
  end

  def mirror(c, room, id, url, "link.created") do
    {n, _} =
      Repo.insert_all(
        Project,
        [%{connection_id: c.id, room_id: room.id, project_id: id, url: url, archived: false}],
        on_conflict: :nothing
      )

    n == 1
  end

  def mirror(c, room, id, _url, "link.deleted") do
    {n, _} =
      Repo.delete_all(
        from p in Project,
          where: p.connection_id == ^c.id and p.room_id == ^room.id and p.project_id == ^id
      )

    n == 1
  end

  def previews(c, refs) do
    rooms =
      Repo.all(
        from r in Room,
          join: p in Project,
          on: p.room_id == r.id,
          where: p.connection_id == ^c.id and r.kind != "direct",
          distinct: true
      )

    %{
      "protocol" => "link/v1",
      "cache_seconds" => 300,
      "previews" => Enum.map(refs, &%{"ref" => &1, "preview" => preview(rooms, &1)})
    }
  end

  defp preview(rooms, %{"url" => url}) do
    Enum.find_value(rooms, fn room ->
      cond do
        url == room_url(room) ->
          summary(room, "room", room.id, url)

        String.starts_with?(url, thread_url(room, "")) ->
          preview([room], %{"type" => "thread", "id" => List.last(String.split(url, "/"))})
          |> exact(url)

        true ->
          nil
      end
    end)
  end

  defp preview(rooms, %{"type" => "room", "id" => id}) do
    if room = Enum.find(rooms, &(to_string(&1.id) == id)),
      do: summary(room, "room", room.id, room_url(room))
  end

  defp preview(rooms, %{"type" => "thread", "id" => id}) do
    with {:ok, n} <- Accounts.parse_id(id),
         true <- to_string(n) == id,
         %{parent_id: nil, deleted_at: nil, room_id: rid} <- Repo.get(Message, n),
         %Room{} = room <- Enum.find(rooms, &(&1.id == rid)) do
      summary(room, "thread", n, thread_url(room, n))
    else
      _ -> nil
    end
  end

  defp preview(_, _), do: nil
  defp exact(%{"url" => url} = p, url), do: p
  defp exact(_, _), do: nil

  defp summary(room, type, id, url) do
    %{
      "type" => type,
      "id" => to_string(id),
      "url" => url,
      "title" => if(type == "room", do: title(room), else: "Thread in " <> title(room)),
      "status" => if(room.archived_at, do: "Archived", else: "Active"),
      "updated_at" => DateTime.to_iso8601(room.updated_at)
    }
  end

  def refresh(room) do
    %{projects: projects, active: active} = state(room)

    updated =
      for c <- active,
          Link.granted?(c, "previews:read"),
          batch <-
            projects
            |> Enum.filter(
              &(&1.connection_id == c.id and (&1.fetched || 0) <= System.system_time(:second))
            )
            |> Enum.chunk_every(25) do
        refs = Enum.map(batch, &%{"url" => &1.url})
        body = Jason.encode!(%{"protocol" => "link/v1", "refs" => refs})

        with {:ok, 200, r} <- Link.call(c, "POST", "/api/link/v1/previews", body),
             true <- Contract.valid?("cairn-techat-previews-response", r),
             true <- Enum.map(r["previews"], & &1["ref"]) == refs do
          for {p, row} <- Enum.zip(batch, r["previews"]),
              v <- [row["preview"]],
              is_nil(v) or
                (v["type"] == "project" and v["id"] == p.project_id and safe?(v["title"])) do
            Repo.update_all(from(x in Project, where: x.id == ^p.id),
              set: [
                preview: Map.put(v || %{"title" => "No longer available"}, "as_of", Link.now()),
                fetched: System.system_time(:second) + (r["cache_seconds"] || 300),
                archived: is_nil(v) or v["status"] == "Archived"
              ]
            )
          end

          true
        else
          _ -> false
        end
      end

    if Enum.any?(updated), do: :changed, else: :ok
  end

  def send_item(
        scope,
        room,
        %{"project" => pid, "message" => mid, "type" => type, "kind" => kind, "title" => title} =
          params
      )
      when type in ["thread", "message"] and kind in ["card", "todo"] do
    with true <- eligible?(scope, room) and safe?(title) and String.trim(title) != "",
         {:ok, id} <- Accounts.parse_id(mid),
         %Message{deleted_at: nil} = m <- Repo.get_by(Message, id: id, room_id: room.id),
         true <- type == "message" or is_nil(m.parent_id),
         %Project{} = p <- Enum.find(state(room).items, &(to_string(&1.id) == pid)),
         %Connection{status: "active"} = c <- Repo.get(Connection, p.connection_id) do
      url =
        cond do
          type == "thread" -> thread_url(room, id)
          m.parent_id -> thread_url(room, m.parent_id) <> "?at=#{id}"
          true -> room_url(room) <> "?at=#{id}"
        end

      ref = %{
        "app" => "techat",
        "instance_id" => Instance.instance_id(),
        "type" => type,
        "id" => to_string(id),
        "title" => title,
        "url" => url
      }

      target = if params["target"] not in [nil, ""], do: params["target"]

      payload = %{
        "protocol" => "link/v1",
        "kind" => kind,
        "project_id" => p.project_id,
        "title" => title,
        "target_id" => target,
        "external_ref" => ref,
        "visible_to_clients" => false,
        "trigger" => "user_action"
      }

      digest =
        :crypto.hash(:sha256, "#{title}\0#{target || ""}")
        |> Base.url_encode64(padding: false)
        |> binary_part(0, 16)

      key = "techat:#{type}:#{id}:cairn:#{kind}:#{p.project_id}:#{digest}"

      with true <- is_nil(target) or safe?(target),
           true <- Contract.valid?("cairn-techat-item-create-request", payload),
           {:ok, n, r} when n in [200, 201] <-
             Link.call(c, "POST", "/api/projects/#{p.project_id}/items", Jason.encode!(payload), [
               {"idempotency-key", key}
             ]),
           true <- Contract.valid?("cairn-techat-item-create-response", r),
           true <-
             r["project"]["id"] == p.project_id and r["project"]["url"] == p.url and
               r["external_ref"]["url"] == url and r["item"]["type"] == kind and
               String.starts_with?(r["item"]["url"], c.peer["origin"] <> "/") do
        :ok
      else
        {:error, 409, _} -> {:error, :conflict}
        _ -> :error
      end
    else
      _ -> :error
    end
  end

  def send_item(_, _, _), do: :error
end
