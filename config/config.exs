# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

# Read by Phoenix generators, so generated code takes the acting member's scope.
config :techat, :scopes,
  member: [
    default: true,
    module: Techat.Accounts.Scope,
    assign_key: :current_scope,
    access_path: [:member, :id],
    schema_key: :member_id,
    schema_type: :id,
    schema_table: :members,
    test_data_fixture: Techat.AccountsFixtures,
    test_setup_helper: :register_and_sign_in_member
  ]

# Every transaction takes SQLite's write lock when it begins, so a check and
# the write that depends on it ("only one owner", "the last owner") cannot
# interleave with another request's.
#
# `secure_delete` overwrites deleted and replaced content with zeros, so a
# removed message's text does not linger in free pages of the database file
# (docs/PLAN.md section 9, "removed").
config :techat, Techat.Repo,
  default_transaction_mode: :immediate,
  secure_delete: :on

# Never write passwords, one-time tokens (invite and reset links) or agent
# tokens to the log. Phoenix logs no request headers; "authorization" is
# here too so the header is filtered wherever it might be.
config :phoenix, :filter_parameters, ["password", "token", "authorization", "claim"]

# Whether a browser on this machine may set up with no setup code
# (TECHAT_LOCAL_SETUP, config/runtime.exs). Off unless whoever starts the
# server opts in.
config :techat, :local_setup, false

config :techat,
  ecto_repos: [Techat.Repo],
  generators: [timestamp_type: :utc_datetime]

# Configure the endpoint
config :techat, TechatWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: TechatWeb.ErrorHTML, json: TechatWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Techat.PubSub,
  live_view: [signing_salt: "7W2/eL9+"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  techat: [
    args:
      ~w(js/app.js js/theme.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.3",
  techat: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# The time zone database, so times show in each viewer's own zone (TechatWeb.Times).
config :elixir, :time_zone_database, Tz.TimeZoneDatabase

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
