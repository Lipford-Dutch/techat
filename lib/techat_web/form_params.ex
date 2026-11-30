defmodule TechatWeb.FormParams do
  @moduledoc """
  The params of a LiveView form event, as a map of string keys to strings.
  A browser only ever sends that; a hand-made event could send maps or lists
  where text belongs, which would crash the form. Such a value becomes an
  empty string, so the field comes back empty with the ordinary form error.
  """

  @doc "The fields under `key` in an event's params, keeping only string values."
  def fields(params, key) when is_map(params) do
    case Map.get(params, key) do
      fields when is_map(fields) ->
        for {name, value} <- fields, is_binary(name), into: %{} do
          {name, if(is_binary(value), do: value, else: "")}
        end

      _ ->
        %{}
    end
  end

  def fields(_params, _key), do: %{}
end
