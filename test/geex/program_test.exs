defmodule Geex.ProgramTest do
  # BUG-80: the VM can't start a program while the folder it is in is gone. The folder is the whole VM's, so
  # not async.
  use ExUnit.Case, async: false

  alias Geex.Program

  setup do
    [was, pwd] = [File.cwd!(), System.get_env("PWD")]
    # As `getcwd` says it, where the temporary folder is a link.
    File.cd!(System.tmp_dir!())
    dir = Path.join(File.cwd!(), "geex_program_#{Geex.Fixtures.uniq()}")
    sub = Path.join(dir, "a/b")
    File.mkdir_p!(sub)

    on_exit(fn ->
      File.cd!(was)
      if pwd, do: System.put_env("PWD", pwd), else: System.delete_env("PWD")
      File.rm_rf!(dir)
    end)

    # As a shell does that starts geex there.
    File.cd!(sub)
    System.put_env("PWD", sub)
    %{dir: dir, sub: sub}
  end

  describe "started in a folder that is gone" do
    setup %{dir: dir} do
      File.rm_rf!(Path.join(dir, "a"))
      # The premise.
      assert_raise ErlangError, ~r/:enoent/, fn -> System.cmd("pwd", [], cd: "/") end
      :ok
    end

    test "geex starts programs again, from the nearest folder that is there", %{dir: dir} do
      assert Program.cmd("pwd", ["-P"], cd: "/") == {"/\n", 0}
      assert File.cwd!() == dir
      assert Program.cmd("pwd", ["-P"]) == {dir <> "\n", 0}
    end

    test "or from the same one, if there is one again", %{sub: sub} do
      File.mkdir_p!(sub)

      port =
        Program.open({:spawn_executable, "/bin/sh"}, [:binary, args: ["-c", "pwd -P; read a"]])

      assert_receive {^port, {:data, said}}
      assert {said, File.cwd!()} == {sub <> "\n", sub}
      Port.close(port)
    end

    test "or from the root, when nothing says where that was" do
      for pwd <- [nil, "", "a/b"] do
        if pwd, do: System.put_env("PWD", pwd), else: System.delete_env("PWD")
        assert Program.leave_gone() == :ok
        assert File.cwd!() == "/"
      end
    end

    # The library starts its program by itself.
    @tag :inotify
    test "and so does a watch that is the library's own", %{dir: dir} do
      {:ok, watch} = Geex.Watch.start_link([dir], inotifywait: :library)
      path = Path.join(dir, "made")

      Geex.Wait.until(fn ->
        File.write!(path, "")
        receive(do: ({:file_event, ^watch, {^path, _}} -> true), after: (0 -> false))
      end)

      GenServer.stop(watch)
    end

    test "whichever of several is the first" do
      starts = for _ <- 1..20, do: Task.async(fn -> Program.cmd("echo", ["a"]) end)
      assert starts |> Task.await_many(:infinity) |> Enum.uniq() == [{"a\n", 0}]
    end
  end

  test "a folder that is there isn't left, whatever the program says", %{dir: dir, sub: sub} do
    # It isn't the one geex was started in.
    System.put_env("PWD", dir)
    assert Program.leave_gone() == :ok
    missing = Path.join(dir, "missing")
    assert_raise ErlangError, ~r/:enoent/, fn -> Program.cmd(missing, []) end

    assert_raise ErlangError, ~r/:enoent/, fn ->
      Program.open({:spawn_executable, missing}, [])
    end

    # One that is there, but can't be run.
    File.write!(missing, "")
    assert_raise ErlangError, ~r/:eacces/, fn -> Program.cmd(missing, []) end
    assert File.cwd!() == sub
  end

  test "every program is started here" do
    start? = fn {mod, fun, _arity} ->
      {mod, fun} in [
        {System, :cmd},
        {System, :shell},
        {Port, :open},
        {:erlang, :open_port},
        {:os, :cmd}
      ]
    end

    # The tests' own modules, and the tasks run from the checkout, aren't the editor.
    ours? = fn mod ->
      source = to_string(mod.module_info(:compile)[:source])
      source =~ "/lib/geex" and not (source =~ "/lib/mix/")
    end

    starters =
      for mod <- Geex.Calls.modules(), Enum.any?(Geex.Calls.of(mod), start?), ours?.(mod), do: mod

    assert starters == [Program]
  end
end
