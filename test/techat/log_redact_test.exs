defmodule Techat.LogRedactTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  require Logger

  alias Techat.LogRedact

  test "every kind of token and signing secret is filtered" do
    pat = "tcp_" <> String.duplicate("A", 43)
    agent = "tca_" <> String.duplicate("b", 43)
    hook = "tch_" <> String.duplicate("C", 43)
    secret = "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32))

    text = LogRedact.redact("got #{pat} and #{agent}, #{hook}; signed with #{secret}.")

    assert text ==
             "got tcp_[FILTERED] and tca_[FILTERED], tch_[FILTERED]; signed with whsec_[FILTERED]."

    assert LogRedact.redact("tcp_ alone and whsec_ alone") == "tcp_ alone and whsec_ alone"
  end

  test "the filter is installed, so a log line never carries a token" do
    pat = "tcp_" <> String.duplicate("Z", 43)
    log = capture_log(fn -> Logger.error("bad token #{pat}") end)
    assert log =~ "tcp_[FILTERED]"
    refute log =~ pat
  end

  test "Link credentials in structured reports and metadata" do
    for prefix <- ["ldlink_", "ldpair_"] do
      token = prefix <> Techat.Base58Token.random(32)
      event = %{msg: {:report, %{reason: {:error, [token]}}}, meta: %{detail: token}}
      clean = LogRedact.filter(event, [])
      refute inspect(clean) =~ token
      assert clean.meta.detail == prefix <> "[FILTERED]"
    end
  end
end
