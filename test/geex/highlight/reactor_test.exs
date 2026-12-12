defmodule Geex.Highlight.ReactorTest do
  use ExUnit.Case, async: true

  alias Geex.{Buffer, Command, ShiftReference}
  alias Geex.Command.Meta
  alias Geex.Commands.Insert
  alias Geex.Highlight.{Reactor, ReactorSupervisor, SpanIndex}

  defp insert(line, col, text) do
    {:ok, cmd} = Insert.parse(%{line: line, col: col, text: text})
    Command.put_meta(cmd, Meta.human())
  end

  defp captures(overlay), do: MapSet.new(overlay.spans, & &1.capture)

  setup do
    buf = start_supervised!({Buffer, text: "defmodule A do\nend\n"})
    reactor = start_supervised!({Reactor, buffer: buf, language: "elixir"})
    %{buf: buf, reactor: reactor}
  end

  test "highlights already-loaded content on start (initial pass)", %{reactor: reactor} do
    assert {:ok, overlay} = Reactor.await(reactor, 0)
    assert overlay.version == 0
    assert "keyword" in captures(overlay)
  end

  test "fires off the command stream: a dispatched edit re-highlights", %{
    buf: buf,
    reactor: reactor
  } do
    {:ok, _} = Reactor.await(reactor, 0)

    # Insert a comment; version goes 0 -> 1.
    assert {:ok, snap} = Buffer.dispatch(buf, insert(1, 0, "  # note\n"))
    assert snap.version == 1

    assert {:ok, overlay} = Reactor.await(reactor, 1)
    assert overlay.version == 1
    # The new comment is now highlighted.
    assert "comment" in captures(overlay)
  end

  test "the buffer's other notices don't stop it: still highlighting after behind, attested, notice",
       %{buf: buf, reactor: reactor} do
    # Found live by the coordinator: a highlighted file that went behind (ADR-0034) crashed its
    # reactor on `{:geex_buffer_behind, …}`, and nothing restarted it.
    {:ok, _} = Reactor.await(reactor, 0)
    send(reactor, {:geex_buffer_behind, buf, %{at: 1, sha256: "x"}})
    send(reactor, {:geex_buffer_attested, buf, 1, {:agent, %{}}})
    send(reactor, {:geex_buffer_notice, buf, "a notice"})

    assert {:ok, _} = Buffer.dispatch(buf, insert(1, 0, "  # note\n"))
    assert {:ok, %{version: 1} = overlay} = Reactor.await(reactor, 1)
    assert "comment" in captures(overlay)
  end

  test "a file of its own going behind on disk leaves it running" do
    dir = Path.join(System.tmp_dir!(), "geex_reactor_#{Geex.Fixtures.uniq()}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    path = Path.join(dir, "a.ex")
    File.write!(path, "defmodule A do\nend\n")

    buf = start_supervised!({Buffer, path: path}, id: :file_buffer)
    reactor = start_supervised!({Reactor, buffer: buf, language: "elixir"}, id: :file_reactor)
    {:ok, _} = Reactor.await(reactor, 0)

    assert Buffer.disk_changed(buf, "defmodule B do\nend\n") == :behind
    assert {:ok, _} = Buffer.dispatch(buf, insert(1, 0, "  # note\n"))
    assert {:ok, %{version: 1}} = Reactor.await(reactor, 1)
  end

  test "render/1 returns the exact overlay when nothing is pending", %{reactor: reactor} do
    {:ok, exact} = Reactor.await(reactor, 0)
    assert Reactor.render(reactor) == exact
  end

  # What each of `asks` gets of a reactor right after it heard of `edit`, before the pass the edit
  # starts can land: all of it is in its mailbox, in that order, before it goes on.
  defp just_after(reactor, edit, asks) do
    :ok = :sys.suspend(reactor)
    edit.()
    {:message_queue_len, heard} = Process.info(reactor, :message_queue_len)
    assert heard > 0

    tasks =
      for {ask, n} <- Enum.with_index(asks, 1) do
        task = Task.async(fn -> ask.(reactor) end)
        queued(reactor, heard + n, System.monotonic_time(:millisecond) + 5_000)
        task
      end

    :ok = :sys.resume(reactor)
    Task.await_many(tasks)
  end

  defp queued(reactor, count, deadline) do
    {:message_queue_len, queued} = Process.info(reactor, :message_queue_len)

    cond do
      queued == count -> :ok
      System.monotonic_time(:millisecond) > deadline -> flunk("#{queued} queued, not #{count}")
      true -> Process.sleep(1) && queued(reactor, count, deadline)
    end
  end

  # `overlay` after one edit, by the rule.
  defp moved(overlay, version, footprint) do
    %{
      version: version,
      spans: ShiftReference.spans(overlay.spans, footprint),
      ranges: ShiftReference.ranges(overlay.ranges, footprint)
    }
  end

  test "right after an edit the overlay is the last pass's, moved across it", %{
    buf: buf,
    reactor: reactor
  } do
    {:ok, exact} = Reactor.await(reactor, 0)
    refute exact.spans == []

    # The painted colours stay in line, while highlights/1 keeps the pass as it was.
    edit = fn -> {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "ab")) end
    [render, highlights] = just_after(reactor, edit, [&Reactor.render/1, &Reactor.highlights/1])

    assert render == moved(exact, 1, %{at: 0, removed: 0, added: 2})
    assert highlights == exact
  end

  test "render/3 is render/1 with only the spans over the window, exact or moved", %{
    buf: buf,
    reactor: reactor
  } do
    {:ok, _exact} = Reactor.await(reactor, 0)

    over = fn %{spans: spans} = whole, from, to ->
      %{whole | spans: Enum.filter(spans, &(&1.end_byte > from and &1.start_byte < to))}
    end

    windows = [{0, 9}, {10, 15}, {15, 19}, {100, 200}]

    for {from, to} <- windows,
        do: assert(Reactor.render(reactor, from, to) == over.(Reactor.render(reactor), from, to))

    # Across an edit too: the window is of the moved overlay, not the pass as it was.
    edit = fn -> {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "ab")) end
    asks = [(&Reactor.render/1) | for({from, to} <- windows, do: &Reactor.render(&1, from, to))]
    [whole | shown] = just_after(reactor, edit, asks)

    assert whole.version == 1
    assert shown == for({from, to} <- windows, do: over.(whole, from, to))
  end

  test "an :unknown-footprint edit keeps the moves of the edits before it (no version regression)",
       %{buf: buf, reactor: reactor} do
    {:ok, exact} = Reactor.await(reactor, 0)

    # A multi-block `edit` can't be followed. It must NOT drop the overlay back to the exact
    # result: the moves the edit before it made still hold.
    edits = fn ->
      {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "ab"))

      {:ok, blocks} =
        Geex.Commands.Edit.parse(%{edits: [%{search: "end", replace: "# the end\nend"}]})

      {:ok, _} = Buffer.dispatch(buf, Command.put_meta(blocks, Meta.human()))
    end

    [render] = just_after(reactor, edits, [&Reactor.render/1])
    assert render == moved(exact, 1, %{at: 0, removed: 0, added: 2})
  end

  test "an undo moves the overlay like any edit (ADR-0031)", %{buf: buf, reactor: reactor} do
    {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "ab\n"))
    {:ok, exact} = Reactor.await(reactor, 1)
    refute exact.spans == []

    # Undo and redo are ordinary byte-footprint changes (not a :reset): the bytes it takes out
    # move the overlay, which is never dropped or left as it was.
    undo = fn -> {:ok, _, _} = Buffer.undo(buf) end
    [render] = just_after(reactor, undo, [&Reactor.render/1])
    assert render == moved(exact, 2, %{at: 0, removed: 3, added: 0})
  end

  # A newer edit waiting when a pass lands: the pass's own colours show, where that edit moved
  # them. Before BUG-35's fix the overlay kept moving its old base, so a comment typed while
  # passes ran stayed uncoloured until one caught up with the typing.
  test "a pass that lands under a newer edit shows its own colours, moved across that edit" do
    buf = start_supervised!({Buffer, text: String.duplicate("def f(a), do: a\n", 3_000)}, id: :b)
    reactor = start_supervised!({Reactor, buffer: buf, language: "elixir"}, id: :r)
    {:ok, exact} = Reactor.await(reactor, 0)
    refute "comment" in captures(exact)
    Reactor.subscribe(reactor)

    # The first starts a pass, which takes far longer than the second does to come.
    {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "# note\n"))
    {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "\n"))
    assert_receive {:geex_highlights, ^buf, _}, 10_000
    %{version: 2, spans: spans} = Reactor.render(reactor, 0, 25)
    {:ok, exact} = Reactor.await(reactor, 2)

    assert %{start_byte: 1, end_byte: 7, capture: "comment"} =
             Enum.find(spans, &(&1.capture == "comment"))

    assert spans == Enum.filter(exact.spans, &(&1.start_byte < 25))
  end

  # A parse past its deadline. The colours there are stay, in line with the text, and the next
  # edit starts another pass.
  @tag :capture_log
  test "a pass that fails leaves the last one's colours, and the next edit tries again" do
    buf = start_supervised!({Buffer, text: String.duplicate("def f(a), do: a\n", 3_000)}, id: :b)
    reactor = start_supervised!({Reactor, buffer: buf, language: "elixir"}, id: :r)
    {:ok, exact} = Reactor.await(reactor, 0)

    :sys.replace_state(reactor, &%{&1 | timeout_ms: 0})
    {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "ab\n"))
    idle(reactor)
    assert Reactor.highlights(reactor) == exact
    assert Reactor.render(reactor) == moved(exact, 1, %{at: 0, removed: 0, added: 3})

    :sys.replace_state(reactor, &%{&1 | timeout_ms: 5_000})
    {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "# note\n"))
    assert {:ok, %{version: 2} = overlay} = Reactor.await(reactor, 2)
    assert "comment" in captures(overlay)
    assert Reactor.render(reactor) == overlay
  end

  # Until no pass runs.
  defp idle(reactor, deadline \\ System.monotonic_time(:millisecond) + 10_000) do
    cond do
      :sys.get_state(reactor).in_flight == nil -> :ok
      System.monotonic_time(:millisecond) > deadline -> flunk("the pass never ended")
      true -> Process.sleep(1) && idle(reactor, deadline)
    end
  end

  # Before BUG-45's fix what was typed while a file's first pass ran was forgotten, so its colours
  # landed out of line and stayed there until a second pass. A line typed above the rest, while
  # that pass runs or just after it: either way what follows it is where the line moved it.
  test "typed while the first pass runs, the colours it finds are in line" do
    buf = start_supervised!({Buffer, text: String.duplicate("def f(a), do: a\n", 3_000)}, id: :b)
    reactor = start_supervised!({Reactor, buffer: buf, language: "elixir"}, id: :r)
    Reactor.subscribe(reactor)
    {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "# note\n"))

    assert_receive {:geex_highlights, ^buf, _}, 10_000
    %{version: 1, spans: spans} = Reactor.render(reactor, 7, 24)
    {:ok, exact} = Reactor.await(reactor, 1)

    assert spans != []
    assert spans == Enum.filter(exact.spans, &(&1.start_byte in 7..23))
  end

  test "undo re-highlights through the normal path on the monotonic seq (ADR-0031)", %{
    buf: buf,
    reactor: reactor
  } do
    {:ok, _} = Reactor.await(reactor, 0)

    # Add a comment (seq 1) -> "comment" capture appears.
    {:ok, _} = Buffer.dispatch(buf, insert(1, 0, "  # note\n"))
    {:ok, after_ins} = Reactor.await(reactor, 1)
    assert "comment" in captures(after_ins)

    # Undo it: seq advances to 2 (even though history shrinks), so the reactor re-highlights and
    # `await(2)` resolves — the comment is gone. (A :reset/backwards version would never reach 2.)
    {:ok, _, _} = Buffer.undo(buf)
    {:ok, after_undo} = Reactor.await(reactor, 2)
    refute "comment" in captures(after_undo)
  end

  # The loop subscribes to each file it shows, and one opened before it came has a pass already:
  # every span of it copied into the loop, for an answer it threw away.
  test "subscribe/2 answers :ok, not the file's spans", %{reactor: reactor} do
    {:ok, _} = Reactor.await(reactor, 0)
    assert Reactor.subscribe(reactor) == :ok
  end

  test "subscribe/2 pushes {:geex_highlights, buffer, version} when a pass lands", %{
    buf: buf,
    reactor: reactor
  } do
    # Drain the initial pass, then subscribe, so we observe the EDIT's notification.
    {:ok, _} = Reactor.await(reactor, 0)
    Reactor.subscribe(reactor)

    {:ok, snap} = Buffer.dispatch(buf, insert(1, 0, "  # note\n"))
    assert_receive {:geex_highlights, ^buf, version}, 1_000
    assert version >= snap.version
  end

  test "unsubscribe/2 stops overlay-ready notifications", %{buf: buf, reactor: reactor} do
    {:ok, _} = Reactor.await(reactor, 0)
    Reactor.subscribe(reactor)
    Reactor.unsubscribe(reactor)
    # A sync round-trip ensures the unsubscribe cast is processed before the edit.
    _ = Reactor.highlights(reactor)

    {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "q = 1\n"))
    refute_receive {:geex_highlights, ^buf, _}, 300
  end

  test "a subscriber that exits is dropped without disturbing the reactor", %{
    buf: buf,
    reactor: reactor
  } do
    {:ok, _} = Reactor.await(reactor, 0)
    test = self()

    sub =
      spawn(fn ->
        Reactor.subscribe(reactor)
        send(test, :subscribed)
        Process.sleep(:infinity)
      end)

    assert_receive :subscribed, 1_000
    Process.exit(sub, :kill)

    # The reactor survives the dead subscriber and keeps notifying the live one
    # (the test process subscribes itself via the default pid).
    Reactor.subscribe(reactor)
    {:ok, snap} = Buffer.dispatch(buf, insert(0, 0, "z = 0\n"))
    assert_receive {:geex_highlights, ^buf, v}, 1_000
    assert v >= snap.version
    assert Process.alive?(reactor)
  end

  test "latest-wins: a burst of edits coalesces to an overlay for the newest text", %{
    buf: buf,
    reactor: reactor
  } do
    {:ok, _} = Reactor.await(reactor, 0)

    final =
      Enum.reduce(1..8, nil, fn i, _ ->
        {:ok, snap} = Buffer.dispatch(buf, insert(0, 0, "x#{i} = #{i}\n"))
        snap.version
      end)

    assert {:ok, overlay} = Reactor.await(reactor, final)
    # Converged to the latest version (no stale overlay left behind).
    assert overlay.version == final
  end

  test "highlights/1 is nil before the first pass, then an overlay", %{reactor: reactor} do
    # Either nil (pass in flight) or already an overlay — both are valid shapes.
    assert Reactor.highlights(reactor) in [nil] or
             match?(%{spans: _}, Reactor.highlights(reactor))

    assert {:ok, %{spans: _}} = Reactor.await(reactor, 0)
  end

  test "the reactor follows its buffer: buffer death stops it", %{reactor: reactor} do
    buf2 = start_supervised!({Buffer, text: "x = 1\n"}, id: :death_buf)
    r2 = start_supervised!({Reactor, buffer: buf2, language: "elixir"}, id: :death_reactor)
    {:ok, _} = Reactor.await(r2, 0)

    ref = Process.monitor(r2)
    :ok = stop_supervised!(:death_buf)
    assert_receive {:DOWN, ^ref, :process, ^r2, _reason}, 1_000

    # And the original reactor is unaffected.
    assert Process.alive?(reactor)
  end

  test "for_buffer finds the reactor; ReactorSupervisor.start_reactor is idempotent" do
    buf = start_supervised!({Buffer, text: "y = 2\n"}, id: :sup_buf)
    assert {:ok, pid} = ReactorSupervisor.start_reactor(buf, "elixir")
    assert Reactor.for_buffer(buf) == {:ok, pid}
    # A second start collapses to the same reactor.
    assert {:ok, ^pid} = ReactorSupervisor.start_reactor(buf, "elixir")
  end

  test "stop releases the registration synchronously (immediate re-register works)" do
    buf = start_supervised!({Buffer, text: "x = 1\n"}, id: :stop_buf)
    {:ok, r1} = ReactorSupervisor.start_reactor(buf, "elixir")
    assert Reactor.for_buffer(buf) == {:ok, r1}

    assert :ok = Reactor.stop(r1)
    refute Process.alive?(r1)
    assert Reactor.for_buffer(buf) == :error

    # No stale {:already_started} from r1's dead registration.
    assert {:ok, r2} = ReactorSupervisor.start_reactor(buf, "elixir")
    assert r2 != r1
  end

  test "rewatch stops the stale reactor for a renamed buffer" do
    buf = start_supervised!({Buffer, text: "x = 1\n"}, id: :rewatch_buf)
    {:ok, r1} = ReactorSupervisor.start_reactor(buf, "elixir")

    # Gated off under mix test → rewatch stops the old reactor without starting a
    # new one; gated on (dev), watch/2 would then restart it for the new language.
    assert :ok = Reactor.rewatch(buf, "/tmp/whatever.json")
    refute Process.alive?(r1)
    assert Reactor.for_buffer(buf) == :error
  end

  describe "a TypeScript buffer (ADR-0056 §3)" do
    # A long interface (a range longer than any syntax span), then plain code far past it.
    @fields Enum.map_join(1..200, "", &"  field#{&1}: number;\n")
    @ts "interface Big {\n" <> @fields <> "}\nconst late = 1 as number;\nconst x = 2;\n"

    setup do
      buf = start_supervised!({Buffer, text: @ts}, id: :ts_buffer)
      reactor = start_supervised!({Reactor, buffer: buf, language: "typescript"}, id: :ts_reactor)
      {:ok, overlay} = Reactor.await(reactor, 0)
      %{ts_buf: buf, ts: reactor, overlay: overlay}
    end

    defp slices(ranges, text), do: for({s, e} <- ranges, do: binary_part(text, s, e - s))

    test "the pass splits the ranges off the spans and merges them", %{overlay: overlay} do
      assert slices(overlay.ranges, @ts) == [
               "interface Big {\n" <> @fields <> "}",
               "as number"
             ]

      refute Enum.any?(overlay.spans, &(&1.capture == "typescript"))
      assert "keyword" in captures(overlay)
    end

    test "the ranges are indexed apart: the long declaration doesn't widen the spans' look-up",
         %{ts: reactor, overlay: overlay} do
      [{s, e} | _] = overlay.ranges
      tail = :binary.match(@ts, "const x") |> elem(0)

      window = Reactor.render(reactor, tail, tail + 5)
      assert window.ranges == []
      assert window.spans != []

      %{overlay: %{pass: %{spans: %SpanIndex{longest: longest}}}} = :sys.get_state(reactor)
      assert longest < e - s

      # A window inside the declaration gets the range; one over both gets both.
      assert Reactor.render(reactor, 100, 110).ranges == [{s, e}]
      assert length(Reactor.render(reactor, 0, byte_size(@ts)).ranges) == 2
    end

    test "an edit moves the ranges with the spans until the next pass lands",
         %{ts_buf: buf, ts: reactor, overlay: exact} do
      edit = fn -> {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "ab\n")) end

      [whole, window] =
        just_after(reactor, edit, [&Reactor.render/1, &Reactor.render(&1, 0, 10)])

      assert whole == moved(exact, 1, %{at: 0, removed: 0, added: 3})
      assert window.ranges == [hd(whole.ranges)]
    end
  end

  test "a language geex keeps no TypeScript query for has no ranges", %{reactor: reactor} do
    assert {:ok, %{ranges: []}} = Reactor.await(reactor, 0)
  end
end
