defmodule Geex.Highlight.LayersTest do
  # Which capture decides a byte, the languages inside a text among them (ADR-0059 §5). The law:
  # what a byte gets is what the spans over it say, taken one at a time by the rule.
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Geex.Highlight.{Layers, Span}

  doctest Layers

  @names ~w(a b.c d.e.f none)

  defp spans do
    list_of(
      gen all(
            from <- integer(0..30),
            len <- integer(0..15),
            capture <- member_of(@names)
          ) do
        %Span{start_byte: from, end_byte: from + len, capture: capture}
      end,
      max_length: 10
    )
  end

  # In order, none overlapping.
  defp ranges do
    gen all(parts <- list_of(tuple({integer(0..8), integer(1..12)}), max_length: 4)) do
      {ranges, _end} =
        Enum.map_reduce(parts, 0, fn {gap, len}, at ->
          {{at + gap, at + gap + len}, at + gap + len}
        end)

      ranges
    end
  end

  defp layer do
    gen all(over <- boolean(), parts <- ranges(), spans <- spans()) do
      %{over: over, parts: parts, spans: spans}
    end
  end

  # The names over `byte`, the one that decides last, and those that name nothing left out.
  defp names(spans, byte) do
    spans
    |> Enum.filter(&(&1.start_byte <= byte and byte < &1.end_byte and &1.capture != "none"))
    |> Enum.sort_by(&{&1.start_byte - &1.end_byte, length(String.split(&1.capture, "."))})
    |> Enum.map(& &1.capture)
  end

  defp one(%{spans: spans, inner: inner}, byte) do
    Enum.reduce(inner, names(spans, byte), fn layer, below ->
      own = names(layer.spans, byte)

      cond do
        not Enum.any?(layer.parts, fn {from, to} -> from <= byte and byte < to end) -> below
        not layer.over -> own
        below == [] or own == [] -> below ++ own
        true -> below ++ ["over"] ++ own
      end
    end)
  end

  property "a byte gets what the spans over it say, its own language's after those around it" do
    check all(
            spans <- spans(),
            inner <- list_of(layer(), max_length: 4),
            ranges <- ranges()
          ) do
      found = %{spans: spans, inner: inner}
      name = fn capture -> if capture != "none", do: capture end
      narrower = fn below, name -> (below || []) ++ [name] end
      over = fn under, above -> under ++ ["over"] ++ above end

      expected =
        for {from, to} <- ranges, byte <- from..(to - 1)//1, one(found, byte) != [], into: %{} do
          {byte, one(found, byte)}
        end

      assert Layers.bytes(found, ranges, name, narrower, over) == expected
    end
  end
end
