import Config

# Only in tests, remove the complexity from the password hashing algorithm
config :pbkdf2_elixir, :rounds, 1

# The data folder when TECHAT_DATA is unset: a folder under the system temp
# dir, one per checkout so two checkouts never share a test database.
checkout_id = :erlang.phash2(Path.expand("..", __DIR__))

config :techat,
  default_data_dir:
    Path.join(
      System.tmp_dir!(),
      "techat-test-#{checkout_id}#{System.get_env("MIX_TEST_PARTITION")}"
    )

# /setup from this machine asks for no setup code, as in development; the
# tests of a production server turn it off.
config :techat, :local_setup, true

# "Is typing" clears this soon after the last keypress, so tests need not wait seconds.
config :techat, typing_ms: 150, typing_every_ms: 600_000

# A focused room page writes its read marker on blur, leave and exit; the
# timer that also writes it every few seconds is kept out of the way in
# tests, which send it `:flush_read` when they mean to.
config :techat, read_flush_ms: 600_000

# Configure your database. Its file lives in the data folder (see Techat.Data).
config :techat, Techat.Repo,
  pool_size: 5,
  pool: Ecto.Adapters.SQL.Sandbox,
  # In the shared sandbox every process uses one connection, so a test that
  # posts from several tasks at once queues them behind each other. On a
  # busy machine that queue can pass DBConnection's default target (50ms)
  # and requests get dropped; let them wait their turn instead.
  queue_target: 5_000,
  queue_interval: 10_000,
  # Each test's sandbox connection holds SQLite's one write lock from the
  # start of its transaction (`Techat.DataCase.setup_sandbox/1`) until it is
  # rolled back, and that rollback runs after the test has ended, as the
  # next test starts on another connection of the pool. On a loaded machine
  # it can take longer than the driver's default 2 s wait. A longer wait is
  # a wait, not a failure.
  busy_timeout: 30_000

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :techat, TechatWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "bs2c3huPGKYSeFo7W3m++IvDVxj2Xz1N1yhG/2ho/WeVBNwUXFHbwWdgcyp1EmLf",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# Tests post far faster than a person; the test of the limit sets its own.
config :techat, Techat.Chat.PostLimiter, per_member: 1_000_000
config :techat, Techat.Search.SearchLimiter, per_member: 1_000_000

# Tests run the work sweep themselves (`Techat.Work.sweep/1`).
config :techat, Techat.Work.Sweeper, every: :timer.hours(24)
# Tests start their own access watch, with a short interval and the sandbox.
config :techat, Techat.Accounts.AccessWatch, every: :timer.hours(24)
# The upload sweep and the WAL checkpoint run hourly in a server. In tests
# they would run inside whichever test's sandbox happened to be shared at
# the time, and the sweep could remove that test's files; the tests call
# `Techat.Uploads.sweep/1` and `Techat.Checkpointer.checkpoint/0` themselves.
config :techat, Techat.Uploads.Sweeper, every: :timer.hours(24)
# Posting an image in a test queues no thumbnail (its row stays "pending"):
# the worker is outside the test's sandbox. Thumbnail tests turn it on.
config :techat, Techat.Uploads.Thumbnails, auto: false
config :techat, Techat.Retention.Sweeper, every: :timer.hours(24)
config :techat, Techat.Checkpointer, every: :timer.hours(24)

# Tests ask agents to start work far faster than a person.
config :techat, Techat.Chat.ActionLimiter,
  limits: [
    work: {1_000_000, 60},
    connector: {1_000_000, 60},
    push: {1_000_000, 60},
    webhook_test: {1_000_000, 60},
    webhook_retry: {1_000_000, 60}
  ]

# Notifications are sent only by the tests about them, which turn this on
# and point it at a fake push service on loopback.
config :techat, Techat.Push, enabled: false, allow_loopback: true

# Outbound webhooks are sent in the test's own process, with no waits
# between tries; receivers in the tests run on loopback.
config :techat, Techat.Webhooks,
  inline: true,
  retry_delays_ms: [0, 0],
  connect_ms: 1_000,
  response_ms: 2_000
