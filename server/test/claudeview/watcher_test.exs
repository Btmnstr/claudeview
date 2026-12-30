defmodule Claudeview.WatcherTest do
  @moduledoc "Exercises how a watched directory is mirrored into the Store."

  use ExUnit.Case, async: false

  alias Claudeview.{Store, Watcher}

  setup {Claudeview.ScratchDir, :create}

  # A watcher of our own, polling only when told to: the interval outlasts any run.
  defp watch(dir, opts \\ []) do
    start_supervised!({Watcher, [watch_dir: dir, poll_ms: 60_000] ++ opts})
  end

  # The watcher handles messages in order, so the state call returns only once the
  # poll before it has finished; `Store.snapshot/0` then flushes its casts.
  defp poll(watcher) do
    send(watcher, :poll)
    :sys.get_state(watcher)
    Store.snapshot()
  end

  defp write(dir, name, text, mtime \\ 1000) do
    path = Path.join(dir, name <> ".md")
    File.write!(path, text)
    File.touch!(path, mtime)
    path
  end

  test "parse_specs/1 reads plain and collapsed directories" do
    assert Watcher.parse_specs("/content") == [{"/content", nil}]

    assert Watcher.parse_specs("/content:/plans=plan") ==
             [{"/content", nil}, {"/plans", "plan"}]
  end

  test "files already present are shown at start", %{tmp_dir: dir} do
    write(dir, "watch~start~doc", "hello")
    watch(dir)

    assert %{html: html, mtime: 1000} = Store.snapshot()["watch~start~doc"]
    assert html =~ "hello"
  end

  test "a tab follows its file as it is added, changed and removed", %{tmp_dir: dir} do
    tab = "watch~life~doc"
    watcher = watch(dir)
    refute Map.has_key?(poll(watcher), tab)

    path = write(dir, tab, "first")
    assert poll(watcher)[tab].html =~ "first"

    write(dir, tab, "second", 1001)
    assert poll(watcher)[tab].html =~ "second"

    File.rm!(path)
    refute Map.has_key?(poll(watcher), tab)
  end

  test "a rewrite within the same second is noticed by its size", %{tmp_dir: dir} do
    tab = "watch~size~doc"
    write(dir, tab, "short")
    watcher = watch(dir)

    write(dir, tab, "rather longer")
    assert poll(watcher)[tab].html =~ "rather longer"
  end

  test "a file that cannot be read is ignored in both modes", %{tmp_dir: dir} do
    write(dir, "watch~readable~doc", "hello")
    File.ln_s!(Path.join(dir, "gone"), Path.join(dir, "watch~dangling~doc.md"))
    start_supervised!({Watcher, watch_dir: dir, poll_ms: 60_000}, id: :per_file)
    start_supervised!({Watcher, watch_dir: dir, tab: "watch-dangling", poll_ms: 60_000}, id: :one)

    tabs = Store.snapshot()
    assert Map.has_key?(tabs, "watch~readable~doc")
    refute Map.has_key?(tabs, "watch~dangling~doc")
    assert tabs["watch-dangling"].html =~ "hello"
  end

  test "a collapsed directory shows only its newest file", %{tmp_dir: dir} do
    tab = "watch-collapsed"
    write(dir, "old", "old plan", 1000)
    newest = write(dir, "new", "new plan", 2000)
    watcher = watch(dir, tab: tab)

    tabs = Store.snapshot()
    assert tabs[tab].html =~ "new plan"
    refute Map.has_key?(tabs, "old")

    File.rm!(newest)
    assert poll(watcher)[tab].html =~ "old plan"

    File.rm!(Path.join(dir, "old.md"))
    refute Map.has_key?(poll(watcher), tab)
  end
end
