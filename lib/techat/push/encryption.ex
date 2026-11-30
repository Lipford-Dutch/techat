defmodule Techat.Push.Encryption do
  @moduledoc """
  Encrypts a push's payload for one browser, as RFC 8291 says, in the
  `aes128gcm` content coding of RFC 8188: a fresh key pair and salt per
  push, a key agreed with the browser's public key (`p256dh`) and mixed
  with its `auth` secret, then AES-128-GCM in a single record. Only that
  browser can read it; the push service sees bytes.
  """

  @record_size 4096
  # One record holds the text, the delimiter byte and the 16-byte tag.
  @max_plaintext @record_size - 1 - 16

  @doc "The longest plaintext one record holds, in bytes."
  def max_plaintext, do: @max_plaintext

  @doc """
  The body to send: `{:ok, body}`, the header (salt, record size, our
  public key) and the ciphertext. `{:error, :too_large}` for a plaintext
  over #{@max_plaintext} bytes (one record; techat never splits a push),
  `{:error, :invalid_key}` when `p256dh` is not a point on P-256 or `auth`
  is not 16 bytes.
  """
  def encrypt(plaintext, p256dh, auth, opts \\ [])

  def encrypt(plaintext, _p256dh, _auth, _opts)
      when is_binary(plaintext) and byte_size(plaintext) > @max_plaintext,
      do: {:error, :too_large}

  def encrypt(plaintext, <<4, _::binary-64>> = p256dh, <<_::binary-16>> = auth, opts)
      when is_binary(plaintext) do
    {:ok, seal(plaintext, p256dh, auth, opts)}
  rescue
    # The browser's key is not a point on the curve.
    ErlangError -> {:error, :invalid_key}
  end

  def encrypt(_plaintext, _p256dh, _auth, _opts), do: {:error, :invalid_key}

  defp seal(plaintext, p256dh, auth, opts) do
    {server_public, server_private} =
      Keyword.get_lazy(opts, :key_pair, fn -> :crypto.generate_key(:ecdh, :prime256v1) end)

    salt = Keyword.get_lazy(opts, :salt, fn -> :crypto.strong_rand_bytes(16) end)
    shared = :crypto.compute_key(:ecdh, p256dh, server_private, :prime256v1)
    {key, nonce} = derive(shared, auth, p256dh, server_public, salt)

    # One record, the last, so the padding delimiter is 2 and nothing follows.
    {ciphertext, tag} =
      :crypto.crypto_one_time_aead(:aes_128_gcm, key, nonce, plaintext <> <<2>>, <<>>, true)

    header = salt <> <<@record_size::unsigned-big-32, byte_size(server_public)>> <> server_public
    header <> ciphertext <> tag
  end

  @doc """
  Reads a body made by `encrypt/4` as the browser would, with its private
  key. For tests, which play the browser.
  """
  def decrypt(body, browser_private, browser_public, auth) do
    <<salt::binary-16, _rs::unsigned-big-32, id_len, rest::binary>> = body
    <<server_public::binary-size(^id_len), sealed::binary>> = rest
    shared = :crypto.compute_key(:ecdh, server_public, browser_private, :prime256v1)
    {key, nonce} = derive(shared, auth, browser_public, server_public, salt)
    ciphertext_size = byte_size(sealed) - 16
    <<ciphertext::binary-size(^ciphertext_size), tag::binary-16>> = sealed

    case :crypto.crypto_one_time_aead(:aes_128_gcm, key, nonce, ciphertext, <<>>, tag, false) do
      :error -> :error
      padded -> unpad(padded)
    end
  end

  # The last record ends with a 2, then any number of zeros.
  defp unpad(<<>>), do: :error

  defp unpad(padded) do
    size = byte_size(padded) - 1

    case padded do
      <<rest::binary-size(^size), 0>> -> unpad(rest)
      <<plaintext::binary-size(^size), 2>> -> {:ok, plaintext}
      _ -> :error
    end
  end

  # RFC 8291 section 3.4, then RFC 8188 section 2.2.
  defp derive(shared, auth, browser_public, server_public, salt) do
    key_info = "WebPush: info" <> <<0>> <> browser_public <> server_public
    ikm = hkdf(auth, shared, key_info, 32)
    key = hkdf(salt, ikm, "Content-Encoding: aes128gcm" <> <<0>>, 16)
    nonce = hkdf(salt, ikm, "Content-Encoding: nonce" <> <<0>>, 12)
    {key, nonce}
  end

  # HKDF with SHA-256 for at most 32 bytes: one round of expand.
  defp hkdf(salt, ikm, info, length) do
    prk = :crypto.mac(:hmac, :sha256, salt, ikm)
    :crypto.mac(:hmac, :sha256, prk, info <> <<1>>) |> binary_part(0, length)
  end
end
