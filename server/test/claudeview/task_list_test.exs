defmodule Claudeview.TaskListTest do
  @moduledoc "Exercises how a checkbox on the page and the mark in the file stay the same thing."

  use ExUnit.Case, async: true

  alias Claudeview.Render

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
end
