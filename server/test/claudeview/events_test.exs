defmodule Claudeview.EventsTest do
  @moduledoc "Exercises the `/events` stream of the running server, over a real connection."

  use ExUnit.Case, async: false

  alias Claudeview.Store

  @tab "events~main~doc"
  @path "/home/me/docs/events~main~doc.md"

  # Longer than the stream waits to merge a burst, so silence means it is done.
  @quiet_ms 400

  setup do
    on_exit(fn -> Store.drop(@tab) end)
    %{stream: open_stream()}
  end

  test "connecting pings at once", %{stream: stream} do
    assert {:ok, data} = :gen_tcp.recv(stream, 0, 1_000)
    assert data =~ "200 OK"
    assert pings(data <> read_until_quiet(stream)) >= 1
  end

  test "a burst of changes causes one ping, and a later change its own", %{stream: stream} do
    read_until_quiet(stream)

    # Spaced like documents that take a moment each to render.
    for n <- 1..5 do
      Store.put(@tab, @path, "version #{n}", n)
      Process.sleep(15)
    end

    assert pings(read_until_quiet(stream)) == 1

    Store.put(@tab, @path, "version 6", 6)
    assert pings(read_until_quiet(stream)) == 1
  end

  defp open_stream do
    {:ok, stream} = :gen_tcp.connect(~c"localhost", server_port(), [:binary, active: false])
    :ok = :gen_tcp.send(stream, "GET /events HTTP/1.1\r\nhost: localhost\r\n\r\n")
    stream
  end

  # The test run lets the system choose the port, so ask the server which it got.
  defp server_port do
    children = Supervisor.which_children(Claudeview.Supervisor)
    {_id, server, _type, _modules} = Enum.find(children, &match?({{Bandit, _}, _, _, _}, &1))
    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    port
  end

  defp read_until_quiet(stream, seen \\ "") do
    case :gen_tcp.recv(stream, 0, @quiet_ms) do
      {:ok, data} -> read_until_quiet(stream, seen <> data)
      {:error, :timeout} -> seen
    end
  end

  defp pings(data), do: length(String.split(data, "data: changed")) - 1
end
