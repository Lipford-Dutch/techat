defmodule Techat.Accounts.Member do
  @moduledoc """
  A member of the chat: a person or an agent. A person's `role` is `owner`,
  `member` or `guest` (`Techat.Chat.Access` has what a guest may do). People sign in with an email
  (used only as the sign-in name; nothing is ever sent to it) and a
  password. An agent has no email and no password: it belongs to the person
  who added it (`owner`) and acts with a token (`Techat.Accounts.Agents`).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @password_min 12

  # PBKDF2 hashes any length, but a cap keeps a huge password from tying up a request.
  @password_max 200

  schema "members" do
    field :name, :string
    field :email, :string
    field :kind, :string, default: "person"
    field :role, :string, default: "member"
    field :password, :string, virtual: true, redact: true
    field :hashed_password, :string, redact: true
    field :deactivated_at, :utc_datetime
    # When the person finished or dismissed the getting-started strip
    # (`Techat.Accounts.GettingStarted`); never cast from a form.
    field :getting_started_done_at, :utc_datetime
    # Set through Techat.Uploads, never cast from a form.
    belongs_to :photo, Techat.Uploads.Upload
    # The person who added an agent; nil for a person.
    belongs_to :owner, __MODULE__

    timestamps(type: :utc_datetime)
  end

  @doc "The shortest password accepted."
  def password_min, do: @password_min

  @doc "A changeset for a new person: name, email and password. The role is set by the caller."
  def registration_changeset(member, attrs, opts \\ []) do
    member
    |> cast(attrs, [:name, :email, :password])
    |> validate_name()
    |> validate_email(opts)
    |> validate_password(opts)
  end

  @doc "A changeset for a new agent: its name. The owner is set by the caller."
  def agent_changeset(member, attrs) do
    member
    |> cast(attrs, [:name])
    |> validate_name()
  end

  @doc "A changeset for a member's own display name."
  def name_changeset(member, attrs) do
    member
    |> cast(attrs, [:name])
    |> validate_name()
  end

  @doc """
  A changeset for a new password. With `hash_password: false` it only
  validates, for live form feedback.
  """
  def password_changeset(member, attrs, opts \\ []) do
    member
    |> cast(attrs, [:password])
    |> validate_password(opts)
  end

  # The shared rule for names people read (Techat.Names).
  defp validate_name(changeset), do: Techat.Names.validate(changeset, :name)

  defp validate_email(changeset, opts) do
    changeset =
      changeset
      |> update_change(:email, &trim/1)
      |> validate_required([:email], message: "Enter an email.")
      |> validate_format(:email, ~r/^[^@,;\s]+@[^@,;\s]+$/,
        message: "Use an email with an @ sign and no spaces."
      )
      |> validate_length(:email, max: 160, message: "Use 160 characters or fewer.")
      |> validate_length(:email,
        max: 320,
        count: :bytes,
        message: "This email is too long to save. Use a shorter one."
      )
      |> validate_printable(:email)

    if Keyword.get(opts, :validate_unique, true) do
      changeset
      |> unsafe_validate_unique(:email, Techat.Repo,
        message: "A member already signs in with this email. Use another one."
      )
      |> unique_constraint(:email,
        message: "A member already signs in with this email. Use another one."
      )
    else
      changeset
    end
  end

  defp validate_password(changeset, opts) do
    changeset =
      changeset
      |> validate_required([:password], message: "Enter a password.")
      |> validate_length(:password,
        min: @password_min,
        message: "Use at least #{@password_min} characters."
      )
      |> validate_length(:password,
        max: @password_max,
        message: "Use #{@password_max} characters or fewer."
      )
      # Bytes too: sign-in refuses a longer password, and hashing a huge one is slow.
      |> validate_length(:password,
        max: @password_max,
        count: :bytes,
        message: "This password is too long to save. Use fewer or simpler characters."
      )

    password = get_change(changeset, :password)

    if Keyword.get(opts, :hash_password, true) && password && changeset.valid? do
      changeset
      |> put_change(:hashed_password, Pbkdf2.hash_pwd_salt(password))
      |> delete_change(:password)
    else
      changeset
    end
  end

  defp trim(value) when is_binary(value), do: String.trim(value)
  defp trim(value), do: value

  # Control characters (a null byte, a newline) have no place in a name or an email.
  defp validate_printable(changeset, field) do
    validate_change(changeset, field, fn _, value ->
      if not String.valid?(value) or String.match?(value, ~r/[[:cntrl:]]/u),
        do: [{field, "Remove the control characters."}],
        else: []
    end)
  end

  @doc """
  Checks a password. With no member or no hash it still spends the time of a
  check, so a wrong email and a wrong password take as long.
  """
  def valid_password?(%__MODULE__{hashed_password: hash}, password)
      when is_binary(hash) and is_binary(password) and byte_size(password) > 0 and
             byte_size(password) <= @password_max do
    Pbkdf2.verify_pass(password, hash)
  end

  def valid_password?(_, _) do
    Pbkdf2.no_user_verify()
    false
  end

  @doc "True while the member may sign in and act."
  def active?(%__MODULE__{deactivated_at: nil}), do: true
  def active?(%__MODULE__{}), do: false

  @doc "True for an agent."
  def agent?(%__MODULE__{kind: "agent"}), do: true
  def agent?(_), do: false

  @doc "True when the member is the owner of the install."
  def owner?(%__MODULE__{role: "owner"}), do: true
  def owner?(_), do: false

  @doc "True when the member is a guest: they see only the rooms they were added to."
  def guest?(%__MODULE__{role: "guest"}), do: true
  def guest?(_), do: false
end
