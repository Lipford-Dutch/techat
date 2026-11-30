defmodule TechatWeb.MemberComponents do
  @moduledoc """
  How a member appears on screen. `avatar/1` is the one avatar every page
  uses; M5 adds the photo and M6 the agent ring here.
  """
  use Phoenix.Component

  # Written out in full so Tailwind finds each class in the source.
  @tints ~w(bg-avatar-1 bg-avatar-2 bg-avatar-3 bg-avatar-4 bg-avatar-5 bg-avatar-6)

  @sizes %{
    "small" => "size-6 text-meta font-semibold",
    "sidebar" => "size-8 text-meta font-semibold",
    "message" => "size-9 text-author font-semibold",
    "profile" => "size-16 text-display font-semibold"
  }

  @doc """
  A member's avatar: their initials on a tint picked from their id, so it
  stays the same everywhere. Sizes: `small` (24px, a thread's latest
  replier), `sidebar` (32px), `message` (36px) and `profile` (64px). With `decorative`, screen readers skip it, for when the
  name is printed beside it.
  """
  attr :member, :map, required: true
  attr :size, :string, default: "message", values: Map.keys(@sizes)
  attr :decorative, :boolean, default: false
  attr :class, :any, default: nil

  def avatar(assigns) do
    assigns =
      assign(assigns,
        initials: initials(assigns.member.name),
        tint: tint(assigns.member.id),
        size_class: Map.fetch!(@sizes, assigns.size)
      )

    ~H"""
    <span
      class={[
        "inline-flex shrink-0 select-none items-center justify-center rounded-full text-base-content",
        @tint,
        @size_class,
        @class
      ]}
      role={if @decorative, do: nil, else: "img"}
      aria-label={if @decorative, do: nil, else: @member.name}
      aria-hidden={if @decorative, do: "true", else: nil}
      data-initials={@initials}
    >
      <span aria-hidden="true">{@initials}</span>
    </span>
    """
  end

  @doc """
  The initials for a name: the first letter of each of its first two words,
  upper-cased. Works for any script; a single word gives one letter.
  """
  def initials(name) when is_binary(name) do
    name
    |> String.split(~r/[\s\p{Pd}]+/u, trim: true)
    |> Enum.take(2)
    |> Enum.map_join(&(&1 |> String.first() |> String.upcase()))
    |> case do
      "" -> "?"
      initials -> initials
    end
  end

  def initials(_), do: "?"

  @doc "The tint class for a member id. Stable: the same id always gets the same tint."
  def tint(id) when is_integer(id), do: Enum.at(@tints, rem(id, length(@tints)))
  def tint(_), do: hd(@tints)

  @doc "The name, email and password fields for setup and invites."
  attr :form, Phoenix.HTML.Form, required: true

  def registration_fields(assigns) do
    ~H"""
    <TechatWeb.CoreComponents.input
      field={@form[:name]}
      type="text"
      label="Name"
      autocomplete="name"
      required
    />
    <TechatWeb.CoreComponents.input
      field={@form[:email]}
      type="email"
      label="Email (your sign-in name; nothing is sent to it)"
      autocomplete="username"
      spellcheck="false"
      required
    />
    <TechatWeb.CoreComponents.input
      field={@form[:password]}
      type="password"
      label={"Password (at least #{Techat.Accounts.Member.password_min()} characters)"}
      autocomplete="new-password"
      required
    />
    """
  end
end
