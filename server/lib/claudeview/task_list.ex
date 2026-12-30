defmodule Claudeview.TaskList do
  @moduledoc """
  The checkboxes of a document's task lists (`- [ ] text`), as the page shows them.

  `cmark-gfm --sourcepos` says where each list item starts in the Markdown, which
  leads from a checkbox on the page to the mark between its brackets in the file.
  """

  # An item's line and byte column, both counted from 1, and the checkbox in it.
  @checkbox ~r|<li data-sourcepos="(\d+):(\d+)-[^"]*">(<input type="checkbox"[^>]*>)|

  @checked ~s( checked="")

  # Quotes in a document's own text are escaped, so this only matches real attributes.
  @position ~r| data-sourcepos="[^"]*"|

  @line_break ~r/\r\n|\n|\r/
  @mark ~r/\G(?:[-+*]|\d+[.)])[ \t]+\[([ xX])\]/

  @doc """
  Give each checkbox in `html` the state it has in `source`, the Markdown `html` was
  rendered from with `--sourcepos`, and drop the positions. The state `cmark-gfm`
  gives is not to be trusted: it ticks `- [ ] text` when the text contains `[x]`.
  """
  @spec link(html :: String.t(), source :: binary()) :: String.t()
  def link(html, source) do
    lines = line_starts(source)

    @checkbox
    |> Regex.replace(html, fn _whole, line, column, original ->
      item = elem(lines, String.to_integer(line) - 1) + String.to_integer(column) - 1
      "<li>" <> checkbox(source, mark_offset(source, item), original)
    end)
    |> String.replace(@position, "")
  end

  @doc "Do two renderings of a document differ in nothing but which boxes are ticked?"
  @spec same_but_for_ticks?(String.t(), String.t()) :: boolean()
  def same_but_for_ticks?(html, other), do: untick(html) == untick(other)

  defp untick(html), do: String.replace(html, @checked, "")

  defp line_starts(source) do
    breaks = Regex.scan(@line_break, source, return: :index)
    List.to_tuple([0 | for([{at, length}] <- breaks, do: at + length)])
  end

  defp mark_offset(source, item) do
    case Regex.run(@mark, source, return: :index, offset: item) do
      [_item, {offset, 1}] -> offset
      nil -> nil
    end
  end

  defp checkbox(_source, nil, original), do: original

  defp checkbox(source, offset, _original) do
    checked = if :binary.at(source, offset) == ?\s, do: "", else: @checked
    ~s(<input type="checkbox"#{checked} disabled="">)
  end
end
