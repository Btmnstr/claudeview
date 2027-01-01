defmodule Claudeview.RouterTest do
  @moduledoc "Exercises the HTTP routes, above all that no name escapes the watched directory."

  use ExUnit.Case, async: false

  import Plug.Test

  alias Claudeview.{Router, Store}

  setup {Claudeview.ScratchDir, :create}

  # The router reads WATCH_DIR per request, so each test can point it at its own
  # directories. `secret.md` sits just outside them, for the escape attempts.
  setup %{tmp_dir: tmp} do
    content = Path.join(tmp, "content")
    plans = Path.join(tmp, "plans")
    Enum.each([content, plans], &File.mkdir_p!/1)
    File.write!(Path.join(tmp, "secret.md"), "secret")

    watch("#{content}:#{plans}=plan")
    %{content: content, plans: plans, secret: Path.join(tmp, "secret.md")}
  end

  @path "/home/me/docs/doc.md"

  @odd_names ["my notes", "issue #1", "why?", "på svenska", ~s(a "quoted" name)]

  defp encode(name), do: URI.encode(name, &URI.char_unreserved?/1)

  defp watch(spec) do
    previous = System.fetch_env!("WATCH_DIR")
    System.put_env("WATCH_DIR", spec)
    on_exit(fn -> System.put_env("WATCH_DIR", previous) end)
  end

  defp request(method, path, body \\ nil) do
    method |> conn(path, body) |> Router.call(Router.init([]))
  end

  test "GET /content lists the tabs and focuses the newest", %{plans: plans} do
    # Far-future mtimes, so these outrank whatever other tests left in the Store.
    Store.put("route~main~older", @path, "<p>older</p>", 9_000_000_001)
    Store.put("route~main~newer", @path, "<p>newer</p>", 9_000_000_002)

    on_exit(fn -> Enum.each(["route~main~older", "route~main~newer"], &Store.drop/1) end)

    conn = request(:get, "/content")
    body = Jason.decode!(conn.resp_body)

    assert conn.status == 200
    assert body["focus"] == "route~main~newer"

    assert List.last(body["tabs"]) == %{
             "name" => "route~main~newer",
             "path" => @path,
             "html" => "<p>newer</p>",
             "mtime" => 9_000_000_002
           }

    assert List.last(body["watching"]) == "#{plans} (plan tab)"
  end

  test "GET /download returns a document's Markdown as an attachment", %{content: content} do
    File.write!(Path.join(content, "a~b~doc.md"), "# Hi")
    conn = request(:get, "/download/a~b~doc")

    assert conn.status == 200
    assert conn.resp_body == "# Hi"

    assert Plug.Conn.get_resp_header(conn, "content-disposition") ==
             [~s(attachment; filename="a~b~doc.md"; filename*=UTF-8''a~b~doc.md)]
  end

  test "GET /download of a collapsed tab returns its newest file", %{plans: plans} do
    for {name, mtime} <- [{"old", 1000}, {"new", 2000}] do
      path = Path.join(plans, name <> ".md")
      File.write!(path, name)
      File.touch!(path, mtime)
    end

    assert request(:get, "/download/plan").resp_body == "new"
  end

  test "GET /download answers 404 for unknown names and escapes" do
    assert request(:get, "/download/missing").status == 404
    assert request(:get, "/download/..%2Fsecret").status == 404
  end

  test "GET /download finds a document whatever characters its name has", %{content: content} do
    for name <- @odd_names do
      File.write!(Path.join(content, name <> ".md"), name)
      conn = request(:get, "/download/" <> encode(name))

      assert {conn.status, conn.resp_body} == {200, name}
      assert [disposition] = Plug.Conn.get_resp_header(conn, "content-disposition")
      assert disposition =~ "filename*=UTF-8''" <> encode(name <> ".md")
    end
  end

  test "GET /media serves an image from any watched directory", %{content: content, plans: plans} do
    File.write!(Path.join(content, "my pic.png"), "content")
    File.write!(Path.join(plans, "plan.png"), "plans")
    conn = request(:get, "/media/my%20pic.png")

    assert {conn.status, conn.resp_body} == {200, "content"}
    assert ["image/png" <> _] = Plug.Conn.get_resp_header(conn, "content-type")
    assert request(:get, "/media/plan.png").resp_body == "plans"
  end

  test "GET /media answers 404 for unknown names and escapes" do
    for name <- ["missing.png", "..%2Fsecret.md", "..", "%2Fetc%2Fpasswd", "a%00b"] do
      assert request(:get, "/media/" <> name).status == 404
    end
  end

  test "POST /push writes the document to the first directory", %{content: content} do
    assert request(:post, "/push?tab=a~b~pushed", "# Pushed").status == 200
    assert File.read!(Path.join(content, "a~b~pushed.md")) == "# Pushed"
  end

  test "POST /push cannot write outside the directory", %{content: content, secret: secret} do
    assert request(:post, "/push?tab=..%2Fsecret", "overwritten").status == 200
    assert File.read!(secret) == "secret"
    assert File.read!(Path.join(content, "secret.md")) == "overwritten"
  end

  test "POST /delete removes exactly the named documents", %{content: content, secret: secret} do
    for name <- ["stale", "kept"], do: File.write!(Path.join(content, name <> ".md"), name)
    body = Jason.encode!(%{delete: ["stale", "missing", "../secret"]})
    conn = request(:post, "/delete", body)

    assert conn.status == 200
    assert conn.resp_body == "removed 1\n"
    assert File.ls!(content) == ["kept.md"]
    assert File.exists?(secret)
  end

  test "POST /delete finds a document whatever characters its name has", %{content: content} do
    for name <- @odd_names, do: File.write!(Path.join(content, name <> ".md"), name)
    conn = request(:post, "/delete", Jason.encode!(%{delete: @odd_names}))

    assert conn.resp_body == "removed #{length(@odd_names)}\n"
    assert File.ls!(content) == []
  end

  test "POST /delete never deletes from a collapsed directory", %{plans: plans} do
    File.write!(Path.join(plans, "plan.md"), "a plan")

    assert request(:post, "/delete", ~s({"delete": ["plan"]})).resp_body == "removed 0\n"
    assert File.ls!(plans) == ["plan.md"]
  end

  test "POST /push refuses a tab name the viewer could never show", %{content: content} do
    for query <- ["tab=", "tab=%2F", "tab=.hidden", "tab=..", "tab[]=list", "tab[a]=map"] do
      assert {query, request(:post, "/push?" <> query, "text").status} == {query, 400}
    end

    assert File.ls!(content) == []
  end

  test "POST /push without a tab writes push.md", %{content: content} do
    assert request(:post, "/push", "text").status == 200
    assert File.ls!(content) == ["push.md"]
  end

  test "POST /delete refuses a malformed request", %{content: content} do
    File.write!(Path.join(content, "x.md"), "x")

    for body <- ["", "not json", "[]", "{}", ~s({"delete": "x"}), ~s({"delete": ["x", 1]})] do
      assert {body, request(:post, "/delete", body).status} == {body, 400}
    end

    assert File.ls!(content) == ["x.md"]
  end

  defp tick(document, task, checked \\ true) do
    request(:post, "/tick", Jason.encode!(%{document: document, task: task, checked: checked}))
  end

  defp task_of(path) do
    [_, task] = Regex.run(~r/data-task="([^"]+)"/, Claudeview.Render.to_html(path))
    task
  end

  test "POST /tick sets the checkbox and shows it at once", %{content: content} do
    path = Path.join(content, "på~main~tasks.md")
    File.write!(path, "- [ ] step\n")
    on_exit(fn -> Store.drop("på~main~tasks") end)

    assert tick("på~main~tasks", task_of(path)).status == 204
    assert File.read!(path) == "- [x] step\n"
    assert Store.snapshot()["på~main~tasks"].html =~ "checked"
  end

  test "POST /tick explains why it did nothing", %{content: content, secret: secret} do
    path = Path.join(content, "tasks.md")
    File.write!(path, "- [ ] step\n")
    File.write!(secret, "- [ ] step\n")
    task = task_of(path)

    for body <- ["", "[]", "{}", ~s({"document": 1, "task": "3:a", "checked": true})] do
      assert {body, request(:post, "/tick", body).status} == {body, 400}
    end

    assert tick("tasks", "nonsense").status == 400
    assert tick("tasks", task, "yes").status == 400
    assert tick("missing", task).status == 404
    assert tick("../secret", task).status == 404
    assert post_from("https://evil.example", "/tick", "{}").status == 403

    File.chmod!(path, 0o444)
    assert tick("tasks", task).status == 403
    assert File.read!(path) == "- [ ] step\n"
    File.chmod!(path, 0o644)

    File.write!(path, "- [ ] another step\n")
    assert tick("tasks", task).status == 409
    assert Enum.map([path, secret], &(File.read!(&1) =~ "[x]")) == [false, false]
  end

  test "a body over 8 MB is refused with 413", %{content: content} do
    huge = String.duplicate("x", 9_000_000)

    assert request(:post, "/push?tab=huge", huge).status == 413
    assert request(:post, "/delete", huge).status == 413
    assert File.ls!(content) == []
  end

  # A POST as a browser sends it, naming the site whose page made the request. Plug
  # does not let a test put a `Host` header, so the headers are set directly.
  defp post_from(origin, path, body) do
    conn = conn(:post, path, body)
    headers = [{"host", "localhost:4790"}, {"origin", origin}]
    Router.call(%{conn | req_headers: headers}, Router.init([]))
  end

  test "a POST is refused when another site's page makes it", %{content: content} do
    for origin <- ["https://evil.example", "http://localhost:3000", "http://localhost", "null"] do
      assert {origin, post_from(origin, "/push?tab=x", "x").status} == {origin, 403}
      assert {origin, post_from(origin, "/delete", "{}").status} == {origin, 403}
    end

    assert File.ls!(content) == []
    assert post_from("http://localhost:4790", "/push?tab=x", "x").status == 200
  end

  test "every response forbids inline scripts and content sniffing", %{content: content} do
    File.write!(Path.join(content, "drawing.svg"), "<svg/>")

    for path <- ["/", "/content", "/media/drawing.svg", "/nowhere"] do
      conn = request(:get, path)
      assert [policy] = Plug.Conn.get_resp_header(conn, "content-security-policy")
      assert policy =~ "script-src 'self';"
      assert Plug.Conn.get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    end
  end

  test "an unknown route answers 404" do
    assert request(:get, "/nowhere").status == 404
  end
end
