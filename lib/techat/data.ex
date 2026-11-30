defmodule Techat.Data do
  @moduledoc """
  Where techat keeps what it stores: the database now, uploads later.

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
