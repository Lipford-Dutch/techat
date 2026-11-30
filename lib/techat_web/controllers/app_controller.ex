defmodule TechatWeb.AppController do
  @moduledoc """
  What makes techat an installable web app: the manifest at
  `/manifest.webmanifest` and the service worker at `/sw.js`. Both are
  served from the root, without a session; the service worker must be at
  the root to act for every page, and is never cached so a new one is
  picked up at once.
  """
  use TechatWeb, :controller

  alias TechatWeb.ThemeColors

  @sw_path Path.expand("../../../priv/service_worker/sw.js", __DIR__)
  @external_resource @sw_path
  @sw File.read!(@sw_path)

  @doc "The web app manifest."
  def manifest(conn, _params) do
    manifest = %{
      "id" => "/",
      "name" => "techat",
      "short_name" => "techat",
      "description" => "Team chat for people and their coding agents.",
      "start_url" => "/",
      "scope" => "/",
      "display" => "standalone",
      "background_color" => ThemeColors.background("light"),
      "theme_color" => ThemeColors.background("light"),
      "icons" => [
        %{"src" => "/images/icon-192.png", "sizes" => "192x192", "type" => "image/png"},
        %{"src" => "/images/icon.png", "sizes" => "512x512", "type" => "image/png"},
        %{
          "src" => "/images/icon-maskable.png",
          "sizes" => "512x512",
          "type" => "image/png",
          "purpose" => "maskable"
        }
      ]
    }

    conn
    |> put_resp_content_type("application/manifest+json")
    |> put_resp_header("cache-control", "no-cache")
    |> send_resp(200, Jason.encode!(manifest))
  end

  @doc "The service worker: shows pushes and opens them when tapped. Nothing else."
  def service_worker(conn, _params) do
    conn
    |> put_resp_content_type("text/javascript")
    |> put_resp_header("cache-control", "no-cache")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> send_resp(200, @sw)
  end
end
