defmodule Geex.Highlight.Layers do
  @moduledoc """
  What is highlighted over some bytes of a text, and what that makes each byte
  ([ADR-0059](../../../doc/adr/0059-keep-the-syntax-tree.md) §5): one rule for the editor
  (`Geex.Highlight.Paint`), a file printed in colour (`Geex.Ansi`) and the preview's code blocks
  (`Geex.Markdown.Layout`), so a byte looks the same in all three. Pure.

  Spans can overlap (an `escape` inside a `string`). Within one language the narrowest decides,
  and of two as wide the one whose name has more dots, the more particular one. Then each language
  inside the text has its own bytes, in turn: it takes them from the languages around it, colours
  and all, or is laid over what they gave, as Markdown's emphasis is over a heading.
  """

  alias Geex.Highlight.{Ranges, Span}

  @typedoc """
  What is over some bytes: the spans of the text's own language in the order they start, the
  ranges of its background (ADR-0056), and the languages inside, outer before inner.
  """
  @type found :: %{
          required(:spans) => [Span.t()],
          optional(:ranges) => [Ranges.range()],
          optional(:inner) => [layer()],
          optional(:version) => non_neg_integer()
        }

  @typedoc "A language inside: the bytes that are its own, its spans, and whether it is laid `over`."
  @type layer :: %{over: boolean(), parts: [Ranges.range()], spans: [Span.t()]}

  @doc """
  What each byte in `ranges` gets, as `byte => value`; a byte that gets nothing isn't in it. For a
  text with no languages inside, its `spans` alone will do.

  - `value_of` is given a capture's name, and gives its value or `nil` for nothing.
  - `narrower` is given what a byte has from a wider span of the same language, `nil` for nothing,
    and what a narrower one gives.
  - `over` is given what it has from the languages around, and what the one laid over them gives.

      iex> alias Geex.Highlight.{Layers, Span}
      iex> heading = %Span{start_byte: 0, end_byte: 4, capture: "title"}
      iex> strong = %Span{start_byte: 2, end_byte: 4, capture: "strong"}
      iex> inner = [%{over: true, parts: [{1, 4}], spans: [strong]}]
      iex> Layers.bytes(%{spans: [heading], inner: inner}, [{1, 3}], & &1, fn _, name -> name end, &(&1 <> " " <> &2))
      %{1 => "title", 2 => "title strong"}
      iex> Layers.bytes(%{spans: [heading], inner: [%{hd(inner) | over: false}]}, [{0, 3}], & &1, fn _, name -> name end, &(&1 <> &2))
      %{0 => "title", 2 => "strong"}
  """
  @spec bytes(
          [Span.t()] | found(),
          [Ranges.range()],
          (String.t() -> value | nil),
          (value | nil, value -> value),
          (value, value -> value)
        ) :: %{non_neg_integer() => value}
        when value: term()
  def bytes(spans, ranges, value_of, narrower, over) when is_list(spans),
    do: bytes(%{spans: spans}, ranges, value_of, narrower, over)

  def bytes(%{spans: spans} = found, ranges, value_of, narrower, over) do
    found
    |> Map.get(:inner, [])
    |> Enum.reduce(own(spans, ranges, value_of, narrower), fn layer, below ->
      parts = Ranges.cut(layer.parts, ranges)
      own = own(layer.spans, parts, value_of, narrower)

      if layer.over,
        do: Map.merge(below, own, fn _byte, under, above -> over.(under, above) end),
        else: below |> Map.drop(Enum.flat_map(parts, &every/1)) |> Map.merge(own)
    end)
  end

  # What the spans of one language give the bytes in `ranges`. A span's whole width decides, the
  # part of it outside them too.
  defp own(spans, ranges, value_of, narrower) do
    for(
      %Span{} = span <- spans,
      Ranges.over?(ranges, {span.start_byte, span.end_byte}),
      value = value_of.(span.capture),
      do: {span, value}
    )
    |> Enum.sort_by(fn {span, _value} ->
      {span.start_byte - span.end_byte, length(:binary.matches(span.capture, "."))}
    end)
    |> Enum.reduce(%{}, fn {span, value}, bytes ->
      [{span.start_byte, span.end_byte}]
      |> Ranges.cut(ranges)
      |> Enum.flat_map(&every/1)
      |> Enum.reduce(bytes, fn byte, bytes ->
        Map.update(bytes, byte, narrower.(nil, value), &narrower.(&1, value))
      end)
    end)
  end

  defp every({from, to}), do: from..(to - 1)//1
end
