defmodule Claudeview.Gc do
  @moduledoc """
  The filesystem side of "Clear old": delete the named documents and their images.

  An image belongs to the document it is named after: `<document>~<what>.png`.

  This is pure disk work — no Store, no HTTP — so the caller wires the
  in-memory drop and the response while this stays trivial to test against a temp
  directory. The viewer decides *what* is stale (it alone knows the grouping and
  which documents are starred); this only carries out the removal.
  """

  require Logger

  alias Claudeview.WatchDir

  # The document is everything before the last "~".
  @owned_image ~r/^(.+)~[^~]+\.(png|jpe?g|gif|webp|svg)$/is

  @doc """
  Delete `<dir>/<name>.md` for each name, from whichever of `dirs` holds it, along
  with its images, and return the names actually removed. A name with no matching file is skipped; a file
  that cannot be deleted is logged.
  """
  @spec remove([String.t()], [Path.t()]) :: [String.t()]
  def remove(names, dirs), do: Enum.filter(names, &remove_one(&1, dirs))

  defp remove_one(name, dirs) do
    case Enum.find_value(dirs, &WatchDir.file_in(&1, name <> ".md")) do
      nil -> false
      path -> delete_with_images(path, name)
    end
  end

  # An image that cannot be deleted is only logged: its document is gone all the same.
  defp delete_with_images(path, name) do
    deleted = delete(path)
    if deleted, do: path |> Path.dirname() |> images_of(name) |> Enum.each(&delete/1)
    deleted
  end

  defp images_of(dir, name) do
    for file <- File.ls!(dir),
        [_file, ^name, _type] <- [Regex.run(@owned_image, file)],
        do: Path.join(dir, file)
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
