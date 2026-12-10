defmodule TechatWeb.UpdateHook do
  @moduledoc """
  A LiveView hook that notices a new version of techat. A page left open
  across an update reconnects to the new server while it still runs the old
  scripts and styles; `@update_ready?` is then true, and `Layouts.app` offers
  a reload instead of forcing one on someone who may be writing.
  """
  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [static_changed?: 1]

  def on_mount(:default, _params, _session, socket),
    do: {:cont, assign(socket, :update_ready?, static_changed?(socket))}
end
