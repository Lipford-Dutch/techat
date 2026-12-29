defmodule TechatWeb.Gettext do
  @moduledoc """
  The Gettext backend. `CoreComponents` translates form errors through it.
  """
  use Gettext.Backend, otp_app: :techat
end
