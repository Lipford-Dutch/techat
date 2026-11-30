defmodule TechatWeb.Api.Params do
  @moduledoc """
  Reads the API's request fields with their types checked, so a wrong type
  is a 400 before anything reaches a context: text must be a JSON string,
  an id a positive whole number (or its digits as a string), and query
  values digits. Each reader answers `{:ok, value}` or `{:error, field}`.
  """

  @limit_default 50
  @limit_max 100

  @doc "The largest `limit` a list takes."
  def limit_max, do: @limit_max

  @doc "Text in `key`: required, or optional (nil when missing or null)."
  def text(params, key, required? \\ false) do
    case Map.fetch(params, key) do
      {:ok, value} when is_binary(value) -> {:ok, value}
      {:ok, nil} when not required? -> {:ok, nil}
      :error when not required? -> {:ok, nil}
      _ -> {:error, key}
    end
  end

  @doc """
  An optional id in `key`: a positive whole number or its digits (no sign,
  space or leading zero); nil when missing or null. A number too large to
  be any id is passed on as it is, so the context answers it as an id that
  names nothing (404 or 422), the same as any unknown id.
  """
  def id(params, key) do
    case Map.get(params, key) do
      nil ->
        {:ok, nil}

      value when is_integer(value) and value > 0 ->
        {:ok, value}

      value when is_binary(value) and byte_size(value) <= 40 ->
        if value =~ ~r/\A[1-9][0-9]*\z/, do: {:ok, value}, else: {:error, key}

      _ ->
        {:error, key}
    end
  end

  @doc "`page`: 1 to 500, 1 when missing."
  def page(params), do: bounded(params, "page", 1, 500, 1)

  @doc "`limit`: 1 to #{@limit_max}, #{@limit_default} when missing."
  def limit(params), do: bounded(params, "limit", 1, @limit_max, @limit_default)

  @doc "`wait`: 0 up to `max` seconds (a larger number is `max`), 0 when missing."
  def wait(params, max) do
    case Map.get(params, "wait") do
      nil ->
        {:ok, 0}

      value when is_binary(value) and byte_size(value) in 1..6 ->
        digits(value, "wait", &min(&1, max))

      _ ->
        {:error, "wait"}
    end
  end

  defp bounded(params, key, low, high, default) do
    case Map.get(params, key) do
      nil ->
        {:ok, default}

      value when is_binary(value) and byte_size(value) in 1..6 ->
        with {:ok, n} <- digits(value, key, & &1),
             true <- (n >= low and n <= high) || {:error, key} do
          {:ok, n}
        end

      _ ->
        {:error, key}
    end
  end

  defp digits(value, key, fun) do
    if value =~ ~r/\A[0-9]+\z/, do: {:ok, fun.(String.to_integer(value))}, else: {:error, key}
  end
end
