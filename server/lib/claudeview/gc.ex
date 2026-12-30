defmodule Claudeview.Gc do
  @moduledoc """
  The filesystem side of "Clear old": delete the named documents.

  This is pure disk work — no Store, no HTTP — so the caller wires the
  in-memory drop and the response while this stays trivial to test against a temp
  directory. The viewer decides *what* is stale (it alone knows the grouping and
  which documents are starred); this only carries out the removal.
  """

  require Logger

  alias Claudeview.WatchDir

  @doc """
  Delete `<dir>/<name>.md` for each name, from whichever of `dirs` holds it, and
  return the names actually removed. A name with no matching file is skipped; a file
  that cannot be deleted is logged.
  """
  @spec remove([String.t()], [Path.t()]) :: [String.t()]
  def remove(names, dirs), do: Enum.filter(names, &remove_one(&1, dirs))

  defp remove_one(name, dirs) do
    case Enum.find_value(dirs, &WatchDir.file_in(&1, name <> ".md")) do
      nil -> false
      path -> delete(path)
    end
  end

  defp delete(path) do
    case File.rm(path) do
      :ok ->
        true

      {:error, reason} ->
        Logger.warning("Could not delete #{path}: #{:file.format_error(reason)}")
        false
    end
  end
end
