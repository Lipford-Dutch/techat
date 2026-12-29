defmodule TechatWeb.LiveHelpers do
  @moduledoc "What several LiveView tests do on the room page."
  import ExUnit.Assertions
  import Phoenix.LiveViewTest

  @doc "Sends `body` from the room's composer."
  def send_message(view, body) do
    view |> form("#composer", message: %{body: body}) |> render_submit()
  end

  @doc "Sends `body` from the thread panel's composer."
  def send_reply(view, body, also \\ "false") do
    view
    |> form("#thread-composer", reply: %{body: body, also_in_room: also})
    |> render_submit()
  end

  @doc "Closes the page and waits until its process is gone."
  def stop_view(view) do
    ref = Process.monitor(view.pid)
    GenServer.stop(view.pid, :normal)
    assert_receive {:DOWN, ^ref, :process, _, _}
  end
end
