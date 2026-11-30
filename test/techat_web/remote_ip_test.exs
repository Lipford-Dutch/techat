defmodule TechatWeb.RemoteIpTest do
  use ExUnit.Case, async: false

  import Plug.Test
  import Plug.Conn

  alias TechatWeb.RemoteIp

  setup do
    on_exit(fn -> RemoteIp.configure("") end)
  end

  defp call(peer, forwarded) do
    conn = conn(:get, "/") |> Map.put(:remote_ip, peer)
    conn = Enum.reduce(forwarded, conn, &put_req_header(&2, "x-forwarded-for", &1))
    RemoteIp.call(conn, []).remote_ip
  end

  test "with no trusted proxies the header is ignored" do
    RemoteIp.configure("")
    assert call({10, 0, 0, 1}, ["203.0.113.9"]) == {10, 0, 0, 1}
  end

  test "from a trusted peer, the right-most untrusted address wins" do
    RemoteIp.configure("10.0.0.1, 192.168.0.0/16")
    assert call({10, 0, 0, 1}, ["203.0.113.9"]) == {203, 0, 113, 9}
    assert call({10, 0, 0, 1}, ["203.0.113.9, 192.168.4.4"]) == {203, 0, 113, 9}
  end

  test "a spoofed left-most entry does not win" do
    RemoteIp.configure("10.0.0.1")
    assert call({10, 0, 0, 1}, ["1.2.3.4, 203.0.113.9"]) == {203, 0, 113, 9}
  end

  test "from an untrusted peer the header is ignored" do
    RemoteIp.configure("10.0.0.1")
    assert call({10, 0, 0, 2}, ["203.0.113.9"]) == {10, 0, 0, 2}
  end

  test "IPv6 addresses and ranges work" do
    RemoteIp.configure("fd00::/8")

    assert call({0xFD00, 0, 0, 0, 0, 0, 0, 1}, ["2001:db8::7"]) ==
             {0x2001, 0xDB8, 0, 0, 0, 0, 0, 7}
  end

  test "a malformed header falls back to the peer" do
    RemoteIp.configure("10.0.0.1")

    for bad <- [
          "",
          "garbage",
          "1.2.3.4, nope",
          "999.1.1.1",
          String.duplicate("1,", 5000),
          <<0xFF>>
        ] do
      assert call({10, 0, 0, 1}, [bad]) == {10, 0, 0, 1}
    end
  end

  test "a bad TECHAT_TRUSTED_PROXIES entry stops start-up" do
    for bad <- ["nope", "10.0.0.1/33", "10.0.0.1/x", "1/2/3"] do
      assert_raise ArgumentError, ~r/TECHAT_TRUSTED_PROXIES/, fn -> RemoteIp.parse(bad) end
    end
  end
end
