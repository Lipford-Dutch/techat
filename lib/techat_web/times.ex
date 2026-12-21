defmodule TechatWeb.Times do
  @moduledoc """
  The one module that formats times for people, by `docs/DESIGN.md` section
  2, in the viewer's own time zone: `09:41` for today, `2026-11-28 16:53` for
  anything older, never "yesterday". The browser reports its zone when the
  LiveView connects; an unknown or missing zone means UTC.
  """

  @utc "Etc/UTC"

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

  @doc "The datetime in the zone."
  def local(%DateTime{} = datetime, zone), do: DateTime.shift_zone!(datetime, zone)

  @doc "The date the datetime falls on in the zone."
  def local_date(%DateTime{} = datetime, zone), do: datetime |> local(zone) |> DateTime.to_date()

  @doc """
  The short time shown beside a message: `09:41` when it falls on today's
  date in the zone, else `2026-11-28 16:53`. `now` is there for tests.
  """
  def short(%DateTime{} = datetime, zone, now \\ DateTime.utc_now()) do
    local = local(datetime, zone)

    if DateTime.to_date(local) == local_date(now, zone),
      do: Calendar.strftime(local, "%H:%M"),
      else: Calendar.strftime(local, "%Y-%m-%d %H:%M")
  end

  @doc """
  The time with its date always, `2026-11-28 16:53`: for a time drawn once and
  left on screen, which `short/3` would leave dateless past midnight.
  """
  def dated(%DateTime{} = datetime, zone),
    do: Calendar.strftime(local(datetime, zone), "%Y-%m-%d %H:%M")

  @doc "The full time for a `title`: `2026-11-28 16:53:07 America/New_York`."
  def full(%DateTime{} = datetime, zone) do
    Calendar.strftime(local(datetime, zone), "%Y-%m-%d %H:%M:%S ") <> zone
  end

  @doc "The time for a `datetime` attribute: ISO 8601 in UTC."
  def iso(%DateTime{} = datetime), do: DateTime.to_iso8601(DateTime.shift_zone!(datetime, @utc))

  @doc "A day separator's label: the absolute date, `2026-11-28`."
  def day(%Date{} = date), do: Date.to_iso8601(date)
end
