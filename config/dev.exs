import Config

# The data folder when TECHAT_DATA is unset: data/ in the repo (git-ignored).
config :techat, default_data_dir: Path.expand("../data", __DIR__)

# A development server listens on loopback only, so /setup from this
# machine asks for no setup code (TECHAT_LOCAL_SETUP overrides it).
config :techat, :local_setup, true

# Configure your database. Its file lives in the data folder (see Techat.Data).
config :techat, Techat.Repo,
  pool_size: 5,
  stacktrace: true,
  show_sensitive_data_on_connection_error: true

# For development, we disable any cache and enable
# debugging and code reloading.
#
# The watchers configuration can be used to run external
# watchers to your application. For example, we can use it
# to bundle .js and .css sources.
config :techat, TechatWeb.Endpoint,
  # Binding to loopback ipv4 address prevents access from other machines.
  # Change to `ip: {0, 0, 0, 0}` to allow access from other machines.
  http: [ip: {127, 0, 0, 1}],
  # The same origin rule as a release (TechatWeb.Origins): the public
  # address, http://localhost:PORT, and its loopback spellings.
  check_origin: {TechatWeb.Origins, :allowed?, []},
  code_reloader: true,
  debug_errors: true,
  secret_key_base: "A9m7xnsHQyhkrJsdMyoTKB+XO3d/4mnlSorkXXnNcuWhSKEEt3GvH5ZUwlOV8zgj",
  watchers: [
    esbuild: {Esbuild, :install_and_run, [:techat, ~w(--sourcemap=inline --watch)]},
    tailwind: {Tailwind, :install_and_run, [:techat, ~w(--watch)]}
  ]

config :techat, dev_routes: true

# Do not include metadata nor timestamps in development logs
config :logger, :default_formatter, format: "[$level] $message\n"

# Set a higher stacktrace during development. Avoid configuring such
# in production as building large stacktraces may be expensive.
config :phoenix, :stacktrace_depth, 20

# Initialize plugs at runtime for faster development compilation
config :phoenix, :plug_init_mode, :runtime

config :phoenix_live_view,
  # Include debug annotations and locations in rendered markup.
  # Changing this configuration will require mix clean and a full recompile.
  debug_heex_annotations: true,
  debug_attributes: true,
  # Enable helpful, but potentially expensive runtime checks
  enable_expensive_runtime_checks: true

# The browser check (scripts/browser-check.sh) runs a stand-in push service
# on loopback and sets this variable, so notifications can be sent to it.
# Only this file reads it: a release and MIX_ENV=prod never load dev.exs.
if System.get_env("TECHAT_BROWSER_CHECK_PUSH") == "1" do
  config :techat, Techat.Push, allow_loopback: true
end
