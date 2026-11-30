defmodule Techat.Accounts.Member do
  @moduledoc """
  A member of the chat: a person now, an agent from M6. People sign in with
  an email (used only as the sign-in name; nothing is ever sent to it) and a
  password.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @password_min 12

  # Bidi embeddings, overrides and isolates, and the directional marks: they
  # can make a name display reversed or reorder the text around it.
  @direction_marks ~r/[\x{202A}-\x{202E}\x{2066}-\x{2069}\x{200E}\x{200F}\x{061C}]/u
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

  defp validate_name(changeset) do
    changeset
    |> update_change(:name, &trim_name/1)
    |> validate_required([:name], message: "Enter a name.")
    |> validate_length(:name, max: 80, message: "Use 80 characters or fewer.")
    |> validate_printable(:name)
    |> validate_change(:name, fn :name, name ->
      cond do
        not String.valid?(name) -> []
        name =~ @direction_marks -> [name: "Remove the invisible direction marks."]
        not (name =~ ~r/[\p{L}\p{N}\p{S}]/u) -> [name: "Use at least one letter, digit or emoji."]
        true -> []
      end
    end)
  end

  defp validate_email(changeset, opts) do
    changeset =
      changeset
      |> update_change(:email, &trim/1)
      |> validate_required([:email], message: "Enter an email.")
      |> validate_format(:email, ~r/^[^@,;\s]+@[^@,;\s]+$/,
        message: "Use an email with an @ sign and no spaces."
      )
      |> validate_length(:email, max: 160, message: "Use 160 characters or fewer.")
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

    password = get_change(changeset, :password)

    if Keyword.get(opts, :hash_password, true) && password && changeset.valid? do
      changeset
      |> put_change(:hashed_password, Pbkdf2.hash_pwd_salt(password))
      |> delete_change(:password)
    else
      changeset
    end
  end

  # Zero-width characters at either end make a name look empty or padded.
  # Inside a name the joiners stay: emoji and some scripts need them.
  defp trim_name(value) when is_binary(value) do
    if String.valid?(value), do: strip_zero_width(value), else: value
  end

  defp trim_name(value), do: value

  defp strip_zero_width(value) do
    value
    |> String.trim()
    |> String.replace(
      ~r/^[\s\x{200B}\x{200C}\x{200D}\x{FEFF}]+|[\s\x{200B}\x{200C}\x{200D}\x{FEFF}]+$/u,
      ""
    )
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
      when is_binary(hash) and is_binary(password) and byte_size(password) > 0 do
    Pbkdf2.verify_pass(password, hash)
  end

  def valid_password?(_, _) do
    Pbkdf2.no_user_verify()
    false
  end

  @doc "True while the member may sign in and act."
  def active?(%__MODULE__{deactivated_at: nil}), do: true
  def active?(%__MODULE__{}), do: false

  @doc "True when the member is the owner of the install."
  def owner?(%__MODULE__{role: "owner"}), do: true
  def owner?(_), do: false
end
