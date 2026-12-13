defmodule Geex.Highlight.ReactorTest do
  use ExUnit.Case, async: true

  alias Geex.{Buffer, Command, ShiftReference}
  alias Geex.Command.Meta
  alias Geex.Commands.Insert
  alias Geex.Highlight.{Ranges, Reactor, ReactorSupervisor, Syntax}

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
    heard = queued(reactor)
    assert heard > 0

    tasks =
      for {ask, n} <- Enum.with_index(asks, 1) do
        task = Task.async(fn -> ask.(reactor) end)
        Geex.Wait.until(fn -> queued(reactor) == heard + n end, "its call never came")
        task
      end

    :ok = :sys.resume(reactor)
    Task.await_many(tasks)
  end

  defp queued(reactor), do: reactor |> Process.info(:message_queue_len) |> elem(1)

  # `overlay` after one edit, by the rule.
  defp moved(overlay, version, footprint) do
    %{
      version: version,
      spans: ShiftReference.spans(overlay.spans, footprint),
      ranges: ShiftReference.ranges(overlay.ranges, footprint),
      inner: []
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

  test "render/2 is render/1 with only the spans over the ranges, exact or moved", %{
    buf: buf,
    reactor: reactor
  } do
    {:ok, _exact} = Reactor.await(reactor, 0)

    over = fn %{spans: spans} = whole, ranges ->
      spans = Enum.filter(spans, &Ranges.over?(ranges, {&1.start_byte, &1.end_byte}))
      %{whole | spans: spans}
    end

    shown = [[{0, 9}], [{10, 15}], [{15, 19}], [{0, 3}, {15, 17}], [{100, 200}], []]

    for ranges <- shown,
        do: assert(Reactor.render(reactor, ranges) == over.(Reactor.render(reactor), ranges))

    # Across an edit too: the window is of the moved overlay, not the pass as it was.
    edit = fn -> {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "ab")) end
    asks = [(&Reactor.render/1) | for(ranges <- shown, do: &Reactor.render(&1, ranges))]
    [whole | answers] = just_after(reactor, edit, asks)

    assert whole.version == 1
    assert answers == for(ranges <- shown, do: over.(whole, ranges))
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
    assert_receive {:geex_highlights, ^buf, _}
    %{version: 2, spans: spans} = Reactor.render(reactor, [{0, 25}])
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
    Geex.Wait.until(fn -> :sys.get_state(reactor).in_flight == nil end, "the pass never ended")
    assert Reactor.highlights(reactor) == exact
    assert Reactor.render(reactor) == moved(exact, 1, %{at: 0, removed: 0, added: 3})

    :sys.replace_state(reactor, &%{&1 | timeout_ms: 5_000})
    {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "# note\n"))
    assert {:ok, %{version: 2} = overlay} = Reactor.await(reactor, 2)
    assert "comment" in captures(overlay)
    assert Reactor.render(reactor) == overlay
  end

  # Before BUG-45's fix what was typed while a file's first pass ran was forgotten, so its colours
  # landed out of line and stayed there until a second pass. A line typed above the rest, while
  # that pass runs or just after it: either way what follows it is where the line moved it.
  test "typed while the first pass runs, the colours it finds are in line" do
    buf = start_supervised!({Buffer, text: String.duplicate("def f(a), do: a\n", 3_000)}, id: :b)
    reactor = start_supervised!({Reactor, buffer: buf, language: "elixir"}, id: :r)
    Reactor.subscribe(reactor)
    {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "# note\n"))

    assert_receive {:geex_highlights, ^buf, _}
    %{version: 1, spans: spans} = Reactor.render(reactor, [{7, 24}])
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
    assert_receive {:geex_highlights, ^buf, version}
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

    assert_receive :subscribed
    Process.exit(sub, :kill)

    # The reactor survives the dead subscriber and keeps notifying the live one
    # (the test process subscribes itself via the default pid).
    Reactor.subscribe(reactor)
    {:ok, snap} = Buffer.dispatch(buf, insert(0, 0, "z = 0\n"))
    assert_receive {:geex_highlights, ^buf, v}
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
    assert_receive {:DOWN, ^ref, :process, ^r2, _reason}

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

    test "a frame gets the range it is inside, whatever the range's length", %{
      ts: reactor,
      overlay: overlay
    } do
      tail = :binary.match(@ts, "const x") |> elem(0)
      window = Reactor.render(reactor, [{tail, tail + 5}])
      assert window.ranges == []
      assert window.spans != []

      # One over both gets both.
      assert Reactor.render(reactor, [{100, 110}]).ranges == [hd(overlay.ranges)]
      assert length(Reactor.render(reactor, [{0, byte_size(@ts)}]).ranges) == 2
    end

    test "an edit moves the ranges with the spans until the next pass lands",
         %{ts_buf: buf, ts: reactor, overlay: exact} do
      edit = fn -> {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "ab\n")) end

      [whole, window] =
        just_after(reactor, edit, [&Reactor.render/1, &Reactor.render(&1, [{0, 10}])])

      assert whole == moved(exact, 1, %{at: 0, removed: 0, added: 3})
      assert window.ranges == [hd(whole.ranges)]
    end
  end

  test "a language geex keeps no TypeScript query for has no ranges", %{reactor: reactor} do
    assert {:ok, %{ranges: []}} = Reactor.await(reactor, 0)
  end

  defp start(text, language, opts \\ []) do
    id = make_ref()
    buf = start_supervised!({Buffer, text: text}, id: {:buffer, id})
    opts = [buffer: buf, language: language] ++ opts
    reactor = start_supervised!({Reactor, opts}, id: {:reactor, id})
    {:ok, _} = Reactor.await(reactor, 0)
    {buf, reactor}
  end

  # The syntax of the pass that landed last, and the version of the text it read.
  defp pass(reactor), do: :sys.get_state(reactor).overlay.pass

  # Nothing running, and nothing due.
  defp idle(reactor) do
    idle = fn -> match?(%{in_flight: nil, pending: false}, :sys.get_state(reactor)) end
    Geex.Wait.until(idle, "the highlighter is still at work")
  end

  # How much parsing made the last pass's tree.
  defp work(reactor), do: TreeSitterWasm.work(pass(reactor).syntax.tree)

  describe "a text that is kept read (ADR-0059)" do
    @code String.duplicate("def f(a), do: {a, :b}\n", 3_000)

    defp whole_work(text) do
      {:ok, syntax} = Syntax.read(text, "elixir", [])
      TreeSitterWasm.work(syntax.tree)
    end

    test "a pass after an edit reads what changed" do
      {buf, reactor} = start(@code, "elixir", settle_ms: 60_000)
      assert work(reactor) == whole_work(@code)
      {:ok, _} = Buffer.dispatch(buf, insert(1_500, 4, "b"))
      {:ok, _} = Reactor.await(reactor, 1)
      # 241 steps of 1,771.
      assert work(reactor) < whole_work(@code) / 4
    end

    test "a while after the last change it is read from nothing, if it has a syntax error" do
      {buf, reactor} = start(@code, "elixir", settle_ms: 0)
      {:ok, _} = Buffer.dispatch(buf, insert(1_500, 4, "("))
      whole = whole_work(Buffer.snapshot(buf).text)
      settled = fn -> work(reactor) == whole and pass(reactor).version == 1 end
      Geex.Wait.until(settled, "the text was never read whole")
      # And that is the end of it.
      assert :sys.get_state(reactor).settle == nil
    end

    test "with none it stays as it is, and one that was mended is left alone too" do
      {buf, reactor} = start(@code, "elixir", settle_ms: 60_000)
      {:ok, _} = Buffer.dispatch(buf, insert(1_500, 4, "b"))
      {:ok, _} = Reactor.await(reactor, 1)
      assert :sys.get_state(reactor).settle == nil

      {:ok, _} = Buffer.dispatch(buf, insert(1_500, 4, "("))
      {:ok, _} = Reactor.await(reactor, 2)
      timer = :sys.get_state(reactor).settle
      assert is_integer(Process.read_timer(timer))

      {:ok, _, _} = Buffer.undo(buf)
      {:ok, _} = Reactor.await(reactor, 3)
      assert :sys.get_state(reactor).settle == nil
      assert Process.read_timer(timer) == false
    end

    test "but not for a change that another followed, nor while nothing changed" do
      {buf, reactor} = start("a = 1\n", "elixir", settle_ms: 60_000)
      {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "b"))
      {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "b"))
      {:ok, _} = Reactor.await(reactor, 2)
      passes = :sys.get_state(reactor).pass_counter

      # When the time since the first change, or since the file was opened, is up.
      send(reactor, {:settle, 1})
      send(reactor, {:settle, 0})
      assert :sys.get_state(reactor).pass_counter == passes
      send(reactor, {:settle, 2})
      assert :sys.get_state(reactor).pass_counter == passes + 1
    end

    test "and it is read from nothing after all if another change comes first" do
      {buf, reactor} = start(@code, "elixir", settle_ms: 60_000)

      # A pass runs for the first change when a grammar is installed, and the second comes.
      changes = fn ->
        {:ok, _} = Buffer.dispatch(buf, insert(1_500, 4, "b"))
        :ok = Reactor.refresh(reactor)
        {:ok, _} = Buffer.dispatch(buf, insert(1_500, 4, "b"))
      end

      [] = just_after(reactor, changes, [])
      {:ok, _} = Reactor.await(reactor, 2)
      idle(reactor)
      assert work(reactor) == whole_work(Buffer.snapshot(buf).text)
    end

    test "nor when the time since the last is up as another change is being read" do
      {buf, reactor} = start("a = 1\n", "elixir", settle_ms: 60_000)
      {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "("))
      {:ok, _} = Reactor.await(reactor, 1)

      up = fn ->
        {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "("))
        send(reactor, {:settle, 1})
      end

      [] = just_after(reactor, up, [])
      {:ok, _} = Reactor.await(reactor, 2)
      idle(reactor)
      # One for the file as it was opened, and one for each change.
      assert :sys.get_state(reactor).pass_counter == 3
    end

    test "the text before an edit is let go once the pass after it landed" do
      {buf, reactor} = start(@code, "elixir")
      size = byte_size(@code)
      held = fn -> for {_, bytes, _} <- elem(Process.info(reactor, :binary), 1), do: bytes end
      assert size in held.()

      {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "x"))
      {:ok, _} = Reactor.await(reactor, 1)
      Geex.Wait.until(fn -> size not in held.() end, "the old text is still there")
      assert (size + 1) in held.()
    end
  end

  describe "the languages inside (ADR-0059 §4)" do
    @markdown "# A *b*\n\n" <>
                String.duplicate("a `b`\n\n", 2_000) <> "```elixir\ndef f, do: 1\n```\n"

    defp layers(reactor, ranges), do: length(Reactor.render(reactor, ranges).inner)

    test "are read around what the frames show, and no further" do
      {_buf, reactor} = start(@markdown, "markdown")
      assert pass(reactor).syntax.inner == []

      # The title's line, and the paragraph after the next.
      assert layers(reactor, [{0, 10}]) == 2
      idle(reactor)
      first = pass(reactor).syntax
      assert Syntax.filled?(first, [{0, 4_000}])
      refute Syntax.filled?(first, [{0, 8_000}])

      # A second pane on the end of the file.
      size = byte_size(@markdown)
      assert layers(reactor, [{size - 20, size}]) == 1
      idle(reactor)
      assert Syntax.filled?(pass(reactor).syntax, [{0, 4_000}, {size - 4_000, size}])
    end

    test "scrolled a row at a time, they are read a few KB at a time" do
      {_buf, reactor} = start(@markdown, "markdown")

      for at <- 0..8_000//40 do
        Reactor.render(reactor, [{at, at + 800}])
        idle(reactor)
      end

      # The first pass, a fill for the first frame, and one for each 2 KB further: not for each of
      # the 201 frames.
      assert :sys.get_state(reactor).pass_counter == 5
    end

    test "are forgotten as the file is scrolled on: what is held is for the last frames" do
      paragraph = "a `b`" <> String.duplicate(" c", 100) <> "\n\n"
      {_buf, reactor} = start(String.duplicate(paragraph, 1_500), "markdown")
      page = 2_000

      held =
        for at <- 0..(1_500 * byte_size(paragraph) - page)//(2 * page) do
          assert layers(reactor, [{at, at + page}]) >= 9
          idle(reactor)
          length(pass(reactor).syntax.inner)
        end

      # Two pages of them and what is around those: without this, all 1,500 at the end.
      assert Enum.max(held) < 2 * (page + 8_192) / byte_size(paragraph) + 4
    end

    # Each pane shows a block of its own. With no time for a frame to read it, or one too big for
    # that, a fill does, which forgets what no pane shows: it forgot what some of them did, they
    # asked for it again, and so on for ever.
    test "are kept for every pane on the file, however many there are" do
      part = "```elixir\ndef f, do: 1\n```\n" <> String.duplicate("a\n\n", 5_000)
      size = byte_size(part)
      {buf, reactor} = start(String.duplicate(part, 7), "markdown", fill_ms: 0)
      Reactor.subscribe(reactor)

      # One frame: what each of the seven panes has of the code in it, its first scrolled by `by`.
      draw = fn by ->
        frame = make_ref()

        for at <- 0..6 do
          from = at * size + if(at == 0, do: by, else: 0)
          length(Reactor.render(reactor, [{from, from + 20}], frame).inner)
        end
      end

      assert draw.(0) == [0, 0, 0, 0, 0, 0, 0]
      idle(reactor)
      assert_received {:geex_highlights, ^buf, 0}
      assert draw.(0) == [1, 1, 1, 1, 1, 1, 1]
      idle(reactor)
      refute_received {:geex_highlights, ^buf, _}
      fills = :sys.get_state(reactor).pass_counter

      # When one is scrolled, to seven short paragraphs, a fill reads those, and forgets nothing the
      # others show, though it starts before they have asked for this frame.
      assert draw.(8_000) == [0, 1, 1, 1, 1, 1, 1]
      idle(reactor)
      assert :sys.get_state(reactor).pass_counter == fills + 1
      assert draw.(8_000) == [7, 1, 1, 1, 1, 1, 1]
    end

    test "are there with the pass that lands after an edit, around what was shown last" do
      {buf, reactor} = start(@markdown, "markdown")
      size = byte_size(@markdown)
      Reactor.render(reactor, [{size - 20, size}])
      {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "x"))
      {:ok, _} = Reactor.await(reactor, 1)
      idle(reactor)
      assert %{inner: [%{spans: spans}]} = Reactor.render(reactor, [{size - 10, size}])
      assert Enum.any?(spans, &(&1.capture == "number"))
    end

    test "are moved by an edit with the rest until then" do
      {buf, reactor} = start("# A *b*\n", "markdown")
      [%{parts: [{2, 7}], spans: spans}] = Reactor.render(reactor, [{0, 8}]).inner
      edit = fn -> {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "\n\n")) end
      [%{inner: [layer]}] = just_after(reactor, edit, [&Reactor.render(&1, [{0, 10}])])

      assert layer.parts == [{4, 9}]
      assert layer.spans == ShiftReference.spans(spans, %{at: 0, removed: 0, added: 2})
    end

    # With no time at all for a frame to read them itself.
    test "a frame goes without those it has no time to read, and is told when they are read" do
      {buf, reactor} = start(@markdown, "markdown", fill_ms: 0)
      Reactor.subscribe(reactor)
      assert layers(reactor, [{0, 10}]) == 0
      assert_receive {:geex_highlights, ^buf, 0}
      assert layers(reactor, [{0, 10}]) == 2

      # The page after it was read with it. What is around that one is read too, and nobody waits
      # for that, so nobody is told.
      assert layers(reactor, [{3_000, 4_000}]) > 100
      idle(reactor)
      assert Syntax.filled?(pass(reactor).syntax, [{4_000, 8_000}])
      refute_received {:geex_highlights, ^buf, _}

      # A pass reads them as well: the frame after an edit has them, and no fill has to follow.
      work = :sys.get_state(reactor).pass_counter
      {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "x"))
      assert_receive {:geex_highlights, ^buf, 1}
      assert layers(reactor, [{3_000, 4_000}]) > 100
      idle(reactor)
      assert :sys.get_state(reactor).pass_counter == work + 1
    end

    test "a frame reads those it shows itself, but for a text that is about to be read" do
      {buf, reactor} = start("# A *b*\n", "markdown")
      edit = fn -> {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "x")) end
      assert just_after(reactor, edit, [&layers(&1, [{0, 9}])]) == [0]

      {_buf, reactor} = start("# A *b*\n", "markdown")
      assert layers(reactor, [{0, 8}]) == 1
      # And that was all there is to read.
      idle(reactor)
      assert :sys.get_state(reactor).pass_counter == 1
    end

    test "a frame that went without is told, though another that has all came after it" do
      {buf, reactor} = start(@markdown, "markdown", fill_ms: 0)
      Reactor.render(reactor, [{0, 10}])
      idle(reactor)
      Reactor.subscribe(reactor)

      # Two panes: one jumps to the end of the file, the other stays.
      size = byte_size(@markdown)
      panes = for ranges <- [[{size - 20, size}], [{0, 10}]], do: &layers(&1, ranges)
      assert just_after(reactor, fn -> send(reactor, :no_matter) end, panes) == [0, 2]
      assert_receive {:geex_highlights, ^buf, 0}
      assert layers(reactor, [{size - 20, size}]) == 1
    end

    # What ends the process that reads them would end the next one's too, and the one after that.
    test "aren't read again at once when what read them died, but a change made meanwhile is" do
      {_buf, reactor} = start(@markdown, "markdown")

      died = fn due ->
        ref = make_ref()
        at_work = %{id: 0, ref: ref, kind: :fill, version: 0}
        shown = [{make_ref(), [[{0, 10}]]}]
        :sys.replace_state(reactor, &%{&1 | in_flight: at_work, pending: due, frames: shown})
        passes = :sys.get_state(reactor).pass_counter
        send(reactor, {:DOWN, ref, :process, self(), :killed})
        state = :sys.get_state(reactor)
        {state.pass_counter - passes, state.in_flight[:kind]}
      end

      assert died.(false) == {0, nil}
      refute Syntax.filled?(pass(reactor).syntax, [{0, 10}])
      assert died.(true) == {1, :read}

      # The next frame that comes to them does.
      idle(reactor)
      assert layers(reactor, [{4_000, 4_010}]) > 0
    end

    test "are read again when a grammar is installed; a text that has none isn't", %{
      reactor: elixir
    } do
      {_buf, json} = start("[1]", "json")
      {_buf, markdown} = start("a `b`", "markdown")
      {:ok, _} = Reactor.await(elixir, 0)

      for {reactor, again?} <- [{json, false}, {markdown, true}, {elixir, true}] do
        tree = pass(reactor).syntax.tree
        :ok = Reactor.refresh(reactor)
        idle(reactor)
        assert pass(reactor).syntax.tree != tree == again?
      end
    end
  end

  describe "a text that takes long to look up" do
    @describetag :capture_log
    @all [{0, byte_size(@code)}]

    # How long a frame waits from now on: 0 ms makes every text slow.
    defp waits(reactor, ms), do: :sys.replace_state(reactor, &%{&1 | look_ms: ms})

    # How long until it is asked about again, or `nil` when it is at every frame.
    defp rest(reactor) do
      with timer when timer != nil <- :sys.get_state(reactor).rest, do: Process.read_timer(timer)
    end

    test "is asked about again in case the machine was busy, then is let rest" do
      {buf, reactor} = start(@code, "elixir", look_ms: 0, rest_ms: 1_000_000)
      Reactor.subscribe(reactor)

      # Each of the first two frames brings word to ask again, the third none.
      for _ <- 1..2 do
        assert Reactor.render(reactor, @all) == nil
        assert_receive {:geex_highlights, ^buf, 0}
        assert rest(reactor) == nil
      end

      assert Reactor.render(reactor, @all) == nil
      assert rest(reactor) in 500_000..1_000_000
      refute_received {:geex_highlights, ^buf, _}

      # Not a frame waits for it, though it would be quick now.
      waits(reactor, 60_000)
      assert Reactor.render(reactor, @all) == nil

      # Then word comes to ask again, and it has its colours.
      send(reactor, :rested)
      assert_receive {:geex_highlights, ^buf, 0}
      assert %{spans: [_ | _]} = Reactor.render(reactor, @all)

      # Three have to be slow in a row again.
      waits(reactor, 0)
      for _ <- 1..2, do: assert(Reactor.render(reactor, @all) == nil)
      assert rest(reactor) == nil
    end

    test "rests twice as long each time, up to a minute or so" do
      {_buf, reactor} = start(@code, "elixir", look_ms: 0, rest_ms: 1_000_000)
      for _ <- 1..2, do: Reactor.render(reactor, @all)

      rests =
        for _ <- 1..9 do
          Reactor.render(reactor, @all)
          rested = rest(reactor)
          send(reactor, :rested)
          round(:math.log2(rested / 1_000_000))
        end

      assert rests == [0, 1, 2, 3, 4, 5, 6, 6, 6]
    end

    test "is given one frame's time when it changed" do
      {buf, reactor} = start(@code, "elixir", look_ms: 0, rest_ms: 1_000_000)
      for _ <- 1..3, do: Reactor.render(reactor, @all)
      Reactor.subscribe(reactor)

      {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "x"))
      assert_receive {:geex_highlights, ^buf, 1}
      assert rest(reactor) == nil
      assert Reactor.render(reactor, @all) == nil
      assert rest(reactor) != nil
      refute_received {:geex_highlights, ^buf, _}

      waits(reactor, 60_000)
      {:ok, _} = Buffer.dispatch(buf, insert(0, 0, "x"))
      assert_receive {:geex_highlights, ^buf, 2}
      assert %{spans: [_ | _]} = Reactor.render(reactor, @all)
    end
  end
end
