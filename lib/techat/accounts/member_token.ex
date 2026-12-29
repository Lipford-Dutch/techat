defmodule Techat.Accounts.MemberToken do
  @moduledoc """
  A member's session tokens and one-time password reset tokens.

  A session token lives in the signed session cookie and is stored as is, so
  a session can be ended from the server. A session also keeps the browser's
  user agent it signed in with (at most 200 characters) and when it was
  last active, for the profile's list of signed-in devices. A reset token is shown once as a
  link; only its SHA-256 hash is stored.
  """
  use Ecto.Schema
  import Ecto.Query
  alias Techat.Accounts.MemberToken

  @rand_size 32
  @session_validity_in_days 30
  @reset_validity_in_hours 24
  @user_agent_max 200

  schema "members_tokens" do
    field :token, :binary
    field :context, :string
    field :name, :string
    field :used_at, :utc_datetime
    field :user_agent, :string
    field :last_active_at, :utc_datetime
    belongs_to :member, Techat.Accounts.Member

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc "Days a session lasts without use."
  def session_validity_in_days, do: @session_validity_in_days

  @doc "Hours a reset link lasts."
  def reset_validity_in_hours, do: @reset_validity_in_hours

  @doc """
  A new session token and the record that stores it, with the user agent of
  the browser that signed in, cut to #{@user_agent_max} characters.
  """
  def build_session_token(member, user_agent \\ nil) do
    token = :crypto.strong_rand_bytes(@rand_size)
    now = DateTime.utc_now(:second)

    {token,
     %MemberToken{
       token: token,
       context: "session",
       member_id: member.id,
       used_at: now,
       last_active_at: now,
       user_agent: clean_user_agent(user_agent)
     }}
  end

  @doc "A user agent as stored: valid text, no control characters, at most #{@user_agent_max} characters; nil otherwise."
  def clean_user_agent(user_agent) when is_binary(user_agent) do
    if String.valid?(user_agent) do
      user_agent
      |> String.replace(~r/[\x00-\x1F\x7F]/u, "")
      |> String.slice(0, @user_agent_max)
      |> String.trim()
      |> case do
        "" -> nil
        cleaned -> cleaned
      end
    end
  end

  def clean_user_agent(_user_agent), do: nil

  @doc """
  A session's device in plain words, from its user agent: "Chrome on
  macOS", "Safari on iPhone", "techat desktop app", or "A browser" when it
  says too little.
  """
  def device_name(user_agent) when is_binary(user_agent) do
    cond do
      desktop_app?(user_agent) ->
        "techat desktop app"

      browser = browser(user_agent) ->
        case system(user_agent) do
          nil -> browser
          system -> "#{browser} on #{system}"
        end

      true ->
        "A browser"
    end
  end

  def device_name(_user_agent), do: "A browser"

  # The desktop app's webview: one that names it, or on a Mac a WebKit view
  # that is no browser (Safari and every Mac browser name themselves).
  defp desktop_app?(ua) do
    String.contains?(ua, ["techat-desktop", "Tauri"]) or
      (String.contains?(ua, "Macintosh") and String.contains?(ua, "AppleWebKit") and
         not String.contains?(ua, ["Safari/", "Chrome/", "Firefox/", "Edg/"]))
  end

  defp browser(ua) do
    cond do
      String.contains?(ua, ["Edg/", "EdgA/", "EdgiOS/"]) -> "Edge"
      String.contains?(ua, ["Firefox/", "FxiOS/"]) -> "Firefox"
      String.contains?(ua, ["Chrome/", "CriOS/"]) -> "Chrome"
      String.contains?(ua, "Safari/") -> "Safari"
      true -> nil
    end
  end

  defp system(ua) do
    cond do
      String.contains?(ua, "Android") -> "Android"
      String.contains?(ua, "iPhone") -> "iPhone"
      String.contains?(ua, "iPad") -> "iPad"
      String.contains?(ua, "Windows") -> "Windows"
      String.contains?(ua, "CrOS") -> "ChromeOS"
      String.contains?(ua, "Mac OS X") -> "macOS"
      String.contains?(ua, "Linux") -> "Linux"
      true -> nil
    end
  end

  @doc """
  The query for the active member holding a session token used within the
  last #{@session_validity_in_days} days. Returns `{member, session}`, the
  session being this record.
  """
  def session_member_query(token) do
    from t in MemberToken,
      where: t.token == ^token and t.context == "session",
      where: t.used_at > ago(@session_validity_in_days, "day"),
      join: m in assoc(t, :member),
      where: is_nil(m.deactivated_at),
      select: {m, t}
  end

  @doc "A new reset token: the encoded value to show once and the hashed record to store."
  def build_reset_token(member) do
    token = :crypto.strong_rand_bytes(@rand_size)

    {Base.url_encode64(token, padding: false),
     %MemberToken{token: hash(token), context: "reset_password", member_id: member.id}}
  end

  @doc """
  The query for an unexpired reset token, by the encoded value from the link.
  Returns `{:ok, query}` or `:error` when the value cannot be a token.
  """
  def reset_token_query(encoded) when is_binary(encoded) do
    with {:ok, token} <- decode(encoded) do
      query =
        from t in MemberToken,
          where: t.token == ^hash(token) and t.context == "reset_password",
          where: t.inserted_at > ago(@reset_validity_in_hours, "hour")

      {:ok, query}
    end
  end

  def reset_token_query(_), do: :error

  @doc "Decodes a token from a link. Anything but 32 random bytes is refused."
  def decode(encoded) when is_binary(encoded) do
    case Base.url_decode64(encoded, padding: false) do
      {:ok, <<_::binary-size(@rand_size)>> = token} -> {:ok, token}
      _ -> :error
    end
  end

  def decode(_), do: :error

  @doc "The SHA-256 hash under which a one-time token is stored."
  def hash(token), do: :crypto.hash(:sha256, token)
end
