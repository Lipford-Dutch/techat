# Tests tagged :performance take seconds; run them with `mix test --include performance`.
# `assert_receive`, and LiveViewTest's `render_async`, `assert_redirect` and
# `assert_patch`, wait at most this long by default (ExUnit's own is
# 100 ms). A test that passes stops waiting as soon as the message comes, so
# only a loaded machine waits longer; `refute_receive` keeps its own 100 ms.
ExUnit.start(exclude: [:performance], assert_receive_timeout: 5_000)
Ecto.Adapters.SQL.Sandbox.mode(Techat.Repo, :manual)

# When TECHAT_DATA is unset, tests use this checkout's own folder under the
# system temp folder (config/test.exs). Remove it once the run ends; a
# folder TECHAT_DATA names belongs to whoever set it. Not in `after_suite`:
# `mix test --repeat-until-failure` runs that after every round, and the
# next round would find no database.
System.at_exit(fn _status ->
  default = Application.get_env(:techat, :default_data_dir)

  if default && System.get_env("TECHAT_DATA") in [nil, ""] do
    File.rm_rf(Path.expand(default))
  end
end)

# Backup tests run the migrations on their own database files, which loads
# each migration module again; that is expected, not a mistake to warn about.
Code.put_compiler_option(:ignore_module_conflict, true)
