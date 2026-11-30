defmodule Techat.Backup.Manifest do
  @moduledoc """
  `manifest.json`, the first thing in a backup: which techat made it and
  when, how many members, rooms, messages and uploads it holds, and the size
  and SHA-256 of every other file in the archive, so a restore can tell a
  whole archive from a damaged or altered one. `missing` names the uploads
  the database has a row for whose file was already gone when the backup
  copied the files (removed a moment after the database was copied).
  """

  @format 1

  @doc "The manifest for `files`, a list of `{archive_path, disk_path}`."
  def build(files, counts, schema_version, missing \\ []) do
    %{
      "format" => @format,
      "app" => "techat",
      "version" => to_string(Application.spec(:techat, :vsn)),
      "created_at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
      "schema_version" => schema_version,
      "counts" => counts,
      "missing" => missing,
      "files" =>
        for {name, path} <- files do
          %{"path" => name, "bytes" => File.stat!(path).size, "sha256" => sha256(path)}
        end
    }
  end

  @doc """
  Checks the manifest text against the files unpacked into `dir`: the same
  set of files, each with the size and checksum the manifest records.
  Returns `{:ok, manifest}` or `{:error, reason}`.
  """
  def verify(text, dir, unpacked) do
    with {:ok, %{"format" => @format, "app" => "techat", "files" => files} = manifest}
         when is_list(files) <- decode(text),
         {:ok, listed} <- listed(files),
         :ok <- missing(manifest, listed),
         :ok <- same_files(listed, unpacked),
         :ok <- checksums(listed, dir) do
      {:ok, manifest}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, "its manifest is not one techat wrote"}
    end
  end

  @doc "The SHA-256 of a file, in lowercase hex."
  def sha256(path) do
    path
    |> File.stream!(65_536)
    |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
  end

  defp decode(text) do
    case Jason.decode(text) do
      {:ok, %{} = manifest} -> {:ok, manifest}
      _ -> {:error, "its manifest cannot be read"}
    end
  end

  defp listed(files) do
    if Enum.all?(
         files,
         &match?(
           %{"path" => p, "bytes" => b, "sha256" => s}
           when is_binary(p) and is_integer(b) and is_binary(s),
           &1
         )
       ) do
      {:ok, Map.new(files, &{&1["path"], &1})}
    else
      {:error, "its manifest is not one techat wrote"}
    end
  end

  # Uploads only, none of them also in the archive.
  defp missing(manifest, listed) do
    case Map.get(manifest, "missing", []) do
      names when is_list(names) ->
        if Enum.all?(
             names,
             &(is_binary(&1) and &1 =~ ~r/\Auploads\// and
                 Techat.Backup.Archive.allowed?(&1) and not Map.has_key?(listed, &1))
           ),
           do: :ok,
           else: {:error, "its manifest is not one techat wrote"}

      _ ->
        {:error, "its manifest is not one techat wrote"}
    end
  end

  defp same_files(listed, unpacked) do
    if MapSet.new(Map.keys(listed)) == MapSet.new(unpacked),
      do: :ok,
      else: {:error, "its files do not match its manifest"}
  end

  defp checksums(listed, dir) do
    bad =
      Enum.find(listed, fn {name, %{"bytes" => bytes, "sha256" => sum}} ->
        path = Path.join(dir, name)
        File.stat!(path).size != bytes or sha256(path) != sum
      end)

    case bad do
      nil -> :ok
      {name, _} -> {:error, "#{name} does not match its checksum"}
    end
  end
end
