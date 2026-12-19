defmodule Techat.Link.Contract do
  @moduledoc "Offline validation against Lipford-Dutch Link 3425444."
  @behaviour JSV.Resolver

  # Translate the contracts’ ASCII control escapes to PCRE without changing the source files.
  @schemas (for file <- Path.wildcard("priv/link_schemas/*.json"), into: %{} do
              @external_resource file
              schema = File.read!(file) |> String.replace(~S(\\u00), ~S(\\x)) |> Jason.decode!()
              {schema["$id"], schema}
            end)
  @impl true
  def resolve(url, _), do: {:normal, Map.fetch!(@schemas, url)}

  def valid?(name, data) do
    key = {__MODULE__, "3425444", name}
    root = :persistent_term.get(key, nil) || build(name, key)
    JSV.valid?(data, root) and consistent?(data)
  end

  defp consistent?(%{"previews" => rows}),
    do:
      Enum.all?(rows, fn %{"ref" => ref, "preview" => p} ->
        is_nil(p) or (Map.take(p, Map.keys(ref)) == ref and consistent?(p))
      end)

  defp consistent?(%{"progress" => %{"done" => done, "total" => total}}), do: done <= total
  defp consistent?(%{"data" => data}), do: consistent?(data)
  defp consistent?(_), do: true

  defp build(name, key) do
    schema =
      Map.fetch!(
        @schemas,
        "https://raw.githubusercontent.com/Lipford-Dutch/link-protocol/main/schemas/#{name}.schema.json"
      )

    root = JSV.build!(schema, resolver: [JSV.Resolver.Embedded, __MODULE__])
    :persistent_term.put(key, root)
    root
  end
end
