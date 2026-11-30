defmodule TechatWeb.ThemeColors do
  @moduledoc """
  The theme's colors for places that cannot use a CSS class: the web app
  manifest and the `theme-color` meta tags. Read from the daisyUI theme
  blocks in `assets/css/app.css` when the app is compiled, so that file
  stays the one place a color is set.
  """

  @css_path Path.expand("../../assets/css/app.css", __DIR__)
  @external_resource @css_path

  @themes (for [_, block] <-
                 Regex.scan(
                   ~r/@plugin "daisyui\/packages\/bundle\/daisyui-theme" \{(.*?)\}/s,
                   File.read!(@css_path)
                 ),
               into: %{} do
             [_, name] = Regex.run(~r/name: "(\w+)";/, block)

             colors =
               for [_, key, value] <- Regex.scan(~r/--color-([\w-]+): (#[0-9a-fA-F]{6});/, block),
                   into: %{},
                   do: {key, value}

             {name, colors}
           end)

  for theme <- ["light", "dark"], not Map.has_key?(@themes[theme] || %{}, "base-100") do
    raise "assets/css/app.css has no --color-base-100 for the #{theme} theme"
  end

  @doc "A color of a theme, as `#rrggbb`: `color(\"light\", \"base-100\")`."
  def color(theme, name) when theme in ["light", "dark"], do: Map.fetch!(@themes[theme], name)

  @doc "The page background in a theme (`surface-100`), for the browser's own bars."
  def background(theme), do: color(theme, "base-100")
end
