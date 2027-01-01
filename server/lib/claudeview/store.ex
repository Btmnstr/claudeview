defmodule Claudeview.Store do
  @moduledoc """
  Holds the rendered content of every tab and the set of SSE subscribers.

  A tab is keyed by name, and keeps the path of the file it was rendered from: a
  collapsed tab's name does not tell which file is on screen. Any change
  broadcasts `:changed` to every subscribed process, which is all the viewer
  needs to know it should re-fetch `/content`.

  The viewer takes a newer `mtime` for new content: it may switch to the document or
  mark it. Ticking a checkbox is not that, so a tab whose ticks alone changed keeps
  its `mtime`, although the file has a later one.
  """

  use GenServer

  alias Claudeview.TaskList

  @typedoc "A rendered tab: its file, its HTML and the file's mtime when that was last news."
  @type tab :: %{path: Path.t(), html: String.t(), mtime: integer()}

  # Public API

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Store `html` (rendered from the file at `path`, of the given `mtime`) under tab `tab`."
  @spec put(String.t(), Path.t(), String.t(), integer()) :: :ok
  def put(tab, path, html, mtime) do
    GenServer.cast(__MODULE__, {:put, tab, path, html, mtime})
  end

  @doc "Forget a tab whose file has vanished."
  @spec drop(String.t()) :: :ok
  def drop(tab), do: GenServer.cast(__MODULE__, {:drop, tab})

  @doc "Every tab's rendered content, keyed by name."
  @spec snapshot() :: %{optional(String.t()) => tab()}
  def snapshot, do: GenServer.call(__MODULE__, :snapshot)

  @doc "Subscribe the calling process; it receives a bare `:changed` on every change."
  @spec subscribe() :: :ok
  def subscribe, do: GenServer.cast(__MODULE__, {:subscribe, self()})

  # Server

  @impl true
  def init(_opts), do: {:ok, %{tabs: %{}, subs: MapSet.new()}}

  @impl true
  def handle_cast({:put, tab, path, html, mtime}, state) do
    new = %{path: path, html: html, mtime: news_mtime(state.tabs[tab], html, mtime)}
    {:noreply, update_tabs(state, Map.put(state.tabs, tab, new))}
  end

  def handle_cast({:drop, tab}, state) do
    {:noreply, update_tabs(state, Map.delete(state.tabs, tab))}
  end

  def handle_cast({:subscribe, pid}, state) do
    Process.monitor(pid)
    {:noreply, update_in(state.subs, &MapSet.put(&1, pid))}
  end

  @impl true
  def handle_call(:snapshot, _from, state), do: {:reply, state.tabs, state}

  @impl true
  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    {:noreply, update_in(state.subs, &MapSet.delete(&1, pid))}
  end

  defp news_mtime(nil, _html, mtime), do: mtime

  defp news_mtime(shown, html, mtime) do
    if TaskList.same_but_for_ticks?(shown.html, html), do: shown.mtime, else: mtime
  end

  # Every signal makes each viewer fetch everything again, so no change, no signal.
  defp update_tabs(%{tabs: tabs} = state, tabs), do: state

  defp update_tabs(state, tabs) do
    Enum.each(state.subs, &send(&1, :changed))
    %{state | tabs: tabs}
  end
end
