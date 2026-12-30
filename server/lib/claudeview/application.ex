defmodule Claudeview.Application do
  @moduledoc "Supervises the content store, the directory watcher and the web server."

  use Application
  require Logger

  # How long a stopping web server waits for open requests. Every connected viewer
  # holds an SSE stream that never ends on its own, so the default of 15 s would
  # always be spent in full, delaying both a recovery and a container stop.
  @shutdown_ms 1_000

  @impl true
  def start(_type, _args) do
    alias Claudeview.Config

    port = Config.port()
    watch_dir = Config.watch_dir()
    poll_ms = Config.poll_ms()

    children =
      [
        {Claudeview.Store,
         join_window_s: Config.join_window_s(), join_pattern: Config.join_pattern()}
      ] ++
        watchers(watch_dir, poll_ms) ++
        [
          {Bandit,
           plug: Claudeview.Router,
           port: port,
           thousand_island_options: [shutdown_timeout: @shutdown_ms]}
        ]

    Logger.info("ClaudeView on :#{port}, watching #{watch_dir} every #{poll_ms}ms")

    # The children depend on the ones before them. A restarted Store is empty and
    # has no subscribers, so the watchers must rescan and the viewers reconnect.
    Supervisor.start_link(children, strategy: :rest_for_one, name: Claudeview.Supervisor)
  end

  # One watcher per `WATCH_DIR` spec (colon-separated, each `DIR` or `DIR=TAB`).
  # They share the module, so each child needs a distinct supervisor id; `Watcher`
  # no longer registers a fixed process name, so several can run side by side.
  defp watchers(watch_dir, poll_ms) do
    watch_dir
    |> Claudeview.WatchDir.parse_specs()
    |> Enum.with_index()
    |> Enum.map(fn {{dir, tab}, i} ->
      Supervisor.child_spec(
        {Claudeview.Watcher, watch_dir: dir, tab: tab, poll_ms: poll_ms},
        id: {Claudeview.Watcher, i}
      )
    end)
  end
end
