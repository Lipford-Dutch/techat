defmodule TechatWeb.MemberComponents do
  @moduledoc """
  How a member appears on screen. `avatar/1` is the one avatar every page
  uses; M6 adds the agent ring here.
  """
  use Phoenix.Component
  use TechatWeb, :verified_routes

  # Written out in full so Tailwind finds each class in the source.
  @tints ~w(bg-avatar-1 bg-avatar-2 bg-avatar-3 bg-avatar-4 bg-avatar-5 bg-avatar-6)

  @sizes %{
    "small" => "size-6 text-meta font-semibold",
    "sidebar" => "size-8 text-meta font-semibold",
    "message" => "size-9 text-author font-semibold",
    "profile" => "size-16 text-display font-semibold"
  }

  @doc """
  A member's avatar: their photo, cropped to a circle by the browser, or
  their initials on a tint picked from their id, so it stays the same
  everywhere. The initials sit under the photo, so they show when there is
  no photo or it fails to load. Sizes: `small` (24px, a thread's latest
  replier), `sidebar` (32px), `message` (36px) and `profile` (64px). With
  `decorative`, screen readers skip it, for when the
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
        "relative inline-flex shrink-0 select-none items-center justify-center overflow-hidden rounded-full text-base-content",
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
      <img
        :if={photo_id(@member)}
        src={~p"/photos/#{photo_id(@member)}"}
        alt=""
        loading="lazy"
        class="absolute inset-0 size-full rounded-full object-cover"
        onerror="this.remove()"
      />
    </span>
    """
  end

  defp photo_id(%{photo_id: id}) when is_integer(id), do: id
  defp photo_id(_), do: nil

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
