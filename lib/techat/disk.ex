defmodule Techat.Disk do
  @moduledoc """
  Whether a disk is full, for a sentence that says why something failed.
  """

  @doc """
  True when the disk that holds the folder `dir` takes no more data.

  It writes a small file there and removes it. SQLite often says only that it
  could not open or read a file, and the free space `df` gives does not tell
  either: a disk may be out of files, not of bytes.
  """
  def full?(dir) do
    probe = Path.join(dir, ".space-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower))
    written = File.write(probe, :binary.copy("x", 4096), [:exclusive, :sync])
    # With what a techat killed at this point left: no more than 4 KB each.
    # Not before, or the space that gives back would hide a full disk.
    for path <- Path.wildcard(Path.join(dir, ".space-*"), match_dot: true), do: File.rm(path)
    written in [{:error, :enospc}, {:error, :edquot}]
  end
end
