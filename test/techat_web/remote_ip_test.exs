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

  # The app listens on `::`, so this is how an IPv4 proxy arrives.
  defp mapped({a, b, c, d}), do: {0, 0, 0, 0, 0, 0xFFFF, a * 256 + b, c * 256 + d}

  test "an IPv4-mapped peer matches an IPv4 address and an IPv4 range" do
    for entry <- ["10.47.53.7", "10.47.53.0/24", "0.0.0.0/0, 10.47.53.7"] do
      RemoteIp.configure(entry)
      peer = mapped({10, 47, 53, 7})
      expected = if entry =~ "0.0.0.0/0", do: {10, 47, 53, 7}, else: {203, 0, 113, 9}
      assert call(peer, ["203.0.113.9"]) == expected, entry
    end

    RemoteIp.configure("10.47.53.0/24")
    assert call(mapped({10, 47, 54, 7}), ["203.0.113.9"]) == {10, 47, 54, 7}
  end

  test "an IPv4-mapped hop is that IPv4 address, as a proxy and as the client" do
    RemoteIp.configure("10.47.53.0/24,127.0.0.1")

    assert call(mapped({127, 0, 0, 1}), ["::ffff:203.0.113.9, ::ffff:10.47.53.2"]) ==
             {203, 0, 113, 9}
  end

  test "a trusted entry written as IPv4-mapped is that IPv4 address or range" do
    for entry <- ["::ffff:10.0.0.1", "::ffff:10.0.0.0/104"], peer <- [{10, 0, 0, 1}] do
      RemoteIp.configure(entry)
      assert call(peer, ["203.0.113.9"]) == {203, 0, 113, 9}
      assert call(mapped(peer), ["203.0.113.9"]) == {203, 0, 113, 9}
    end
  end

  test "a client that reaches the app directly has its IPv4 address" do
    RemoteIp.configure("")
    assert call(mapped({192, 0, 2, 4}), ["203.0.113.9"]) == {192, 0, 2, 4}
  end
end
