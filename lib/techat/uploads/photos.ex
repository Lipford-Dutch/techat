defmodule Techat.Uploads.Photos do
  @moduledoc """
  Members' photos: set, replace and remove. A photo is a PNG, JPEG or WebP
  (decided from its bytes) within `TECHAT_MAX_PHOTO_MB`, stored like any
  upload. Nothing is resized; the browser crops it to a circle. Replacing or
  removing a photo deletes the old file once the change has committed.
  Reached through `Techat.Uploads`.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat.Access
  alias Techat.Uploads
  alias Techat.Uploads.Upload

  @photo_types ~w(image/png image/jpeg image/webp)

  @doc """
  Sets the photo of a member the acting member may edit, replacing any
  photo they had. Returns `{:ok, member}`, or `{:error, reason}`:
  `:not_found` for a member the caller may not edit, `:photo_too_large`,
  `:photo_gif`, `:photo_not_image`, `:upload_unreadable`,
  `:uploads_too_fast` or `:upload_bytes_exceeded`.
  """
  def set_photo(scope, member_id, file) do
    with {:ok, member} <- editable_member(scope, member_id),
         {:ok, [file]} <- Uploads.stat_all([file], Uploads.max_photo_bytes(), :photo_too_large),
         :ok <- Uploads.count_against_limits(scope, [file]),
         {:ok, [file]} <- Uploads.describe_all([file]),
         :ok <- check_type(file) do
      result =
        Uploads.with_stored([file], fn [stored] ->
          Repo.transact(fn ->
            now = DateTime.utc_now(:second)
            {1, [upload_id]} = insert_photo(stored, scope.member.id, now)
            {:ok, replace_photo_id(member.id, upload_id)}
          end)
        end)

      with {:ok, old} <- result do
        Uploads.remove_files(List.wrap(old))
        {:ok, Repo.get!(Member, member.id)}
      end
    end
  end

  @doc """
  Removes the photo of a member the acting member may edit, so they show
  their initials again. Returns `{:ok, member}` or `{:error, :not_found}`.
  """
  def remove_photo(scope, member_id) do
    with {:ok, member} <- editable_member(scope, member_id) do
      {:ok, old} = Repo.transact(fn -> {:ok, replace_photo_id(member.id, nil)} end)
      Uploads.remove_files(List.wrap(old))
      {:ok, Repo.get!(Member, member.id)}
    end
  end

  # Whose photo the acting person may change: their own, and that of each
  # active agent they own. An agent changes no photo.
  defp editable_member(%Scope{member: %Member{id: id}} = scope, member_id) do
    with true <- Access.person?(scope) and Access.active?(scope),
         {:ok, member_id} <- Techat.Accounts.parse_id(member_id),
         %Member{} = member <- Repo.get(Member, member_id),
         true <- member.id == id or (member.owner_id == id and Member.active?(member)) do
      {:ok, member}
    else
      _ -> {:error, :not_found}
    end
  end

  defp editable_member(_scope, _member_id), do: {:error, :not_found}

  defp check_type(%{content_type: type}) when type in @photo_types, do: :ok
  defp check_type(%{content_type: "image/gif"}), do: {:error, :photo_gif}
  defp check_type(_file), do: {:error, :photo_not_image}

  defp insert_photo(stored, uploader_id, now) do
    Repo.insert_all(Upload, [Uploads.row(stored, uploader_id, "photo", now)], returning: [:id])
    |> then(fn {n, rows} -> {n, Enum.map(rows, & &1.id)} end)
  end

  # Points the member at `upload_id` (or nil) and deletes the photo they had,
  # returning its stored name. Runs in the caller's transaction, so two
  # changes at once each see the other's result.
  defp replace_photo_id(member_id, upload_id) do
    old_id = Repo.one(from(m in Member, where: m.id == ^member_id, select: m.photo_id))
    now = DateTime.utc_now(:second)

    Repo.update_all(from(m in Member, where: m.id == ^member_id),
      set: [photo_id: upload_id, updated_at: now]
    )

    if old_id do
      {_, names} =
        Repo.delete_all(from(u in Upload, where: u.id == ^old_id, select: u.stored_name))

      List.first(names)
    end
  end
end
