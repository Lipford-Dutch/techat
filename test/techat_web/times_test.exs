defmodule TechatWeb.TimesTest do
  use ExUnit.Case, async: true

  alias TechatWeb.Times

  test "today shows the time only, older shows the absolute date and time, never 'yesterday'" do
    now = ~U[2026-11-30 15:00:00Z]
    assert Times.short(~U[2026-11-30 09:41:00Z], "Etc/UTC", now) == "09:41"
    assert Times.short(~U[2026-11-29 16:53:00Z], "Etc/UTC", now) == "2026-11-29 16:53"
    assert Times.short(~U[2025-01-02 03:04:00Z], "Etc/UTC", now) == "2025-01-02 03:04"
  end

  test "'today' turns over at midnight in the viewer's zone, on both sides" do
    message = ~U[2026-11-30 04:30:00Z]
    # 23:30 on the 29th in New York (UTC-5).
    zone = "America/New_York"

    # Just before New York's midnight the message is today's.
    assert Times.short(message, zone, ~U[2026-11-30 04:59:59Z]) == "23:30"
    # Just after, it is yesterday's, so it shows its date.
    assert Times.short(message, zone, ~U[2026-11-30 05:00:00Z]) == "2026-11-29 23:30"
    # In UTC the same instants are both on the 30th.
    assert Times.short(message, "Etc/UTC", ~U[2026-11-30 05:00:00Z]) == "04:30"
  end

  test "a daylight-saving boundary moves the local time and the day with it" do
    # 2026-03-08: New York goes from UTC-5 to UTC-4 at 07:00 UTC.
    zone = "America/New_York"
    assert Times.short(~U[2026-03-08 06:30:00Z], zone, ~U[2026-03-08 12:00:00Z]) == "01:30"
    assert Times.short(~U[2026-03-08 07:30:00Z], zone, ~U[2026-03-08 12:00:00Z]) == "03:30"
    # 04:30 UTC is still the 7th in New York.
    assert Times.short(~U[2026-03-08 04:30:00Z], zone, ~U[2026-03-08 12:00:00Z]) ==
             "2026-03-07 23:30"
  end

  test "an unknown or malformed zone means UTC" do
    assert Times.zone("Europe/Amsterdam") == "Europe/Amsterdam"
    assert Times.zone("Mars/Olympus") == "Etc/UTC"
    assert Times.zone("../../etc/passwd") == "Etc/UTC"
    assert Times.zone(String.duplicate("A", 100)) == "Etc/UTC"
    assert Times.zone(nil) == "Etc/UTC"
    assert Times.zone(42) == "Etc/UTC"
  end

  test "the full time and the attribute value" do
    at = ~U[2026-11-28 21:53:07Z]
    assert Times.full(at, "America/New_York") == "2026-11-28 16:53:07 America/New_York"
    assert Times.iso(at) == "2026-11-28T21:53:07Z"
  end
end
