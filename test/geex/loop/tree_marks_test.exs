defmodule Geex.Loop.TreeMarksTest do
  # git's colours in the tree (ADR-0060), through the loop's own handle_info/2: when it asks what
  # changed, and what it does with the answer. The global Session and Renderer, and the marker's own
  # name, so not async.
  use ExUnit.Case, async: false
  @moduletag :capture_log

  alias Geex.{Edits, Loop, LoopSave, Screen, Session}
  alias Geex.Tree.{Marker, Marks}

  setup do
    dir = Path.join(System.tmp_dir!(), "geex_tree_marks_#{Geex.Fixtures.uniq()}")
    File.mkdir_p!(Path.join(dir, "lib"))
    File.write!(Path.join(dir, "a.txt"), "a\n")
    File.write!(Path.join(dir, "lib/b.txt"), "b\n")
    git(dir, ["init", "-q"])
    git(dir, ["add", "-A"])
    git(dir, ["commit", "-qm", "one"])
    Session.set_start(dir)

    on_exit(fn ->
      for %{pid: pid} <- Session.buffers(),
          do: DynamicSupervisor.terminate_child(Geex.BufferSupervisor, pid)

      Session.set_active_buffer(nil)
      File.rm_rf(dir)
    end)

    %{dir: dir}
  end

  defp git(dir, args) do
    who = ["-c", "user.name=t", "-c", "user.email=t@example.invalid"]
    {_, 0} = System.cmd("git", ["-C", dir | who ++ args], stderr_to_stdout: true)
  end

  # The marker, saying what it is asked.
  defp start_marker do
    test = self()

    read = fn root ->
      {:ok, entries} = Geex.Git.status(root)
      send(test, {:asked, root})
      {Marks.new(entries), nil}
    end

    start_supervised!({Marker, read: read, rest_ms: 0})
  end

  defp handle(state, msg) do
    {:noreply, state} = Loop.handle_info(msg, state)
    state
  end

  # The tree read, as a start or a file coming or going has it.
  defp read(state) do
    state = handle(put_in(state.tree.index, %{}), {:geex_tree_changed, Session.start().root})
    assert_receive {:geex_tree, _pid, _answer} = msg
    handle(%{state | repaint?: false}, msg)
  end

  defp marked(state) do
    assert_receive {:geex_tree_marks, _root, _marks} = msg
    handle(%{state | repaint?: false}, msg)
  end

  # Each row's path and the colour of its name, as drawn.
  defp names(state) do
    handle(state, :repaint)
    pal = state.theme.palette
    called = %{pal.changed => :changed, pal.new => :new}

    for {row, y} <- Enum.with_index(state.tree.rows, 1), into: %{} do
      cell = Screen.get_cell(Geex.Renderer.current(), 2 * row.depth + 2, y)
      {row.path, Map.get(called, cell.fg)}
    end
  end

  test "the tree says what git says once it is read, and again when a file is written to", %{
    dir: dir
  } do
    start_marker()
    File.write!(Path.join(dir, "new.txt"), "n\n")
    state = read(Loop.new_state(120, 24)) |> marked()
    assert state.repaint?
    assert names(state) == %{"lib" => nil, "a.txt" => nil, "new.txt" => :new}

    File.write!(Path.join(dir, "lib/b.txt"), "more\n")
    state = state |> handle({:geex_tree_touched, dir}) |> marked()
    assert names(state) == %{"lib" => :changed, "a.txt" => nil, "new.txt" => :new}

    # The same answer again draws nothing.
    state = %{state | repaint?: false}
    assert state |> handle({:geex_tree_touched, dir}) |> marked() == state
  end

  # As when the tree's files can't be read (ADR-0035 §1).
  test "a question that failed is said, and the tree keeps what it has", %{dir: dir} do
    start_marker()
    File.write!(Path.join(dir, "new.txt"), "n\n")
    state = read(Loop.new_state(120, 24)) |> marked()

    state = handle(%{state | repaint?: false}, {:geex_tree_marks, dir, :failed})
    assert state.repaint?
    assert state.notice =~ "git couldn't say what changed"
    assert names(state)["new.txt"] == :new
  end

  # One before 2.31 can't be told to run no filter.
  test "with no git, or one too old to ask, no name has a colour, and the log says why", %{
    dir: dir
  } do
    old = Path.join(dir, "old-git")
    File.write!(old, ~s|#!/bin/sh\nunset GIT_CONFIG_COUNT\nexec git "$@"\n|)
    File.chmod!(old, 0o755)
    on_exit(fn -> Application.delete_env(:geex, :git_executable) end)

    for {git, why} <- [{old, "git is older than 2.31"}, {"geex-test-no-such-git", "without git"}] do
      Application.put_env(:geex, :git_executable, git)
      start_supervised!(Marker)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          state = read(Loop.new_state(120, 24)) |> marked()
          assert state.notice == nil
          assert names(state) |> Map.values() |> Enum.uniq() == [nil]
        end)

      assert log =~ "geex tree: " <> why
      stop_supervised!(Marker)
    end
  end

  # In a tree with too many folders to watch, nothing else says so, nor in the two after this.
  test "a file you have open that changed on disk asks", %{dir: dir} do
    {:ok, pid} = Session.open_file(Path.join(dir, "a.txt"))
    state = read(Loop.new_state(120, 24)) |> handle({:geex_active_buffer, pid})
    start_marker()

    # As reconcile has the buffer say it.
    File.write!(Path.join(dir, "a.txt"), "more\n")
    state = state |> handle({:geex_buffer_behind, pid, true}) |> marked()
    assert names(state) == %{"lib" => nil, "a.txt" => :changed}
  end

  # What an agent's hook has geex know of, the edits list says: that file needn't be open.
  test "an agent's write asks", %{dir: dir} do
    state = read(Loop.new_state(120, 24))
    start_marker()
    Edits.subscribe(self())

    path = Path.join(dir, "lib/b.txt")
    File.write!(path, "more\n")
    who = %{harness: "claude-code", session: "s", turn: nil, tool_use: "t"}
    Edits.attested(Map.merge(who, %{path: path, sha256: Geex.Fixtures.uniq()}))
    assert_receive {:geex_edits, :changed} = msg
    assert state |> handle(msg) |> marked() |> names() == %{"lib" => :changed, "a.txt" => nil}
  end

  test "a save asks", %{dir: dir} do
    {:ok, pid} = Session.open_file(Path.join(dir, "a.txt"))
    state = read(Loop.new_state(120, 24)) |> handle({:geex_active_buffer, pid})
    start_marker()
    Edits.subscribe(self())

    state = state |> handle({:geex_io, {:char, "x"}}) |> handle({:geex_io, {:ctrl, ?o}})
    state = LoopSave.finish(state)
    refute_received {:asked, _}
    assert_receive {:geex_edits, :changed} = msg
    assert state |> handle(msg) |> marked() |> names() == %{"lib" => nil, "a.txt" => :changed}
  end

  test "a tree that isn't shown, or read yet, asks nothing", %{dir: dir} do
    marker = start_marker()
    state = Loop.new_state(120, 24)

    for state <- [state, %{read(state) | tree_shown: false}],
        msg <- [{:geex_tree_touched, dir}, {:geex_edits, :changed}] do
      # The question would be there by now, and the marker at it.
      Geex.Wait.until(fn -> match?(%{reading: nil, resting: nil}, :sys.get_state(marker)) end)
      for _ <- 1..2, do: receive(do: ({:asked, _} -> :ok), after: (0 -> :ok))
      handle(state, msg)
      assert %{reading: nil, resting: nil} = :sys.get_state(marker)
      refute_received {:asked, _}
    end
  end
end
