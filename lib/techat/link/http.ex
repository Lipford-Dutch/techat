defmodule Techat.Link.HTTP do
  @moduledoc "One pinned HTTP request. No proxy, redirect or unbounded response."
  alias Techat.Webhooks.Target

  def request(origin, private, method, path, headers, body) do
    timeout = if path == "/api/link/v1/previews", do: 3000, else: 10000

    task =
      Task.Supervisor.async_nolink(Techat.Webhooks.Tasks, fn ->
        try do
          case Target.check(origin <> path, private) do
            {:ok, t} ->
              case Mint.HTTP.connect(
                     if(t.scheme == "https", do: :https, else: :http),
                     t.ip,
                     t.port,
                     hostname: t.host,
                     protocols: [:http1],
                     mode: :passive,
                     transport_opts: [timeout: timeout]
                   ) do
                {:ok, c} ->
                  try do
                    case Mint.HTTP.request(
                           c,
                           method,
                           t.path,
                           [{"content-type", "application/json"} | headers],
                           body
                         ) do
                      {:ok, c, _} -> read(c, {0, [], <<>>})
                      _ -> {:error, :unreachable}
                    end
                  after
                    Mint.HTTP.close(c)
                  end

                _ ->
                  {:error, :unreachable}
              end

            {:error, :blocked_address} ->
              {:error, :address_blocked}

            {:error, :private_address} ->
              {:error, :address_not_allowed}

            {:error, :invalid} ->
              {:error, :address_not_allowed}

            {:error, :unresolved} ->
              {:error, :unreachable}
          end
        rescue
          _ -> {:error, :unreachable}
        end
      end)

    case Task.yield(task, timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      _ -> {:error, :unreachable}
    end
  end

  defp read(c, state) do
    case Mint.HTTP.recv(c, 0, 10000) do
      {:ok, c, parts} -> consume(c, parts, state)
      _ -> {:error, :unreachable}
    end
  end

  defp consume(c, [], s), do: read(c, s)
  defp consume(c, [{:status, _, n} | rest], {_, h, b}), do: consume(c, rest, {n, h, b})

  defp consume(c, [{:headers, _, headers} | rest], {n, h, b}),
    do: consume(c, rest, {n, h ++ headers, b})

  defp consume(c, [{:data, _, chunk} | rest], {n, h, b})
       when byte_size(b) + byte_size(chunk) <= 1_048_576, do: consume(c, rest, {n, h, b <> chunk})

  defp consume(_, [{:done, _} | _], {n, _h, b}) when n in 200..299,
    do:
      {:ok, n,
       case Jason.decode(b) do
         {:ok, data} -> data
         _ -> nil
       end}

  defp consume(_, [{:done, _} | _], {n, h, b}) do
    code =
      case Jason.decode(b) do
        {:ok, %{"error" => %{"code" => c}}} when is_binary(c) -> c
        _ -> nil
      end

    {:error, n, %{retry_after: List.keyfind(h, "retry-after", 0), code: code}}
  end

  defp consume(_, _, _), do: {:error, :unreachable}
end
