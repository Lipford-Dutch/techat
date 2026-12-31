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
  alias Techat.Accounts.{Admin, Agents, Member, Scope}

  @app :techat

  @usage """
  Usage: techatctl COMMAND

    owner --name NAME --email EMAIL     create the first owner; password on standard input
    setup-code                          a new one-time code for /setup from another machine
    reset-link --email EMAIL            a one-time password reset link for that person (24 hours)
    invite                              a one-time invite link (7 days)
    invite --guest --rooms SLUG,SLUG    a one-time invite link for a guest of those rooms
    members list                        id, name, email, role and state of every person
    members deactivate --email EMAIL    sign them out and revoke their tokens and connectors
    members reactivate --email EMAIL    let them sign in again
    members owner --email EMAIL         make them an owner
    members member --email EMAIL        make a guest a member, or take the owner role away
                                        (never from the last owner)
    members guest --email EMAIL         make a member a guest: they see only the rooms they are in
    agent add --owner EMAIL --name NAME add an agent; prints only its token
    agent token add ID --owner EMAIL --name NAME
    agent token list ID --owner EMAIL
    agent token revoke ID TOKEN_ID --owner EMAIL
    agent list                          id, name, owner and state of every agent
    agent revoke ID                     revoke an agent
    search rebuild                      rebuild the search index
    uploads strip                       remove metadata from images stored before it was removed
    uploads thumbnails                  make thumbnails for images stored before they existed
    push-keys [--rotate]                print the push public key, or make a new pair
    backup FILE                         back up the data folder to FILE (- for standard output)
    restore FILE [--force] [--keep-connections] [--backup N]
                                        restore a backup (- for standard input); stop techat first.
                                        --backup says which, when the file holds more than one
                                        Outbound webhooks and push are paused afterwards unless --keep-connections
    restore --undo                      put the data folder back after a restore that was killed part way
    outbound status | pause | resume    outbound webhooks and push notifications, and the instance id
    token add --owner EMAIL --name NAME [--scopes read,write,admin,start_agents]
                                        a personal access token; prints only the token
    token list --owner EMAIL            id, name, scopes and last use of a person's tokens
    token rotate TOKEN_ID --owner EMAIL a new value for a token; prints only the token
    token revoke TOKEN_ID --owner EMAIL revoke a personal access token
    connector add --owner EMAIL --name NAME
                                        a connector token for that person; prints only the token
    connector list --owner EMAIL        id, name, last check-in and machine of a person's connectors
    connector revoke ID --owner EMAIL   revoke a connector; its token stops working at once
    migrate                             run database migrations
    version                             the version of techat this is
  """

  # How long a stopped command tries to say so: nobody may be reading.
  @say_ms 1_000

  @doc """
  Runs one `techatctl` command from its arguments, prints, and exits: 0 when
  it worked, 1 with one sentence on standard error when it failed, 2 with
  the usage on standard error when the command was not one it knows.
  """
  def main(args \\ System.argv()) do
    # What it prints is part of the work: nobody may read that either.
    status =
      case stoppable(fn -> args |> outcome() |> say() end, args) do
        {_, _, _} = failed -> say(failed)
        status -> status
      end

    System.halt(exit_status(status))
  end

  defp say({status, device, text}) do
    if text != "", do: IO.puts(device, text)
    status
  end

  # `techatctl` waits for the command and takes a plain 0 or 143 for one that
  # ended without a word (stopped as the VM started, say), so a command that
  # has said what it had to ends with another status there.
  defp exit_status(status) do
    if System.get_env("TECHAT_CTL"), do: %{0 => 100, 143 => 101}[status] || status, else: status
  end

  @doc false
  # Runs a command so that ending it (SIGTERM, and Ctrl-C through
  # `techatctl`) works at once and is not taken for success: the VM on its own
  # stops with status 0, and not while a read or a write waits. The work is a
  # process of its own, gone before anything is said about what it left; a
  # system call it is in goes with the VM, a moment later. Saying it has a
  # time limit, or a full pipe nobody reads would hold the stop. Returns what
  # `work` does, or halts.
  def stoppable(work, args \\ ["restore"]) do
    me = self()
    {pid, ref} = spawn_monitor(fn -> send(me, {:outcome, self(), work.()}) end)

    {:ok, trap} =
      System.trap_signal(:sigterm, fn ->
        ended = Process.monitor(pid)
        Process.exit(pid, :kill)

        receive do: ({:DOWN, ^ended, _, _, _} -> :ok)

        {_, said} =
          spawn_monitor(fn ->
            parts = ["techatctl was stopped before it finished." | stopped(args)]
            IO.puts(:stderr, Enum.join(parts, " "))
          end)

        receive do
          {:DOWN, ^said, _, _, _} -> :ok
        after
          @say_ms -> :ok
        end

        # Without waiting for what is still to be written.
        :erlang.halt(exit_status(143), flush: false)
      end)

    receive do
      {:outcome, ^pid, outcome} ->
        System.untrap_signal(:sigterm, trap)
        Process.demonitor(ref, [:flush])
        outcome

      {:DOWN, ^ref, _, _, :killed} ->
        # The trap above ends the program.
        Process.sleep(:infinity)

      {:DOWN, ^ref, _, _, reason} ->
        {1, :stderr, reason |> ended_by() |> failure()}
    end
  end

  # The folder itself says how far a restore got (`Techat.Backup.Swap`).
  defp stopped(["restore" | _]) do
    if Techat.Backup.Swap.interrupted(Techat.Data.dir!()) == [] do
      [
        "The data folder is complete: it holds what it held before or, if the restore " <>
          "was just done, the restored data. To be sure, run the restore again."
      ]
    else
      [
        "The restore did not finish and the data folder is not complete. Run " <>
          "`techatctl restore --undo` to put it back as it was, or run the restore again."
      ]
    end
  end

  defp stopped(["backup" | _]), do: ["Do not use what it wrote; run the backup again."]
  defp stopped(_args), do: []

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
    error -> {1, :stderr, failure(Exception.message(error))}
  end

  # A process the work was linked to (Ecto runs migrations in one) took it
  # along. The first line of an exit's text only says that it was an error.
  defp ended_by({%{__exception__: true} = error, stack}) when is_list(stack),
    do: Exception.message(error)

  defp ended_by({reason, {module, _call, args}}) when is_atom(module) and is_list(args),
    do: ended_by(reason)

  defp ended_by(reason), do: Exception.format_exit(reason)

  @doc false
  # On a full disk the database fails in many ways, none of which says so.
  def failure(message, full? \\ &Techat.Disk.full?/1) do
    dir = Techat.Data.dir!()

    if full?.(dir),
      do:
        "The command failed: the disk that holds #{dir} is full. Free some space, then try again.",
      else: "The command failed: #{one_line(message)}"
  end

  defp one_line(text),
    do: text |> String.split("\n", trim: true) |> List.first("") |> String.trim()

  @doc false
  def run(args) when is_list(args) do
    cond do
      Enum.any?(args, &(&1 in ["--help", "-h"])) -> usage()
      opens_database?(args) -> with :ok <- database_to_open(), do: command(args)
      true -> command(args)
    end
  end

  # Every command but these opens the database, so a data folder a newer
  # techat migrated is refused first, in one sentence. `restore` is the way
  # back from one (a backup taken before the update), so it may run, and so
  # may `backup`, so the folder can be kept before a restore replaces it: it
  # copies the database file and the uploads without this build's schema,
  # starting neither the repo nor a migration. Restoring that backup with
  # this build is still refused (`Techat.Backup.Database.check_techat/1`).
  defp opens_database?([first | _]), do: first not in ["help", "version", "restore", "backup"]
  defp opens_database?([]), do: false

  # Nor may one be opened while a restore has moved only part of the files;
  # `restore` and `backup` are the ways out of that too.
  defp database_to_open do
    with :ok <- Techat.Backup.unfinished_restore(Techat.Data.dir!()),
         do: Techat.SchemaCheck.check()
  end

  defp command(["owner" | args]) do
    with {:ok, %{name: name, email: email}} <- options(args, [:name, :email]),
         {:ok, password} <- read_password() do
      create_owner(name, email, password)
    end
  end

  defp command(["reset-link" | args]) do
    with {:ok, %{email: email}} <- options(args, [:email]), do: reset_link(email)
  end

  defp command(["setup-code"]), do: setup_code()
  defp command(["invite"]), do: invite()

  defp command(["invite" | args]) do
    case OptionParser.parse(args, strict: [guest: :boolean, rooms: :string]) do
      {[guest: true, rooms: rooms], [], []} -> invite_guest(rooms)
      {[rooms: rooms, guest: true], [], []} -> invite_guest(rooms)
      {[guest: true], [], []} -> {:error, "A guest invite needs --rooms with at least one room."}
      _ -> usage()
    end
  end

  defp command(["members", "list"]), do: list_members()

  defp command(["members", action | args])
       when action in ["deactivate", "reactivate", "owner", "member", "guest"] do
    with {:ok, %{email: email}} <- options(args, [:email]), do: member_action(action, email)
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
  defp command(["uploads", "strip"]), do: strip_uploads()
  defp command(["uploads", "thumbnails"]), do: thumbnail_uploads()
  defp command(["push-keys"]), do: push_keys(false)
  defp command(["push-keys", "--rotate"]), do: push_keys(true)
  defp command(["backup", file]) when file != "", do: backup(file)

  defp command(["restore", "--undo"]), do: undo_restore()

  defp command(["restore", "--undo" | _]), do: usage()

  defp command(["restore", file | flags]) when file != "" do
    case restore_options(flags) do
      {:ok, opts} -> restore(file, opts)
      {:error, sentence} -> {:usage, sentence}
      :error -> usage()
    end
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

  defp command(["connector", "add" | args]) do
    with {:ok, %{owner: owner, name: name}} <- options(args, [:owner, :name]) do
      connector_command(owner, fn scope ->
        case Techat.Work.Connectors.add_connector(scope, %{"name" => name}) do
          {:ok, _connector, token} -> {:ok, token}
          {:error, :not_found} -> {:error, :guest}
          error -> error
        end
      end)
    end
  end

  defp command(["connector", "list" | args]) do
    with {:ok, %{owner: owner}} <- options(args, [:owner]) do
      connector_command(owner, fn scope ->
        {:ok,
         scope
         |> Techat.Work.Connectors.list_connectors()
         |> Enum.map_join("\n", fn c ->
           seen = if c.last_seen_at, do: DateTime.to_iso8601(c.last_seen_at), else: "never"
           Enum.join([c.id, c.name, seen, c.machine || "-"], "\t")
         end)}
      end)
    end
  end

  defp command(["connector", "revoke", id | args]) do
    with {:ok, %{owner: owner}} <- options(args, [:owner]) do
      connector_command(owner, fn scope ->
        case Techat.Work.Connectors.revoke_connector(scope, id) do
          :ok -> {:ok, "Connector revoked."}
          _ -> {:error, "No connector #{id} belongs to #{owner}."}
        end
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

  @doc false
  # What `restore FILE` is told, each at most once: `{:ok, opts}`, a sentence
  # about a number that is none, or `:error`.
  def restore_options(flags, opts \\ [])
  def restore_options([], opts), do: {:ok, opts}

  def restore_options([flag | rest], opts) when flag in ["--force", "--keep-connections"] do
    key = if flag == "--force", do: :force, else: :keep_connections
    if opts[key], do: :error, else: restore_options(rest, [{key, true} | opts])
  end

  def restore_options(["--backup", text | rest], opts) do
    case {opts[:backup], Integer.parse(text)} do
      {nil, {n, ""}} when n > 0 ->
        restore_options(rest, [{:backup, n} | opts])

      {nil, _} ->
        {:error,
         "--backup takes the number of a backup in the file, 1 for the first; it was #{inspect(text)}."}

      _ ->
        :error
    end
  end

  def restore_options(_flags, _opts), do: :error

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
    dir = Techat.Data.dir!()

    Techat.RestoreLock.sharing(dir, fn ->
      with :ok <- Techat.Backup.unfinished_restore(dir) do
        migrate = &Techat.Backup.Database.run_migrations(&1, :up, all: true)
        {:ok, result, _} = Ecto.Migrator.with_repo(Techat.Repo, migrate)
        with {:ok, _} <- result, do: {:ok, "Migrated."}
      end
    end)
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
        with {:error, {_app, reason}} <- Application.ensure_all_started(@app),
             do: raise("techat could not start: #{one_line(Application.format_error(reason))}")
      after
        # Warnings and errors only from here: no query logs, which would
        # show what a command writes, passwords' hashes included.
        Logger.configure(level: :warning)
      end
    end

    :ok
  end

  @doc """
  Creates the first owner, as the `/setup` page does. The shell is this
  machine, so no setup code is needed.
  """
  def create_owner(name, email, password) do
    start()
    attrs = %{"name" => name, "email" => email, "password" => password}

    case Techat.Accounts.create_first_owner(attrs, :local) do
      {:ok, owner} -> {:ok, "Created the owner #{owner.name} <#{owner.email}>."}
      {:error, :already_set_up} -> {:error, "An owner already exists, so nothing was changed."}
      {:error, changeset} -> {:error, "The owner was not created: #{errors(changeset)}"}
    end
  end

  @doc """
  A new one-time setup code, for `/setup` opened from anywhere but this
  machine while there is no owner. It replaces the code the server printed
  at start, and works until the server next starts, which prints a new one.
  The code is the first line, alone; the lines after it say so.
  """
  def setup_code do
    start()

    if Techat.Accounts.setup_needed?(),
      do:
        {:ok,
         Techat.Accounts.SetupCode.new!() <>
           "\nThis code replaces the one in the log and works until the server next starts; " <>
           "the server prints a new one to its log at each start while there is no owner."},
      else: {:error, "This install already has an owner, so no setup code is needed."}
  end

  @doc """
  A one-time password reset link for the person with `email`, the same as
  an owner makes on Members: it works once, for 24 hours, and earlier links
  for that person stop working. The shell is the authority, so no owner is
  needed; this is how an owner who forgot their password gets back in. The
  text is only the link.
  """
  def reset_link(email) do
    start()

    with {:ok, person} <- person(email) do
      case Admin.create_reset_token(:operator, person.id) do
        {:ok, token} ->
          {:ok, public_url("/reset-password?token=#{token}")}

        {:error, :deactivated} ->
          {:error, "#{email} is deactivated, so no link was made; reactivate them first."}
      end
    end
  end

  @doc "A one-time invite link, as Members makes: it works once, for 7 days. The text is only the link."
  def invite do
    start()

    # Someone joining by invite is a member, so the owner comes first.
    with {:ok, _owner} <- install_owner() do
      {:ok, _invite, token} = Techat.Accounts.Invites.create_invite(:operator)
      {:ok, public_url("/invite?token=#{token}")}
    end
  end

  @doc """
  A one-time invite link for a guest of the rooms with these slugs
  (comma-separated): they see only those rooms and their direct messages.
  The text is only the link.
  """
  def invite_guest(slugs) do
    start()

    slugs = slugs |> String.split(",", trim: true) |> Enum.map(&String.trim/1)

    rooms =
      Repo.all(
        from(r in Techat.Chat.Room,
          where: r.slug in ^slugs and r.kind != "direct" and is_nil(r.archived_at)
        )
      )

    missing = slugs -- Enum.map(rooms, & &1.slug)

    with {:ok, _owner} <- install_owner(),
         true <- (slugs != [] and missing == []) || {:error, no_rooms(missing)},
         {:ok, _invite, token} <-
           Techat.Accounts.Invites.create_invite(:operator,
             role: "guest",
             room_ids: Enum.map(rooms, & &1.id)
           ) do
      {:ok, public_url("/invite?token=#{token}")}
    else
      {:error, :no_rooms} -> {:error, no_rooms([])}
      error -> error
    end
  end

  defp no_rooms([]), do: "Name at least one room with --rooms, so no invite was made."

  defp no_rooms(missing),
    do:
      "No open or private room has the address #{Enum.join(missing, ", ")}, so no invite was made."

  @doc "One tab-separated line per person: id, name, email, `owner`, `member` or `guest`, `active` or `deactivated`."
  def list_members do
    start()

    lines =
      from(m in Member, where: m.kind == "person", order_by: [asc: m.name, asc: m.id])
      |> Repo.all()
      |> Enum.map(fn m ->
        state = if m.deactivated_at, do: "deactivated", else: "active"
        Enum.join([m.id, m.name, m.email, m.role, state], "\t")
      end)

    {:ok, Enum.join(lines, "\n")}
  end

  @doc """
  Deactivates, reactivates, makes an owner of, makes a member of (from a
  guest, or taking the owner role), or makes a guest of the person with
  `email` (`"deactivate"`, `"reactivate"`, `"owner"`, `"member"`,
  `"guest"`), by the same rules as Members: the last active owner is never
  deactivated or made a member, and someone with agents is not made a guest.
  """
  def member_action(action, email) do
    start()

    with {:ok, person} <- person(email) do
      result =
        case action do
          "deactivate" -> Admin.deactivate_member(:operator, person.id)
          "reactivate" -> Admin.reactivate_member(:operator, person.id)
          "owner" -> Admin.make_owner(:operator, person.id)
          "member" when person.role == "guest" -> Admin.make_member(:operator, person.id)
          "member" -> Admin.remove_owner(:operator, person.id)
          # An owner is made a member first, whatever else stands in the
          # way: the order docs/guide/guests.md gives.
          "guest" when person.role == "owner" -> {:error, :owner}
          "guest" -> Admin.make_guest(:operator, person.id)
        end

      case result do
        {:ok, member} ->
          done = if action == "member" and person.role == "guest", do: "from_guest", else: action
          {:ok, member_done(done, member)}

        {:error, :last_owner} ->
          {:error,
           "#{member_label(person)} is the last active owner, so nothing was changed; " <>
             "make someone else an owner first."}

        {:error, :deactivated} ->
          {:error,
           "#{member_label(person)} is deactivated, so nothing was changed; reactivate them first."}

        {:error, :has_agents} ->
          {:error,
           "#{member_label(person)} has agents, so nothing was changed; revoke their agents first (a guest has none)."}

        {:error, :owner} ->
          {:error,
           "#{member_label(person)} is an owner, so nothing was changed; make them a member first."}

        {:error, :guest} ->
          {:error,
           "#{member_label(person)} is a guest, so nothing was changed; make them a member first."}

        {:error, _} ->
          {:error, "Nothing was changed."}
      end
    end
  end

  defp member_done("deactivate", m),
    do:
      "Deactivated #{member_label(m)}: they cannot sign in, and their personal access tokens and connectors are revoked. " <>
        "Pages they have open on a running server close within 30 seconds."

  defp member_done("reactivate", m),
    do:
      "Reactivated #{member_label(m)}: they can sign in again, and their agents' tokens work again. " <>
        "Personal access tokens and connectors were revoked; they make new ones on their profile."

  defp member_done("owner", m), do: "#{member_label(m)} is an owner."

  defp member_done("guest", m),
    do:
      "#{member_label(m)} is a guest: they see only the rooms they are in and their direct messages. " <>
        "Their personal access tokens and connectors are revoked."

  defp member_done("from_guest", m),
    do: "#{member_label(m)} is a member, not a guest: they see every open room again."

  defp member_done("member", m),
    do:
      "#{member_label(m)} is a member, not an owner. " <>
        "Their open Members and Connections pages on a running server close within 30 seconds."

  defp member_label(m), do: "#{m.name} <#{m.email}>"

  # Any person with that email, active or not.
  defp person(email) do
    case Repo.one(from(m in Member, where: m.email == ^email and m.kind == "person")) do
      %Member{} = member -> {:ok, member}
      nil -> {:error, "No person signs in with #{email}, so nothing was changed."}
    end
  end

  @doc false
  # The install's public address and a path, as the server's links have
  # them. Commands run without the web server, so this reads the endpoint's
  # configuration rather than asking the endpoint.
  def public_url(path) do
    config = Application.get_env(@app, TechatWeb.Endpoint, [])
    url = Keyword.get(config, :url, [])
    scheme = Keyword.get(url, :scheme, "http")
    port = Keyword.get(url, :port) || get_in(config, [:http, :port])

    port =
      case port do
        p when is_integer(p) -> p
        p when is_binary(p) -> String.to_integer(p)
        _ -> nil
      end

    base =
      %URI{scheme: scheme, host: Keyword.get(url, :host, "localhost"), port: port}
      |> URI.to_string()

    base <> path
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

  # A person's connectors, as on Connectors and tokens (`/settings/tokens`),
  # through the same context functions (`Techat.Work.Connectors`).
  defp connector_command(email, action) do
    start()
    person = active_person(email)

    case person && action.(Scope.for_member(person)) do
      nil ->
        {:error, "No active person signs in with #{email}."}

      {:ok, text} ->
        {:ok, text}

      {:error, :guest} ->
        {:error, "A guest has no connectors. Make #{email} a member first."}

      {:error, :too_fast} ->
        {:error, "Too many connectors made just now. Try again in a minute."}

      {:error, :too_many} ->
        {:error,
         "That person has #{Techat.Work.Connectors.max_per_person()} connectors. Revoke one first."}

      {:error, %Ecto.Changeset{} = cs} ->
        {:error, "The connector was not made: #{errors(cs)}"}

      {:error, text} when is_binary(text) ->
        {:error, text}
    end
  end

  @doc """
  Outbound deliveries, webhooks and push notifications: `:status` prints
  the instance id and whether they are paused; `:pause` and `:resume`
  change that.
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
        not status.paused ->
          "Outbound webhooks and push notifications are on."

        status.reason == "restore" ->
          "Outbound webhooks and push notifications are paused since a restore."

        true ->
          "Outbound webhooks and push notifications are paused."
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

  @doc """
  Removes location, camera and other metadata from JPEG, PNG and WebP files
  stored before techat removed it on upload, and says how many it changed.
  """
  def strip_uploads do
    start()
    {:ok, %{changed: changed, too_large: too_large}} = Techat.Uploads.strip_stored()
    images = if changed == 1, do: "image", else: "images"

    skipped =
      if too_large > 0,
        do:
          "\n#{too_large} over #{div(Techat.Uploads.Metadata.max_strip_bytes(), 1_000_000)} MB " <>
            "#{if too_large == 1, do: "was", else: "were"} left as stored.",
        else: ""

    {:ok, "Removed metadata from #{changed} stored #{images}." <> skipped}
  end

  @doc """
  Makes thumbnails for image attachments stored before thumbnails existed,
  and tries again those the server could not queue (and, with no server
  running, those it left queued), one at a time, and says how many it
  made, skipped and could not make. Safe beside a running server and safe
  to run again; a stopped run picks up where it left off.
  """
  def thumbnail_uploads do
    start()

    # On standard error at once: if this image ends the program again, nothing
    # after it is said.
    retrying = fn upload ->
      IO.puts(
        :stderr,
        "The others are done. Now #{inspect(upload.original_name)} (upload #{upload.id}) again: " <>
          "an earlier run ended while it made this preview."
      )
    end

    {:ok, counts} = Techat.Uploads.Thumbnails.backfill(fn _ -> :ok end, retrying)
    {:ok, Techat.Uploads.Thumbnails.summary(counts)}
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

      # Whatever read standard output ended first.
      {:error, :not_read} ->
        {:error, "The backup was not read to its end, so it is not complete."}

      {:error, reason} ->
        {:error, "No backup was made: #{reason}."}
    end
  end

  @doc """
  Restores the backup `file`, or standard input for `-`, into the data
  folder. The options are those of `Techat.Backup.restore/3`: outbound webhooks
  and push are paused in the restored copy unless `keep_connections`.
  """
  def restore(file, opts \\ []) do
    source = if file == "-", do: :stdin, else: file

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
                 "Outbound webhooks and push notifications are paused, so this copy sends " <>
                   "nothing to other apps or to anyone's devices. " <>
                   "An owner resumes them on /admin or with: techatctl outbound resume"
             ])
          |> lines()

        {:ok, text}

      {:error, reason} ->
        {:error, "Nothing was restored: #{String.trim_trailing(reason, ".")}."}
    end
  end

  @doc """
  Puts the data folder back as it was before a restore that was cut short
  while it moved files (`Techat.Backup.undo/2`).
  """
  def undo_restore do
    case Techat.Backup.undo(Techat.Data.dir!()) do
      {:ok, []} -> {:ok, "No restore was cut short here, so there was nothing to undo."}
      {:ok, messages} -> {:ok, Enum.join(messages, "\n")}
      {:error, reason} -> {:error, "The restore was not undone: #{reason}."}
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
