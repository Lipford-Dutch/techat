defmodule Techat.Push do
  @moduledoc """
  Push notifications to a person's phone or computer, with the open Web
  Push protocol and the install's own keys (`Techat.Push.Keys`). A person
  turns them on per device on the Notifications page. Mentions, direct
  messages, questions and work have separate switches. A room set to
  Every message also sends other messages in its list.
  The chat calls one function per event, after the event
  is saved and broadcast; what follows happens in other processes, so a
  slow or dead push service never delays or fails the action: deciding in
  `Techat.Push.Dispatch`, sending, fairly per person, in
  `Techat.Push.Outbox`.

  Push is outbound: while `Techat.Instance` has outbound deliveries paused
  (a restore pauses them), nothing is sent.
  """

  alias Techat.Chat.{Message, Room}
  alias Techat.Push.{Dispatch, Keys, Notifications, Subscriptions}
  alias Techat.Work.Request

  ## Events

  @doc "A message was saved: notify those it mentions, asks or was sent to directly."
  def message_created(%Room{} = room, %Message{} = message) do
    if Notifications.anyone?(room, message),
      do: Dispatch.start(message.author_id, fn -> Notifications.for_message(room, message) end),
      else: Dispatch.nothing()
  end

  @doc "A work request ended: notify whoever asked, and the agent's owner when it failed."
  def work_ended(%Request{status: status} = request) when status in ["finished", "failed"] do
    Dispatch.start(nil, fn -> Notifications.for_work(request) end)
  end

  def work_ended(_request), do: :ok

  ## Devices and settings

  defdelegate list_devices(scope), to: Subscriptions, as: :list
  defdelegate get_device(scope, id), to: Subscriptions, as: :get
  defdelegate device_for_endpoint(scope, endpoint), to: Subscriptions, as: :get_by_endpoint
  defdelegate subscribe(scope, attrs, session_token \\ nil), to: Subscriptions
  defdelegate forget_endpoint(member_id, endpoint), to: Subscriptions
  defdelegate renew_device(scope, session_token, attrs), to: Subscriptions, as: :renew
  defdelegate adopt_device(scope, session_token, attrs), to: Subscriptions, as: :adopt
  defdelegate devices_without_session(scope), to: Subscriptions, as: :without_session
  defdelegate change_device_name(subscription, attrs \\ %{}), to: Subscriptions, as: :change_name
  defdelegate rename_device(scope, id, attrs), to: Subscriptions, as: :rename
  defdelegate remove_device(scope, id), to: Subscriptions, as: :remove
  defdelegate max_devices(), to: Subscriptions, as: :max_per_person
  defdelegate settings(scope), to: Subscriptions
  defdelegate change_settings(settings, attrs \\ %{}), to: Subscriptions
  defdelegate update_settings(scope, attrs), to: Subscriptions

  @doc """
  Sends a test notification to one of the acting person's devices: `:ok`
  once it is on its way, `{:error, :not_found}` for anyone else's device,
  `{:error, :too_fast}` past the per-member limit, or `{:error, :paused}`
  while outbound deliveries are paused (`Techat.Instance`).
  """
  def send_test(scope, id) do
    with {:ok, device} <- Subscriptions.get(scope, id),
         :ok <- Techat.Chat.ActionLimiter.hit(:push, scope.member.id) do
      Dispatch.start_test(device)
    end
  end

  ## Keys

  @doc "The public key a browser subscribes with, as URL-safe Base64."
  def public_key, do: Keys.load!() |> Keys.public_key_text()

  @doc """
  Replaces the install's key pair. Every device was subscribed with the old
  public key, so every device is removed too; returns how many.
  """
  def rotate_keys! do
    Keys.replace!()
    Subscriptions.remove_all()
  end
end
