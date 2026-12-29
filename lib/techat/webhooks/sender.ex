defmodule Techat.Webhooks.Sender do
  @moduledoc """
  Sends one webhook request and reports the HTTP status. Like
  `Techat.Push.Sender`, the request is written by hand over Erlang's
  `:ssl` (or `:gen_tcp` for `http`), to the address
  `Techat.Webhooks.Target` checked: one request, one status line, closed,
  no redirect ever followed, short time limits.
  """

  alias Techat.Webhooks.Target

  @doc "`{:ok, status}` or `{:error, reason}`."
  def post(%Target{} = target, headers, body) when is_binary(body) do
    Techat.HTTPPost.post(target, headers, body, Techat.Webhooks)
  end
end
