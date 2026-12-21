defmodule TechatWeb.Mcp.Schema do
  @moduledoc """
  Checks a tool's arguments against its input schema before the tool runs.
  It understands the small part of JSON Schema the tools use: an object of
  named `string`, `array` and `integer` properties, `required`, `maxLength`,
  `minimum`, `maximum` and no other properties. A failure is a sentence
  that tells the agent what to send instead.

  An integer with no `maximum` is an id. Ids are read by
  `Techat.Accounts.parse_id/1`, the app's one id parser, so a JSON number
  or its digits as text both work, and anything outside 1 to 2^63 - 1 is
  refused here rather than reaching the database.
  """

  @doc "`{:ok, args}` (ids as integers) when `args` fits `schema`, or `{:error, message}`."
  def validate(schema, args) when is_map(args) do
    props = schema["properties"]

    with :ok <- known(props, args),
         :ok <- required(schema["required"] || [], args) do
      Enum.reduce_while(args, {:ok, %{}}, fn {key, value}, {:ok, acc} ->
        case check(key, props[key], value) do
          {:ok, value} -> {:cont, {:ok, Map.put(acc, key, value)}}
          {:error, _} = error -> {:halt, error}
        end
      end)
    end
  end

  def validate(_schema, _args), do: {:error, "arguments must be a JSON object."}

  defp known(props, args) do
    case Enum.reject(Map.keys(args), &Map.has_key?(props, &1)) do
      [] ->
        :ok

      unknown ->
        {:error,
         "Unknown argument #{Enum.map_join(unknown, ", ", &inspect/1)}. " <>
           "This tool takes: #{props |> Map.keys() |> Enum.sort() |> Enum.join(", ")}."}
    end
  end

  defp required(names, args) do
    case Enum.reject(names, &(Map.has_key?(args, &1) and args[&1] != nil)) do
      [] -> :ok
      [name | _] -> {:error, String.trim("#{name} is required. #{hint(name)}")}
    end
  end

  # null is the same as leaving an optional argument out.
  defp check(_key, _prop, nil), do: {:ok, nil}

  defp check(key, %{"type" => "string"} = prop, value) when is_binary(value) do
    cond do
      not String.valid?(value) or String.contains?(value, <<0>>) ->
        {:error, "#{key} must be plain text, without a null character."}

      prop["maxLength"] && String.length(value) > prop["maxLength"] ->
        {:error, "#{key} is too long: at most #{prop["maxLength"]} characters."}

      true ->
        {:ok, value}
    end
  end

  # Questions validates each answer and normalizes the list for both transports.
  defp check(_key, %{"type" => "array"}, value) when is_list(value), do: {:ok, value}

  defp check(_key, %{"type" => "boolean"}, value) when is_boolean(value), do: {:ok, value}

  # An id: a whole number or its digits, through the one id parser.
  defp check(key, %{"type" => "integer"} = prop, value)
       when not is_map_key(prop, "maximum") and (is_integer(value) or is_binary(value)) do
    case Techat.Accounts.parse_id(value) do
      {:ok, id} ->
        {:ok, id}

      _ ->
        {:error,
         String.trim("#{key} must be an id: a whole number from 1 to 2^63 - 1. #{hint(key)}")}
    end
  end

  defp check(key, %{"type" => "integer"} = prop, value) when is_integer(value) do
    low = prop["minimum"] || 0
    high = prop["maximum"]

    if value >= low and value <= high,
      do: {:ok, value},
      else: {:error, "#{key} must be a whole number from #{low} to #{high}."}
  end

  # `to` takes a member id (a number) or a name (text).
  defp check(key, %{"type" => ["integer", "string"]}, value) when is_integer(value) do
    case Techat.Accounts.parse_id(value) do
      {:ok, id} -> {:ok, id}
      _ -> {:error, "#{key} must be a member id from 1 to 2^63 - 1, or a name as text."}
    end
  end

  defp check(key, %{"type" => ["integer", "string"]}, value) when is_binary(value),
    do: check(key, %{"type" => "string", "maxLength" => 80}, value)

  defp check(key, %{"type" => type}, _value),
    do: {:error, String.trim("#{key} has the wrong type: send #{type_name(type)}. #{hint(key)}")}

  defp type_name("array"), do: "a list of choices"
  defp type_name("boolean"), do: "true or false"
  defp type_name("string"), do: "a string"
  defp type_name("integer"), do: "a whole number"
  defp type_name(["integer", "string"]), do: "a member id or a name"

  defp hint("room"), do: "Send the room's slug, like \"general\" (list_rooms gives them)."
  defp hint("body"), do: "Send the text as a string."
  defp hint("query"), do: "Send the words to search for as a string."
  defp hint("question_id"), do: "Send the id ask_question returned, like 7."
  defp hint("message_id"), do: "Send a message id from read_room, like 151."
  defp hint("work_id"), do: "Send the work request id, like 42."
  defp hint("reaction"), do: "Use one of: #{Enum.join(Techat.Chat.Reactions.keys(), ", ")}."
  defp hint(_), do: ""
end
