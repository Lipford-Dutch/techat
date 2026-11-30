defmodule TechatWeb.ErrorHTML do
  @moduledoc """
  The pages for errors on HTML requests (see `render_errors` in
  config/config.exs): the signed-out layout of `docs/DESIGN.md`, with the
  logo, one sentence and a link to the start page, in both themes.

  Self-contained, so they render when the app is unwell: a whole page with
  no LiveView, no layout, no session and no database read. Only the built
  stylesheet, the theme script and the logo are fetched, all static files.
  `/api` and `/mcp` errors stay JSON (`TechatWeb.ErrorJSON`).
  """
  use TechatWeb, :html

  def render(template, assigns) do
    status = template |> String.split(".") |> hd()

    assigns =
      Map.merge(assigns, %{
        title: Phoenix.Controller.status_message_from_template(template),
        sentence: sentence(status)
      })

    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>{@title} · techat</title>
        <link rel="icon" href={~p"/favicon.ico"} sizes="32x32" />
        <link rel="stylesheet" href={~p"/assets/css/app.css"} />
        <script src={~p"/assets/js/theme.js"}>
        </script>
      </head>
      <body class="min-h-screen bg-base-100 text-base-content font-sans text-body">
        <header class="flex items-center justify-between gap-4 px-4 py-3 sm:px-6">
          <a href="/" class="inline-flex">
            <img
              src={~p"/images/techat-logo.svg"}
              alt="techat"
              width="127"
              height="32"
              class="dark:hidden"
            />
            <img
              src={~p"/images/techat-logo-on-dark.svg"}
              alt="techat"
              width="127"
              height="32"
              class="hidden dark:block"
            />
          </a>
        </header>
        <main id="main" class="px-4 pt-6 pb-12 sm:px-6">
          <div class="mx-auto max-w-sm space-y-6">
            <div class="space-y-2">
              <h1 class="text-display font-semibold">{@title}</h1>
              <p id="error-sentence" class="text-body text-ink-muted">{@sentence}</p>
            </div>
            <a id="error-home" href="/" class="btn btn-primary">Go to the start page</a>
          </div>
        </main>
      </body>
    </html>
    """
  end

  defp sentence("404"),
    do: "Nothing is at this address. Check it, or start again from the start page."

  defp sentence("5" <> _),
    do: "Something went wrong on the server. Try again in a moment, or go to the start page."

  defp sentence(_), do: "This request could not be answered. Go to the start page and try again."
end
