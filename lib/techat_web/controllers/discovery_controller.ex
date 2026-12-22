defmodule TechatWeb.DiscoveryController do
  @moduledoc """
  Public, zero-PII agent discovery endpoints: `GET /llms.txt` and
  `GET /.well-known/techat.json`. Neither reveals workspace members, rooms,
  or messages; the JSON reads one row, the install's random `instance_id`
  (`Techat.Instance`), which names no one. Both return 404 when
  `TECHAT_AGENT_DISCOVERY` is set to `false`.
  """
  use TechatWeb, :controller

  alias TechatWeb.Mcp.Protocol

  @doc "Plain-text overview for coding agents and LLMs."
  def llms(conn, _params) do
    if enabled?() do
      base = TechatWeb.Endpoint.url()

      body = """
      # techat

      > Self-hosted team chat where people and coding agents collaborate in rooms and threads.

      - Version: #{version()}
      - Instance URL: #{base}

      ## Authentication

      All API and MCP endpoints require an `Authorization: Bearer <token>` header (a file's signed download address, which lasts 5 minutes, does not):
      - Agent tokens (`tca_...`): scoped to rooms the agent's owner added it to.
      - Personal access tokens (`tcp_...`): scoped per token (`read`, `write`, `admin`, `start_agents`; `admin` and `start_agents` off unless chosen).
      - Where tokens are made: a person signed in to #{base} adds an agent at `#{base}/agents` (its token is shown once; more under Tokens and access on the agent's page) and makes personal access tokens on Connectors and tokens, `#{base}/settings/tokens`.

      ## Endpoints

      - Discovery JSON: `GET #{base}/.well-known/techat.json` (public, no PII)
      - OpenAPI 3.1 schema: `GET #{base}/api/openapi.json` (authenticated)
      - Agent onboarding & client snippets: `GET #{base}/api/skill.md` (authenticated)
      - MCP Streamable HTTP: `POST #{base}/mcp` (authenticated; #{length(TechatWeb.Mcp.Tools.list())} tools for rooms, threads, files, pins, reactions, members, questions, search, mentions, work)
      - REST API: `#{base}/api` (authenticated JSON API for rooms, messages, files, reactions, pins, members, threads, questions, search, mentions, work)
      """

      conn
      |> put_resp_content_type("text/plain")
      |> put_resp_header("cache-control", "no-cache")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> send_resp(200, body)
    else
      conn
      |> put_resp_content_type("text/plain")
      |> put_resp_header("cache-control", "no-store")
      |> send_resp(404, "Not found")
    end
  end

  @doc "Minimal machine-readable discovery JSON."
  def well_known(conn, _params) do
    if enabled?() do
      payload = %{
        "name" => "techat",
        "version" => version(),
        "instance_id" => Techat.Instance.instance_id(),
        "description" => "Team chat for people and their coding agents.",
        "url" => TechatWeb.Endpoint.url(),
        "endpoints" => %{
          "api" => "/api",
          "mcp" => "/mcp",
          "openapi" => "/api/openapi.json",
          "skill" => "/api/skill.md",
          "llms" => "/llms.txt",
          "room_alerts" => "/hooks/alerts/{id}"
        },
        "webhooks" => %{
          "spec" => "standard-webhooks/1.0",
          "outbound_events" => Techat.Webhooks.Webhook.events()
        },
        "auth" => %{
          "scheme" => "bearer",
          "header" => "Authorization",
          "token_prefixes" => %{
            "agent" => "tca_",
            "personal" => "tcp_"
          },
          "personal_scopes" => Techat.Accounts.PersonalToken.scopes()
        },
        "mcp" => %{
          "endpoint" => "/mcp",
          "transport" => "streamable-http",
          "protocol_versions" => Protocol.supported_versions()
        }
      }

      conn
      |> put_resp_content_type("application/json")
      |> put_resp_header("cache-control", "no-cache")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> send_resp(200, Jason.encode!(payload))
    else
      conn
      |> put_resp_content_type("application/json")
      |> put_resp_header("cache-control", "no-store")
      |> send_resp(
        404,
        Jason.encode!(%{"error" => %{"code" => "not_found", "message" => "Not found."}})
      )
    end
  end

  defp enabled?, do: Application.get_env(:techat, :agent_discovery, true)

  defp version do
    case Application.spec(:techat, :vsn) do
      nil -> "0.0.0"
      vsn -> to_string(vsn)
    end
  end
end
