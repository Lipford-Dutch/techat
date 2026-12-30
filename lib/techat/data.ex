defmodule Techat.Data do
  @moduledoc """
  The data folder holds the SQLite database and uploaded files.

  The `TECHAT_DATA` environment variable names the folder. When it is unset,
  the `:default_data_dir` set in `config/dev.exs` or `config/test.exs` is used;
  prod sets no default, so prod requires the variable.
  """

  @db_file "techat.db"

  @doc "The data folder, created if missing."
  def dir! do
    dir = resolve(System.get_env("TECHAT_DATA"), Application.get_env(:techat, :default_data_dir))
    File.mkdir_p!(dir)
    dir
  end

  @doc "The SQLite database file inside the data folder."
  def database_path!, do: Path.join(dir!(), @db_file)

  @doc """
  The files and folders under `dir` that match `pattern`, such as `"*/*"` or
  `"**"`, hidden ones too, each with its whole path. For any folder whose path
  somebody else chose: `Path.wildcard/2` on a joined path reads the brackets
  and braces of the folder's own name as a pattern as well.
  """
  def find(dir, pattern) do
    # With the folder as an argument of its own, Erlang takes it as it is.
    for name <- :filelib.wildcard(String.to_charlist(pattern), String.to_charlist(dir)),
        do: Path.join(dir, List.to_string(name))
  end

  @doc """
  Picks the data folder from the `TECHAT_DATA` value and the environment's
  default, as an absolute path. Raises when neither is set.
  """
  def resolve(env_value, default) do
    case {blank_to_nil(env_value), default} do
      {nil, nil} ->
        raise "TECHAT_DATA is not set. Set it to the folder that holds techat's database and uploads, for example /var/lib/techat."

      {nil, default} ->
        Path.expand(default)

      {value, _} ->
        Path.expand(value)
    end
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(value), do: if(String.trim(value) == "", do: nil, else: value)
end
