defmodule Geex.Highlight.ReactorTest do
  use ExUnit.Case, async: true

  alias Geex.{Buffer, Command}
  alias Geex.Command.Meta
  alias Geex.Commands.Insert
  alias Geex.Highlight.{Reactor, ReactorSupervisor}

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

  test "render/1 returns an optimistically byte-shifted overlay across an edit", %{
    buf: buf,
    reactor: reactor
  } do
    {:ok, exact} = Reactor.await(reactor, 0)
    refute exact.spans == []

    # Simulate the buffer's post-dispatch emit for a 2-byte insert at offset 0 (version 1),
    # ahead of the real re-highlight: render/1 must serve the shifted overlay so the painted
    # colours stay aligned, while highlights/1 keeps the exact result.
    footprint = %{at: 0, removed: 0, added: 2}
    send(reactor, {:geex_buffer_change, buf, 1, footprint})

    render = Reactor.render(reactor)
    assert render.version == 1
    assert render.spans == Geex.Highlight.Span.shift_all(exact.spans, footprint)
    # The authoritative overlay is untouched by the optimism (still the exact v0 pass).
    assert Reactor.highlights(reactor).version == 0
  end

  test "render/3 is render/1 with only the spans over the window, exact or shifted", %{
    buf: buf,
    reactor: reactor
  } do
    {:ok, _exact} = Reactor.await(reactor, 0)

    over = fn %{version: v, spans: spans}, from, to ->
      %{version: v, spans: Enum.filter(spans, &(&1.end_byte > from and &1.start_byte < to))}
    end

    for {from, to} <- [{0, 9}, {10, 15}, {15, 19}, {100, 200}] do
      assert Map.take(Reactor.render(reactor, from, to), [:version, :spans]) ==
               over.(Reactor.render(reactor), from, to)
    end

    # Across an edit the window comes from the shifted overlay, not the stale exact one.
    send(reactor, {:geex_buffer_change, buf, 1, %{at: 0, removed: 0, added: 2}})
    assert %{version: 1} = Reactor.render(reactor, 0, 11)

    assert Map.take(Reactor.render(reactor, 0, 11), [:version, :spans]) ==
             over.(Reactor.render(reactor), 0, 11)
  end

  test "an :unknown-footprint edit keeps the prior optimistic overlay (no version regression)", %{
    buf: buf,
    reactor: reactor
  } do
    {:ok, _exact} = Reactor.await(reactor, 0)
    fp = %{at: 0, removed: 0, added: 1}
    send(reactor, {:geex_buffer_change, buf, 1, fp})
    send(reactor, {:geex_buffer_change, buf, 2, fp})
    assert Reactor.render(reactor).version == 2

    # A non-shiftable (multi-block `edit`) change must NOT drop render back to the old
    # exact result — it keeps the still-valid shifts the prior edits accumulated.
    send(reactor, {:geex_buffer_change, buf, 3, :unknown})
    assert Reactor.render(reactor).version == 2
  end

  test "an undo-shaped change (removing bytes) shifts the overlay like any edit (ADR-0031)", %{
    buf: buf,
    reactor: reactor
  } do
    {:ok, exact} = Reactor.await(reactor, 0)
    refute exact.spans == []

    # Undo/redo are ordinary byte-footprint changes now (not a :reset). A shrinking footprint
    # (remove 2 bytes at offset 0) must shift the overlay exactly, never drop it to nil/stale.
    fp = %{at: 0, removed: 2, added: 0}
    send(reactor, {:geex_buffer_change, buf, 1, fp})

    render = Reactor.render(reactor)
    assert render.version == 1
    assert render.spans == Geex.Highlight.Span.shift_all(exact.spans, fp)
  end

  test "a pass that lands under a newer edit shows its own colours, shifted across that edit", %{
    buf: buf,
    reactor: reactor
  } do
    {:ok, exact} = Reactor.await(reactor, 0)
    refute "comment" in captures(exact)
    Reactor.subscribe(reactor)

    # Hold the reactor while a real edit (a comment, version 1) and a newer one (version 2, the
    # buffer's change alone) arrive: the pass the first starts highlights version 1, and lands
    # with version 2 not yet highlighted.
    fp = %{at: 0, removed: 0, added: 2}
    :ok = :sys.suspend(reactor)
    {:ok, _} = Buffer.dispatch(buf, insert(1, 0, "  # note\n"))
    send(reactor, {:geex_buffer_change, buf, 2, fp})
    :ok = :sys.resume(reactor)

    assert_receive {:geex_highlights, ^buf, 1}, 10_000
    pass = Reactor.highlights(reactor)
    render = Reactor.render(reactor)

    # The pass's colours, the comment among them, where the newer edit moved them (BUG-35's fix
    # rebases onto each pass; before it, the overlay kept shifting its old base, so the comment
    # stayed uncoloured until a pass caught up with the typing).
    assert pass.version == 1
    assert render.version == 2
    assert "comment" in captures(render)
    assert render.spans == Geex.Highlight.Span.shift_all(pass.spans, fp)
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

  test "subscribe/2 returns the current overlay so a subscriber can paint immediately", %{
    reactor: reactor
  } do
    {:ok, _} = Reactor.await(reactor, 0)
    assert %{version: 0, spans: _} = Reactor.subscribe(reactor)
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

      %{shown: %Geex.Highlight.Optimistic{spans: {_spans, longest}}} = :sys.get_state(reactor)
      assert longest < e - s

      # A window inside the declaration gets the range; one over both gets both.
      assert Reactor.render(reactor, 100, 110).ranges == [{s, e}]
      assert length(Reactor.render(reactor, 0, byte_size(@ts)).ranges) == 2
    end

    test "an edit shifts the ranges with the spans until the next pass lands",
         %{ts_buf: buf, ts: reactor, overlay: exact} do
      fp = %{at: 0, removed: 0, added: 3}
      send(reactor, {:geex_buffer_change, buf, 1, fp})

      render = Reactor.render(reactor)
      assert render.version == 1
      assert render.ranges == Geex.Highlight.Ranges.shift(exact.ranges, fp)
      assert render.spans == Geex.Highlight.Span.shift_all(exact.spans, fp)
      assert Reactor.render(reactor, 0, 10).ranges == [hd(render.ranges)]
    end
  end

  test "a language geex keeps no TypeScript query for has no ranges", %{reactor: reactor} do
    assert {:ok, %{ranges: []}} = Reactor.await(reactor, 0)
  end

end
