defmodule Claudeview.TaskList do
  @moduledoc """
  The checkboxes of a document's task lists (`- [ ] text`), as the page shows them.

  `cmark-gfm --sourcepos` says where each list item starts in the Markdown, which
  leads from a checkbox on the page to the mark between its brackets in the file.

  A checkbox that can be ticked carries a *task*, `<offset>:<fingerprint>`: where its
  mark is, and which document that holds for. Ticking hands the task back, so a page
  that is behind the file is refused instead of ticking whatever is there now.
  """

  # An item's line and byte column, both counted from 1, and the checkbox in it.
  @checkbox ~r|<li data-sourcepos="(\d+):(\d+)-[^"]*">(<input type="checkbox"[^>]*>)|

  @checked ~s( checked="")

  # Quotes in a document's own text are escaped, so this only matches real attributes.
  @position ~r| data-sourcepos="[^"]*"|

  @line_break ~r/\r\n|\n|\r/
  @mark ~r/\G(?:[-+*]|\d+[.)])[ \t]+\[([ xX])\]/

  @typedoc "Why a checkbox was not ticked."
  @type refusal :: :malformed | :changed | :read_only

  @doc """
  Give each checkbox in `html` the state it has in `source`, the Markdown `html` was
  rendered from with `--sourcepos`, and drop the positions. When the document is
  `writable?` its checkboxes can be ticked; otherwise they are disabled. The state `cmark-gfm`
  gives is not to be trusted: it ticks `- [ ] text` when the text contains `[x]`.
  """
  @spec link(html :: String.t(), source :: binary(), writable? :: boolean()) :: String.t()
  def link(html, source, writable?) do
    lines = line_starts(source)
    print = if writable?, do: fingerprint(source)

    @checkbox
    |> Regex.replace(html, fn _whole, line, column, original ->
      item = elem(lines, String.to_integer(line) - 1) + String.to_integer(column) - 1
      ~s(<li class="task">) <> checkbox(source, mark_offset(source, item), print, original)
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

  defp checkbox(_source, nil, _print, original), do: original

  defp checkbox(source, offset, print, _original) do
    checked = if :binary.at(source, offset) == ?\s, do: "", else: @checked
    access = if print, do: ~s(data-task="#{offset}:#{print}"), else: ~s(disabled="")
    ~s(<input type="checkbox"#{checked} #{access}>)
  end

  @doc """
  Set the checkbox `task` in the file at `path`. Only the mark itself is written, so
  the rest of the file, and a tick made at the same moment, are left alone.
  """
  @spec tick(Path.t(), task :: String.t(), checked? :: boolean()) :: :ok | {:error, refusal()}
  def tick(path, task, checked?) do
    with {:ok, offset, print} <- parse(task),
         {:ok, source} <- read(path),
         true <- fingerprint(source) == print and mark_at?(source, offset) do
      write_mark(path, offset, if(checked?, do: "x", else: " "))
    else
      false -> {:error, :changed}
      refused -> refused
    end
  end

  defp parse(task) do
    with [offset, print] <- String.split(task, ":"),
         {offset, ""} when offset > 0 <- Integer.parse(offset) do
      {:ok, offset, print}
    else
      _ -> {:error, :malformed}
    end
  end

  defp read(path) do
    with {:error, _reason} <- File.read(path), do: {:error, :changed}
  end

  # Ticks are left out, so the page stays valid while one after another is made.
  defp fingerprint(source) do
    ~r/\[[xX]\]/ |> Regex.replace(source, "[ ]") |> :erlang.md5() |> Base.encode16(case: :lower)
  end

  defp mark_at?(source, offset) do
    before = offset - 1
    match?(<<_::binary-size(before), "[", mark, "]", _::binary>> when mark in ~c" xX", source)
  end

  defp write_mark(path, offset, mark) do
    with {:ok, file} <- File.open(path, [:read, :write, :raw, :binary]),
         written = :file.pwrite(file, offset, mark),
         :ok <- File.close(file),
         :ok <- written do
      :ok
    else
      {:error, _reason} -> {:error, :read_only}
    end
  end
end
