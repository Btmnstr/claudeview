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

  defp watch(spec) do
    previous = System.fetch_env!("WATCH_DIR")
    System.put_env("WATCH_DIR", spec)
    on_exit(fn -> System.put_env("WATCH_DIR", previous) end)
  end

  defp request(method, path, body \\ nil) do
    method |> conn(path, body) |> Router.call(Router.init([]))
  end

  test "GET /content lists the tabs and focuses the newest" do
    # Far-future mtimes, so these outrank whatever other tests left in the Store.
    Store.put("route~main~older", "<p>older</p>", 9_000_000_001)
    Store.put("route~main~newer", "<p>newer</p>", 9_000_000_002)

    on_exit(fn -> Enum.each(["route~main~older", "route~main~newer"], &Store.drop/1) end)

    conn = request(:get, "/content")
    body = Jason.decode!(conn.resp_body)

    assert conn.status == 200
    assert body["focus"] == "route~main~newer"

    assert %{"name" => "route~main~newer", "html" => "<p>newer</p>", "mtime" => 9_000_000_002} in body[
             "tabs"
           ]

    assert List.last(body["watching"]) == "plan tab"
  end

  test "GET /download returns a document's Markdown as an attachment", %{content: content} do
    File.write!(Path.join(content, "a~b~doc.md"), "# Hi")
    conn = request(:get, "/download/a~b~doc")

    assert conn.status == 200
    assert conn.resp_body == "# Hi"

    assert Plug.Conn.get_resp_header(conn, "content-disposition") ==
             [~s(attachment; filename="a~b~doc.md")]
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

  test "GET /media serves an image, but nothing outside the directory", %{content: content} do
    watch(content)
    File.write!(Path.join(content, "pic.png"), "png")
    conn = request(:get, "/media/pic.png")

    assert conn.status == 200
    assert ["image/png" <> _] = Plug.Conn.get_resp_header(conn, "content-type")
    assert request(:get, "/media/..%2Fsecret.md").status == 404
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

  test "POST /clear-old removes exactly the named documents", %{content: content, secret: secret} do
    for name <- ["stale", "kept"], do: File.write!(Path.join(content, name <> ".md"), name)
    body = Jason.encode!(%{delete: ["stale", "missing", "../secret"], keep: 10})
    conn = request(:post, "/clear-old", body)

    assert conn.status == 200
    assert conn.resp_body == "removed 1\n"
    assert File.ls!(content) == ["kept.md"]
    assert File.exists?(secret)
  end

  test "an unknown route answers 404" do
    assert request(:get, "/nowhere").status == 404
  end
end
