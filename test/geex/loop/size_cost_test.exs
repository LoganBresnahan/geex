defmodule Geex.Loop.SizeCostTest do
  # ADR-0035's frame rule, held to the size of the file itself: what the loop does for an event and
  # its frame, in its own process, is the same in a file of 1,000 lines and in one a hundred times as
  # long, whose screens are alike but for the line numbers. `frame_cost_test.exs` bounds what it
  # costs; a walk of every line hides under such a bound (a hundred thousand reductions of 300,000),
  # and stands out here. Counted in reductions (ADR-0057), the least of five runs. Uses the global
  # Session and Renderer, so not async.
  use ExUnit.Case, async: false

  alias Geex.{Cost, Loop, Session}

  @line "  def add(a, b), do: a + b\n"

  setup do
    dir = Path.join(System.tmp_dir!(), "geex_size_cost_#{Geex.Fixtures.uniq()}")
    File.mkdir_p!(dir)
    Session.set_start(dir)

    on_exit(fn ->
      for %{pid: pid} <- Session.buffers(),
          do: DynamicSupervisor.terminate_child(Geex.BufferSupervisor, pid)

      Session.set_active_buffer(nil)
      File.rm_rf(dir)
    end)

    %{dir: dir}
  end

  # A loop on a file of `lines` lines, its cursor in the middle, drawn once.
  defp open(dir, lines) do
    path = Path.join(dir, "#{lines}.txt")
    File.write!(path, String.duplicate(@line, lines))
    {:ok, pid} = Session.open_file(path)
    Session.set_cursor({div(lines, 2), 3})
    state = %{Loop.new_state(120, 40) | tree_shown: false, edits_shown: false}
    {:noreply, state} = Loop.handle_info({:geex_active_buffer, pid}, state)
    repaint(state)
  end

  defp repaint(state), do: elem(Loop.handle_info(:repaint, state), 1)

  defp send_event(state, event), do: elem(Loop.handle_info({:geex_io, event}, state), 1)

  defp wheel(button), do: {:mouse, %{action: :wheel, button: button, x: 20, y: 10, mods: []}}

  test "a frame costs the same in a file a hundred times as long", %{dir: dir} do
    events = [nothing: nil, the_wheel: wheel(:down)]

    [short, long] =
      for lines <- [1_000, 100_000] do
        state = open(dir, lines)

        for {name, event} <- events, into: %{} do
          f = fn -> repaint(if(event, do: send_event(state, event), else: state)) end
          {name, Enum.min(for _ <- 1..5, do: elem(Cost.reductions(f), 0))}
        end
      end

    for {name, _event} <- events do
      assert long[name] < 1.25 * short[name],
             "#{name}: #{long[name]} reductions, #{short[name]} in the short file"
    end
  end
end
