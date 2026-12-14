defmodule Geex.PurityTest do
  # Invariant 3 (ADR-0014's 2026-12-11 amendments): the pure core is values in, values out, so a
  # recorded history replays to the same text every time. Code that can't reach a process, the
  # clock, a file or chance can't depend on one, so this reads what each pure module's compiled
  # code calls, and what the geex modules it calls call, all the way down. Drawing a frame is held
  # to the same.
  use ExUnit.Case, async: true

  alias Geex.Calls

  # The core invariant 3 names, then the others documented as pure. Every command joins them. A
  # module one of them calls counts whole, whichever of its functions is called, which keeps the
  # layers apart.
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
    Geex.Edit.LineMatch,
    Geex.Edit.Merge,
    Geex.Edit.Resolve,
    Geex.Edit.Shift,
    Geex.Highlight.Injections,
    Geex.Highlight.Layers,
    Geex.Highlight.Optimistic,
    Geex.Highlight.Ranges,
    Geex.Input.Parser,
    Geex.Input.Paste,
    Geex.Layout,
    Geex.Loop.Bindings,
    Geex.Loop.Extent,
    Geex.Loop.KeyHelp,
    Geex.Loop.Keymap,
    Geex.Loop.Mouse,
    Geex.Loop.Output,
    Geex.Loop.Panes,
    Geex.Loop.Popup,
    Geex.Loop.ScrollBar,
    Geex.Loop.TabBar,
    Geex.Loop.Verbs,
    Geex.Loop.Viewport,
    Geex.Markdown.Layout,
    Geex.Markdown.Place,
    Geex.MCP.Schema,
    Geex.Minibuffer,
    Geex.Screen,
    Geex.Search,
    Geex.Tree.Marks
  ]

  # What draws a frame besides. It calls modules that do more than it needs (`Geex.Theme` loads
  # theme files, `Geex.Markdown.Preview` is a process), so for these only the functions called
  # count.
  @drawing [
    Geex.Highlight.Paint,
    Geex.Loop.Frame,
    Geex.Loop.PreviewPane,
    Geex.Loop.State,
    Geex.Loop.StatusLine,
    Geex.Loop.TextPane,
    Geex.Markdown.Style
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
    :math,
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
    {Path, :dirname, 1},
    {Path, :extname, 1},
    {Path, :relative_to, 2},
    {:elixir_erl_pass, :no_parens_remote, 2},
    {:elixir_erl_pass, :parens_map_field, 2},
    {:file, :format_error, 1}
  ]

  # The same of `:erlang`, whose others are processes, ports, the clock and the node. Operators
  # aren't calls in the compiled form, apart from a few.
  @bifs ~w(
    ++ -- - atom_to_binary binary_part binary_to_atom binary_to_integer byte_size element error
    float_to_binary hd integer_to_binary iolist_to_binary is_atom is_binary is_bitstring is_boolean
    is_float is_function is_integer is_list is_map is_map_key is_tuple length list_to_bitstring
    list_to_tuple map_get map_size max min phash2 round tl trunc tuple_size tuple_to_list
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

    assert impure(@pure ++ commands, :modules) == []
  end

  test "nor does drawing a frame" do
    assert impure(@drawing, :functions) == []
  end

  # Else an empty answer above could mean the search went nowhere.
  test "a module that does is named, with the way there" do
    way = "Geex.Dispatch.run/2 > Geex.Session.active_buffer/0 calls GenServer.call/2"
    assert way in impure([Geex.Dispatch], :functions)
    # By modules, asking `Geex.Theme` for a colour counts the files it can read too.
    assert Enum.any?(impure([Geex.Loop.StatusLine], :modules), &(&1 =~ "calls File.read/1"))
  end

  describe "Geex.Calls" do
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
          def inside(paths), do: {Enum.map(paths, &private/1), called("a")}
          defp private(path), do: File.read(path)
        end

      # And which function made each, one of its own module's among them.
      assert %{{:inside, 1} => inside, {:private, 1} => [{File, :read, 1}]} =
               Calls.functions(beam)

      assert Enum.sort(inside) ==
               [
                 {Enum, :map, 2},
                 {Geex.PurityTest.Probe, :called, 1},
                 {Geex.PurityTest.Probe, :private, 1}
               ]

      assert Enum.sort(Calls.of(beam)) ==
               Enum.sort([
                 {Enum, :map, 2},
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

  # Each call from a function of `mods`, or from a geex function they lead to, that isn't a value
  # worked out, with the way there. By `:functions`, a call leads to the function called; by
  # `:modules`, to every function of its module.
  defp impure(mods, by) do
    calls = Map.new(Calls.modules(), &{&1, Calls.functions(&1)})
    all = fn mod -> for {name, arity} <- Map.keys(calls[mod]), do: {mod, name, arity} end
    to = if by == :modules, do: fn {mod, _, _} -> all.(mod) end, else: &[&1]

    for {{mod, name, arity}, way} <- reached(Enum.flat_map(mods, all), calls, to),
        {to, _, _} = call <- calls[mod][{name, arity}],
        not is_map_key(calls, to) and not value?(call) and {mod, call} not in @allowed do
      "#{way |> Enum.reverse() |> Enum.map_join(" > ", &mfa/1)} calls #{mfa(call)}"
    end
  end

  defp mfa({mod, name, arity}), do: "#{inspect(mod)}.#{name}/#{arity}"

  # Every geex function the `from` functions lead to, with the way there, the shortest first.
  defp reached(from, calls, to), do: reached(Enum.map(from, &[&1]), calls, to, %{})

  defp reached([], _calls, _to, seen), do: seen

  defp reached(ways, calls, to, seen) do
    {next, seen} =
      Enum.flat_map_reduce(ways, seen, fn [{mod, name, arity} = at | _] = way, seen ->
        if is_map_key(seen, at) do
          {[], seen}
        else
          made = Map.fetch!(calls[mod], {name, arity})
          next = for {m, _, _} = call <- made, is_map_key(calls, m), f <- to.(call), do: [f | way]
          {next, Map.put(seen, at, way)}
        end
      end)

    reached(next, calls, to, seen)
  end

  defp value?({:erlang, name, _}), do: name in @bifs

  defp value?({mod, _, _} = call),
    do: (mod in @values and call not in @not_values) or call in @functions
end
