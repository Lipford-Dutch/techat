defmodule Techat.Backup.Parts do
  @moduledoc """
  The backups in one file. `backup - >>file` puts one after the other. This
  finds where each begins.

  Each is a complete gzip stream whose tar begins with `manifest.json`. The
  first begins where the file does, and the next one where the one before it
  ends. Only what a shell sent to the same file may stand between them: lines
  of text (see `after_text/2`). At anything else the search is over, and so it
  is at a backup that is cut short or damaged.
  """

  @chunk 65_536
  # What every gzip stream begins with: two bytes that name it, and deflate.
  @gzip <<0x1F, 0x8B, 8>>

  # Between two backups: this many bytes of text at most, in lines no longer
  # than that.
  @text 65_536
  @line 1_000

  @most 10_000

  @doc """
  The backups in the file at `path`, in their order: where each begins (`at`),
  its `size`, and when it was made (`made_at`, as its manifest says, or nil).
  With them, why there are no more:

    * `:end` - the file ends there, or nothing in the rest looks like a backup
    * `:damaged` - what follows is damaged, or neither a backup nor text
    * `:more` - there are more than #{@most}

  Of a file with one backup, the usual case, only the beginning is read out,
  and its size is nil.
  """
  def list(path) do
    {:ok, file} = File.open(path, [:read, :raw, :binary])

    try do
      case manifest(file, 0) do
        {:ok, made_at} ->
          if another?(file, 1, 0),
            do: walk(file, 0, []),
            else: {[%{at: 0, size: nil, made_at: made_at}], :end}

        :error ->
          {[], :damaged}
      end
    after
      File.close(file)
    end
  end

  @doc "Copies one of them to `target`."
  def copy(path, %{at: at, size: size}, target) do
    with {:ok, from} <- File.open(path, [:read, :raw, :binary]),
         {:ok, ^at} <- :file.position(from, at),
         {:ok, to} <- File.open(target, [:write, :raw, :binary]),
         {:ok, _} <- File.copy(from, to, size),
         :ok <- File.close(to) do
      File.close(from)
    end
  end

  defp walk(_file, _at, found) when length(found) == @most, do: {Enum.reverse(found), :more}

  defp walk(file, at, found) do
    with {:ok, made_at} <- manifest(file, at),
         size when size != nil <- size(file, at) do
      found = [%{at: at, size: size, made_at: made_at} | found]

      case after_text(file, at + size) do
        :end -> {Enum.reverse(found), :end}
        :damaged -> {Enum.reverse(found), :damaged}
        next -> walk(file, next, found)
      end
    else
      _ -> {Enum.reverse(found), :damaged}
    end
  end

  # Where the next gzip stream begins, after nothing or after text: whole lines
  # of UTF-8 without control characters, but for tabs and a return at the end.
  defp after_text(file, at) do
    case :file.pread(file, at, @text + 3) do
      {:ok, bytes} -> text(bytes, 0, at)
      _ -> :end
    end
  end

  defp text(<<@gzip, _::binary>>, _read, at), do: at
  defp text("", _read, _at), do: :end

  defp text(bytes, read, at) do
    with {n, 1} when read + n < @text <-
           :binary.match(bytes, "\n", scope: {0, min(byte_size(bytes), @line + 1)}),
         <<line::binary-size(^n), ?\n, rest::binary>> = bytes,
         true <- String.valid?(line) and line =~ ~r/\A(?:[^\p{Cc}]|\t)*\r?\z/u do
      text(rest, read + n + 1, at + n + 1)
    else
      _ -> :damaged
    end
  end

  # Whether the rest of the file has something that looks like a backup. After
  # many that begin like one and are none, it is taken to have.
  defp another?(_file, _at, tried) when tried > 1_000, do: true

  defp another?(file, at, tried) do
    case :file.pread(file, at, @chunk) do
      {:ok, <<_, _, _, _::binary>> = bytes} ->
        starts = for {p, _} <- :binary.matches(bytes, @gzip), do: at + p

        # Two bytes less, for one that begins at the end of these.
        Enum.any?(starts, &match?({:ok, _}, manifest(file, &1))) or
          another?(file, at + byte_size(bytes) - 2, tried + length(starts))

      _ ->
        false
    end
  end

  # When the backup that begins there was made. The time is among the first
  # lines of the manifest, before its list of files.
  defp manifest(file, at) do
    with {:ok, bytes} <- :file.pread(file, at, 8_192),
         "manifest.json\0" <> _ = tar <- first(bytes) do
      case Regex.run(~r/"created_at": ?"([^"]+)"/, tar) do
        [_, made_at] -> {:ok, made_at}
        nil -> {:ok, nil}
      end
    else
      _ -> :error
    end
  end

  defp first(bytes) do
    inflating(fn z ->
      case :zlib.safeInflate(z, bytes) do
        {_, out} -> IO.iodata_to_binary(out)
        _ -> ""
      end
    end) || ""
  end

  # The bytes from there to the end of the stream, or nil. `:zlib` checks the
  # stream and does not say where it ended. Its last eight bytes are the
  # checksum and the length of what it held, so it ends where those of all that
  # came out stand, and `inflateEnd/1` raises when the stream has not ended by
  # then. Where they stand more than once, as with the same small backup twice,
  # the first place at which the stream has ended is it.
  defp size(file, at) do
    inflating(fn z -> size(file, z, at, at, "", 0, 0) end)
  end

  defp size(file, z, from, at, before, sum, length) do
    case :file.pread(file, at, @chunk) do
      {:ok, bytes} ->
        {sum, length} = inflate(:zlib.safeInflate(z, bytes), z, sum, length)
        window = before <> bytes
        last = <<sum::little-32, rem(length, 0x1_0000_0000)::little-32>>

        case :binary.matches(window, last) do
          [] ->
            kept = min(byte_size(window), 7)
            tail = binary_part(window, byte_size(window) - kept, kept)
            size(file, z, from, at + byte_size(bytes), tail, sum, length)

          found ->
            :ok = :zlib.inflateEnd(z)
            sizes = for {p, 8} <- found, do: at - byte_size(before) + p + 8 - from
            if match?([_], sizes), do: hd(sizes), else: Enum.find(sizes, &ends?(file, from, &1))
        end

      _ ->
        nil
    end
  end

  defp ends?(file, at, size) do
    inflating(fn z ->
      for from <- at..(at + size - 1)//@chunk do
        {:ok, bytes} = :file.pread(file, from, min(@chunk, at + size - from))
        inflate(:zlib.safeInflate(z, bytes), z, 0, 0)
      end

      :zlib.inflateEnd(z)
    end) == :ok
  end

  defp inflate({state, out}, z, sum, length) do
    sum = :erlang.crc32(sum, out)
    length = length + IO.iodata_length(out)

    if state == :continue,
      do: inflate(:zlib.safeInflate(z, []), z, sum, length),
      else: {sum, length}
  end

  # Runs `fun` with a new inflater for one gzip stream, whatever follows it, or
  # returns nil when it is none or damaged.
  defp inflating(fun) do
    z = :zlib.open()

    try do
      :ok = :zlib.inflateInit(z, 31, :cut)
      fun.(z)
    rescue
      _ in ErlangError -> nil
    after
      :zlib.close(z)
    end
  end
end
