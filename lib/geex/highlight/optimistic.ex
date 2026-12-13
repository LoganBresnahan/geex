defmodule Geex.Highlight.Optimistic do
  @moduledoc """
  The overlay a frame paints: the last highlight pass that landed, and the edits made since the
  text it read ([ADR-0035](../../../doc/adr/0035-the-loop-never-waits.md)). An edit moves no span:
  the edits are kept as one move (`Geex.Edit.Shift`), and a frame moves the spans it shows by it.
  So an edit and a frame cost what is on screen and the places edited, not the file's spans,
  however long a pass takes and however much is typed meanwhile (BUG-35, BUG-45).

  A frame asks in two steps, since what a pass found is asked of its syntax tree
  (`Geex.Highlight.Syntax`, [ADR-0059](../../../doc/adr/0059-keep-the-syntax-tree.md)), which this
  module only keeps: `ask/2` says which bytes of the text the pass read are over those on screen,
  and `show/3` moves what was found there to where it is now. That gives what moving every span
  across each edit in turn would. (A move keeps spans in order, so a window of the text now is a
  window of the text the pass read.)

  While a pass runs, the edits made since the text it reads are kept apart as well, and are the
  overlay's when it lands. That holds for a file's first pass too, so what was typed while it ran
  doesn't throw its colours out of line.

  An `:unknown` footprint (the multi-block `edit` tool) can't be followed. It moves nothing and
  doesn't advance the overlay's version, so a frame keeps the moves the edits before it made. Pure.
  """

  alias Geex.Edit.{Footprint, Shift}
  alias Geex.Highlight.{Layers, Ranges, Span, Syntax}

  defstruct pass: nil, shown: nil, running: nil

  @typedoc "The edits made since a text: the version the last one made, and where the bytes went."
  @type moved :: {non_neg_integer(), Shift.t()}

  @typedoc """
  The pass that landed last (`nil` before the first): the version of the text it read, and its
  syntax. Then the edits since that text (`shown`), and those since the text of the pass that
  started last (`running`, `nil` once that one has landed).
  """
  @type t :: %__MODULE__{
          pass: nil | %{version: non_neg_integer(), syntax: Syntax.t()},
          shown: nil | moved(),
          running: nil | moved()
        }

  @doc "Before the first pass: nothing to paint."
  @spec new() :: t()
  def new, do: %__MODULE__{}

  @doc "A pass over the text at `version` started. One that ran before it and failed is forgotten."
  @spec started(t(), non_neg_integer()) :: t()
  def started(%__MODULE__{} = overlay, version),
    do: %{overlay | running: {version, Shift.none()}}

  @doc """
  An edit made the text's `version`; its `footprint` is in the text before it, `:unknown` when it
  isn't one splice. An edit already in the text a pass read changes nothing for that pass.
  """
  @spec edit(t(), non_neg_integer(), Footprint.t() | :unknown) :: t()
  def edit(%__MODULE__{shown: shown, running: running} = overlay, version, footprint) do
    %{
      overlay
      | shown: moved(shown, version, footprint),
        running: moved(running, version, footprint)
    }
  end

  defp moved({last, shift}, version, %{} = footprint) when version > last,
    do: {version, Shift.add(shift, footprint)}

  defp moved(moved, _version, _footprint), do: moved

  @doc "The pass that was running landed: it read the text at `version`."
  @spec landed(t(), non_neg_integer(), Syntax.t()) :: t()
  def landed(%__MODULE__{running: {_version, _shift} = since}, version, syntax),
    do: %__MODULE__{pass: %{version: version, syntax: syntax}, shown: since, running: nil}

  @doc """
  The bytes of the text the last pass read to look over for what is over the bytes `ranges` of the
  text now: sorted, none overlapping, and never too few. `nil` before the first pass lands.
  """
  @spec ask(t(), [{integer(), integer()}]) :: [Ranges.range()] | nil
  def ask(%__MODULE__{pass: nil}, _ranges), do: nil

  def ask(%__MODULE__{shown: {_version, shift}}, ranges) do
    ranges
    |> Enum.map(fn {from, to} ->
      {from, to} = Shift.window(shift, from, to)
      # Bytes typed since are none of the old text's. What is over them is what lies across the
      # place they were typed at, so that is asked about with a byte on each side.
      {max(min(from, to) - 1, 0), max(from, to) + 1}
    end)
    |> Ranges.join()
  end

  @doc """
  What of `found`, the answer to `ask/2`'s question, is over the bytes `ranges` of the text now,
  where it is now: what a frame paints. Its version is the last edit's, or the pass's when there
  is none since.
  """
  @spec show(t(), Layers.found(), [{integer(), integer()}]) :: Layers.found()
  def show(%__MODULE__{shown: {version, shift}}, found, ranges) do
    %{
      version: version,
      spans: spans(found.spans, shift, ranges),
      ranges: parts(found.ranges, shift, ranges),
      inner:
        for(
          layer <- found.inner,
          parts = parts(layer.parts, shift, ranges),
          parts != [],
          do: %{layer | parts: parts, spans: spans(layer.spans, shift, ranges)}
        )
    }
  end

  defp spans(spans, shift, ranges) do
    for %Span{} = span <- spans,
        {from, to} <- [Shift.span(shift, span.start_byte, span.end_byte)],
        Ranges.over?(ranges, {from, to}),
        do: %{span | start_byte: from, end_byte: to}
  end

  defp parts(parts, shift, ranges) do
    for {from, to} <- parts,
        {from, to} <- [Shift.span(shift, from, to)],
        Ranges.over?(ranges, {from, to}),
        do: {from, to}
  end
end
