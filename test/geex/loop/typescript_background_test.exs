defmodule Geex.Loop.TypeScriptBackgroundTest do
  # The TypeScript background drawn by the loop (ADR-0056 §4, §6): a .ts file open with its
  # reactor, painted through handle_info/2 in Birds of Paradise; the setting off draws none.
  # Uses the global Session and Renderer, so not async.
  use ExUnit.Case, async: false

  alias Geex.{Loop, Renderer, Screen, Session}
  alias Geex.Highlight.Reactor

  @ts {:rgb, 0x36, 0x36, 0x42}

  setup do
    dir = Path.join(System.tmp_dir!(), "geex_ts_bg_#{Geex.Fixtures.uniq()}")
    File.mkdir_p!(dir)
    Session.set_start(dir)

    on_exit(fn ->
      for %{pid: pid} <- Session.buffers(),
          do: DynamicSupervisor.terminate_child(Geex.BufferSupervisor, pid)

      Session.set_active_buffer(nil)
      File.rm_rf(dir)
    end)

    path = Path.join(dir, "a.ts")
    File.write!(path, "function plain(a, b) { return a + b; }\nlet n: number = 1;\n")
    {:ok, pid} = Session.open_file(path)
    reactor = start_supervised!({Reactor, buffer: pid, language: "typescript"})
    {:ok, %{ranges: [_]}} = Reactor.await(reactor, 0)
    Session.set_cursor({0, 0})

    state = %{
      Loop.new_state(60, 10)
      | tree_shown: false,
        edits_shown: false,
        theme: Geex.Fixtures.birds()
    }

    {:noreply, state} = Loop.handle_info({:geex_active_buffer, pid}, state)
    %{state: state}
  end

  defp repaint(state) do
    {:noreply, _state} = Loop.handle_info(:repaint, state)
    Renderer.current()
  end

  # The screen columns of `row` on the TypeScript background.
  defp marked(screen, row),
    do: for(x <- 0..(screen.w - 1), Screen.get_cell(screen, x, row).bg == @ts, do: x)

  defp row_text(screen, row),
    do: Enum.map_join(0..(screen.w - 1), &Screen.get_cell(screen, &1, row).char)

  test "the annotation is drawn on the background, the JavaScript isn't; off, nothing is",
       %{state: state} do
    screen = repaint(state)
    y = Enum.find(0..(screen.h - 1), &(row_text(screen, &1) =~ "let n"))
    x0 = :binary.match(row_text(screen, y), ": number") |> elem(0)

    # `: number` (8 columns), exactly; the plain function on its line gets none.
    assert marked(screen, y) == Enum.to_list(x0..(x0 + 7))
    plain = Enum.find(0..(screen.h - 1), &(row_text(screen, &1) =~ "function plain"))
    assert marked(screen, plain) == []

    off = repaint(Loop.apply_settings(state, %{"typescript_background" => false}))
    assert marked(off, y) == []
    assert row_text(off, y) == row_text(screen, y)
  end
end
