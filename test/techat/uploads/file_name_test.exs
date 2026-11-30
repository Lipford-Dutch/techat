defmodule Techat.Uploads.FileNameTest do
  use ExUnit.Case, async: true

  alias Techat.Uploads.FileName

  test "keeps an ordinary name" do
    assert FileName.clean("Screenshot 2026-11-30 at 09.41.png") ==
             "Screenshot 2026-11-30 at 09.41.png"

    assert FileName.clean("日本語のファイル.pdf") == "日本語のファイル.pdf"
    assert FileName.clean("Ünïcödé — notes.txt") == "Ünïcödé — notes.txt"
  end

  test "path separators become underscores, so a name never reads as a path" do
    assert FileName.clean("../../etc/passwd") == ".._.._etc_passwd"
    assert FileName.clean("..\\windows\\system.ini") == ".._windows_system.ini"
    assert FileName.clean("..") == "file"
    assert FileName.clean(".") == "file"
  end

  test "control characters, a null byte and bidi controls are taken out" do
    assert FileName.clean("a\0b.txt") == "ab.txt"
    assert FileName.clean("line\nbreak\r\t.txt") == "linebreak.txt"
    assert FileName.clean("invoice" <> <<0x202E::utf8>> <> "txt.exe") == "invoicetxt.exe"
    assert FileName.clean("​​") == "file"
    assert FileName.clean("") == "file"
    assert FileName.clean(nil) == "file"
    assert FileName.clean(<<0xFF, 0xFE, "x.txt">>) == "__x.txt"
  end

  test "quotes stay in the name; it is only ever shown escaped" do
    assert FileName.clean(~s{say "hi" it's.txt}) == ~s{say "hi" it's.txt}
  end

  test "a long name is shortened, keeping its extension" do
    name = FileName.clean(String.duplicate("a", 300) <> ".pdf")
    assert String.length(name) == FileName.max_chars()
    assert String.ends_with?(name, "aaa.pdf")

    # A pile of combining marks is capped in bytes too.
    heavy = FileName.clean("e" <> String.duplicate("́", 1000) <> ".txt")
    assert byte_size(heavy) <= 360
  end
end
