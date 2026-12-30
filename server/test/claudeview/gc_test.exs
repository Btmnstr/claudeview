defmodule Claudeview.GcTest do
  @moduledoc "Exercises the file removal behind `POST /delete`."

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

  test "remove/2 takes the images a document owns and nothing else", %{tmp_dir: tmp} do
    write(tmp, "proj~main", 100)
    write(tmp, "proj~main~review", 100)
    owned = ["proj~main~review~panel.png", "proj~main~review~MAP.JPG"]

    others = [
      "proj~main~panel.png.bak",
      "proj~main~review~data.csv",
      "proj~main~review-2~panel.png",
      "proj~main~reviews~panel.png",
      "proj~main~review~old~panel.png",
      "panel.png"
    ]

    for name <- owned ++ others, do: File.write!(Path.join(tmp, name), "")

    assert Gc.remove(["proj~main~review"], [tmp]) == ["proj~main~review"]
    assert Enum.sort(File.ls!(tmp)) == Enum.sort(["proj~main.md" | others])

    assert Gc.remove(["proj~main"], [tmp]) == ["proj~main"]
    assert Enum.sort(File.ls!(tmp)) == Enum.sort(others)
  end

  test "remove/2 keeps the images of a document it cannot delete", %{tmp_dir: tmp} do
    # A directory in the document's place: not a document, so nothing is removed.
    File.mkdir!(Path.join(tmp, "proj~main~review.md"))
    File.write!(Path.join(tmp, "proj~main~review~panel.png"), "")

    assert Gc.remove(["proj~main~review"], [tmp]) == []
    assert File.exists?(Path.join(tmp, "proj~main~review~panel.png"))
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
