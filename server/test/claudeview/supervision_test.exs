defmodule Claudeview.SupervisionTest do
  @moduledoc "Exercises recovery of the running application after a crash."

  use ExUnit.Case, async: false

  alias Claudeview.{Store, Watcher}

  @tab "supervision~main~doc"

  defp await_tab(attempts \\ 100)
  defp await_tab(0), do: flunk("#{@tab} never appeared")

  defp await_tab(attempts) do
    unless shown?() do
      Process.sleep(50)
      await_tab(attempts - 1)
    end
  end

  # While the Store is down there is nobody to answer the call.
  defp shown? do
    Map.has_key?(Store.snapshot(), @tab)
  catch
    :exit, _ -> false
  end

  test "documents return after the Store crashes" do
    [{content, nil} | _] = Watcher.parse_specs(Claudeview.Config.watch_dir())
    path = Path.join(content, @tab <> ".md")
    File.write!(path, "still here")
    on_exit(fn -> File.rm(path) end)
    await_tab()

    store = Process.whereis(Store)
    ref = Process.monitor(store)
    Process.exit(store, :kill)
    assert_receive {:DOWN, ^ref, :process, _pid, :killed}

    await_tab()
  end
end
