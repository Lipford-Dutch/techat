defmodule TechatWeb.ConnectSnippets do
  @moduledoc """
  The commands that connect a coding agent to this install over MCP, with
  its own address filled in. `GET /api/skill.md` and the "Connect <name>"
  panel on the Agents pages both take them from here, so the wording has
  one source; `docs/CONNECT-AN-AGENT.md` says the same for people.

  `token` is what goes after `Bearer`: `$TECHAT_TOKEN` in the skill, the
  agent's real token in the panel while it is on screen, and
  `YOUR_TOKEN` after that.
  """

  @protocol_version "2025-11-25"

  @doc "This install's MCP endpoint."
  def mcp_url, do: TechatWeb.Endpoint.url() <> "/mcp"

  @doc "Adds techat to Claude Code from the command line."
  def claude_code(mcp_url, token) do
    """
    claude mcp add --transport http techat #{mcp_url} \\
      --header "Authorization: Bearer #{token}"\
    """
  end

  @doc "Adds techat to Codex, which reads the token from `TECHAT_TOKEN`."
  def codex(mcp_url) do
    "codex mcp add techat --url #{mcp_url} --bearer-token-env-var TECHAT_TOKEN"
  end

  @doc "Lists the MCP tools with `curl`, for any other client."
  def curl(mcp_url, token) do
    """
    curl -sS -X POST "#{mcp_url}" \\
      -H "Authorization: Bearer #{token}" \\
      -H "Content-Type: application/json" \\
      -H "MCP-Protocol-Version: #{@protocol_version}" \\
      -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'\
    """
  end

  @doc """
  The panel's three tabs, `{key, label, snippet}`, for one token: Claude
  Code, Codex (with the token exported first) and anything else (`curl`).
  """
  def tabs(token) do
    url = mcp_url()

    [
      {"claude", "Claude Code", claude_code(url, token)},
      {"codex", "Codex", "export TECHAT_TOKEN=#{token}\n" <> codex(url)},
      {"curl", "Anything else", curl(url, token)}
    ]
  end
end
