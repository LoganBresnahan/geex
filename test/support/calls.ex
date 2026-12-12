defmodule Geex.Calls do
  @moduledoc """
  What a module's code calls, read from its compiled file, for the tests that hold a boundary:
  the pure core and a frame's drawing reach no process (`purity_test.exs`), only `Geex.Install`
  reaches the network (`install_test.exs`).

  It reads the abstract code in the beam's debug info rather than the import table, which holds
  only the functions called by name: a captured one (`&File.read/1`) isn't there, nor is a
  `receive`.
  """

  @typedoc """
  A function called or captured, `{module, name, arity}`. A `receive` is `{:erlang, :receive, 0}`,
  and a call on a module known only at run time (`mod.run(x)`) is `{:dynamic, name, arity}`.
  """
  @type call :: {module() | :dynamic, atom(), arity()}

  @doc "geex's own modules, as compiled for the tests (`test/support`'s among them)."
  @spec modules() :: [module()]
  def modules do
    for beam <- :code.lib_dir(:geex) |> Path.join("ebin/*.beam") |> Path.wildcard(),
        do: beam |> Path.basename(".beam") |> String.to_atom()
  end

  @doc """
  Every call `module` makes to another module when it runs, each once. Its macros' bodies run in
  the compiler instead, so they don't count. A compiled module's binary is read the same way.
  """
  @spec of(module() | binary()) :: [call()]
  def of(module) do
    {module, functions} = read(module)
    for {_, calls} <- functions, {to, _, _} = call <- calls, to != module, uniq: true, do: call
  end

  @doc """
  The same by function, private ones too, and with the calls a function makes to others of its own
  module: `%{{name, arity} => calls}`. What lets a search follow the functions a path goes
  through, where a module has others that do more.
  """
  @spec functions(module() | binary()) :: %{{atom(), arity()} => [call()]}
  def functions(module), do: module |> read() |> elem(1)

  defp read(module) when is_atom(module), do: module |> :code.which() |> read()

  defp read(beam) do
    {:ok, {module, [debug_info: {:debug_info_v1, backend, data}]}} =
      :beam_lib.chunks(beam, [:debug_info])

    {:ok, forms} = backend.debug_info(:erlang_v1, module, data, [])

    {module,
     for {:function, _, name, arity, clauses} <- forms, runs?(name), into: %{} do
       calls = for {to, fun, n} <- walk(clauses, []), uniq: true, do: {to || module, fun, n}
       {{name, arity}, calls}
     end}
  end

  # `__info__/1` is the compiler's own, in every module.
  defp runs?(:__info__), do: false
  defp runs?(name), do: not String.starts_with?(Atom.to_string(name), "MACRO-")

  # A function of the same module, called or captured by name alone: `nil` until `read/1` names it.
  defp walk({:call, _, {:atom, _, fun}, args}, acc),
    do: walk(args, [{nil, fun, length(args)} | acc])

  defp walk({:fun, _, {:function, fun, arity}}, acc) when is_atom(fun),
    do: [{nil, fun, arity} | acc]

  defp walk({:call, _, {:remote, _, {:atom, _, mod}, {:atom, _, fun}}, args}, acc),
    do: walk(args, [{mod, fun, length(args)} | acc])

  defp walk({:call, _, {:remote, _, mod, {:atom, _, fun}}, args}, acc),
    do: walk([mod | args], [{:dynamic, fun, length(args)} | acc])

  defp walk({:call, _, {:remote, _, mod, fun}, args}, acc),
    do: walk([mod, fun | args], [{:dynamic, :dynamic, length(args)} | acc])

  defp walk({:fun, _, {:function, {:atom, _, mod}, {:atom, _, fun}, {:integer, _, arity}}}, acc),
    do: [{mod, fun, arity} | acc]

  defp walk({:fun, _, {:function, mod, fun, arity}}, acc),
    do: walk([mod, fun, arity], [{:dynamic, :dynamic, 0} | acc])

  defp walk(receive, acc) when is_tuple(receive) and elem(receive, 0) == :receive,
    do: receive |> Tuple.to_list() |> tl() |> walk([{:erlang, :receive, 0} | acc])

  defp walk(node, acc) when is_tuple(node), do: node |> Tuple.to_list() |> walk(acc)
  defp walk([node | rest], acc), do: walk(rest, walk(node, acc))
  defp walk(_leaf, acc), do: acc
end
