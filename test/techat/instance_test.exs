defmodule Techat.InstanceTest do
  use Techat.DataCase

  alias Techat.{Instance, Release}

  test "the instance id is durable, random and names no one" do
    id = Instance.instance_id()
    assert id =~ ~r/\Ainst_[1-9A-HJ-NP-Za-km-z]{24}\z/
    assert Instance.instance_id() == id

    assert Repo.one(
             from(s in "instance_settings", where: s.key == "instance_id", select: s.value)
           ) == id
  end

  test "is made again if it is missing" do
    Repo.delete_all(from(s in "instance_settings", where: s.key == "instance_id"))
    id = Instance.instance_id()
    assert "inst_" <> _ = id
    assert Instance.instance_id() == id
  end

  test "outbound deliveries pause and resume, saying why" do
    refute Instance.outbound_paused?()
    assert %{paused: false, reason: nil} = Instance.outbound_status()

    Instance.pause_outbound("restore")
    assert Instance.outbound_paused?()
    assert %{paused: true, reason: "restore", since: %DateTime{}} = Instance.outbound_status()

    Instance.resume_outbound()
    refute Instance.outbound_paused?()
  end

  test "techatctl outbound status, pause and resume" do
    id = Instance.instance_id()
    assert {0, :stdio, text} = Release.outcome(["outbound", "status"])
    assert text == "Instance #{id}\nOutbound webhooks and push notifications are on."

    assert {0, :stdio, text} = Release.outcome(["outbound", "pause"])
    assert text =~ "Outbound webhooks and push notifications are paused."
    assert Instance.outbound_paused?()

    Instance.pause_outbound("restore")
    assert {0, :stdio, text} = Release.outcome(["outbound", "status"])
    assert text =~ "paused since a restore"

    assert {0, :stdio, text} = Release.outcome(["outbound", "resume"])
    assert text =~ "Outbound webhooks and push notifications are on."
    refute Instance.outbound_paused?()

    assert {2, :stderr, _} = Release.outcome(["outbound", "bogus"])
  end
end
