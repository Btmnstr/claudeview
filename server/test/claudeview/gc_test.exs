defmodule Claudeview.GcTest do
  @moduledoc "Exercises the file removal behind \"Clear old\"."

  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Claudeview.Gc

  setup {Claudeview.ScratchDir, :create}

  # A tab's file is `<dir>/<name>.md`, `mtime` giving its age (seconds resolution).
  defp write(dir, name, mtime) do
    path = Path.join(dir, name <> ".md")
    File.write!(path, name)
    File.touch!(path, mtime)
    path
  end

  defp names(dir) do
    Path.join(dir, "*.md")
    |> Path.wildcard()
    |> Enum.map(&Path.basename(&1, ".md"))
    |> Enum.sort()
  end

  test "remove/2 deletes the named files across dirs and reports what it removed", %{tmp_dir: tmp} do
    a = Path.join(tmp, "a")
    b = Path.join(tmp, "b")
    File.mkdir_p!(a)
    File.mkdir_p!(b)
    write(a, "proj~main~plan", 100)
    write(b, "proj~main~note", 100)

    # "proj~main~gone" has no file; it is skipped, not reported as removed.
    removed = Gc.remove(["proj~main~plan", "proj~main~note", "proj~main~gone"], [a, b])

    assert Enum.sort(removed) == ["proj~main~note", "proj~main~plan"]
    assert names(a) == []
    assert names(b) == []
  end

  test "remove/2 logs a file it cannot delete", %{tmp_dir: tmp} do
    write(tmp, "proj~main~stuck", 100)
    File.chmod!(tmp, 0o500)
    on_exit(fn -> File.chmod!(tmp, 0o700) end)

    log = capture_log(fn -> assert Gc.remove(["proj~main~stuck"], [tmp]) == [] end)

    assert log =~ "Could not delete"
    assert names(tmp) == ["proj~main~stuck"]
  end
end
