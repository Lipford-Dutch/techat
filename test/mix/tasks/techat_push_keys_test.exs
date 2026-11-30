defmodule Mix.Tasks.Techat.Push.KeysTest do
  use Techat.DataCase

  import ExUnit.CaptureIO

  alias Mix.Tasks.Techat.Push.Keys, as: Task
  alias Techat.Push.{Keys, Subscription}

  test "prints the public key and only that" do
    output = capture_io(fn -> Task.run([]) end)
    assert output == Techat.Push.public_key() <> "\n"
    refute output =~ Base.url_encode64(Keys.load!().private_key, padding: false)
  end

  test "--rotate makes new keys, removes every device and says how many" do
    sam = member_fixture(%{name: "Sam"})
    old = Keys.load!()

    for n <- 1..2 do
      Repo.insert!(%Subscription{
        member_id: sam.id,
        endpoint: "https://push.example.com/#{n}",
        p256dh: old.public_key,
        auth: :crypto.strong_rand_bytes(16),
        name: "Phone"
      })
    end

    output = capture_io(fn -> Task.run(["--rotate"]) end)
    new = Keys.load!()

    assert new.public_key != old.public_key
    assert output =~ "Removed 2 devices subscribed with the old key"
    assert output =~ Techat.Push.public_key()
    refute output =~ Base.url_encode64(new.private_key, padding: false)
    assert Repo.aggregate(Subscription, :count) == 0
    %File.Stat{mode: mode} = File.stat!(Keys.path())
    assert Bitwise.band(mode, 0o777) == 0o600
  end

  test "refuses anything else" do
    assert_raise Mix.Error, ~r/Usage/, fn -> Task.run(["--rotat"]) end
    assert_raise Mix.Error, ~r/Usage/, fn -> Task.run(["extra"]) end
  end
end
