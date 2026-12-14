defmodule Geex.Tree.MarkerTest do
  # The process that asks git what changed (ADR-0060): off the loop, one question at a time, with a
  # rest after each.
  use ExUnit.Case, async: true
  @moduletag :capture_log

  alias Geex.Tree.{Marker, Marks}

  doctest Marker

  defp start(opts) do
    name = :"tree_marker_#{System.unique_integer([:positive])}"
    start_supervised!({Marker, [name: name] ++ opts}, id: name)
  end

  # A read that says it began, and gives what the test then tells it to: the marks, and why there are
  # none if there is a reason.
  defp held(test) do
    fn root ->
      send(test, {:reading, self(), root})
      receive(do: ({:give, marks, why} -> {marks, why}))
    end
  end

  defp give(root, marks, why \\ nil) do
    assert_receive {:reading, reader, ^root}
    send(reader, {:give, marks, why})
  end

  # The question under way, answered.
  defp answer(root, marks) do
    give(root, marks)
    assert_receive {:geex_tree_marks, ^root, ^marks}
  end

  test "answers whoever asked; what comes meanwhile is one more question, asked after it" do
    marker = start(read: held(self()), rest_ms: 0)
    Marker.ask(marker, "/a")
    assert_receive {:reading, reader, "/a"}

    for root <- ["/a", "/a", "/b"], do: Marker.ask(marker, root)
    :sys.get_state(marker)
    refute_received {:reading, _, _}

    send(reader, {:give, %Marks{}, nil})
    assert_receive {:geex_tree_marks, "/a", %Marks{}}
    answer("/b", %Marks{paths: %{"x" => :new}})

    # It has rested, and nothing is left to ask.
    Geex.Wait.until(fn -> match?(%{resting: nil}, :sys.get_state(marker)) end)
    assert %{reading: nil, again: false} = :sys.get_state(marker)
    refute_received {:reading, _, _}
  end

  test "rests after an answer, a second if not told otherwise: a question waits for the end of it" do
    assert %{rest_ms: 1_000} = :sys.get_state(start([]))

    marker = start(read: held(self()), rest_ms: :timer.hours(1))
    Marker.ask(marker, "/a")
    answer("/a", %Marks{})

    Marker.ask(marker, "/a")
    assert %{reading: nil, resting: rested, again: true} = :sys.get_state(marker)
    assert Process.read_timer(rested) > :timer.minutes(30)

    # The timer's message, early.
    send(marker, :rested)
    answer("/a", %Marks{})
  end

  # What each question of `asked` had for an answer is told, and how often the log says `why`.
  defp told(marker, asked, why) do
    log =
      ExUnit.CaptureLog.capture_log(fn ->
        for {marks, why} <- asked do
          Marker.ask(marker, "/a")
          give("/a", marks, why)
        end

        # The last question is over, so all of them were told.
        Geex.Wait.until(fn -> match?(%{reading: nil, again: false}, :sys.get_state(marker)) end)
      end)

    {received(), length(String.split(log, why)) - 1}
  end

  defp received do
    receive do
      {:geex_tree_marks, "/a", marks} -> [marks | received()]
    after
      0 -> []
    end
  end

  test "a failure is said once, in the log too, until git answers or fails another way" do
    marker = start(read: held(self()), rest_ms: 0)
    failed = {:failed, "git's end"}
    assert told(marker, [failed, failed, failed], "git's end") == {[:failed], 1}
    assert told(marker, [{%Marks{}, nil}, failed], "git's end") == {[%Marks{}, :failed], 1}
    assert told(marker, [{:failed, "another"}, failed], "git's end") == {[:failed, :failed], 1}
  end

  # The loop ended, and the one in its place has no marks to keep.
  test "a failure that goes on is said to whoever asks next" do
    marker = start(read: held(self()), rest_ms: 0)
    failed = {:failed, "git's end"}
    assert told(marker, [failed, failed], "git's end") == {[:failed], 1}

    next =
      Task.async(fn ->
        Marker.ask(marker, "/a")
        receive(do: ({:geex_tree_marks, "/a", marks} -> marks))
      end)

    give("/a", :failed, "git's end")
    assert Task.await(next) == :failed
  end

  # As without the program that watches files: geex does without, and the log has why.
  test "a git too old to be asked gives no marks, and the log says so once" do
    marker = start(read: held(self()), rest_ms: 0)
    old = {%Marks{}, "too old"}
    assert told(marker, [old, old], "too old") == {[%Marks{}, %Marks{}], 1}
  end

  test "a process that dies asking is a failure, and the next question is asked" do
    held = held(self())
    marker = start(read: fn root -> {_, nil} = held.(root) end, rest_ms: 0)
    asked = [{%Marks{}, "dies of this"}, {%Marks{}, nil}]
    assert told(marker, asked, "geex tree: asking git") == {[:failed, %Marks{}], 1}
  end

  test "reads a repository's marks, none where there is no git, and fails where git does" do
    dir = Path.join(System.tmp_dir!(), "geex_marker_#{Geex.Fixtures.uniq()}")
    on_exit(fn -> File.rm_rf(dir) end)
    File.mkdir_p!(Path.join(dir, "lib"))
    File.write!(Path.join(dir, "lib/a.ex"), "")

    marker = start(rest_ms: 0)
    Marker.ask(marker, dir)
    assert_receive {:geex_tree_marks, ^dir, %Marks{paths: none}} when none == %{}

    {_, 0} = System.cmd("git", ["init", "-q", dir])
    Marker.ask(marker, dir)
    assert_receive {:geex_tree_marks, ^dir, marks}
    assert Marks.of(marks, "lib/a.ex") == :new

    File.write!(Path.join(dir, ".git/HEAD"), "nothing of git's")
    Marker.ask(marker, dir)
    assert_receive {:geex_tree_marks, ^dir, :failed}
  end

  test "ask/2 is a no-op when no marker runs" do
    assert Marker.ask(:no_such_tree_marker, "/x") == :ok
  end
end
