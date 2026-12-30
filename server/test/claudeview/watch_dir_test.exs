defmodule Claudeview.WatchDirTest do
  @moduledoc "Exercises how `WATCH_DIR` is read and how its directories are labelled."

  use ExUnit.Case, async: false

  alias Claudeview.WatchDir

  defp put_env(name, value) do
    previous = System.get_env(name)
    System.put_env(name, value)

    on_exit(fn ->
      if previous, do: System.put_env(name, previous), else: System.delete_env(name)
    end)
  end

  test "parse_specs/1 reads plain and collapsed directories" do
    assert WatchDir.parse_specs("/content") == [{"/content", nil}]

    assert WatchDir.parse_specs("/content:/plans=plan") ==
             [{"/content", nil}, {"/plans", "plan"}]
  end

  test "labels/0 gives CLAUDEVIEW_LABEL to the first plain directory only" do
    put_env("WATCH_DIR", "/plans=plan:/content:/mnt/nfs")
    assert WatchDir.labels() == ["plan tab", "/content", "/mnt/nfs"]

    put_env("CLAUDEVIEW_LABEL", "~/.claudeview")
    assert WatchDir.labels() == ["plan tab", "~/.claudeview", "/mnt/nfs"]
  end
end
