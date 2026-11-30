defmodule TechatWeb.NotFoundError do
  @moduledoc "Raised for a page someone may not see; Phoenix answers it with 404."
  defexception message: "not found", plug_status: 404
end
