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

  @doc "A top-level text param, or \"\" when it is missing or not text (a list, a map)."
  def text(params, key) when is_map(params) do
    case Map.get(params, key) do
      value when is_binary(value) -> value
      _ -> ""
    end
  end

  def text(_params, _key), do: ""

  @doc """
  The `page` of a paged list's params: a string of at most five digits
  above 0, else 1. A list, a map or anything else a visitor sends is 1.
  """
  def page(%{"page" => page}) when is_binary(page) and byte_size(page) in 1..5 do
    if page =~ ~r/\A[0-9]+\z/ and String.to_integer(page) > 0,
      do: String.to_integer(page),
      else: 1
  end

  def page(_params), do: 1
end
