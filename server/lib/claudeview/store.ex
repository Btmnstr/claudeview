defmodule Claudeview.Store do
  @moduledoc """
  Holds the rendered content of every tab and the set of SSE subscribers.

  A tab is `%{html: String.t(), mtime: integer()}` keyed by name. Any change
  broadcasts `:changed` to every subscribed process, which is all the viewer
  needs to know it should re-fetch `/content`.
  """

  use GenServer

  @typedoc "A rendered tab: its HTML and the mtime of the file it came from."
  @type tab :: %{html: String.t(), mtime: integer()}

  # Public API

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Store `html` (rendered from a file of the given `mtime`) under tab `tab`."
  @spec put(String.t(), String.t(), integer()) :: :ok
  def put(tab, html, mtime), do: GenServer.cast(__MODULE__, {:put, tab, html, mtime})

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
  def handle_cast({:put, tab, html, mtime}, state) do
    {:noreply, update_tabs(state, Map.put(state.tabs, tab, %{html: html, mtime: mtime}))}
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

  # Every signal makes each viewer fetch everything again, so no change, no signal.
  defp update_tabs(%{tabs: tabs} = state, tabs), do: state

  defp update_tabs(state, tabs) do
    Enum.each(state.subs, &send(&1, :changed))
    %{state | tabs: tabs}
  end
end
