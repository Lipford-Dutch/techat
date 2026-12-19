defmodule Techat.LinkContractTest do
  use ExUnit.Case
  alias Techat.Link.Contract

  for {dir, valid} <- [{"valid", true}, {"invalid", false}],
      file <- Path.wildcard("test/fixtures/link_v1/fixtures/#{dir}/*/*.json"),
      schema = Path.basename(Path.dirname(file)),
      not String.starts_with?(schema, "rapport") do
    test file do
      data = Jason.decode!(File.read!(unquote(file)))
      assert Contract.valid?(unquote(schema), data) == unquote(valid)
    end
  end

  test "Standard Webhooks signing vectors" do
    alias Techat.Webhooks.Signature

    data =
      File.read!("test/fixtures/link_v1/fixtures/signing/standard-webhooks-vectors.json")
      |> Jason.decode!()

    for v <- data["vectors"] do
      h = v["headers"]

      assert "v1," <>
               Signature.sign(v["secret"], h["webhook-id"], h["webhook-timestamp"], v["body"]) ==
               v["expected_signature"]

      result =
        Signature.verify(
          v["secret"],
          h["webhook-id"],
          h["webhook-timestamp"],
          h["webhook-signature"],
          v["body"],
          v["now"]
        )

      result = if result == {:error, :missing_headers}, do: {:error, :stale}, else: result

      assert result ==
               Map.fetch!(
                 %{
                   nil => :ok,
                   "timestamp_out_of_window" => {:error, :stale},
                   "signature_invalid" => {:error, :bad_signature}
                 },
                 v["expect"]["reason"]
               )
    end
  end
end
