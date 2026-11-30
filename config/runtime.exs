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

config :techat, TechatWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

# The reverse proxies or tunnel in front of techat, whose X-Forwarded-For
# header names the client (see TechatWeb.RemoteIp). Empty: the header is ignored.
config :techat, :trusted_proxies, System.get_env("TECHAT_TRUSTED_PROXIES", "")

# Upload limits, in MB (decimal): a file attached to a message, a member's
# photo, and everything one member uploads in an hour. A value that is not
# a positive whole number stops the boot.
upload_mb = fn name, default ->
  case String.trim(System.get_env(name, "")) do
    "" ->
      default

    value ->
      case Integer.parse(value) do
        {mb, ""} when mb > 0 and mb <= 10_000 -> mb
        _ -> raise "#{name} must be a whole number of megabytes between 1 and 10000."
      end
  end
end

config :techat, Techat.Uploads,
  max_upload_mb: upload_mb.("TECHAT_MAX_UPLOAD_MB", 25),
  max_photo_mb: upload_mb.("TECHAT_MAX_PHOTO_MB", 5),
  max_upload_mb_per_hour: upload_mb.("TECHAT_MAX_UPLOAD_MB_PER_HOUR", 500)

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
  # The database file lives in the folder TECHAT_DATA names (see Techat.Data),
  # which prod requires; fail at boot rather than on the first query.
  System.get_env("TECHAT_DATA") ||
    raise """
    environment variable TECHAT_DATA is missing.
    Set it to the folder that holds techat's database and uploads, for example /var/lib/techat
    """

  config :techat, Techat.Repo, pool_size: String.to_integer(System.get_env("POOL_SIZE") || "5")

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  config :techat, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :techat, TechatWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :techat, TechatWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :techat, TechatWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end
