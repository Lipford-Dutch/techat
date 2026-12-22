import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/techat start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :techat, TechatWeb.Endpoint, server: true
end

# A setting that cannot work stops the start here, with a sentence naming
# the variable and a correct example, rather than starting half-configured.
# Every variable is listed, with its default, in docs/CONFIG.md.
whole_number = fn name, default, min, max, example ->
  case String.trim(System.get_env(name, "")) do
    "" ->
      default

    value ->
      case Integer.parse(value) do
        {n, ""} when n >= min and n <= max ->
          n

        _ ->
          raise "#{name} must be a whole number from #{min} to #{max}, for example #{name}=#{example}; it is #{inspect(value)}."
      end
  end
end

port = whole_number.("PORT", 4000, 1, 65_535, 4000)
config :techat, TechatWeb.Endpoint, http: [port: port]

# The reverse proxies or tunnel in front of techat, whose X-Forwarded-For
# header names the client (see TechatWeb.RemoteIp). Empty: the header is
# ignored. Each entry is an address or a CIDR range.
trusted_proxies = System.get_env("TECHAT_TRUSTED_PROXIES", "")

for entry <- String.split(trusted_proxies, ",", trim: true),
    entry = String.trim(entry),
    entry != "" do
  {address, bits} =
    case String.split(entry, "/") do
      [address] -> {address, nil}
      [address, bits] -> {address, bits}
      _ -> {entry, "bad"}
    end

  ok =
    case :inet.parse_strict_address(String.to_charlist(address)) do
      {:ok, ip} ->
        size = if tuple_size(ip) == 4, do: 32, else: 128
        bits == nil or match?({n, ""} when n >= 0 and n <= size, Integer.parse(bits))

      _ ->
        false
    end

  if not ok do
    raise "TECHAT_TRUSTED_PROXIES has #{inspect(entry)}, which is not an address or a CIDR range; " <>
            "write them comma-separated, for example TECHAT_TRUSTED_PROXIES=10.47.53.0/24,127.0.0.1."
  end
end

config :techat, :trusted_proxies, trusted_proxies

# First run (/setup) asks everyone for the setup code the server prints to
# its log. TECHAT_LOCAL_SETUP=true lets a browser on this machine
# (TechatWeb.RemoteIp.local?/1) set up with no code: whoever starts the
# server opts into it, as the desktop app does for its own local server.
# A forwarder on the host (ssh -R, socat, a proxy that adds no header)
# connects from loopback too, so a server that may sit behind one never
# sets it. false, empty or unset: everyone gives the code; any other value
# stops the boot rather than guess. Development and the tests opt in
# (config/dev.exs, config/test.exs) unless it is set.
case System.get_env("TECHAT_LOCAL_SETUP") do
  nil ->
    if config_env() == :prod, do: config(:techat, :local_setup, false)

  value ->
    local_setup? =
      case String.trim(value) do
        "true" ->
          true

        value when value in ["false", ""] ->
          false

        _ ->
          raise "TECHAT_LOCAL_SETUP must be true or false, for example TECHAT_LOCAL_SETUP=false; it is #{inspect(value)}."
      end

    config :techat, :local_setup, local_setup?
end

# Upload limits, in MB (decimal): a file attached to a message, a member's
# photo, and everything one member uploads in an hour. A value that is not
# a positive whole number stops the boot.
upload_mb = fn name, default -> whole_number.(name, default, 1, 10_000, default) end

config :techat, Techat.Uploads,
  max_upload_mb: upload_mb.("TECHAT_MAX_UPLOAD_MB", 25),
  max_photo_mb: upload_mb.("TECHAT_MAX_PHOTO_MB", 5),
  max_upload_mb_per_hour: upload_mb.("TECHAT_MAX_UPLOAD_MB_PER_HOUR", 500)

# Image thumbnails (#102): an image with more pixels than this, in
# megapixels, gets no thumbnail and never reaches the image library; nor
# does one that must be decoded whole (a progressive JPEG, an interlaced
# PNG, a GIF or WebP) and would need more than max_decode_mb to do it.
config :techat, Techat.Uploads.Thumbnails,
  max_megapixels: whole_number.("TECHAT_THUMBNAIL_MAX_MEGAPIXELS", 50, 1, 1_000, 50),
  max_decode_mb: whole_number.("TECHAT_THUMBNAIL_MAX_DECODE_MB", 48, 8, 4_096, 48)

# The most a restore may unpack, in GB (decimal): an archive whose entries
# declare more is refused before anything is written (Techat.Backup).
config :techat, Techat.Backup,
  max_restore_gb: whole_number.("TECHAT_MAX_RESTORE_GB", 100, 1, 100_000, 100)

# How long a queued work request waits for a connector to take it before
# failing, in hours (Techat.Work.Timeouts).
config :techat, Techat.Work,
  queue_timeout_hours: whole_number.("TECHAT_WORK_QUEUE_TIMEOUT_HOURS", 24, 1, 720, 24)

# Public agent discovery (/llms.txt and /.well-known/techat.json): enabled by
# default, zero PII, toggleable with TECHAT_AGENT_DISCOVERY=false.
agent_discovery? =
  case System.get_env("TECHAT_AGENT_DISCOVERY", "") |> String.trim() |> String.downcase() do
    "" ->
      true

    value when value in ["true", "1"] ->
      true

    value when value in ["false", "0"] ->
      false

    value ->
      raise "TECHAT_AGENT_DISCOVERY must be true or false, for example TECHAT_AGENT_DISCOVERY=false; it is #{inspect(value)}."
  end

config :techat, :agent_discovery, agent_discovery?

# Where the account menu's Help goes (a full http or https address). Unset,
# the site_url in mkdocs.yml; with neither, the menu has no Help.
help_url = String.trim(System.get_env("TECHAT_HELP_URL", ""))

unless help_url == "" or
         match?(
           %URI{scheme: s, host: h} when s in ["http", "https"] and is_binary(h) and h != "",
           URI.parse(help_url)
         ) do
  raise "TECHAT_HELP_URL must be a full http or https address, for example TECHAT_HELP_URL=https://docs.example.com/techat/; it is #{inspect(help_url)}."
end

config :techat, :help_url, if(help_url != "", do: help_url)

# The desktop app starts its server with standard input as a pipe it holds,
# and sets TECHAT_STOP_ON_STDIN_CLOSE=true so the server stops when the app is
# gone, however it ended (Techat.StdinWatch). Off by default.
stop_on_stdin_close? =
  case System.get_env("TECHAT_STOP_ON_STDIN_CLOSE", "") |> String.trim() |> String.downcase() do
    value when value in ["", "false", "0"] ->
      false

    value when value in ["true", "1"] ->
      true

    value ->
      raise "TECHAT_STOP_ON_STDIN_CLOSE must be true or false, for example TECHAT_STOP_ON_STDIN_CLOSE=true; it is #{inspect(value)}."
  end

config :techat, :stop_on_stdin_close, stop_on_stdin_close?

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :techat, TechatWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Gettext translations
        ~r"priv/gettext/.*\.po$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/techat_web/router\.ex$"E,
        ~r"lib/techat_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end

if config_env() == :prod do
  # Every variable read here is listed, with its default, in docs/CONFIG.md.

  # The database file lives in the folder TECHAT_DATA names (see Techat.Data),
  # which prod requires; fail at boot rather than on the first query.
  server? = System.get_env("PHX_SERVER")
  opens_nothing? = System.get_env("TECHAT_CTL_OPENS_NOTHING") == "true"

  # `techatctl help` and `version` open nothing, so they run with none
  # (the script sets TECHAT_CTL_OPENS_NOTHING for those two alone).
  data_dir =
    case String.trim(System.get_env("TECHAT_DATA", "")) do
      "" when server? == nil and opens_nothing? ->
        nil

      "" ->
        raise "TECHAT_DATA is not set; set it to the folder that holds techat's database and uploads, " <>
                "for example TECHAT_DATA=/var/lib/techat."

      dir ->
        dir
    end

  config :techat, Techat.Repo, pool_size: whole_number.("POOL_SIZE", 5, 1, 100, 5)

  # The key that signs cookies. From SECRET_KEY_BASE when it is set (and
  # then nothing is written); otherwise made once, on the first start, and
  # kept in the data folder readable by its owner only, so an install needs
  # no secret pasted in. Written to a temporary name and renamed, so a
  # half-written file is never read as the key. Made by the server only.
  secret_key_base =
    case System.get_env("SECRET_KEY_BASE", "") do
      "" when data_dir == nil ->
        Base.encode64(:crypto.strong_rand_bytes(48))

      "" ->
        path = Path.join(Path.expand(data_dir), "secret_key_base")

        case File.read(path) do
          {:ok, secret} ->
            String.trim(secret)

          {:error, :enoent} when not is_binary(server?) ->
            # A command (techatctl) serves no pages and signs no cookies:
            # it leaves making the key to the server's first start.
            Base.encode64(:crypto.strong_rand_bytes(48))

          {:error, :enoent} ->
            File.mkdir_p!(Path.dirname(path))
            secret = Base.encode64(:crypto.strong_rand_bytes(48))
            temp = path <> ".tmp-" <> Base.encode16(:crypto.strong_rand_bytes(4))
            File.write!(temp, "", [:exclusive])
            File.chmod!(temp, 0o600)
            File.write!(temp, secret)
            File.rename!(temp, path)
            secret

          {:error, reason} ->
            raise "#{path} cannot be read (#{reason}); it holds the key that signs cookies."
        end

      secret ->
        secret
    end

  if byte_size(secret_key_base) < 64 do
    raise "SECRET_KEY_BASE must be at least 64 bytes long, for example the output of " <>
            "openssl rand -base64 48 (or leave it unset, and techat makes and keeps one)."
  end

  # The public address. PHX_HOST is the name people type; the scheme is
  # https unless the host is this machine itself (or PHX_SCHEME says
  # otherwise). Behind a proxy or tunnel that ends HTTPS the address is
  # https on port 443, whatever port the app itself listens on.
  host =
    case String.trim(System.get_env("PHX_HOST", "")) do
      "" -> "localhost"
      name -> name
    end

  label = "[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?"

  if not (host =~ Regex.compile!("\\A#{label}(\\.#{label})*\\z") or
            match?({:ok, _}, :inet.parse_strict_address(String.to_charlist(host)))) do
    raise "PHX_HOST must be the bare host name people type, for example PHX_HOST=chat.example.com " <>
            "(no https://, port or path); it is #{inspect(host)}."
  end

  scheme =
    case System.get_env("PHX_SCHEME", "") do
      "" ->
        if host in ["localhost", "127.0.0.1", "::1"], do: "http", else: "https"

      value when value in ["http", "https"] ->
        value

      value ->
        raise "PHX_SCHEME must be http or https, for example PHX_SCHEME=https; it is #{inspect(value)}."
    end

  public_port = if scheme == "https", do: 443, else: port
  https? = scheme == "https"

  # The live socket and /mcp accept pages from the public address only (and,
  # when that is this machine, its other loopback spellings), plus any
  # listed in TECHAT_ALLOWED_ORIGINS (full origins, comma-separated):
  # scheme, host and port must all match (TechatWeb.Origins).
  extra_origins =
    System.get_env("TECHAT_ALLOWED_ORIGINS", "")
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(fn origin ->
      case URI.new(origin) do
        {:ok, %URI{scheme: s, host: h, path: p}}
        when s in ["http", "https"] and is_binary(h) and h != "" and p in [nil, ""] ->
          origin

        _ ->
          raise "TECHAT_ALLOWED_ORIGINS has #{inspect(origin)}, which is not an origin; " <>
                  "write them in full, for example TECHAT_ALLOWED_ORIGINS=https://chat2.example.com."
      end
    end)

  # The address techat listens on (TECHAT_BIND). By default every interface,
  # IPv6 and IPv4: in a container the port is published on loopback only
  # (see compose.yml). The desktop app sets 127.0.0.1, so its local
  # workspace is reachable from this computer only.
  bind_ip =
    case String.trim(System.get_env("TECHAT_BIND", "")) do
      "" ->
        {0, 0, 0, 0, 0, 0, 0, 0}

      value ->
        case :inet.parse_strict_address(String.to_charlist(value)) do
          {:ok, ip} ->
            ip

          _ ->
            raise "TECHAT_BIND must be an IP address with no port, for example TECHAT_BIND=127.0.0.1; it is #{inspect(value)}."
        end
    end

  # Cookies are Secure and HSTS is sent when the public address is https.
  # There is no redirect to https: the proxy or tunnel does that, and a
  # redirect here would loop behind one that speaks plain HTTP to the app.
  config :techat, secure_cookies: https?, hsts: https?, allowed_origins: extra_origins

  config :techat, TechatWeb.Endpoint,
    url: [host: host, port: public_port, scheme: scheme],
    check_origin: {TechatWeb.Origins, :allowed?, []},
    http: [ip: bind_ip],
    secret_key_base: secret_key_base
end
