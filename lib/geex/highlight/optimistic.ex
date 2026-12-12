defmodule Geex.Highlight.Optimistic do
  @moduledoc """
  The overlay a frame paints: the last highlight pass that landed, and the edits made since the
  text it read ([ADR-0035](../../../doc/adr/0035-the-loop-never-waits.md)). An edit moves no span:
  the edits are kept as one move (`Geex.Edit.Shift`), and a frame moves the spans it shows by it.
  So an edit and a frame cost what is on screen and the places edited, not the file's spans,
  however long a pass takes and however much is typed meanwhile (BUG-35, BUG-45).

  What it gives is what moving every span across each edit in turn gives. A move keeps spans in
  order, so the window a frame asks for is a window of the pass's own spans: `Shift.window/3` says
  which bytes of the text the pass read it is.

  While a pass runs, the edits made since the text it reads are kept apart as well, and are the
  overlay's when it lands. That holds for a file's first pass too, so what was typed while it ran
  doesn't throw its colours out of line.

  An `:unknown` footprint (the multi-block `edit` tool) can't be followed. It moves nothing and
  doesn't advance the overlay's version, so a frame keeps the moves the edits before it made. Pure.
  """

  alias Geex.Edit.{Footprint, Shift}
  alias Geex.Highlight.{Ranges, Span, SpanIndex}

  defstruct pass: nil, shown: nil, running: nil

  @typedoc "The edits made since a text: the version the last one made, and where the bytes went."
  @type moved :: {non_neg_integer(), Shift.t()}

  @typedoc """
  The pass that landed last (`nil` before the first): the version of the text it read, and its
  spans and ranges, indexed. Then the edits since that text (`shown`), and those since the text
  of the pass that started last (`running`, `nil` once that one has landed).
  """
  @type t :: %__MODULE__{
          pass:
            nil
            | %{version: non_neg_integer(), spans: SpanIndex.t(), ranges: Ranges.index()},
          shown: nil | moved(),
          running: nil | moved()
        }

  @typedoc "What a frame paints, and the version of the text it is for."
  @type window :: %{
          version: non_neg_integer(),
          spans: [Span.t()],
          ranges: [Ranges.range()]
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
  @spec landed(t(), non_neg_integer(), SpanIndex.t(), Ranges.index()) :: t()
  def landed(%__MODULE__{running: {_version, _shift} = since}, version, spans, ranges),
    do: %__MODULE__{
      pass: %{version: version, spans: spans, ranges: ranges},
      shown: since,
      running: nil
    }

  @doc """
  The spans and ranges over bytes `[from, to)` of the text now, in start order: what a frame
  paints. Its version is the last edit's, or the pass's when there is none since. `nil` before
  the first pass lands.
  """
  @spec window(t(), integer(), integer()) :: window() | nil
  def window(%__MODULE__{pass: nil}, _from, _to), do: nil

  def window(%__MODULE__{pass: pass, shown: {version, shift}}, from, to) do
    {from, to} = Shift.window(shift, from, to)

    %{
      version: version,
      spans:
        for(
          %Span{} = span <- SpanIndex.window(pass.spans, from, to),
          {s, e} <- [Shift.span(shift, span.start_byte, span.end_byte)],
          do: %{span | start_byte: s, end_byte: e}
        ),
      ranges:
        for(
          {s, e} <- Ranges.window(pass.ranges, from, to),
          {s, e} <- [Shift.span(shift, s, e)],
          do: {s, e}
        )
    }
  end

  @doc "The whole overlay, as `window/3` gives a part of it."
  @spec whole(t()) :: window() | nil
  def whole(%__MODULE__{} = overlay), do: window(overlay, 0, Shift.past())

  @doc "The last pass that landed as it was, without the edits since; `nil` before the first."
  @spec exact(t()) :: window() | nil
  def exact(%__MODULE__{pass: nil}), do: nil

  def exact(%__MODULE__{pass: pass}),
    do: %{pass | spans: SpanIndex.to_list(pass.spans), ranges: Ranges.to_list(pass.ranges)}
end
