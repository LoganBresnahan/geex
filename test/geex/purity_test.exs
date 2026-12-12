defmodule Geex.PurityTest do
  # Invariant 3 (ADR-0014's 2026-12-11 amendment): the pure core is values in, values out, so a
  # recorded history replays to the same text every time. Code that can't reach a process, the
  # clock, a file or chance can't depend on one, so this reads what each pure module's compiled
  # code calls, and what the geex modules it calls call, all the way down.
  use ExUnit.Case, async: true

  alias Geex.Calls

  # The core invariant 3 names, then the others documented as pure. Every command joins them.
  @pure [
    Geex.Runner,
    Geex.History,
    Geex.Blame,
    Geex.Coord,
    Geex.Fuzzy,
    Geex.Selection,
    Geex.Width,
    Geex.Edit.Footprint,
    Geex.Edit.LineDiff,
    Geex.Edit.Merge,
    Geex.Edit.Resolve,
    Geex.Highlight.Optimistic,
    Geex.Highlight.Ranges,
    Geex.Highlight.SpanIndex,
    Geex.Input.Parser,
    Geex.Input.Paste,
    Geex.Layout,
    Geex.Loop.Bindings,
    Geex.Loop.KeyHelp,
    Geex.Loop.Keymap,
    Geex.Loop.Mouse,
    Geex.Loop.Output,
    Geex.Loop.Panes,
    Geex.Loop.TabBar,
    Geex.Loop.Verbs,
    Geex.Markdown.Layout,
    Geex.Markdown.Place,
    Geex.MCP.Schema,
    Geex.Minibuffer,
    Geex.Screen,
    Geex.Search
  ]

  # Elixir's and OTP's modules whose functions only work out a value …
  @values [
    Access,
    ArgumentError,
    Enum,
    Integer,
    Kernel,
    Keyword,
    List,
    Map,
    MapSet,
    Range,
    Regex,
    Stream,
    String,
    String.Chars,
    :array,
    :binary,
    :lists,
    :maps,
    :re,
    :unicode,
    :unicode_util
  ]

  # … but for these, which draw at random or wait.
  @not_values [
    {Enum, :random, 1},
    {Enum, :shuffle, 1},
    {Enum, :take_random, 2},
    {Stream, :interval, 1},
    {Stream, :timer, 1}
  ]

  # Single functions of modules that can do more. `:elixir_erl_pass`'s are how the compiler
  # writes `map.field`.
  @functions [
    {Exception, :message, 1},
    {Exception, :normalize, 3},
    {Path, :basename, 1},
    {Path, :extname, 1},
    {:elixir_erl_pass, :no_parens_remote, 2},
    {:elixir_erl_pass, :parens_map_field, 2}
  ]

  # The same of `:erlang`, whose others are processes, ports, the clock and the node. Operators
  # aren't calls in the compiled form, apart from a few.
  @bifs ~w(
    ++ -- - atom_to_binary binary_part binary_to_atom binary_to_integer byte_size element error
    float_to_binary hd integer_to_binary iolist_to_binary is_atom is_binary is_boolean is_float
    is_function is_integer is_list is_map is_map_key is_tuple length list_to_tuple map_get
    map_size max min tl trunc tuple_size tuple_to_list
  )a

  # What one module alone may do: keep a constant compiled, the same whenever it is read
  # (BUG-36), or call a command on its module, each of which is checked here.
  @allowed [
    {Geex.Ascii, {:persistent_term, :get, 2}},
    {Geex.Ascii, {:persistent_term, :put, 2}},
    {Geex.Shell.Text, {:persistent_term, :get, 2}},
    {Geex.Shell.Text, {:persistent_term, :put, 2}},
    {Geex.Runner, {:dynamic, :run, 2}},
    {Geex.MCP.Schema, {:dynamic, :__command__, 0}},
    {Geex.MCP.Schema, {:dynamic, :__fields__, 0}}
  ]

  test "the pure core reaches no process, clock, file or chance" do
    commands = for mod <- Calls.modules(), command?(mod), do: mod
    assert Geex.Commands.Edit in commands

    assert impure(@pure ++ commands) == []
  end

  # Else an empty answer above could mean the search went nowhere.
  test "a module that does is named, with the way there" do
    assert "Geex.Dispatch > Geex.Session calls GenServer.call/2" in impure([Geex.Dispatch])
  end

  describe "Geex.Calls.of/1" do
    test "sees every way a module reaches out: a call, a capture, a receive, a late module" do
      {:module, _, beam, _} =
        defmodule Probe do
          # Mix keeps none for a test file's modules.
          @compile {:debug_info, true}

          defmacro in_the_compiler(path), do: File.read!(path)

          def called(path), do: fn -> if(path, do: File.read(path)) end
          def captured, do: &File.write/2
          def waits, do: receive(do: (message -> message))

          def waits_a_while do
            receive do
              message -> message
            after
              0 -> node()
            end
          end

          def sends(pid), do: send(pid, :hi)
          def late(mod), do: mod.run(1, 2)
          def applied(args), do: apply(Geex.Session, :view, args)
        end

      assert Enum.sort(Calls.of(beam)) ==
               Enum.sort([
                 {File, :read, 1},
                 {File, :write, 2},
                 {:dynamic, :run, 2},
                 {:erlang, :apply, 3},
                 {:erlang, :node, 0},
                 {:erlang, :receive, 0},
                 {:erlang, :send, 2}
               ])
    end
  end

  defp command?(mod), do: Code.ensure_loaded?(mod) and function_exported?(mod, :__command__, 0)

  # Each call from `mods`, or from a geex module they lead to, that isn't a value worked out.
  defp impure(mods) do
    own = MapSet.new(Calls.modules())

    for {mod, way} <- reached(Enum.map(mods, &[&1]), own, %{}),
        {to, name, arity} = call <- Calls.of(mod),
        to not in own and not value?(call) and {mod, call} not in @allowed do
      "#{way |> Enum.reverse() |> Enum.map_join(" > ", &inspect/1)} calls " <>
        "#{inspect(to)}.#{name}/#{arity}"
    end
  end

  # Every geex module the ones at the front of `ways` lead to, with the way there.
  defp reached([], _own, seen), do: seen

  defp reached([[mod | _] = way | ways], own, seen) do
    if is_map_key(seen, mod) do
      reached(ways, own, seen)
    else
      next = for {to, _, _} <- Calls.of(mod), to in own, uniq: true, do: [to | way]
      reached(ways ++ next, own, Map.put(seen, mod, way))
    end
  end

  defp value?({:erlang, name, _}), do: name in @bifs

  defp value?({mod, _, _} = call),
    do: (mod in @values and call not in @not_values) or call in @functions
end
