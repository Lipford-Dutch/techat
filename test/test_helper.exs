# Tests tagged :performance take seconds; run them with `mix test --include performance`.
ExUnit.start(exclude: [:performance])
Ecto.Adapters.SQL.Sandbox.mode(Techat.Repo, :manual)

# When TECHAT_DATA is unset, tests use this checkout's own folder under the
# system temp folder (config/test.exs). Remove it once the suite ends; a
# folder TECHAT_DATA names belongs to whoever set it.
ExUnit.after_suite(fn _results ->
  default = Application.get_env(:techat, :default_data_dir)

  if default && System.get_env("TECHAT_DATA") in [nil, ""] do
    File.rm_rf(Path.expand(default))
  end
end)

# Backup tests run the migrations on their own database files, which loads
# each migration module again; that is expected, not a mistake to warn about.
Code.put_compiler_option(:ignore_module_conflict, true)
