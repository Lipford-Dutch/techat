defmodule TechatWeb.Api.AdminController do
  @moduledoc """
  The owner's calls under `/api/admin`: the instance id and whether outbound
  webhooks are paused (`GET /api/admin/outbound`), and pausing and resuming
  them (`POST /api/admin/outbound/pause`, `/resume`). Only an active owner,
  and through a personal access token only one with the `admin` scope; an
  agent never.
  """
  use TechatWeb, :controller

  alias Techat.Accounts.Admin
  alias Techat.Instance
  alias TechatWeb.Api.{AgentAuth, Errors}

  @doc "Plug: an owner acting with the `admin` scope, else 403 or 404."
  def require_admin(%{assigns: %{current_scope: scope}} = conn, _opts) do
    cond do
      scope.member.kind != "person" or not Admin.owner?(scope) -> Errors.not_found(conn)
      true -> AgentAuth.check_token_scope(conn, scope, "admin")
    end
  end

  def outbound(conn, _params), do: json(conn, status())

  def pause(conn, _params) do
    Instance.pause_outbound("manual")
    json(conn, status())
  end

  def resume(conn, _params) do
    Instance.resume_outbound()
    json(conn, status())
  end

  defp status do
    s = Instance.outbound_status()

    %{
      "instance_id" => Instance.instance_id(),
      "outbound_paused" => s.paused,
      "reason" => s.reason,
      "since" => s.since && DateTime.to_iso8601(s.since)
    }
  end
end

defmodule TechatWeb.Api.AdminController.RequireAdmin do
  @moduledoc false
  @behaviour Plug
  def init(opts), do: opts
  def call(conn, opts), do: TechatWeb.Api.AdminController.require_admin(conn, opts)
end
