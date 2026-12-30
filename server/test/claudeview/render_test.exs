defmodule Claudeview.RenderTest do
  @moduledoc "Exercises the Markdown pipeline against the renderers the image ships."

  use ExUnit.Case, async: true

  alias Claudeview.Render

  setup {Claudeview.ScratchDir, :create}

  defp render(markdown, dir) do
    path = Path.join(dir, "doc.md")
    File.write!(path, markdown)
    Render.to_html(path)
  end

  test "GitHub extensions such as tables are enabled", %{tmp_dir: dir} do
    assert render("| a |\n|---|\n| 1 |\n", dir) =~ "<table>"
  end

  test "only relative images are routed through /media", %{tmp_dir: dir} do
    assert render("![x](pic.png)", dir) =~ ~s(src="/media/pic.png")

    for url <- ["https://example.com/pic.png", "/assets/pic.png"] do
      assert render("![x](#{url})", dir) =~ ~s(src="#{url}")
    end
  end

  test "an image's address changes when its file does", %{tmp_dir: dir} do
    image = Path.join(Claudeview.WatchDir.push_dir(), "render test~shot.png")
    File.write!(image, "")
    on_exit(fn -> File.rm!(image) end)

    for mtime <- [100, 200] do
      File.touch!(image, mtime)

      assert render("![x](<render test~shot.png>)", dir) =~
               ~s(src="/media/render%20test~shot.png?v=#{mtime}")
    end
  end

  test "an image name with a stray percent sign is left as written", %{tmp_dir: dir} do
    assert render("![x](100%.png)", dir) =~ ~s(src="/media/100%.png")
  end

  test "a known language is highlighted", %{tmp_dir: dir} do
    assert render("```elixir\ndef hi, do: :ok\n```\n", dir) =~ ~r/<span class="\w+">def/
  end

  test "an unknown language stays verbatim", %{tmp_dir: dir} do
    assert render("```console\n$ ls\n```\n", dir) =~
             ~s(<pre><code class="language-console">$ ls\n</code></pre>)
  end

  test "mermaid and dot blocks become inline SVG", %{tmp_dir: dir} do
    for {lang, source} <- [{"dot", "digraph { a -> b }"}, {"mermaid", "flowchart LR\n  A --> B"}] do
      html = render("```#{lang}\n#{source}\n```\n", dir)

      assert html =~ ~r/<div class="cv-diagram">\s*<svg/
      refute html =~ "<?xml"
    end
  end

  test "a diagram that fails to render keeps its source", %{tmp_dir: dir} do
    assert render("```dot\nnot a graph {\n```\n", dir) =~
             ~s(<pre><code class="language-dot">not a graph {\n</code></pre>)
  end

  test "a checkbox shares a line with its text", %{tmp_dir: dir} do
    tight = render("- [ ] one\n- [x] two\n", dir)
    assert tight =~ ~r|<li class="task"><input type="checkbox"[^>]*> one</li>|
    assert tight =~ ~r|<li class="task"><input type="checkbox"[^>]*> two</li>|

    for marker <- ["-", "1."] do
      loose = render("#{marker} [ ] one\n\n#{marker} [x] two\n\n   more\n", dir)
      assert loose =~ ~r|<li class="task"><p><input type="checkbox"[^>]*> one</p>|
      assert loose =~ ~r|<li class="task"><p><input type="checkbox"[^>]*> two</p>\n<p>more</p>|
    end
  end
end
