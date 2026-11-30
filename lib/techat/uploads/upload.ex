defmodule Techat.Uploads.Upload do
  @moduledoc """
  A file on disk: an attachment to a message or a member's photo. The stored
  name is random and is the only thing used as a path; the original name is
  kept for display and download. The content type is decided by the server
  from the file's bytes (`Techat.Uploads.FileType`).
  """
  use Ecto.Schema

  schema "uploads" do
    field :stored_name, :string
    field :original_name, :string
    field :content_type, :string
    field :size, :integer
    field :width, :integer
    field :height, :integer
    field :kind, :string
    belongs_to :uploader, Techat.Accounts.Member
    belongs_to :message, Techat.Chat.Message

    timestamps(type: :utc_datetime)
  end

  @doc "True when the file is one of the image types shown and served inline."
  def image?(%__MODULE__{content_type: type}), do: type in Techat.Uploads.FileType.image_types()
end
