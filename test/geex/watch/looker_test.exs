defmodule Geex.Watch.LookerTest do
  # Whether the folders that are watched are still where they were: `Geex.Watch`'s one looker. Nothing here
  # waits for its second to pass: each look is asked for.
  use ExUnit.Case, async: true

  alias Geex.Watch
  alias Geex.Watch.Looker

  setup do
    dir = Path.join(System.tmp_dir!(), "geex_looker_#{Geex.Fixtures.uniq()}")
    [a, b] = for name <- ~w(a b), do: Path.join(dir, name)
    for path <- [a, b], do: File.mkdir_p!(path)
    on_exit(fn -> File.rm_rf(dir) end)
    name = :"looker_#{System.unique_integer([:positive])}"
    %{looker: start_supervised!({Looker, name: name, every_ms: :timer.hours(1)}), a: a, b: b}
  end

  # What this process was told by a look made now.
  defp told(looker) do
    send(looker, :look)
    :sys.get_state(looker)

    receive do
      {:geex_other, dirs} -> Enum.sort(dirs)
    after
      0 -> nil
    end
  end

  defp timer(looker), do: :sys.get_state(looker).next

  test "says which folders are others, once, and then no more until it is asked again",
       %{looker: looker, a: a, b: b} do
    missing = a <> ".not"
    ids = %{a => Watch.id(a), b => Watch.id(b), missing => nil}
    Looker.ask(looker, ids)
    assert told(looker) == nil

    # Another in its place, one gone, and one that has come.
    File.rename!(a, a <> ".old")
    File.mkdir!(a)
    File.rmdir!(b)
    File.mkdir!(missing)
    assert told(looker) == [a, missing, b]
    assert told(looker) == nil

    Looker.ask(looker, ids)
    assert told(looker) == [a, missing, b]
  end

  test "a link is the folder it leads to, and a file is none", %{looker: looker, a: a, b: b} do
    link = a <> ".link"
    File.ln_s!(a, link)
    assert Watch.id(link) == Watch.id(a)
    Looker.ask(looker, %{link => Watch.id(link)})
    assert told(looker) == nil
    File.rm!(link)
    File.ln_s!(b, link)
    assert told(looker) == [link]

    File.rm!(link)
    File.write!(link, "")
    assert {Watch.id(link), Watch.watchable?(link)} == {nil, false}
  end

  test "asked again, only the last question stands", %{looker: looker, a: a, b: b} do
    Looker.ask(looker, %{a => Watch.id(a)})
    Looker.ask(looker, %{b => Watch.id(b)})
    File.rmdir!(a)
    assert told(looker) == nil
    File.rmdir!(b)
    assert told(looker) == [b]
  end

  test "each is told of its own, and who is gone of nothing", %{looker: looker, a: a, b: b} do
    test = self()

    other =
      spawn(fn ->
        Looker.ask(looker, %{b => Watch.id(b)})
        send(test, :asked)
        receive(do: ({:geex_other, dirs} -> send(test, {:other_told, dirs})))
        Looker.ask(looker, %{b => nil})
        send(test, :asked)
        Process.sleep(:infinity)
      end)

    assert_receive :asked
    Looker.ask(looker, %{a => Watch.id(a)})
    File.rmdir!(b)
    assert told(looker) == nil
    assert_receive {:other_told, [^b]}

    assert_receive :asked
    assert map_size(:sys.get_state(looker).asked) == 2
    Process.exit(other, :kill)
    Geex.Wait.until(fn -> map_size(:sys.get_state(looker).asked) == 1 end)
  end

  test "it wakes each time it was told to, and not with nothing to look at",
       %{looker: looker, a: a} do
    assert timer(looker) == nil
    Looker.ask(looker, %{a => Watch.id(a)})
    :sys.get_state(looker)
    assert :timer.hours(1) - :erlang.read_timer(timer(looker)) < 60_000

    # One timer, however often it is asked or looks.
    for _ <- 1..3, do: Looker.ask(looker, %{a => Watch.id(a)})
    first = timer(looker)
    assert told(looker) == nil
    assert timer(looker) not in [nil, first]
    assert :erlang.read_timer(first) == false

    File.rmdir!(a)
    assert told(looker) == [a]
    assert timer(looker) == nil
  end

  test "by itself it looks again and again", %{a: a} do
    name = :"looker_#{System.unique_integer([:positive])}"
    looker = start_supervised!({Looker, name: name, every_ms: 1}, id: name)

    for _ <- 1..3 do
      Looker.ask(looker, %{a => Watch.id(a)})
      File.rmdir!(a)
      assert_receive {:geex_other, [^a]}
      Looker.ask(looker, %{a => nil})
      File.mkdir!(a)
      assert_receive {:geex_other, [^a]}
    end
  end
end
