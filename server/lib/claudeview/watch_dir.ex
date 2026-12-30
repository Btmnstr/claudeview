defmodule Claudeview.WatchDir do
  @moduledoc """
  What a watched directory is: the `WATCH_DIR` specs, the documents a directory
  holds and the file behind a tab name.

  A spec is `{dir, nil}` for a plain directory, where every `*.md` is a tab of its
  own, or `{dir, tab}` for a collapsed one, where a single tab shows the newest
  file. Everything here only reads the disk; `Claudeview.Watcher` does the polling
  and `Claudeview.Gc` the deleting.
  """

  alias Claudeview.Config

  @type spec :: {Path.t(), String.t() | nil}

  @typedoc """
  What tells one version of a file from the next. POSIX mtime is
  seconds-resolution, so a rewrite in the same second shares it; the size closes
  that gap and keeps such an edit from being skipped as unchanged.
  """
  @type stamp :: {mtime :: integer(), size :: non_neg_integer()}

  @doc "The configured directories, in order."
  @spec specs() :: [spec()]
  def specs, do: parse_specs(Config.watch_dir())

  @doc """
  Parse a colon-separated `WATCH_DIR` into specs. Each entry is `DIR` (one tab per
  file) or `DIR=TAB` (the directory collapsed to a single tab).
  """
  @spec parse_specs(String.t()) :: [spec()]
  def parse_specs(watch_dir) do
    watch_dir
    |> String.split(":", trim: true)
    |> Enum.map(fn entry ->
      case String.split(entry, "=", parts: 2) do
        [dir] -> {dir, nil}
        [dir, tab] -> {dir, tab}
      end
    end)
  end

  @doc """
  Where an HTTP push lands: the first directory, the same one the file-delivery
  hook writes to.
  """
  @spec push_dir() :: Path.t()
  def push_dir do
    [{dir, _tab} | _] = specs()
    dir
  end

  @doc """
  Every `*.md` in `dir` with its stamp. A file that cannot be read — a dangling
  symlink, or one deleted since the listing — is left out.
  """
  @spec documents(Path.t()) :: [{Path.t(), stamp()}]
  def documents(dir) do
    for path <- Path.wildcard(Path.join(dir, "*.md")),
        {:ok, %File.Stat{mtime: mtime, size: size}} <- [File.stat(path, time: :posix)] do
      {path, {mtime, size}}
    end
  end

  @doc "The newest document in `dir` — the one a collapsed tab shows — or nil."
  @spec newest(Path.t()) :: {Path.t(), stamp()} | nil
  def newest(dir) do
    dir
    |> documents()
    |> Enum.max_by(fn {_path, {mtime, _size}} -> mtime end, fn -> nil end)
  end

  @doc "The file whose content the tab `name` shows, or nil when there is none."
  @spec find_document(String.t()) :: Path.t() | nil
  def find_document(name) do
    Enum.find_value(specs(), fn
      {dir, nil} -> file_in(dir, name <> ".md")
      {dir, ^name} -> newest_path(dir)
      {_dir, _tab} -> nil
    end)
  end

  @doc """
  Host-facing description of each watched directory, for the viewer's header. The
  container only knows `/content`, so `CLAUDEVIEW_LABEL` names the first plain
  directory; a collapsed one shows "<tab> tab" instead of its opaque path.
  """
  @spec labels() :: [String.t()]
  def labels do
    specs = specs()
    labelled = Enum.find(specs, fn {_dir, tab} -> is_nil(tab) end)

    Enum.map(specs, fn
      ^labelled -> Config.label() || elem(labelled, 0)
      {dir, nil} -> dir
      {_dir, tab} -> "#{tab} tab"
    end)
  end

  @doc "The first file called `name` in any watched directory, or nil."
  @spec find_file(String.t()) :: Path.t() | nil
  def find_file(name) do
    Enum.find_value(specs(), fn {dir, _tab} -> file_in(dir, name) end)
  end

  @doc """
  The file called `name` directly in `dir`, or nil. Names come from requests, so
  anything but a plain file name is refused: it could lead out of the directory.
  """
  @spec file_in(Path.t(), String.t()) :: Path.t() | nil
  def file_in(dir, name) do
    path = Path.join(dir, name)
    if Path.basename(name) == name and File.regular?(path), do: path
  end

  defp newest_path(dir) do
    case newest(dir) do
      nil -> nil
      {path, _stamp} -> path
    end
  end
end
