defmodule Claudeview.StoreTest do
  @moduledoc "Exercises what the Store keeps, and when it tells its subscribers."

  use ExUnit.Case, async: false

  alias Claudeview.Store

  @path "/home/me/docs/doc.md"

  # The application already supervises a Store, which these tests share.
  # `snapshot/0` is a call, so it returns only after the `put/4` casts before it
  # have been applied.
  test "a rewrite replaces the document, however soon it comes" do
    Store.put("store~main~summary", @path, "FIRST", 100)
    Store.put("store~main~summary", @path, "SECOND", 101)

    assert Store.snapshot()["store~main~summary"] == %{path: @path, html: "SECOND", mtime: 101}
  end

  test "a document keeps its time when only its ticks change" do
    open = ~s(<li><input type="checkbox"> step</li>)
    ticked = ~s(<li><input type="checkbox" checked=""> step</li>)

    Store.put("store~main~tasks", @path, open, 100)
    Store.put("store~main~tasks", @path, ticked, 200)
    assert Store.snapshot()["store~main~tasks"] == %{path: @path, html: ticked, mtime: 100}

    Store.put("store~main~tasks", @path, ticked <> "<p>more</p>", 300)
    assert Store.snapshot()["store~main~tasks"].mtime == 300
  end

  test "the same content from another file is announced, for its path" do
    Store.put("store~main~moved", "/home/me/plans/old.md", "PLAN", 100)
    subscribe_when_quiet()

    assert signals_from(fn -> Store.put("store~main~moved", @path, "PLAN", 200) end) == 1
    assert Store.snapshot()["store~main~moved"].path == @path
  end

  test "only a real change is announced, once" do
    subscribe_when_quiet()

    assert signals_from(fn -> Store.put("store~main~news", @path, "NEWS", 100) end) == 1
    assert signals_from(fn -> Store.drop("store~main~news") end) == 1
    assert signals_from(fn -> Store.drop("store~main~news") end) == 0
  end

  # Files removed by earlier tests may still be on their way out of the Store.
  defp subscribe_when_quiet do
    Store.subscribe()
    await_quiet()
  end

  defp await_quiet do
    receive do
      :changed -> await_quiet()
    after
      200 -> :ok
    end
  end

  defp signals_from(change) do
    change.()
    Store.snapshot()
    count_signals(0)
  end

  defp count_signals(count) do
    receive do
      :changed -> count_signals(count + 1)
    after
      0 -> count
    end
  end
end
