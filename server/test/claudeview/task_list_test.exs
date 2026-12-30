defmodule Claudeview.TaskListTest do
  @moduledoc "Exercises how a checkbox on the page and the mark in the file stay the same thing."

  use ExUnit.Case, async: true

  alias Claudeview.{Render, TaskList}

  setup {Claudeview.ScratchDir, :create}

  # Every way of writing an item that has misled a parser: tabs, wide characters,
  # numbers, nesting, both line endings, and brackets later in the text.
  @tasks "# På svenska\r\n\r\n-\t[ ] öppen\r\n\t- [x] klar\r\n\r\n" <>
           "10) [X] ten\n\n    - [ ] says [x]\n\n* [x] says [ ]\n\n```\n- [ ] sample\n```\n"
  @states [false, true, true, false, true]

  defp write(dir, markdown) do
    path = Path.join(dir, "doc.md")
    File.write!(path, markdown)
    path
  end

  defp checkboxes(html),
    do: ~r/<input type="checkbox"[^>]*>/ |> Regex.scan(html) |> List.flatten()

  defp states(html), do: html |> checkboxes() |> Enum.map(&(&1 =~ "checked"))

  test "a checkbox is shown as the file has it", %{tmp_dir: dir} do
    assert dir |> write(@tasks) |> Render.to_html() |> states() == @states
  end

  test "source positions do not reach the page, but text about them does", %{tmp_dir: dir} do
    html = Render.to_html(write(dir, ~s(# Hi\n\n- [ ] `data-sourcepos="1:1-1:2"`\n)))

    refute html =~ ~s(data-sourcepos=")
    assert html =~ "data-sourcepos=&quot;1:1-1:2&quot;"
  end

  defp tasks(html), do: ~r/data-task="([^"]+)"/ |> Regex.scan(html) |> Enum.map(&List.last/1)

  # The page as first rendered: every tick below comes from it, never a refreshed one.
  test "each tick changes its own mark and nothing else", %{tmp_dir: dir} do
    path = write(dir, @tasks)
    tasks = path |> Render.to_html() |> tasks()
    assert length(tasks) == length(@states)

    for {task, index} <- Enum.with_index(tasks) do
      wanted = not Enum.at(@states, index)
      assert TaskList.tick(path, task, wanted) == :ok
      assert Enum.at(states(Render.to_html(path)), index) == wanted
      assert TaskList.tick(path, task, not wanted) == :ok
      assert File.read!(path) |> String.downcase() == String.downcase(@tasks)
    end

    for task <- tasks, do: assert(TaskList.tick(path, task, true) == :ok)

    assert File.read!(path) ==
             @tasks
             |> String.replace("[ ] öppen", "[x] öppen")
             |> String.replace("[X] ten", "[x] ten")
             |> String.replace("[ ] says [x]", "[x] says [x]")
  end

  test "a page that is behind the file cannot tick anything", %{tmp_dir: dir} do
    path = write(dir, "- [ ] one\n- [ ] two\n")
    [task | _] = path |> Render.to_html() |> tasks()

    # The same place now holds another item's checkbox.
    write(dir, "- [ ] new\n- [ ] one\n- [ ] two\n")

    assert TaskList.tick(path, task, true) == {:error, :changed}
    refute File.read!(path) =~ "[x]"
  end

  test "only a task from the page is accepted", %{tmp_dir: dir} do
    path = write(dir, "- [ ] one\n")
    ["3:" <> print] = path |> Render.to_html() |> tasks()

    for task <- ["", "3", "x:#{print}", "0:#{print}", "-1:#{print}", "3:#{print}:"] do
      assert {task, TaskList.tick(path, task, true)} == {task, {:error, :malformed}}
    end

    for task <- ["4:#{print}", "999:#{print}"] do
      assert {task, TaskList.tick(path, task, true)} == {task, {:error, :changed}}
    end

    assert File.read!(path) == "- [ ] one\n"
  end

  test "checkboxes in a read-only document cannot be ticked", %{tmp_dir: dir} do
    path = write(dir, "- [ ] one\n- [x] two\n")
    [task | _] = path |> Render.to_html() |> tasks()
    File.chmod!(path, 0o444)
    html = Render.to_html(path)

    assert states(html) == [false, true]
    assert Enum.all?(checkboxes(html), &(&1 =~ "disabled"))
    assert tasks(html) == []
    assert TaskList.tick(path, task, true) == {:error, :read_only}
  end
end
