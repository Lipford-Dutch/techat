defmodule TechatWeb.TimesTest do
  use ExUnit.Case, async: true

  alias TechatWeb.Times

  test "a time alone formats both 12-hour and 24-hour clocks, including midnight and noon" do
    zone = "Etc/UTC"

    # Midnight
    assert Times.time(~U[2026-12-21 00:00:00Z], zone, :h12) == "12:00 AM"
    assert Times.time(~U[2026-12-21 00:00:00Z], zone, :h24) == "00:00"
    assert Times.time(~U[2026-12-21 00:05:00Z], zone, :h12) == "12:05 AM"
    assert Times.time(~U[2026-12-21 00:05:00Z], zone, :h24) == "00:05"

    # Morning (no leading zero in 12-hour)
    assert Times.time(~U[2026-12-21 09:41:00Z], zone, :h12) == "9:41 AM"
    assert Times.time(~U[2026-12-21 09:41:00Z], zone, :h24) == "09:41"
    assert Times.time(~U[2026-12-21 11:43:00Z], zone, :h12) == "11:43 AM"
    assert Times.time(~U[2026-12-21 11:43:00Z], zone, :h24) == "11:43"

    # Noon
    assert Times.time(~U[2026-12-21 12:00:00Z], zone, :h12) == "12:00 PM"
    assert Times.time(~U[2026-12-21 12:00:00Z], zone, :h24) == "12:00"
    assert Times.time(~U[2026-12-21 12:30:00Z], zone, :h12) == "12:30 PM"

    # Afternoon and late evening (no leading zero in 12-hour)
    assert Times.time(~U[2026-12-21 13:05:00Z], zone, :h12) == "1:05 PM"
    assert Times.time(~U[2026-12-21 13:05:00Z], zone, :h24) == "13:05"
    assert Times.time(~U[2026-12-21 23:59:00Z], zone, :h12) == "11:59 PM"
    assert Times.time(~U[2026-12-21 23:59:00Z], zone, :h24) == "23:59"
  end

  test "a time in a list formats today, yesterday, this year, and other years for both clocks" do
    now = ~U[2026-12-21 15:00:00Z]

    # Today
    assert Times.short(~U[2026-12-21 11:43:00Z], "Etc/UTC", :h12, now) == "11:43 AM"
    assert Times.short(~U[2026-12-21 11:43:00Z], "Etc/UTC", :h24, now) == "11:43"

    # Yesterday
    assert Times.short(~U[2026-12-20 16:53:00Z], "Etc/UTC", :h12, now) == "Yesterday 4:53 PM"
    assert Times.short(~U[2026-12-20 16:53:00Z], "Etc/UTC", :h24, now) == "Yesterday 16:53"

    # Earlier this year
    assert Times.short(~U[2026-06-05 09:07:00Z], "Etc/UTC", :h12, now) == "Jun 5, 9:07 AM"
    assert Times.short(~U[2026-06-05 09:07:00Z], "Etc/UTC", :h24, now) == "Jun 5, 09:07"

    # Previous year (and future year, e.g. invite expiry)
    assert Times.short(~U[2025-12-21 11:43:00Z], "Etc/UTC", :h12, now) == "Dec 21, 2025"
    assert Times.short(~U[2025-12-21 11:43:00Z], "Etc/UTC", :h24, now) == "Dec 21, 2025"
    assert Times.short(~U[2027-01-03 11:43:00Z], "Etc/UTC", :h12, now) == "Jan 3, 2027"
  end

  test "day separators and their accessible names across today, yesterday, this year, and year boundary" do
    now = ~U[2026-12-21 15:00:00Z]

    assert Times.day(~D[2026-12-21], "Etc/UTC", now) == "Today"
    assert Times.day(~D[2026-12-20], "Etc/UTC", now) == "Yesterday"
    assert Times.day(~D[2026-12-14], "Etc/UTC", now) == "Mon, Dec 14"
    assert Times.day(~D[2026-01-01], "Etc/UTC", now) == "Thu, Jan 1"
    assert Times.day(~D[2025-12-31], "Etc/UTC", now) == "Dec 31, 2025"

    # On Jan 1, yesterday is Dec 31 of the previous year.
    jan1 = ~U[2026-01-01 10:00:00Z]
    assert Times.day(~D[2026-01-01], "Etc/UTC", jan1) == "Today"
    assert Times.day(~D[2025-12-31], "Etc/UTC", jan1) == "Yesterday"
    assert Times.day(~D[2025-12-30], "Etc/UTC", jan1) == "Dec 30, 2025"

    assert Times.day_full(~D[2026-12-21]) == "Monday, December 21, 2026"
    assert Times.day_full(~D[2025-01-01]) == "Wednesday, January 1, 2025"
  end

  test "zones west and east of UTC turn the day over at their own midnight" do
    # West of UTC: America/New_York (UTC-5 in winter).
    # 04:30 UTC on Nov 30 is 11:30 PM on Nov 29 in New York.
    message = ~U[2026-11-30 04:30:00Z]
    west = "America/New_York"

    assert Times.short(message, west, :h12, ~U[2026-11-30 04:59:59Z]) == "11:30 PM"
    assert Times.short(message, west, :h12, ~U[2026-11-30 05:00:00Z]) == "Yesterday 11:30 PM"
    assert Times.short(message, "Etc/UTC", :h24, ~U[2026-11-30 05:00:00Z]) == "04:30"

    # East of UTC: Asia/Tokyo (UTC+9).
    # 16:30 UTC on Dec 31, 2025 is 01:30 on Jan 1, 2026 in Tokyo.
    east = "Asia/Tokyo"
    at_ny = ~U[2025-12-31 16:30:00Z]
    now_tokyo = ~U[2026-01-01 02:00:00Z]

    assert Times.local_date(at_ny, east) == ~D[2026-01-01]
    assert Times.short(at_ny, east, :h24, now_tokyo) == "01:30"
    assert Times.short(at_ny, east, :h12, now_tokyo) == "1:30 AM"
    assert Times.day(Times.local_date(at_ny, east), east, now_tokyo) == "Today"
    # In New York at the same instant (9:00 PM on Dec 31, 2025), it is still 2025.
    assert Times.local_date(at_ny, west) == ~D[2025-12-31]
    assert Times.day(Times.local_date(at_ny, west), west, ~U[2026-01-01 12:00:00Z]) == "Yesterday"
  end

  test "a daylight-saving boundary moves the local time and the day with it" do
    # 2026-03-08: New York goes from UTC-5 to UTC-4 at 07:00 UTC.
    zone = "America/New_York"
    assert Times.short(~U[2026-03-08 06:30:00Z], zone, :h24, ~U[2026-03-08 12:00:00Z]) == "01:30"
    assert Times.short(~U[2026-03-08 07:30:00Z], zone, :h24, ~U[2026-03-08 12:00:00Z]) == "03:30"
    # 04:30 UTC is still the 7th in New York.
    assert Times.short(~U[2026-03-08 04:30:00Z], zone, :h24, ~U[2026-03-08 12:00:00Z]) ==
             "Yesterday 23:30"
  end

  test "clock and zone parsing from connect params" do
    assert Times.zone("Europe/Amsterdam") == "Europe/Amsterdam"
    assert Times.zone("Mars/Olympus") == "Etc/UTC"
    assert Times.zone("../../etc/passwd") == "Etc/UTC"
    assert Times.zone(String.duplicate("A", 100)) == "Etc/UTC"
    assert Times.zone(nil) == "Etc/UTC"
    assert Times.zone(42) == "Etc/UTC"

    assert Times.clock("h11") == :h12
    assert Times.clock("h12") == :h12
    assert Times.clock("h23") == :h24
    assert Times.clock("h24") == :h24
    assert Times.clock(nil) == :h24
    assert Times.clock("bogus") == :h24

    assert Times.from_connect_params(%{"time_zone" => "America/New_York", "hour_cycle" => "h12"}) ==
             {"America/New_York", :h12}

    assert Times.from_connect_params(nil) == {"Etc/UTC", :h24}
  end

  test "the full title text with zone short name and the ISO datetime attribute" do
    at = ~U[2026-12-21 16:43:35Z]

    assert Times.full(at, "America/New_York", :h12) ==
             "Monday, December 21, 2026 at 11:43:35 AM EST"

    assert Times.full(at, "America/New_York", :h24) ==
             "Monday, December 21, 2026 at 11:43:35 EST"

    assert Times.full(at, "Etc/UTC", :h24) ==
             "Monday, December 21, 2026 at 16:43:35 UTC"

    assert Times.full(at, "Asia/Tokyo", :h12) ==
             "Tuesday, December 22, 2026 at 1:43:35 AM JST"

    assert Times.iso(at) == "2026-12-21T16:43:35Z"
  end
end
