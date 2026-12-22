defmodule Techat.Accounts.GettingStarted do
  @moduledoc """
  The getting-started strip in `general` (#92): what an owner or a member
  has still to do in their first hour, and whether the strip still shows.

  An owner has four steps (invite someone, add an agent, turn on
  notifications on this device, install the app), a member the last three,
  a guest none. In the desktop app, which shows notifications by itself
  (`assets/js/desktop.js`, nothing to turn on) and is already an app, the
  last two are left out: an owner has two steps there, a member
  one. Each step is a fact this module reads from the database, except
  what only the page knows: whether it runs installed (`display-mode:
  standalone`) and whether it runs in the desktop app. The page passes
  those in (`steps/3`). Once every step is done, or the
  person dismisses the strip, `finish/1` stamps `getting_started_done_at`
  and the strip is gone for good.

  `changed/1` tells the person's open pages that a fact may have changed
  (an invite made or revoked, an agent added or revoked, a device turned on
  or off), so a tick shows without a reload.
  """

  import Ecto.Query, warn: false

  alias Techat.Repo
  alias Techat.Accounts.{Invite, Member, MemberToken, Scope}
  alias Techat.Push.Subscription

  @type step :: %{key: atom(), label: String.t(), done?: boolean()}

  @typedoc """
  What only the page knows: `installed?`, it runs as an installed web app;
  `desktop_app?`, it runs in techat's desktop app. Both false by default.
  """
  @type page :: %{optional(:installed?) => boolean(), optional(:desktop_app?) => boolean()}

  @doc """
  The steps for the acting person, in order, each with whether it is done;
  `[]` when the strip does not show (a guest, an agent, a deactivated person,
  or one who finished or dismissed it). `session_token` is the page's
  session, for "this device"; `page` what the page said of itself (`t:page/0`).
  """
  @spec steps(term(), String.t() | nil, page()) :: [step()]
  def steps(scope, session_token, page \\ %{})

  def steps(%Scope{} = scope, session_token, page) when is_map(page) do
    app? = Map.get(page, :desktop_app?) == true

    case shown_to(scope) do
      %Member{getting_started_done_at: nil} = me ->
        [
          me.role == "owner" && %{key: :invite, label: "Invite someone", done?: invited?(me.id)},
          %{key: :agent, label: "Add an agent", done?: has_agent?(me.id)},
          !app? &&
            %{
              key: :notifications,
              label: "Turn on notifications on this device",
              done?: device?(me.id, session_token)
            },
          !app? &&
            %{key: :install, label: "Install the app", done?: Map.get(page, :installed?) == true}
        ]
        |> Enum.filter(& &1)

      _ ->
        []
    end
  end

  def steps(_scope, _session_token, _page), do: []

  # The acting person as the database has them now, when the strip is for
  # them: an active owner or member at the keyboard; never a guest or an
  # agent, never through a token. One query, since the room page asks on
  # every open of `general`.
  defp shown_to(%Scope{member: %Member{kind: "person", id: id}, token_scopes: nil}) do
    Repo.one(
      from(m in Member,
        where: m.id == ^id and m.kind == "person" and m.role in ["owner", "member"],
        where: is_nil(m.deactivated_at)
      )
    )
  end

  defp shown_to(_scope), do: nil

  @doc """
  Ends the strip for the acting person: they dismissed it, or every step is
  done. Idempotent: the first time is kept. `:ok`, or `{:error, :not_found}`
  for anyone the strip never shows to.
  """
  def finish(%Scope{member: %Member{id: me}} = scope) do
    if shown_to(scope) do
      now = DateTime.utc_now(:second)

      Repo.update_all(
        from(m in Member, where: m.id == ^me and is_nil(m.getting_started_done_at)),
        set: [getting_started_done_at: now]
      )

      :ok
    else
      {:error, :not_found}
    end
  end

  def finish(_scope), do: {:error, :not_found}

  @doc "The topic a person's pages listen on for `:getting_started_changed`."
  def topic(member_id), do: "getting_started:#{member_id}"

  @doc "Listens for changes to the acting person's steps."
  def subscribe(%Scope{member: %Member{id: id}}),
    do: Phoenix.PubSub.subscribe(Techat.PubSub, topic(id))

  @doc "Tells a person's open pages that one of their steps may have changed."
  def changed(member_id) when is_integer(member_id),
    do: Phoenix.PubSub.broadcast(Techat.PubSub, topic(member_id), :getting_started_changed)

  def changed(_member_id), do: :ok

  # Another active person is here, or an invite is waiting to be used.
  defp invited?(me) do
    now = DateTime.utc_now()

    Repo.exists?(
      from(m in Member,
        where: m.kind == "person" and m.id != ^me and is_nil(m.deactivated_at)
      )
    ) or
      Repo.exists?(
        from(i in Invite,
          where: is_nil(i.used_at) and is_nil(i.revoked_at) and i.expires_at > ^now
        )
      )
  end

  # An active agent of theirs; a room alert endpoint is not one.
  defp has_agent?(me) do
    Repo.exists?(
      from(m in Member,
        as: :agent,
        where: m.kind == "agent" and m.owner_id == ^me and is_nil(m.deactivated_at),
        where:
          not exists(from(h in Techat.RoomAlerts.Hook, where: h.agent_id == parent_as(:agent).id))
      )
    )
  end

  # A push device that this session turned on.
  defp device?(me, token) when is_binary(token) do
    Repo.exists?(
      from(s in Subscription,
        join: t in MemberToken,
        on: t.id == s.session_token_id,
        where: s.member_id == ^me and t.member_id == ^me,
        where: t.token == ^token and t.context == "session"
      )
    )
  end

  defp device?(_me, _token), do: false
end
