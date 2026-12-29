defmodule Techat.ExportsTest do
  use ExUnit.Case, async: true

  # Allow existing callbacks, local and test-only calls. Count a call at any
  # arity so default arguments do not look unused. Check dynamic callers
  # before removing an export.
  @exceptions %{
    Techat.Accounts.Member => [],
    Techat.Chat => [:archive_room, :edit_agent_message, :rooms_page_size, :unarchive_room],
    Techat.Chat.Markdown => [],
    Techat.Chat.Mentions => [],
    Techat.Chat.Message => [:body_max],
    Techat.Chat.Threads => [:threads_page_size],
    Techat.Limiter => [
      :code_change,
      :handle_call,
      :handle_cast,
      :handle_info,
      :init,
      :start_link,
      :terminate
    ],
    Techat.Push.Subscription => [],
    Techat.Questions => [:topic],
    Techat.Questions.Question => [],
    Techat.RoomAlerts => [:broken_reason, :format, :parse],
    Techat.Uploads.Metadata => [:strip],
    Techat.Uploads.Thumbnails.Vips => [],
    Techat.Work => [:subscribe_mine, :sweep],
    Techat.Work.Requests => [:for_messages, :text, :thread_url]
  }

  test "core modules do not grow unused exports" do
    # Read the same BEAM import tables as module-level xref, excluding fixtures.
    calls =
      for module <- Application.spec(:techat, :modules),
          path = :code.which(module),
          {:ok, {_, chunks}} = :beam_lib.chunks(path, [:imports, :compile_info]),
          source = to_string(chunks[:compile_info][:source]),
          not String.contains?(source, "/test/support/"),
          {target, fun, _arity} <- chunks[:imports],
          into: MapSet.new(),
          do: {target, fun}

    for {module, allowed} <- @exceptions do
      unused =
        for {fun, _arity} <- module.__info__(:functions),
            not String.starts_with?(Atom.to_string(fun), "__"),
            fun not in allowed,
            not MapSet.member?(calls, {module, fun}),
            uniq: true,
            do: fun

      assert unused == [],
             "#{inspect(module)} has new unreferenced exports: #{inspect(unused)}"
    end
  end
end
