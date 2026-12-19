defmodule Techat.Release do
  @moduledoc """
  The operator's commands, for a release with no Mix installed and for the
  mix tasks alike, so both run the same code.

  In the release, `bin/techatctl` calls `main/1` through `bin/techat eval`;
  `bin/techatctl help` lists the commands. Each function below returns
  `{:ok, text}` (for standard output), `{:note, text}` (for standard error,
  when standard output carries data) or `{:error, reason}`, and leaves
  printing to its caller.
  Commands that need the app start it without its web server, sweeps or
  upload folder reset (`start/0`), so they can run beside a running server.
  """

  import Ecto.Query, only: [from: 2]

  alias Techat.Repo
  alias Techat.Accounts.{Agents, Member, Scope}

  @app :techat

  @usage """
  Usage: techatctl COMMAND

    owner --name NAME --email EMAIL     create the first owner; password on standard input
    agent add --owner EMAIL --name NAME add an agent; prints only its token
    agent token add ID --owner EMAIL --name NAME
    agent token list ID --owner EMAIL
    agent token revoke ID TOKEN_ID --owner EMAIL
    agent list                          id, name, owner and state of every agent
    agent revoke ID                     revoke an agent
    search rebuild                      rebuild the search index
    push-keys [--rotate]                print the push public key, or make a new pair
    backup FILE                         back up the data folder to FILE (- for standard output)
    restore FILE [--force] [--keep-connections]
                                        restore a backup (- for standard input); stop techat first.
                                        Outbound webhooks are paused afterwards unless --keep-connections
    outbound status | pause | resume    outbound webhook deliveries, and the instance id
    token add --owner EMAIL --name NAME [--scopes read,write,admin,start_agents]
                                        a personal access token; prints only the token
    token list --owner EMAIL            id, name, scopes and last use of a person's tokens
    token rotate TOKEN_ID --owner EMAIL a new value for a token; prints only the token
    token revoke TOKEN_ID --owner EMAIL revoke a personal access token
    migrate                             run database migrations
    version                             the version of techat this is
  """

  @doc """
  Runs one `techatctl` command from its arguments, prints, and exits: 0 when
  it worked, 1 with one sentence on standard error when it failed, 2 with
  the usage on standard error when the command was not one it knows.
  """
  def main(args \\ System.argv()) do
    {status, device, text} = outcome(args)
    if text != "", do: IO.puts(device, text)
    System.halt(status)
  end

  @doc false
  # What `main/1` prints, where, and its exit status. Nothing a command
  # raises reaches the terminal as a stack trace.
  def outcome(args) do
    case run(args) do
      {:ok, text} -> {0, :stdio, text}
      {:note, text} -> {0, :stderr, text}
      {:error, reason} -> {1, :stderr, reason}
      {:usage, text} -> {2, :stderr, text}
    end
  rescue
    error -> {1, :stderr, "The command failed: #{one_line(Exception.message(error))}"}
  end

  defp one_line(text),
    do: text |> String.split("\n", trim: true) |> List.first("") |> String.trim()

  @doc false
  def run(args) when is_list(args) do
    if Enum.any?(args, &(&1 in ["--help", "-h"])), do: usage(), else: command(args)
  end

  defp command(["owner" | args]) do
    with {:ok, %{name: name, email: email}} <- options(args, [:name, :email]),
         {:ok, password} <- read_password() do
      create_owner(name, email, password)
    end
  end

  defp command(["agent", "add" | args]) do
    with {:ok, %{owner: owner, name: name}} <- options(args, [:owner, :name]) do
      add_agent(owner, name)
    end
  end

  defp command(["agent", "token", "add", id | args]) do
    with {:ok, opts} <- options(args, [:owner, :name]) do
      token_command(opts.owner, fn scope -> Agents.add_token(scope, id, opts.name) end)
    end
  end

  defp command(["agent", "token", "list", id | args]) do
    with {:ok, opts} <- options(args, [:owner]) do
      token_command(opts.owner, fn scope ->
        with {:ok, tokens} <- Agents.list_tokens(scope, id) do
          {:ok,
           Enum.map_join(tokens, "\n", fn t ->
             used = if t.last_used_at, do: DateTime.to_iso8601(t.last_used_at), else: "never"
             Enum.join([t.id, t.name, used], "\t")
           end)}
        end
      end)
    end
  end

  defp command(["agent", "token", "revoke", id, token_id | args]) do
    with {:ok, opts} <- options(args, [:owner]) do
      token_command(opts.owner, fn scope -> Agents.revoke_token(scope, id, token_id) end)
    end
  end

  defp command(["agent", "list"]), do: list_agents()
  defp command(["agent", "revoke", id]), do: revoke_agent(id)
  defp command(["search", "rebuild"]), do: rebuild_search()
  defp command(["push-keys"]), do: push_keys(false)
  defp command(["push-keys", "--rotate"]), do: push_keys(true)
  defp command(["backup", file]) when file != "", do: backup(file)

  defp command(["restore", file | flags]) when file != "" do
    if flags -- ["--force", "--keep-connections"] == [] and flags == Enum.uniq(flags),
      do: restore(file, "--force" in flags, "--keep-connections" in flags),
      else: usage()
  end

  defp command(["outbound", "status"]), do: outbound(:status)
  defp command(["outbound", "pause"]), do: outbound(:pause)
  defp command(["outbound", "resume"]), do: outbound(:resume)

  defp command(["token", "add" | args]) do
    parsed = OptionParser.parse(args, strict: [owner: :string, name: :string, scopes: :string])

    case parsed do
      {opts, [], []} ->
        if is_nil(opts[:owner]) or is_nil(opts[:name]), do: throw(:usage)

        scopes =
          case opts[:scopes] do
            nil -> Techat.Accounts.PersonalToken.default_scopes()
            list -> String.split(list, ",", trim: true) |> Enum.map(&String.trim/1)
          end

        pat_command(opts[:owner], fn scope ->
          case Techat.Accounts.PersonalTokens.add_token(scope, %{
                 "name" => opts[:name],
                 "scopes" => scopes
               }) do
            {:ok, _record, token} -> {:ok, token}
            error -> error
          end
        end)

      _ ->
        usage()
    end
  catch
    :usage -> usage()
  end

  defp command(["token", "list" | args]) do
    with {:ok, opts} <- options(args, [:owner]) do
      pat_command(opts.owner, fn scope ->
        {:ok,
         scope
         |> Techat.Accounts.PersonalTokens.list_tokens()
         |> Enum.map_join("\n", fn t ->
           used = if t.last_used_at, do: DateTime.to_iso8601(t.last_used_at), else: "never"
           Enum.join([t.id, t.name, Enum.join(t.scopes, ","), used], "\t")
         end)}
      end)
    end
  end

  defp command(["token", "rotate", id | args]) do
    with {:ok, opts} <- options(args, [:owner]) do
      pat_command(opts.owner, fn scope ->
        case Techat.Accounts.PersonalTokens.rotate_token(scope, id) do
          {:ok, _record, token} -> {:ok, token}
          error -> error
        end
      end)
    end
  end

  defp command(["token", "revoke", id | args]) do
    with {:ok, opts} <- options(args, [:owner]) do
      pat_command(opts.owner, fn scope ->
        with :ok <- Techat.Accounts.PersonalTokens.revoke_token(scope, id),
             do: {:ok, "Token revoked."}
      end)
    end
  end

  defp command(["migrate"]), do: migrate()
  defp command(["version"]), do: {:ok, version()}
  defp command(["help"]), do: {:ok, String.trim_trailing(@usage)}
  defp command(_args), do: usage()

  defp usage, do: {:usage, String.trim_trailing(@usage)}

  @doc "This techat's version, from the VERSION file through `mix.exs`."
  def version, do: to_string(Application.spec(@app, :vsn))

  # Every one of `names` given once as `--name value`, and nothing else.
  defp options(args, names) do
    case OptionParser.parse(args, strict: Enum.map(names, &{&1, :string})) do
      {opts, [], []} ->
        if Enum.all?(names, &Keyword.has_key?(opts, &1)), do: {:ok, Map.new(opts)}, else: usage()

      _ ->
        usage()
    end
  end

  defp read_password do
    case IO.read(:stdio, :line) do
      line when is_binary(line) ->
        {:ok, line |> String.trim_trailing("\n") |> String.trim_trailing("\r")}

      _ ->
        {:error, "Give the password on standard input."}
    end
  end

  @doc "Runs the database migrations (the release also does this at start)."
  def migrate do
    Application.ensure_all_started(:ecto_sqlite3)
    Application.ensure_loaded(@app)

    for repo <- Application.fetch_env!(@app, :ecto_repos) do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end

    {:ok, "Migrated."}
  end

  @doc """
  Starts the app for a command: the database (migrated), PubSub and the
  limits, but not the web server, the sweeps or anything that clears the
  data folder. Does nothing when the app is already running (in tests, or
  a mix task in a running session). Logging is silenced while it starts and
  kept to warnings after, so only the command's own lines reach the
  terminal.
  """
  def start do
    if not List.keymember?(Application.started_applications(), @app, 0) do
      Application.load(@app)
      Application.put_env(@app, :tool, true)
      Logger.configure(level: :none)

      try do
        {:ok, _} = Application.ensure_all_started(@app)
      after
        # Warnings and errors only from here: no query logs, which would
        # show what a command writes, passwords' hashes included.
        Logger.configure(level: :warning)
      end
    end

    :ok
  end

  @doc "Creates the first owner, as the `/setup` page does."
  def create_owner(name, email, password) do
    start()
    attrs = %{"name" => name, "email" => email, "password" => password}

    case Techat.Accounts.create_first_owner(attrs) do
      {:ok, owner} -> {:ok, "Created the owner #{owner.name} <#{owner.email}>."}
      {:error, :already_set_up} -> {:error, "An owner already exists, so nothing was changed."}
      {:error, changeset} -> {:error, "The owner was not created: #{errors(changeset)}"}
    end
  end

  @doc "Adds an agent owned by the active person with `owner_email`; the text is its token."
  def add_agent(owner_email, name) do
    start()

    owner = active_person(owner_email)

    case owner && Agents.add_agent(Scope.for_member(owner), %{"name" => name}) do
      nil -> {:error, "No active person signs in with #{owner_email}, so no agent was added."}
      {:ok, _agent, token} -> {:ok, token}
      {:error, %Ecto.Changeset{} = cs} -> {:error, "The agent was not added: #{errors(cs)}"}
      {:error, _} -> {:error, "The agent was not added."}
    end
  end

  defp active_person(owner_email) do
    Repo.one(
      from(m in Member,
        where: m.email == ^owner_email and m.kind == "person" and is_nil(m.deactivated_at)
      )
    )
  end

  defp token_command(email, action) do
    start()
    owner = active_person(email)

    case owner && action.(Scope.for_member(owner)) do
      :ok -> {:ok, "Token revoked."}
      {:ok, text} -> {:ok, text}
      {:error, :name_taken} -> {:error, "That token name is already in use."}
      {:error, :invalid_name} -> {:error, "Use a token name of 1 to 64 printable characters."}
      {:error, :too_fast} -> {:error, "Too many tokens. Try again in a minute."}
      _ -> {:error, "Check the owner email, agent id and token id."}
    end
  end

  defp pat_command(email, action) do
    start()
    person = active_person(email)

    case person && action.(Scope.for_member(person)) do
      nil -> {:error, "No active person signs in with #{email}."}
      {:ok, text} -> {:ok, text}
      {:error, :too_fast} -> {:error, "Too many tokens. Try again in a minute."}
      {:error, :too_many} -> {:error, "That person has too many tokens. Revoke one first."}
      {:error, %Ecto.Changeset{} = cs} -> {:error, "The token was not made: #{errors(cs)}"}
      _ -> {:error, "Check the owner email and token id."}
    end
  end

  @doc """
  Outbound webhook deliveries: `:status` prints the instance id and whether
  they are paused; `:pause` and `:resume` change that.
  """
  def outbound(action) do
    start()

    case action do
      :pause -> Techat.Instance.pause_outbound("manual")
      :resume -> Techat.Instance.resume_outbound()
      :status -> :ok
    end

    status = Techat.Instance.outbound_status()

    state =
      cond do
        not status.paused -> "Outbound webhooks are on."
        status.reason == "restore" -> "Outbound webhooks are paused since a restore."
        true -> "Outbound webhooks are paused."
      end

    {:ok, "Instance #{Techat.Instance.instance_id()}\n#{state}"}
  end

  @doc "One tab-separated line per agent: id, name, owner's email, `active` or `revoked`."
  def list_agents do
    start()

    with {:ok, owner} <- install_owner() do
      scope = Scope.for_member(owner)

      lines =
        for agent <- Agents.list_agents(scope) ++ Agents.list_other_agents(scope) do
          status = if agent.deactivated_at, do: "revoked", else: "active"
          owner = if agent.owner, do: agent.owner.email, else: "-"
          Enum.join([agent.id, agent.name, owner, status], "\t")
        end

      {:ok, Enum.join(lines, "\n")}
    end
  end

  @doc "Revokes an agent, acting as the install's owner."
  def revoke_agent(id) do
    start()

    with {:ok, owner} <- install_owner() do
      case Agents.revoke_agent(Scope.for_member(owner), id) do
        {:ok, agent} -> {:ok, "Revoked #{agent.name} (#{agent.id})."}
        {:error, _} -> {:error, "No agent has the id #{id}, so nothing was revoked."}
      end
    end
  end

  @doc "Drops and rebuilds the search index."
  def rebuild_search do
    start()
    {:ok, count} = Techat.Search.rebuild()
    {:ok, "Indexed #{count} #{if count == 1, do: "message", else: "messages"}."}
  end

  @doc """
  The push public key, or, with `rotate`, a new key pair (every device
  subscribed with the old key is removed and must turn notifications on
  again). The private key is never printed.
  """
  def push_keys(rotate) do
    start()

    if rotate do
      removed = Techat.Push.rotate_keys!()
      devices = if removed == 1, do: "device", else: "devices"

      {:ok,
       "Made a new push key pair. Removed #{removed} #{devices} subscribed with the old key; " <>
         "each person turns notifications on again on each device.\n" <>
         "Public key: #{Techat.Push.public_key()}"}
    else
      {:ok, Techat.Push.public_key()}
    end
  end

  @doc """
  Backs up the data folder to `file`, or to standard output for `-`
  (`Techat.Backup.create/3`); then the message goes to standard error.
  """
  def backup(file) do
    target = if file == "-", do: :stdout, else: file

    case Techat.Backup.create(Techat.Data.dir!(), target) do
      {:ok, %{manifest: manifest, swept: swept, undone: undone}} ->
        where = if file == "-", do: "standard output", else: Path.expand(file)
        missing = length(Map.get(manifest, "missing", []))

        text =
          (undone ++
             [
               Techat.Backup.Staging.swept_message(swept),
               "Backed up #{counts(manifest)} to #{where}.",
               missing > 0 &&
                 "#{missing} #{if missing == 1, do: "file was", else: "files were"} removed " <>
                   "while the backup ran and #{if missing == 1, do: "is", else: "are"} listed as missing."
             ])
          |> lines()

        if file == "-", do: {:note, text}, else: {:ok, text}

      {:error, reason} ->
        {:error, "No backup was made: #{reason}."}
    end
  end

  @doc """
  Restores the backup `file`, or standard input for `-`, into the data
  folder. Outbound webhooks are paused in the restored copy unless
  `keep_connections`.
  """
  def restore(file, force, keep_connections \\ false) do
    source = if file == "-", do: :stdin, else: file
    opts = [force: force, keep_connections: keep_connections]

    case Techat.Backup.restore(source, Techat.Data.dir!(), opts) do
      {:ok, %{manifest: manifest, kept: kept} = summary} ->
        missing = length(Map.get(manifest, "missing", []))

        text =
          (summary.undone ++
             [
               Techat.Backup.Staging.swept_message(summary.swept),
               "Restored #{counts(manifest)} from a backup made by techat #{manifest["version"]} " <>
                 "at #{manifest["created_at"]}.",
               missing > 0 &&
                 "#{missing} uploaded #{if missing == 1, do: "file was", else: "files were"} " <>
                   "already gone when the backup was made.",
               summary.migrations_run > 0 &&
                 "Ran #{summary.migrations_run} database migrations to bring it up to date.",
               summary.messages_indexed > 0 &&
                 "Rebuilt the search index (#{summary.messages_indexed} messages).",
               kept && "What it replaced is in #{kept}.",
               summary[:outbound_paused] &&
                 "Outbound webhooks are paused, so this copy sends nothing to other apps. " <>
                   "An owner resumes them on /admin or with: techatctl outbound resume"
             ])
          |> lines()

        {:ok, text}

      {:error, reason} ->
        {:error, "Nothing was restored: #{reason}."}
    end
  end

  defp lines(list), do: list |> Enum.filter(&is_binary/1) |> Enum.join("\n")

  defp counts(%{"counts" => counts}) do
    ~w(members rooms messages uploads)
    |> Enum.map(fn table -> "#{Map.get(counts, table, 0)} #{noun(table, counts[table])}" end)
    |> then(fn [a, b, c, d] -> "#{a}, #{b}, #{c} and #{d}" end)
  end

  defp noun(table, 1), do: String.trim_trailing(table, "s")
  defp noun(table, _), do: table

  defp install_owner do
    owner =
      Repo.one(
        from(m in Member,
          where: m.role == "owner" and is_nil(m.deactivated_at),
          order_by: [asc: m.id],
          limit: 1
        )
      )

    if owner,
      do: {:ok, owner},
      else: {:error, "This install has no active owner yet. Create the owner first."}
  end

  defp errors(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, _opts} -> message end)
    |> Enum.map_join(" ", fn {field, messages} -> "#{field}: #{Enum.join(messages, " ")}" end)
  end
end
