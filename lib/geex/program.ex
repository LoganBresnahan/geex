defmodule Geex.Program do
  @moduledoc """
  Starts a program. Every one that geex runs is started here (`test/geex/program_test.exs` reads the
  compiled code): `cmd/3` is `System.cmd/3`, and `open/2` is `Port.open/2`.

  **The VM can't start any while the folder it is in is gone**, whichever folder the program is to run in:
  both raise `:enoent`. So with geex started in a subfolder, the checkout of a branch that hasn't got that
  folder was enough, for good: no git, so nothing could be saved, no `!`, and no tree (BUG-80). When a
  start fails that way, geex leaves: for the folder it was started in, if there is one again, or for the
  nearest above it that is there. Then the program is started once more.
  """

  @doc "`System.cmd/3`."
  @spec cmd(String.t(), [String.t()], keyword()) :: {Collectable.t(), non_neg_integer()}
  def cmd(program, args, opts \\ []), do: start(fn -> System.cmd(program, args, opts) end)

  @doc "`Port.open/2`. The port is the caller's."
  @spec open({:spawn_executable, Path.t()}, list()) :: port()
  def open(name, opts), do: start(fn -> Port.open(name, opts) end)

  # A program that isn't there is `:enoent` too, and is again. Asking first which of the two it is would
  # miss the folder that another start has just left.
  defp start(run) do
    run.()
  rescue
    error in ErlangError ->
      if error.original != :enoent, do: reraise(error, __STACKTRACE__)
      leave_gone()
      run.()
  end

  @doc """
  Leaves the folder geex is in, if that is gone. For a program that a library starts in a process of its
  own.
  """
  @spec leave_gone() :: :ok
  def leave_gone do
    # The shell geex was started from says where that was; the VM can't any more.
    if match?({:error, _}, Geex.Disk.cwd()), do: leave(System.get_env("PWD", "/")), else: :ok
  end

  defp leave("/" <> _ = dir) do
    if Geex.Disk.cd(dir) == :ok or dir == "/", do: :ok, else: dir |> Path.dirname() |> leave()
  end

  defp leave(_not_a_path), do: leave("/")
end
