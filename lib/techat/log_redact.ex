defmodule Techat.LogRedact do
  @moduledoc """
  A primary `:logger` filter that blanks out every techat secret a log
  line could carry: agent (`tca_`), personal access (`tcp_`), connector
  (`tcc_`) and room alert (`tch_`) tokens, Link codes and tokens (`ldpair_` and `ldlink_`), and webhook signing secrets
  (`whsec_`). Parameters named like a token are already filtered
  (`config :phoenix, :filter_parameters`); this catches one that reaches a
  log any other way, such as inside an error. Installed when the app starts.
  """

  @pattern ~r/(\btc[apch]|ldpair|ldlink)_[A-Za-z0-9_-]{16,}|\bwhsec_[A-Za-z0-9+\/=]{16,}/

  @doc "Installs the filter; harmless when it already is."
  def install do
    case :logger.add_primary_filter(:techat_redact, {&__MODULE__.filter/2, []}) do
      :ok -> :ok
      {:error, {:already_exist, _}} -> :ok
      other -> other
    end
  end

  @doc "Text with every secret replaced by its prefix and `[FILTERED]`."
  def redact(text) when is_binary(text) do
    Regex.replace(@pattern, text, fn
      whole, "" -> String.slice(whole, 0, 6) <> "[FILTERED]"
      _whole, prefix -> prefix <> "_[FILTERED]"
    end)
  end

  @doc false
  def filter(%{msg: msg} = event, _opts) do
    Map.merge(event, %{msg: redact_msg(msg), meta: scrub(Map.get(event, :meta, %{}))})
  rescue
    _ -> event
  end

  defp redact_msg({:string, chardata}), do: {:string, redact(IO.chardata_to_string(chardata))}

  defp redact_msg({:report, report}), do: {:report, scrub(report)}

  defp redact_msg({format, args}) when is_list(args) do
    {:string, redact(IO.chardata_to_string(:io_lib.format(format, args)))}
  end

  defp redact_msg(other), do: other

  # Structured logger reports and metadata can bypass string formatting.
  defp scrub(value) when is_binary(value), do: redact(value)

  defp scrub(value) when is_map(value),
    do: Map.new(Map.to_list(value), fn {k, v} -> {scrub(k), scrub(v)} end)

  defp scrub(value) when is_tuple(value),
    do: value |> Tuple.to_list() |> scrub() |> List.to_tuple()

  defp scrub([head | tail]), do: [scrub(head) | scrub(tail)]
  defp scrub(value), do: value
end
