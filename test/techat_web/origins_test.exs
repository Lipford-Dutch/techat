defmodule TechatWeb.OriginsTest do
  @moduledoc """
  The one origin rule for the live socket and `/mcp` (decision 144), and
  the "Connection lost" hint that names the address the install expects.
  """
  use TechatWeb.ConnCase

  alias TechatWeb.Origins

  defp uri(text), do: URI.parse(text)

  test "scheme, host and port must all match" do
    public = uri("https://chat.example.com")
    assert Origins.allowed?("https://chat.example.com", public, [])
    assert Origins.allowed?("https://chat.example.com:443", public, [])
    refute Origins.allowed?("http://chat.example.com", public, [])
    refute Origins.allowed?("https://chat.example.com:8443", public, [])
    refute Origins.allowed?("https://127.0.0.1", public, [])
    refute Origins.allowed?("null", public, [])
    refute Origins.allowed?("file://", public, [])
    assert Origins.allowed?("https://two.example.com", public, ["https://two.example.com"])
    refute Origins.allowed?("http://two.example.com", public, ["https://two.example.com"])
  end

  test "on this machine, each loopback spelling stands for the others, on the same port only" do
    for host <- ["localhost", "127.0.0.1", "[::1]"] do
      public = uri("http://#{host}:4000")

      for origin <- ["http://localhost:4000", "http://127.0.0.1:4000", "http://[::1]:4000"],
          do: assert(Origins.allowed?(origin, public, []), "#{origin} on #{host}")

      for origin <- ["http://localhost:4001", "https://127.0.0.1:4000", "http://127.0.0.2:4000"],
          do: refute(Origins.allowed?(origin, public, []), "#{origin} on #{host}")
    end
  end

  test "the socket's check_origin takes the URI Phoenix passes" do
    assert Origins.allowed?(URI.parse("http://127.0.0.1:4000"))
    refute Origins.allowed?(URI.parse("http://evil.example"))
  end

  test "every page carries the expected address in parts, for the Connection lost hint", %{
    conn: conn
  } do
    html = conn |> get(~p"/setup") |> html_response(200)
    [hint] = Regex.run(~r/<span[^>]*id="origin-hint"[^>]*>/, html)
    assert hint =~ ~s(data-scheme="http")
    assert hint =~ ~s(data-host="localhost")
    assert hint =~ ~s(data-port="4000")
    assert hint =~ "hidden"
    assert html =~ "may have been opened at an address this install does not expect"
  end
end
