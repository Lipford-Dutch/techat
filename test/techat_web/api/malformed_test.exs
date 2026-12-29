defmodule TechatWeb.Api.MalformedTest do
  @moduledoc """
  Every `/api` route answers malformed input with a JSON 4xx in the one
  error shape: no body, invalid JSON, a wrong type for each field, a null
  byte, an id that is not a number, a body over 64 KB. Never a 500, never
  HTML.
  """
  use TechatWeb.ApiCase

  setup %{sam: sam, general: g} do
    parent = message_fixture(sam, g, "Parent")
    %{parent: parent}
  end

  defp send_raw(token, method, path, body, type \\ "application/json") do
    token
    |> api_conn([{"content-type", type}])
    |> dispatch(TechatWeb.Endpoint, method, path, body)
  end

  defp assert_4xx(conn) do
    assert conn.status in 400..429, "got #{conn.status}: #{conn.resp_body}"
    assert [type | _] = get_resp_header(conn, "content-type")
    assert type =~ "application/json"
    assert %{"error" => %{"code" => _, "message" => _}} = Jason.decode!(conn.resp_body)
    refute conn.resp_body =~ "<html"
    conn.status
  end

  @posts ["/api/rooms/general/messages", "/api/rooms/general/questions"]

  test "posts with no body, invalid JSON or JSON that is not an object are 400", %{token: token} do
    for path <- @posts,
        body <- ["", "{", "{\"body\": }", "[1, 2]", "\"text\"", "null", "\xff\xfe"] do
      assert assert_4xx(send_raw(token, :post, path, body)) == 400, "#{path} #{inspect(body)}"
    end

    # Another content type is not read at all: the body field is missing.
    for path <- @posts do
      assert assert_4xx(
               send_raw(token, :post, path, "body=hi", "application/x-www-form-urlencoded")
             ) ==
               400
    end
  end

  test "a wrong type for each field is 400", %{token: token, parent: parent} do
    wrong = [%{"a" => 1}, [1], 12, true, 1.5]

    for value <- wrong do
      for path <- @posts do
        assert assert_4xx(post_json(token, path, %{"body" => value})) == 400

        assert assert_4xx(post_json(token, path, %{"body" => "x", "work_label" => value})) in [
                 400,
                 422
               ]
      end

      unless is_integer(value) do
        assert assert_4xx(
                 post_json(token, "/api/rooms/general/messages", %{
                   "body" => "x",
                   "thread" => value
                 })
               ) == 400

        assert assert_4xx(
                 post_json(token, "/api/rooms/general/questions", %{"body" => "x", "to" => value})
               ) == 400
      end
    end

    for bad_id <- ["x", "-1", "0", "1.0", "01", " 1"] do
      assert assert_4xx(
               post_json(token, "/api/rooms/general/messages", %{
                 "body" => "x",
                 "thread" => bad_id
               })
             ) == 400

      assert assert_4xx(
               post_json(token, "/api/rooms/general/questions", %{"body" => "x", "to" => bad_id})
             ) == 400
    end

    # A well-formed id that names nothing is a 404 or 422, never a 500.
    assert assert_4xx(
             post_json(token, "/api/rooms/general/messages", %{"body" => "x", "thread" => 999_999})
           ) == 404

    # The same id as digits in a string works like the number.
    conn =
      post_json(token, "/api/rooms/general/messages", %{
        "body" => "x",
        "thread" => Integer.to_string(parent.id)
      })

    assert json!(conn, 201)["thread"] == parent.id
  end

  test "a null byte anywhere is refused", %{token: token} do
    for path <- @posts do
      assert assert_4xx(post_json(token, path, %{"body" => "a\u0000b"})) == 422

      assert assert_4xx(post_json(token, path, %{"body" => "a", "work_label" => "a\u0000b"})) ==
               422
    end

    assert assert_4xx(get_api(token, "/api/rooms/gen%00eral/messages")) == 404
    assert assert_4xx(get_api(token, "/api/rooms/general/messages?limit=1%00")) == 400
    assert assert_4xx(get_api(token, "/api/questions/1%00?wait=1")) == 404
    assert assert_4xx(get_api(token, "/api/questions/1?wait=1%00")) == 400
  end

  test "an id that is not a number is 404", %{token: token} do
    for id <- ["x", "-1", "1.5", "01", "%201", "99999999999999999999999"] do
      assert assert_4xx(get_api(token, "/api/messages/#{id}/thread")) == 404
      assert assert_4xx(get_api(token, "/api/questions/#{id}")) == 404
      assert assert_4xx(post_json(token, "/api/questions/#{id}/withdraw", %{})) == 404
    end
  end

  test "bad query strings and paths are 400", %{token: token} do
    assert assert_4xx(get_api(token, "/api/rooms/general/messages?limit=%ZZ")) == 400
    assert assert_4xx(get_api(token, "/api/rooms/general/messages?limit[]=1")) == 400
    assert assert_4xx(get_api(token, "/api/rooms/%ZZ/messages")) in [400, 404]
    assert assert_4xx(get_api(token, "/api/questions/1?wait=x")) == 400
    assert assert_4xx(get_api(token, "/api/questions/1?wait[a]=1")) == 400
  end

  test "a body over 64 KB is refused before it is parsed", %{token: token} do
    big = Jason.encode!(%{"body" => String.duplicate("x", 66_000)})

    for path <- @posts ++ ["/api/questions/1/withdraw"] do
      assert assert_4xx(send_raw(token, :post, path, big)) == 413
    end

    # Not valid JSON either: refused for its size, never parsed.
    assert assert_4xx(send_raw(token, :post, hd(@posts), String.duplicate("{", 66_000))) == 413
  end

  test "a body just under 64 KB is read", %{token: token} do
    body = Jason.encode!(%{"body" => "Fits", "padding" => String.duplicate("y", 60_000)})
    assert byte_size(body) < 65_536
    assert json!(send_raw(token, :post, hd(@posts), body), 201)
  end

  # Read from the router, so a new address that takes no token is covered
  # the day it is added.
  test "a malformed signed address is 400 with no referrer; every other GET is 401" do
    routes =
      for %{verb: :get, path: "/api/" <> _ = path} <- TechatWeb.Router.__routes__(),
          path = String.replace(path, ~r/:\w+/, "1"),
          %{pipe_through: pipes} <-
            [Phoenix.Router.route_info(TechatWeb.Router, "GET", path, "localhost")],
          do: {path, :api_file_address in pipes}

    assert {"/api/files/1/download", true} in routes
    assert {"/api/files/1/thumbnail", true} in routes
    assert {"/api/files/1", false} in routes

    for {path, signed?} <- routes do
      conn = get_api(nil, path <> "?token=%FF")
      assert {path, conn.status} == {path, if(signed?, do: 400, else: 401)}

      if signed?,
        do: assert({path, get_resp_header(conn, "referrer-policy")} == {path, ["no-referrer"]})
    end
  end

  # The endpoint reads the body before the router checks the token (decision
  # 84 in docs/PLAN.md), so a body that is not JSON is 400 to anyone. `/mcp`
  # reads its own body, after the token.
  test "without a token, a body that is not JSON is 400 and any other request 401" do
    assert assert_4xx(send_raw(nil, :post, hd(@posts), "{")) == 400
    assert assert_4xx(send_raw(nil, :post, hd(@posts), "{}")) == 401
  end
end
