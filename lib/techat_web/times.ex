defmodule TechatWeb.Times do
  @moduledoc """
  The one module that formats times for people, by `docs/DESIGN.md` section
  2, in the viewer's own time zone and 12- or 24-hour clock:

    * A time alone (a message's time): `11:43 AM` or `11:43`.
    * Day separators: `Today`, `Yesterday`, `Mon, Dec 21` (this year),
      `Dec 21, 2025` (other years); full accessible name
      `Monday, December 21, 2026`.
    * A time in a list: `11:43 AM` (today), `Yesterday 11:43 AM`,
      `Dec 21, 11:43 AM` (this year), `Dec 21, 2025` (other years).
    * Full `title`: `Monday, December 21, 2026 at 11:43:35 AM EST`.
    * `datetime` attribute: ISO 8601 UTC.

  The browser reports its zone and `hourCycle` when the LiveView connects; an
  unknown or missing zone means UTC and a missing clock means 24-hour.
  """

  @utc "Etc/UTC"

  @weekdays_short {"Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"}
  @weekdays_long {"Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"}
  @months_short {"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov",
                 "Dec"}
  @months_long {
    "January",
    "February",
    "March",
    "April",
    "May",
    "June",
    "July",
    "August",
    "September",
    "October",
    "November",
    "December"
  }

  @type clock :: :h12 | :h24

  @doc "The zone to use: the one given when it is a known IANA zone, else UTC."
  def zone(name) when is_binary(name) and byte_size(name) <= 64 do
    if String.match?(name, ~r{\A[A-Za-z0-9_+\-]+(/[A-Za-z0-9_+\-]+)*\z}) and
         match?({:ok, _}, DateTime.shift_zone(DateTime.utc_now(), name)) do
      name
    else
      @utc
    end
  end

  def zone(_), do: @utc

  @doc "The clock to use: `:h12` when the browser reports `h11` or `h12`, else `:h24`."
  def clock(cycle) when cycle in ["h11", "h12", :h12], do: :h12
  def clock(_), do: :h24

  @doc "Reads `{zone, clock}` from LiveView connect params."
  def from_connect_params(params) when is_map(params) do
    {zone(params["time_zone"]), clock(params["hour_cycle"])}
  end

  def from_connect_params(_), do: {@utc, :h24}

  @doc "Parses an ISO 8601 string into a DateTime, or returns nil."
  def parse_iso(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end

  def parse_iso(_), do: nil

  @doc "The datetime in the zone."
  def local(%DateTime{} = datetime, zone), do: DateTime.shift_zone!(datetime, zone)

  @doc "The date the datetime falls on in the zone."
  def local_date(%DateTime{} = datetime, zone), do: datetime |> local(zone) |> DateTime.to_date()

  @doc """
  A time alone, for a message under a day separator: `11:43 AM` (12-hour, no
  leading zero on the hour) or `11:43` (24-hour).
  """
  def time(%DateTime{} = datetime, zone, clock \\ :h24) when clock in [:h12, :h24] do
    datetime |> local(zone) |> format_time(clock)
  end

  @doc """
  A time in a list, in the viewer's zone and clock: today `11:43 AM`,
  yesterday `Yesterday 11:43 AM`, this year `Dec 21, 11:43 AM`, another year
  `Dec 21, 2025`. `now` is there for tests.
  """
  def short(%DateTime{} = datetime, zone, clock \\ :h24, %DateTime{} = now \\ DateTime.utc_now())
      when clock in [:h12, :h24] do
    local = local(datetime, zone)
    date = DateTime.to_date(local)
    today = local_date(now, zone)
    yesterday = Date.add(today, -1)

    cond do
      date == today ->
        format_time(local, clock)

      date == yesterday ->
        "Yesterday #{format_time(local, clock)}"

      date.year == today.year ->
        "#{month_short(date)} #{date.day}, #{format_time(local, clock)}"

      true ->
        "#{month_short(date)} #{date.day}, #{date.year}"
    end
  end

  @doc """
  The full local date and time with the zone's short name for a `<time>`
  `title`: `Monday, December 21, 2026 at 11:43:35 AM EST` or
  `Monday, December 21, 2026 at 11:43:35 EST`.
  """
  def full(%DateTime{} = datetime, zone, clock \\ :h24) when clock in [:h12, :h24] do
    local = local(datetime, zone)
    date = DateTime.to_date(local)
    "#{day_full(date)} at #{format_time_with_seconds(local, clock)} #{local.zone_abbr}"
  end

  @doc "The time for a `datetime` attribute: ISO 8601 in UTC."
  def iso(%DateTime{} = datetime), do: DateTime.to_iso8601(DateTime.shift_zone!(datetime, @utc))

  @doc """
  A day separator's visible label in the viewer's zone: `Today`, `Yesterday`,
  `Mon, Dec 21` within this year, and `Dec 21, 2025` beyond it.
  """
  def day(%Date{} = date, zone \\ @utc, %DateTime{} = now \\ DateTime.utc_now()) do
    today = local_date(now, zone)
    yesterday = Date.add(today, -1)

    cond do
      date == today -> "Today"
      date == yesterday -> "Yesterday"
      date.year == today.year -> "#{weekday_short(date)}, #{month_short(date)} #{date.day}"
      true -> "#{month_short(date)} #{date.day}, #{date.year}"
    end
  end

  @doc "A day separator's full accessible name: `Monday, December 21, 2026`."
  def day_full(%Date{} = date) do
    "#{weekday_long(date)}, #{month_long(date)} #{date.day}, #{date.year}"
  end

  defp format_time(%DateTime{} = local, :h24) do
    "#{pad2(local.hour)}:#{pad2(local.minute)}"
  end

  defp format_time(%DateTime{} = local, :h12) do
    {hour, ampm} = hour_12(local.hour)
    "#{hour}:#{pad2(local.minute)} #{ampm}"
  end

  defp format_time_with_seconds(%DateTime{} = local, :h24) do
    "#{pad2(local.hour)}:#{pad2(local.minute)}:#{pad2(local.second)}"
  end

  defp format_time_with_seconds(%DateTime{} = local, :h12) do
    {hour, ampm} = hour_12(local.hour)
    "#{hour}:#{pad2(local.minute)}:#{pad2(local.second)} #{ampm}"
  end

  defp hour_12(0), do: {12, "AM"}
  defp hour_12(12), do: {12, "PM"}
  defp hour_12(h) when h < 12, do: {h, "AM"}
  defp hour_12(h), do: {h - 12, "PM"}

  defp pad2(n) when n < 10, do: "0#{n}"
  defp pad2(n), do: Integer.to_string(n)

  defp weekday_short(%Date{} = date), do: elem(@weekdays_short, Date.day_of_week(date) - 1)
  defp weekday_long(%Date{} = date), do: elem(@weekdays_long, Date.day_of_week(date) - 1)
  defp month_short(%Date{} = date), do: elem(@months_short, date.month - 1)
  defp month_long(%Date{} = date), do: elem(@months_long, date.month - 1)
end
