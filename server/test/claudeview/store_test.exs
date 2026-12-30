defmodule Claudeview.StoreTest do
  @moduledoc "Exercises what the Store keeps when a document is rewritten."

  use ExUnit.Case, async: false

  alias Claudeview.Store

  # The application already supervises a Store, which these tests share.
  # `snapshot/0` is a call, so it returns only after the `put/3` casts before it
  # have been applied.
  test "a rewrite replaces the document, however soon it comes" do
    Store.put("store~main~summary", "FIRST", 100)
    Store.put("store~main~summary", "SECOND", 101)

    assert Store.snapshot()["store~main~summary"] == %{html: "SECOND", mtime: 101}
  end
end
