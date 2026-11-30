defmodule Techat.Push.StandardsTest.B64 do
  @moduledoc false
  # The RFCs print base64url wrapped over lines; this reads it.
  def b64(text), do: text |> String.replace(~r/\s+/, "") |> Base.url_decode64!(padding: false)
end

defmodule Techat.Push.StandardsTest do
  @moduledoc """
  The push crypto against the published standards, not only against our own
  decryptor: RFC 8291's worked example (section 5 and appendix A) and the
  shape and signature of RFC 8292's VAPID header, including the example
  header the RFC prints.
  """
  use ExUnit.Case, async: true

  alias Techat.Push.{Encryption, Keys, Vapid}

  import Techat.Push.StandardsTest.B64

  # RFC 8291, section 5 and appendix A.
  @plaintext "When I grow up, I want to be a watermelon"
  @auth b64("BTBZMqHH6r4Tts7J_aSIgg")
  @ua_private b64("q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94")
  @ua_public b64(
               "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcx aOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4"
             )
  @as_private b64("yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw")
  @as_public b64(
               "BP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIg Dll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8"
             )
  @salt b64("DGv6ra1nlYgDCS1FRnbzlw")
  @header b64("""
          DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z 9KsN6nGRTbVYI_c7VJSPQTBtkgcy27ml
          mlMoZIIgDll6e3vCYLocInmYWAmS6Tlz AC8wEqKK6PBru3jl7A8
          """)
  @ciphertext b64(
                "8pfeW0KbunFT06SuDKoJH9Ql87S1QUrd irN6GcG7sFz1y1sqLgVi1VhjVkHsUoEs bI_0LpXMuGvnzQ"
              )
  @body b64("""
        DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27ml
        mlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPT
        pK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN
        """)

  describe "RFC 8291's example" do
    test "the example's inputs are consistent: each private key gives its public key" do
      assert {@as_public, _} = :crypto.generate_key(:ecdh, :prime256v1, @as_private)
      assert {@ua_public, _} = :crypto.generate_key(:ecdh, :prime256v1, @ua_private)
      assert @body == @header <> @ciphertext
      # The example's request says Content-Length: 145, but the body it
      # prints is 144 bytes: an 86-byte header, 41 bytes of text and the
      # delimiter, and the 16-byte tag.
      assert byte_size(@body) == 86 + byte_size(@plaintext) + 1 + 16
    end

    test "the same inputs encrypt to exactly the RFC's message" do
      {:ok, body} =
        Encryption.encrypt(@plaintext, @ua_public, @auth,
          key_pair: {@as_public, @as_private},
          salt: @salt
        )

      assert binary_part(body, 0, 86) == @header
      assert body == @body
    end

    test "the RFC's message decrypts to its plaintext" do
      assert Encryption.decrypt(@body, @ua_private, @ua_public, @auth) == {:ok, @plaintext}
    end

    test "a changed byte or the wrong auth secret does not decrypt" do
      <<head::binary-100, byte, rest::binary>> = @body
      tampered = head <> <<Bitwise.bxor(byte, 1)>> <> rest
      assert Encryption.decrypt(tampered, @ua_private, @ua_public, @auth) == :error

      assert Encryption.decrypt(@body, @ua_private, @ua_public, :crypto.strong_rand_bytes(16)) ==
               :error
    end
  end

  # RFC 8292, figure 1: a header made by someone else's implementation.
  @rfc_token """
  eyJ0eXAiOiJKV1QiLCJhbGciOiJFUzI1NiJ9.eyJhdWQiOiJodHRwczovL3
  B1c2guZXhhbXBsZS5uZXQiLCJleHAiOjE0NTM1MjM3NjgsInN1YiI6Im1ha
  Wx0bzpwdXNoQGV4YW1wbGUuY29tIn0.i3CYb7t4xfxCDquptFOepC9GAu_H
  LGkMlMuCGSK2rpiUfnK9ojFwDXb1JrErtmysazNjjvW2L9OkSSHzvoD1oA
  """
  @rfc_key """
  BA1Hxzyi1RUM1b5wjxsn7nGxAszw2u61m164i3MrAIxHF6YK5h4SDYic-dR
  uU_RCPCfA5aq9ojSwk5Y2EmClBPs
  """

  # Verifies a JWT as a push service would: ES256 over "header.claims",
  # the signature as 32 bytes of r then 32 of s.
  defp verify(token, public_key) do
    [header, claims, signature] = String.split(token, ".")
    raw = Base.url_decode64!(signature, padding: false)
    assert byte_size(raw) == 64
    <<r::unsigned-big-256, s::unsigned-big-256>> = raw
    der = :public_key.der_encode(:"ECDSA-Sig-Value", {:"ECDSA-Sig-Value", r, s})
    :crypto.verify(:ecdsa, :sha256, header <> "." <> claims, der, [public_key, :prime256v1])
  end

  defp decode(part), do: part |> Base.url_decode64!(padding: false) |> Jason.decode!()

  describe "RFC 8292's VAPID header" do
    test "our verifier accepts the RFC's own example, read as raw r||s" do
      token = String.replace(@rfc_token, ~r/\s+/, "")
      key = b64(@rfc_key)
      assert verify(token, key)
      [_, claims, _] = String.split(token, ".")

      assert decode(claims) == %{
               "aud" => "https://push.example.net",
               "exp" => 1_453_523_768,
               "sub" => "mailto:push@example.com"
             }
    end

    test "ours has the RFC's shape and verifies with the key it names" do
      {public, private} = :crypto.generate_key(:ecdh, :prime256v1)
      keys = %Keys{public_key: public, private_key: private}
      now = 1_800_000_000

      header =
        Vapid.header(keys, "https://push.example.net/p/abc?x=1", "https://chat.example.com", now)

      assert ["vapid t=" <> token, "k=" <> k] = String.split(header, ", ")
      refute k =~ "=" or token =~ "="
      assert Base.url_decode64!(k, padding: false) == public
      assert <<4, _::binary-64>> = public

      [head, claims, _signature] = String.split(token, ".")
      assert decode(head) == %{"typ" => "JWT", "alg" => "ES256"}
      claims = decode(claims)
      assert claims["aud"] == "https://push.example.net"
      assert claims["sub"] == "https://chat.example.com"
      assert claims["exp"] > now and claims["exp"] <= now + 24 * 60 * 60
      assert verify(token, public)

      # Another key does not verify it.
      {other, _} = :crypto.generate_key(:ecdh, :prime256v1)
      refute verify(token, other)
    end

    test "the audience is the endpoint's origin, with a port only when not the default" do
      assert Vapid.audience("https://fcm.googleapis.com/fcm/send/abc") ==
               "https://fcm.googleapis.com"

      assert Vapid.audience("https://push.example.net:8443/p/1") ==
               "https://push.example.net:8443"
    end
  end
end
