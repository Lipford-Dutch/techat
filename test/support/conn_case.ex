defmodule TechatWeb.ConnCase do
  @moduledoc """
  The case for tests that need a connection: the SQL sandbox, a fresh
  sign-in limiter and helpers to sign members in. SQLite has one writer, so
  these tests are never async.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      # The default endpoint for testing
      @endpoint TechatWeb.Endpoint

      use TechatWeb, :verified_routes

      # Import conveniences for testing with connections
      import Plug.Conn
      import Phoenix.ConnTest
      import TechatWeb.ConnCase
      import Techat.AccountsFixtures
      import Techat.ChatFixtures
      import Techat.UploadsFixtures
      import Techat.WorkFixtures
    end
  end

  setup tags, do: setup_case(tags)

  @doc "The sandbox, fresh limiters and an empty uploads folder; returns `conn`."
  def setup_case(tags) do
    Techat.DataCase.setup_sandbox(tags)
    Techat.Accounts.SignInLimiter.reset()
    Techat.Chat.PostLimiter.reset()
    Techat.Chat.ActionLimiter.reset()
    Techat.Accounts.AgentLimiter.reset()
    Techat.Work.ConnectorLimiter.reset()
    Techat.Uploads.UploadLimiter.reset()
    Techat.Uploads.ByteLimiter.reset()
    # Each test starts with an empty uploads folder.
    File.rm_rf!(Techat.Uploads.Storage.root())
    File.rm_rf!(Techat.UploadsFixtures.test_files_dir())
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end

  @doc """
  Setup helper: an owner exists (so the install is set up) and a plain
  member is signed in. Adds `conn`, `member`, `owner` and `scope`.
  """
  def register_and_sign_in_member(%{conn: conn}) do
    owner = Techat.AccountsFixtures.owner_fixture()
    member = Techat.AccountsFixtures.member_fixture()

    %{
      conn: sign_in_member(conn, member),
      member: member,
      owner: owner,
      scope: Techat.Accounts.Scope.for_member(member)
    }
  end

  @doc "Setup helper: the owner is signed in. Adds `conn`, `owner` and `scope`."
  def register_and_sign_in_owner(%{conn: conn}) do
    owner = Techat.AccountsFixtures.owner_fixture()

    %{
      conn: sign_in_member(conn, owner),
      owner: owner,
      scope: Techat.Accounts.Scope.for_member(owner)
    }
  end

  @doc "Signs `member` in on `conn` with a new session token."
  def sign_in_member(conn, member) do
    token = Techat.Accounts.generate_session_token(member)

    conn
    |> Phoenix.ConnTest.init_test_session(%{})
    |> Plug.Conn.put_session(:member_token, token)
    |> Plug.Conn.put_session(:live_socket_id, Techat.Accounts.session_topic(token))
  end
end
