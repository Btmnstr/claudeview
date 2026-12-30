# Everything a test run writes lives under one scratch directory in the system's
# temp dir. ExUnit's own `:tmp_dir` would put it in the working tree, and on an NFS
# checkout a file created right after a listing can stay missing from the next ones.
root = Path.join(System.tmp_dir!(), "claudeview-test-#{System.pid()}")

defmodule Claudeview.ScratchDir do
  @moduledoc "Gives each test an empty directory: `setup {Claudeview.ScratchDir, :create}`."

  @root root

  @spec create(map()) :: {:ok, tmp_dir: Path.t()}
  def create(_context) do
    dir = Path.join(@root, "test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    {:ok, tmp_dir: dir}
  end
end

# A free port and watched directories of our own, so the run neither meets a
# running viewer on 4790 nor shows the default `content/`. The app reads these as
# it starts, which is why mix.exs runs `test` with --no-start.
System.put_env(%{
  "PORT" => "0",
  "POLL_MS" => "50",
  "WATCH_DIR" => "#{root}/content:#{root}/plans=plan"
})

{:ok, _} = Application.ensure_all_started(:claudeview)

ExUnit.after_suite(fn _ -> File.rm_rf!(root) end)
ExUnit.start()
