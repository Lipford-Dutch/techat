defmodule TechatWeb.FormParamsTest do
  use ExUnit.Case, async: true

  alias TechatWeb.FormParams

  test "page/1 takes one to five digits above 0 and answers 1 otherwise" do
    assert FormParams.page(%{"page" => "3"}) == 3
    assert FormParams.page(%{"page" => "99999"}) == 99_999

    for bad <- ["0", "-1", "1e3", " 2", "2 ", "abc", "", "100000", ["1"], %{"a" => "1"}, nil, 2] do
      assert FormParams.page(%{"page" => bad}) == 1
    end

    assert FormParams.page(%{}) == 1
    assert FormParams.page(nil) == 1
  end
end
