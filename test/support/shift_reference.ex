defmodule Geex.ShiftReference do
  @moduledoc """
  What one edit does to highlighted spans, written out plainly: the rule `Geex.Edit.Shift` keeps
  a run of edits by, and what its tests and the highlighter's hold it to. Applied to each edit in
  turn it is right for any run, and walks every span each time, which is what `Geex.Edit.Shift`
  is there to avoid (BUG-35, BUG-45).

  An edit replaces `removed` bytes at `at` with `added` new ones. A byte before `at` stays, one
  past the removed bytes moves by `added - removed`, and one among them lands on `at`. A span that
  starts exactly at `at` moves past the new bytes and one that ends there stays, so a character
  typed between two tokens takes neither's colour. A span left with no bytes is dropped.
  """

  alias Geex.Highlight.Span

  @doc "`spans` after one edit."
  def spans(spans, %{at: at, removed: removed, added: added}) do
    removed_end = at + removed
    by = added - removed

    Enum.flat_map(spans, fn %Span{start_byte: from, end_byte: to} = span ->
      from =
        cond do
          from < at -> from
          from >= removed_end -> from + by
          true -> at
        end

      to =
        cond do
          to <= at -> to
          to >= removed_end -> to + by
          true -> at
        end

      if to > from, do: [%{span | start_byte: from, end_byte: to}], else: []
    end)
  end

  @doc "`ranges`, `{from, to}` each, after one edit."
  def ranges(ranges, footprint) do
    ranges
    |> Enum.map(fn {from, to} -> %Span{start_byte: from, end_byte: to, capture: nil} end)
    |> spans(footprint)
    |> Enum.map(&{&1.start_byte, &1.end_byte})
  end
end
