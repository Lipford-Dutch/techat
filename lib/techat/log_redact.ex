defmodule Techat.LogRedact do
  @moduledoc """
  A primary `:logger` filter that blanks out every techat secret a log
  line could carry: agent (`tca_`), personal access (`tcp_`), connector
  (`tcc_`) and room alert (`tch_`) tokens, and webhook signing secrets
  (`whsec_`). Parameters named like a token are already filtered
  (`config :phoenix, :filter_parameters`); this catches one that reaches a
  log any other way, such as inside an error. Installed when the app starts.
  """

  @pattern ~r/\b(tc[apch])_[A-Za-z0-9_-]{16,}|\bwhsec_[A-Za-z0-9+\/=]{16,}/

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
    %{event | msg: redact_msg(msg)}
  rescue
    _ -> event
  end

  defp redact_msg({:string, chardata}), do: {:string, redact(IO.chardata_to_string(chardata))}

  defp redact_msg({:report, report}), do: {:report, report}

  defp redact_msg({format, args}) when is_list(args) do
    {:string, redact(IO.chardata_to_string(:io_lib.format(format, args)))}
  end

  defp redact_msg(other), do: other
end
