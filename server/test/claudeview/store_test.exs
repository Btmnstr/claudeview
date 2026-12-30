defmodule Claudeview.StoreTest do
  @moduledoc "Exercises what the Store keeps, and when it tells its subscribers."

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

  test "a document keeps its time when only its ticks change" do
    open = ~s(<li><input type="checkbox"> step</li>)
    ticked = ~s(<li><input type="checkbox" checked=""> step</li>)

    Store.put("store~main~tasks", open, 100)
    Store.put("store~main~tasks", ticked, 200)
    assert Store.snapshot()["store~main~tasks"] == %{html: ticked, mtime: 100}

    Store.put("store~main~tasks", ticked <> "<p>more</p>", 300)
    assert Store.snapshot()["store~main~tasks"].mtime == 300
  end

  test "only a real change is announced, once" do
    subscribe_when_quiet()

    assert signals_from(fn -> Store.put("store~main~news", "NEWS", 100) end) == 1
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
