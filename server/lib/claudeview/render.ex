defmodule Claudeview.Render do
  @moduledoc """
  Renders a Markdown file to HTML via the `cmark-gfm` CLI, then transforms each
  fenced code block: a diagram language is rendered to inline SVG, a recognised
  programming language is coloured with `chroma`, anything else is left as-is.

  GitHub-Flavored-Markdown extensions are enabled explicitly — plain CommonMark
  has no tables, strikethrough or task lists, so those would otherwise pass
  through as literal text.

  `cmark-gfm` renders a fenced block as `<pre><code class="language-X">…</code></pre>`
  with the code HTML-escaped. That single seam drives everything below:

    * `mermaid` / `dot` / `svg` blocks become an inline `<svg>` (see `@diagram_langs`);
    * a language in `@lexers` is handed to `chroma`, which wraps each token in a
      `<span class="…">` that `theme.css` colours;
    * an unrecognised language — or a renderer that fails — is left exactly as
      `cmark-gfm` produced it. A diagram thus degrades to its verbatim source,
      never to a broken image.
  """

  alias Claudeview.{TaskList, WatchDir}

  @extensions ~w(table strikethrough autolink tasklist)

  # Markdown info-string → chroma lexer. Only these are highlighted; anything
  # else (plain prose, a stray ```console```) passes through unchanged.
  @lexers %{
    "python" => "python",
    "py" => "python",
    "c" => "c",
    "elixir" => "elixir",
    "ex" => "elixir",
    "exs" => "elixir",
    "elm" => "elm",
    "typescript" => "typescript",
    "ts" => "typescript",
    "html" => "html",
    "bash" => "bash",
    "sh" => "bash",
    "shell" => "bash"
  }

  # Info-strings rendered to inline SVG rather than syntax-highlighted. `mermaid`
  # and `dot` shell out to a pinned binary; `svg` is authored SVG we unwrap.
  @diagram_langs ~w(mermaid dot graphviz svg)

  @code_block ~r|<pre><code class="language-([^"]+)">(.*?)</code></pre>|s

  # A relative Markdown image (not http(s), not a data: URI, not already rooted)
  # points at a file the author dropped beside the .md; route it through /media.
  @img_src ~r/(<img[^>]+\bsrc=")(?!https?:|data:|\/)([^"]+)(")/i

  # In a loose list, one with blank lines in it, the item's text is a paragraph and
  # `cmark-gfm` puts the checkbox before it, on a line of its own.
  @stranded_checkbox ~r|(<input type="checkbox"[^>]*>)\s*<p>|

  @doc """
  Render the Markdown file at `path` to an HTML string: GFM to HTML via
  `cmark-gfm`, then each fenced block transformed (diagram → SVG, known language →
  highlighted, else verbatim), relative image links routed through `/media` and
  checkboxes matched to the file (see `Claudeview.TaskList`).
  A missing `cmark-gfm` or a non-zero exit yields an HTML error notice, never a raise.
  """
  @spec to_html(Path.t()) :: String.t()
  def to_html(path) do
    args = ["--sourcepos"] ++ Enum.flat_map(@extensions, &["-e", &1]) ++ [path]

    # Read first: should the file change in between, the next poll renders it again.
    with {:ok, source} <- File.read(path),
         {html, 0} <- System.cmd("cmark-gfm", args) do
      html
      |> TaskList.link(source, writable?(path))
      |> join_checkboxes()
      |> route_images()
      |> render_blocks()
    else
      {:error, reason} -> "<pre>Could not read the document: #{:file.format_error(reason)}</pre>"
      {err, _status} -> "<pre>cmark-gfm failed:\n#{err}</pre>"
    end
  rescue
    _ -> "<pre>cmark-gfm is not installed on the server.</pre>"
  end

  defp writable?(path) do
    match?({:ok, %File.Stat{access: :read_write}}, File.stat(path))
  end

  defp join_checkboxes(html), do: Regex.replace(@stranded_checkbox, html, "<p>\\1 ")

  defp route_images(html) do
    Regex.replace(@img_src, html, fn _whole, before, src, quote ->
      before <> "/media/" <> src <> version(src) <> quote
    end)
  end

  # A browser that has shown an image does not ask for it again while the page is
  # open, so a replaced file needs an address of its own.
  defp version(src) do
    with path when is_binary(path) <- WatchDir.find_file(decode(src)),
         {:ok, %File.Stat{mtime: mtime}} <- File.stat(path, time: :posix) do
      "?v=#{mtime}"
    else
      _ -> ""
    end
  end

  # A stray "%" in a link is not an encoding; take such a name as it is written.
  defp decode(src) do
    URI.decode(src)
  rescue
    ArgumentError -> src
  end

  # Replace each fenced block with its rendered form, or keep it verbatim when no
  # renderer matches or a renderer returns nil (a failure is never load-bearing).
  defp render_blocks(html) do
    Regex.replace(@code_block, html, fn whole, lang, body ->
      render_block(String.downcase(lang), body) || whole
    end)
  end

  defp render_block(lang, body) when lang in @diagram_langs do
    wrap(diagram_svg(lang, unescape(body)))
  end

  defp render_block(lang, body) do
    case @lexers[lang] do
      nil -> nil
      lexer -> chroma(lexer, unescape(body))
    end
  end

  # Wrap a rendered SVG in a themed card; nil (render failed) propagates so the
  # caller falls back to the verbatim block.
  defp wrap(nil), do: nil
  defp wrap(svg), do: ~s(<div class="cv-diagram">\n#{svg}\n</div>)

  # `mermaid`/`dot` render through a pinned binary; `svg` is already SVG we unwrap.
  defp diagram_svg("mermaid", source),
    do: svg_via_files("mmdr", fn i, o -> ["-i", i, "-o", o, "-e", "svg"] end, source)

  defp diagram_svg(lang, source) when lang in ~w(dot graphviz),
    do: svg_via_files("dot", fn i, o -> ["-Tsvg", "-o", o, i] end, source)

  defp diagram_svg("svg", source), do: strip_to_svg(source)

  # Render diagram source to an SVG string via a renderer that reads an input file
  # and writes an output file (System.cmd has no stdin). Mirrors chroma/2: a
  # non-zero exit or a missing binary yields nil, and the caller keeps the plain
  # block. `build_args` maps {in_path, out_path} to the renderer's argv.
  defp svg_via_files(cmd, build_args, source) do
    out_path = tmp_path()

    try do
      with_temp_input(source, fn in_path ->
        case System.cmd(cmd, build_args.(in_path, out_path), stderr_to_stdout: true) do
          {_, 0} -> strip_to_svg(File.read!(out_path))
          _ -> nil
        end
      end)
    after
      File.rm(out_path)
    end
  end

  # Keep only the <svg>…</svg> element, dropping any XML prolog / DOCTYPE that
  # Graphviz emits and that is invalid mid-HTML. nil when there is no <svg>, so a
  # malformed render — or an empty ```svg block — falls back to the verbatim block.
  defp strip_to_svg(text) do
    case Regex.run(~r/<svg.*<\/svg>/s, text) do
      [svg] -> svg
      _ -> nil
    end
  end

  # chroma reads its input from a file, so the source round-trips through a temp
  # file. A non-zero exit — or a missing chroma — yields nil and the caller keeps
  # the plain block: highlighting is a nicety, never load-bearing.
  defp chroma(lexer, code) do
    with_temp_input(code, fn path ->
      args = ["--lexer", lexer, "--html", "--html-only", "--html-tab-width", "2", path]

      case System.cmd("chroma", args, stderr_to_stdout: true) do
        {out, 0} -> out
        _ -> nil
      end
    end)
  end

  # Write `source` to a temp file and hand its path to `run`, always removing the
  # file afterward. `run` returns the rendered string, or nil to fall back to the
  # verbatim block; an exception (a missing binary) is nil too. Both external
  # renderers build on this, so the best-effort temp-file shape lives in one place.
  defp with_temp_input(source, run) do
    path = tmp_path()
    File.write!(path, source)

    try do
      run.(path)
    rescue
      _ -> nil
    after
      File.rm(path)
    end
  end

  defp tmp_path,
    do: Path.join(System.tmp_dir!(), "claudeview-#{:erlang.unique_integer([:positive])}")

  # cmark escapes only & < > in code text; unescape so a renderer sees the source
  # it expects (chroma re-escapes itself). The & substitution must come last.
  defp unescape(text) do
    text
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&quot;", "\"")
    |> String.replace("&#39;", "'")
    |> String.replace("&amp;", "&")
  end
end
