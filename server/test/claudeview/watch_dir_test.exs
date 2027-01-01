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

  test "parse_specs/1 makes a relative directory absolute" do
    assert WatchDir.parse_specs("docs:plans=plan") ==
             [{Path.join(File.cwd!(), "docs"), nil}, {Path.join(File.cwd!(), "plans"), "plan"}]
  end

  test "usable_path/1 leaves out a directory that exists only in the container" do
    assert WatchDir.usable_path("/home/me/content/a~b~doc.md") == "/home/me/content/a~b~doc.md"
    assert WatchDir.usable_path("/content/a~b~doc.md") == "a~b~doc.md"
    assert WatchDir.usable_path("/plans/some-plan.md") == "some-plan.md"
  end

  test "labels/0 gives each directory's path, and the tab of a collapsed one" do
    put_env("WATCH_DIR", "/home/me/plans=plan:/home/me/docs")
    assert WatchDir.labels() == ["/home/me/plans (plan tab)", "/home/me/docs"]
  end
end
