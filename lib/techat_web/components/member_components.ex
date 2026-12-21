defmodule TechatWeb.MemberComponents do
  @moduledoc """
  How a member appears on screen. `avatar/1` is the one avatar every page
  uses, with the 2px `agent` ring for an agent; `member_name/1` is a name as
  printed, followed for an agent by a compact `agent_badge/1` ("· Sam") so
  the agent's name is never repeated (or by `role_badge/1`'s "guest" for a
  guest); standalone `agent_badge/1` prints the
  full "Claude · Sam" label; `work_label/1` is an agent post's work label.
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
  no photo or it fails to load (`assets/js/app.js` removes a photo that
  fails: the Content-Security-Policy allows no inline handler). Sizes:
  `small` (24px, a thread's latest replier), `sidebar` (32px), `message`
  (36px) and `profile` (64px). With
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
        agent?(@member) && "ring-2 ring-secondary",
        @class
      ]}
      data-agent={agent?(@member) && "true"}
      role={if @decorative, do: nil, else: "img"}
      aria-label={if @decorative, do: nil, else: label(@member)}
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
        data-avatar-photo
      />
    </span>
    """
  end

  defp photo_id(%{photo_id: id}) when is_integer(id), do: id
  defp photo_id(_), do: nil

  @doc "True for an agent."
  def agent?(%{kind: "agent"}), do: true
  def agent?(_), do: false

  @doc """
  How an agent is named everywhere: its name, a middle dot and its owner's
  name ("Claude · Sam"). Needs `owner` preloaded; without it the second
  part is "agent". A person is just their name.
  """
  def label(%{kind: "agent", name: name} = agent), do: "#{name} · #{owner_name(agent)}"
  def label(%{name: name}), do: name

  defp owner_name(%{owner: %{name: name}}), do: name
  defp owner_name(_), do: "agent"

  @doc """
  The agent badge (`.agent-badge` in `docs/design/components-reference.css`):
  the chip icon, then "Claude · Sam" (or "· Sam" when `compact` is true, right
  after the agent's printed name) in `meta` at 600 weight, `agent` on
  `agent-tint`, `radius-sm`, with "Agent:" for screen readers. Its icon and
  text, not its color, say it is an agent; no name may hold the middle dot
  (`Techat.Names`), so a person's name cannot read like a badge. A long
  label is cut with an ellipsis, the whole of it in `title`; the badge
  shrinks with its row rather than run past the edge. Renders nothing for
  a person.
  """
  attr :member, :map, required: true
  attr :compact, :boolean, default: false
  attr :class, :any, default: nil

  def agent_badge(assigns) do
    ~H"""
    <span
      :if={agent?(@member)}
      class={[
        "agent-badge inline-flex h-5 min-w-0 max-w-full items-center gap-1 whitespace-nowrap rounded-sm bg-agent-tint px-1.5 text-meta font-semibold text-secondary",
        @class
      ]}
      title={label(@member)}
    >
      <TechatWeb.CoreComponents.icon name="hero-cpu-chip-micro" class="size-3 shrink-0" />
      <span class="sr-only">Agent:{if @compact, do: " #{label(@member)}"}</span>
      <span :if={@compact} aria-hidden="true" class="min-w-0 truncate">· {owner_name(@member)}</span>
      <span :if={!@compact} class="min-w-0 truncate">{label(@member)}</span>
    </span>
    """
  end

  @doc """
  A person's role badge: "owner" or "guest" in a small ghost badge, the
  same component and style for both (`docs/DESIGN.md`, "Role badges").
  With `only` set, it prints for that role alone. Renders nothing for a
  member or an agent.
  """
  attr :member, :map, required: true
  attr :only, :string, default: nil
  attr :class, :any, default: nil

  def role_badge(assigns) do
    assigns = assign(assigns, :role, role_shown(assigns.member, assigns.only))

    ~H"""
    <span
      :if={@role}
      class={["role-badge badge badge-sm badge-ghost shrink-0", @class]}
      data-role={@role}
    >{@role}</span>
    """
  end

  defp role_shown(%{kind: "person", role: role}, only)
       when role in ["owner", "guest"] and (is_nil(only) or only == role),
       do: role

  defp role_shown(_member, _only), do: nil

  @doc """
  A member's name as printed beside their avatar, then the compact owner
  attribution badge for an agent so the agent's name is never printed twice,
  or the "guest" badge for a guest, so people know who is reading.
  `class` styles the name (`text-author font-semibold` in a message group).
  """
  attr :member, :map, required: true
  attr :class, :any, default: nil
  attr :id, :string, default: nil

  def member_name(assigns) do
    ~H"""
    <span id={@id} class="inline-flex min-w-0 max-w-full flex-wrap items-baseline gap-x-1 gap-y-0.5">
      <span
        class={["min-w-0 max-w-full truncate", @class]}
        title={@member.name}
        aria-hidden={agent?(@member) && "true"}
      >{@member.name}</span>
      <.agent_badge member={@member} compact class="self-center" />
      <.role_badge member={@member} only="guest" class="self-center" />
    </span>
    """
  end

  @doc """
  An agent post's work label (`.work-label` in the component reference):
  subtle inline monospace metadata (`font-mono` at `meta` size on `surface-200`
  with a `line` border), so two sessions of one agent can be told apart. The
  words "Work label" are there for screen readers.
  """
  attr :label, :string, required: true

  def work_label(assigns) do
    ~H"""
    <span class="work-label inline-flex h-5 max-w-full shrink-0 items-center self-center truncate rounded-sm border border-line bg-base-200 px-1.5 font-mono text-meta text-ink-muted">
      <span class="sr-only">Work label:</span>{@label}
    </span>
    """
  end

  @doc """
  When an agent was last active (last used its token), in the viewer's time
  zone: "Last active 09:41". The token's use is noted once a minute.
  """
  attr :at, :any, required: true, doc: "a DateTime, or nil when it never was"
  attr :zone, :string, required: true
  attr :clock, :atom, default: :h24

  def last_active(assigns) do
    ~H"""
    <span :if={is_nil(@at)}>Not active yet</span>
    <span :if={@at}>
      Last active
      <time
        datetime={TechatWeb.Times.iso(@at)}
        title={TechatWeb.Times.full(@at, @zone, @clock)}
      >
        {TechatWeb.Times.short(@at, @zone, @clock)}
      </time>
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

  @doc """
  Why a signed-out form (sign in, setup, an invite, a reset link) was
  refused, as one sentence directly above its submit button, read out at
  once (`role="alert"`). Renders nothing without a message.
  """
  attr :id, :string, required: true
  attr :message, :string, default: nil

  def form_refusal(assigns) do
    ~H"""
    <p :if={@message} id={@id} class="mb-3 text-body font-medium text-error" role="alert">
      {@message}
    </p>
    """
  end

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
