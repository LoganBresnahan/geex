defmodule Geex.Loop.StateTest do
  use ExUnit.Case, async: true

  # The modules whose functions take the loop's state.
  @sources ["lib/geex/loop.ex"] ++
             for(
               name <- ~w(frame popup preview_pane status_line text_pane),
               do: "lib/geex/loop/#{name}.ex"
             )

  # The compiler catches a field the state doesn't have where it knows the value is the struct, and
  # it forgets that of a value a private function returned. So a head that takes the state by name
  # alone (or as a bare map) is a place where a misspelled field compiles.
  test "every function that takes the loop's state names its struct" do
    plain =
      for path <- @sources, {name, line, args} <- heads(path), arg <- args, not typed?(arg) do
        "#{path}:#{line} #{name}"
      end

    assert plain == []
  end

  defp typed?({:state, _, nil}), do: false
  defp typed?({:=, _, [{:%{}, _, _}, {:state, _, nil}]}), do: false
  defp typed?(_arg), do: true

  # Each clause's name, line and arguments; a head without a body (`def f(state, id \\ nil)`) can't
  # take a pattern.
  defp heads(path) do
    {_, found} =
      path
      |> File.read!()
      |> Code.string_to_quoted!(file: path)
      |> Macro.prewalk([], fn
        {kind, meta, [head, _body]} = node, acc when kind in [:def, :defp] ->
          case head do
            {:when, _, [{name, _, args} | _]} when is_list(args) ->
              {node, [{name, meta[:line], args} | acc]}

            {name, _, args} when is_list(args) ->
              {node, [{name, meta[:line], args} | acc]}

            _no_arguments ->
              {node, acc}
          end

        node, acc ->
          {node, acc}
      end)

    Enum.reverse(found)
  end
end
