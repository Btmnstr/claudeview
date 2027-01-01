defmodule Claudeview.Router do
  @moduledoc """
  The HTTP surface, a `Plug.Router`: the viewer and its static assets, the JSON
  content snapshot, the SSE stream and the push endpoint.

  Most routes (`/`, `/assets`, `/media`, `/download`, `/content`, `/push`,
  `/tick`, `/delete`) build one response and return. `/events` is the exception: it
  opens a chunked response and then *stays* in a receive loop (`sse_loop/1` ↔ `send_chunk/2`), forwarding a chunk
  whenever the Store signals `:changed` — and a keep-alive comment otherwise — for
  the life of the connection. `/content` reports the newest-modified tab as the
  focus; the viewer honours or overrides it per its pin state.
  """

  use Plug.Router

  alias Claudeview.{Render, Store, TaskList, WatchDir}

  # What a page from this server may load. Documents carry authored SVG, so scripts
  # come only from our own files, never inline. Diagrams do rely on inline styles,
  # and a document may show an image from anywhere.
  @content_security_policy Enum.join(
                             [
                               "default-src 'self'",
                               "script-src 'self'",
                               "style-src 'self' 'unsafe-inline'",
                               "img-src 'self' data: http: https:",
                               "object-src 'none'",
                               "frame-src 'none'",
                               "frame-ancestors 'none'",
                               "base-uri 'none'",
                               "form-action 'none'"
                             ],
                             "; "
                           )

  plug(:secure_headers)
  plug(:refuse_other_sites)
  plug(:match)
  plug(:dispatch)

  get "/" do
    serve(conn, "index.html")
  end

  get "/assets/:name" do
    serve(conn, name)
  end

  # Images an author dropped beside their .md, referenced as ![alt](name.png).
  get "/media/:name" do
    case WatchDir.find_file(name) do
      nil -> not_found(conn)
      path -> send_static(conn, path)
    end
  end

  # Hand back a document's raw Markdown as a download. The tab name resolves to a
  # real `.md` on disk (see WatchDir.find_document/1); the browser's same-origin
  # `download` attribute names the saved file, and the headers make a direct hit
  # save rather than render too.
  get "/download/:name" do
    case WatchDir.find_document(name) do
      nil ->
        not_found(conn)

      path ->
        conn
        |> put_resp_content_type("text/markdown")
        |> put_resp_header("content-disposition", attachment(name <> ".md"))
        |> send_file(200, path)
    end
  end

  get "/content" do
    tabs =
      Store.snapshot()
      |> Enum.map(fn {name, t} ->
        %{name: name, path: WatchDir.usable_path(t.path), html: t.html, mtime: t.mtime}
      end)
      |> Enum.sort_by(& &1.mtime)

    focus =
      case List.last(tabs) do
        nil -> nil
        tab -> tab.name
      end

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(200, Jason.encode!(%{tabs: tabs, focus: focus, watching: WatchDir.labels()}))
  end

  get "/events" do
    Store.subscribe()

    conn
    |> put_resp_header("content-type", "text/event-stream")
    |> put_resp_header("cache-control", "no-cache")
    |> send_chunked(200)
    # Sync immediately: every (re)connect makes the viewer refetch fresh content.
    |> send_chunk("data: changed\n\n")
  end

  post "/push" do
    conn = fetch_query_params(conn)

    with {:ok, tab} <- pushed_tab(conn),
         {:ok, body, conn} <- read_whole_body(conn) do
      dir = WatchDir.push_dir()
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, tab <> ".md"), body)
      send_resp(conn, 200, "ok\n")
    else
      {:refuse, conn, status, reason} -> send_resp(conn, status, reason)
    end
  end

  # Delete documents. The viewer, which alone knows the grouping and which documents
  # are starred, sends the exact list. Body: {"delete": [names]}.
  post "/delete" do
    with {:ok, body, conn} <- read_whole_body(conn),
         {:ok, names} <- names_to_delete(conn, body) do
      send_resp(conn, 200, "removed #{delete_documents(names)}\n")
    else
      {:refuse, conn, status, reason} -> send_resp(conn, status, reason)
    end
  end

  # Set one checkbox in a document's file. Body: {"document": name, "task": the
  # checkbox's `data-task`, "checked": the state wanted}.
  post "/tick" do
    with {:ok, body, conn} <- read_whole_body(conn),
         {:ok, name, task, checked?} <- wanted_tick(conn, body) do
      case WatchDir.find_document(name) do
        nil -> not_found(conn)
        path -> tick(conn, name, path, task, checked?)
      end
    else
      {:refuse, conn, status, reason} -> send_resp(conn, status, reason)
    end
  end

  match _ do
    not_found(conn)
  end

  # Access. There is no login: whoever can reach the port may read and write, so
  # these only stop a web page from using the reader's browser to get in.

  defp secure_headers(conn, _opts) do
    merge_resp_headers(conn, [
      {"content-security-policy", @content_security_policy},
      {"x-content-type-options", "nosniff"}
    ])
  end

  # Browsers name the page behind a POST in `Origin`; curl and the hook send none.
  defp refuse_other_sites(%Plug.Conn{method: "POST"} = conn, _opts) do
    host = get_req_header(conn, "host")

    if Enum.all?(get_req_header(conn, "origin"), &([URI.parse(&1).authority] == host)) do
      conn
    else
      conn |> send_resp(403, "cross-site request refused\n") |> halt()
    end
  end

  defp refuse_other_sites(conn, _opts), do: conn

  # Static assets

  defp serve(conn, name) do
    send_static(conn, Path.join(Claudeview.Config.web_dir(), Path.basename(name)))
  end

  # Serve a file under its content type, or 404 when it is absent. The two static
  # routes — assets from web_dir, author images from the watch dir — differ only
  # in how they build `path`, so the send/404 shape lives here once.
  defp send_static(conn, path) do
    if File.regular?(path) do
      conn
      |> put_resp_content_type(content_type(path))
      |> send_file(200, path)
    else
      not_found(conn)
    end
  end

  defp not_found(conn), do: send_resp(conn, 404, "not found\n")

  # `filename*` carries the exact name (RFC 6266); the plain `filename` is the
  # ASCII stand-in for clients that do not know it.
  defp attachment(filename) do
    exact = URI.encode(filename, &URI.char_unreserved?/1)
    ~s(attachment; filename="#{safe_name(filename)}"; filename*=UTF-8''#{exact})
  end

  # Request validation. Each step yields what it found, or the refusal to send. A
  # refusal carries the conn, which remembers how much of the body has been read.

  @typep refusal :: {:refuse, Plug.Conn.t(), status :: 400 | 413, reason :: String.t()}

  # Up to `read_body/1`'s own limit of 8 MB, far beyond any document worth reading.
  @spec read_whole_body(Plug.Conn.t()) :: {:ok, binary(), Plug.Conn.t()} | refusal()
  defp read_whole_body(conn) do
    case read_body(conn) do
      {:ok, body, conn} -> {:ok, body, conn}
      {:more, _partial, conn} -> {:refuse, conn, 413, "body too large\n"}
      {:error, _reason} -> {:refuse, conn, 400, "could not read the body\n"}
    end
  end

  # A dotted name is refused because the watcher would never show it.
  @spec pushed_tab(Plug.Conn.t()) :: {:ok, String.t()} | refusal()
  defp pushed_tab(conn) do
    with name when is_binary(name) <- Map.get(conn.query_params, "tab", "push"),
         tab when tab != "" <- safe_name(name),
         false <- String.starts_with?(tab, ".") do
      {:ok, tab}
    else
      _ -> {:refuse, conn, 400, "tab must be a name that does not start with a dot\n"}
    end
  end

  @spec names_to_delete(Plug.Conn.t(), binary()) :: {:ok, [String.t()]} | refusal()
  defp names_to_delete(conn, body) do
    with {:ok, %{"delete" => names}} when is_list(names) <- Jason.decode(body),
         true <- Enum.all?(names, &is_binary/1) do
      {:ok, names}
    else
      _ -> {:refuse, conn, 400, ~s(expected {"delete": [names]}\n)}
    end
  end

  @spec wanted_tick(Plug.Conn.t(), binary()) ::
          {:ok, String.t(), String.t(), boolean()} | refusal()
  defp wanted_tick(conn, body) do
    with {:ok, %{"document" => name, "task" => task, "checked" => checked?}} <-
           Jason.decode(body),
         true <- is_binary(name) and is_binary(task) and is_boolean(checked?) do
      {:ok, name, task, checked?}
    else
      _ -> {:refuse, conn, 400, ~s(expected {"document": name, "task": task, "checked": bool}\n)}
    end
  end

  # The watcher would show the tick on its next poll. Storing it before answering
  # means no viewer is handed the document without a tick already confirmed.
  defp tick(conn, name, path, task, checked?) do
    case TaskList.tick(path, task, checked?) do
      :ok ->
        Store.put(name, path, Render.to_html(path), File.stat!(path, time: :posix).mtime)
        send_resp(conn, 204, "")

      {:error, :malformed} ->
        send_resp(conn, 400, "not a task\n")

      {:error, :read_only} ->
        send_resp(conn, 403, "the document is read-only\n")

      {:error, :changed} ->
        send_resp(conn, 409, "the document has changed\n")
    end
  end

  # Delete the named tabs' files and return how many went. Only plain directories
  # are touched: a collapsed one belongs to somebody else, and its tab hides all but
  # the newest file. The watcher would drop the tabs on its next poll; doing it here
  # makes them disappear from the viewer at once.
  defp delete_documents(names) do
    plain_dirs = for {dir, nil} <- WatchDir.specs(), do: dir
    removed = Claudeview.Gc.remove(names, plain_dirs)
    Enum.each(removed, &Store.drop/1)
    length(removed)
  end

  @content_types %{
    ".html" => "text/html",
    ".js" => "text/javascript",
    ".css" => "text/css",
    ".woff2" => "font/woff2",
    ".png" => "image/png",
    ".jpg" => "image/jpeg",
    ".jpeg" => "image/jpeg",
    ".gif" => "image/gif",
    ".webp" => "image/webp",
    ".svg" => "image/svg+xml"
  }

  @spec content_type(Path.t()) :: String.t()
  defp content_type(path) do
    ext = path |> Path.extname() |> String.downcase()
    Map.get(@content_types, ext, "application/octet-stream")
  end

  # The file name for a pushed tab. Only names being created pass through here;
  # an existing file is looked up by the name it has.
  #
  # `~` is kept: it is the reserved session/doc delimiter in tab names, and the
  # local and HTTP push paths must agree on it or a remote push would be mangled.
  @spec safe_name(String.t()) :: String.t()
  defp safe_name(name) do
    name |> Path.basename() |> String.replace(~r/[^A-Za-z0-9_.~-]/, "_")
  end

  # How long the stream waits after a change for more to join it. Documents written
  # together arrive one render apart, and every ping costs a full `/content` fetch.
  @burst_ms 100

  # Server-Sent Events: block until the store signals a change, then ping the
  # client. A comment line every 20s keeps proxies from closing an idle stream.
  @spec sse_loop(Plug.Conn.t()) :: Plug.Conn.t()
  defp sse_loop(conn) do
    receive do
      :changed ->
        Process.sleep(@burst_ms)
        drop_queued_changes()
        send_chunk(conn, "data: changed\n\n")
    after
      20_000 -> send_chunk(conn, ": ping\n\n")
    end
  end

  # The ping about to be sent covers them: the fetch it causes sees them all.
  defp drop_queued_changes do
    receive do
      :changed -> drop_queued_changes()
    after
      0 -> :ok
    end
  end

  # Write one chunk, then re-enter `sse_loop/1` to await the next: the two
  # mutually recurse to stream for the connection's life. A write error means the
  # client hung up, which ends the recursion and lets the request finish.
  @spec send_chunk(Plug.Conn.t(), iodata()) :: Plug.Conn.t()
  defp send_chunk(conn, data) do
    case chunk(conn, data) do
      {:ok, conn} -> sse_loop(conn)
      {:error, _} -> conn
    end
  end
end
