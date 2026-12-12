defmodule Geex.Highlight.Optimistic do
  @moduledoc """
  The overlay a frame paints: the last exact highlight pass, indexed, and the edits made since it
  ([ADR-0035](../../../doc/adr/0035-the-loop-never-waits.md)'s BUG-35 amendment). An edit is kept,
  not applied. A frame shifts only the spans it shows, through each edit (`Span.shift/2`), so a
  typed character costs what the screen shows, not every span in the file. Before BUG-35's fix,
  each edit shifted every span and the next frame sorted them all again: about 4 million
  reductions a keystroke on a 900 KB file.

  The result is the one shifting every span across each edit in turn gives (`Span.shift_all/2`,
  `Ranges.shift/2`). A shift keeps spans in start order and decides each span on its own, so a
  window needs only the spans the edits could have moved into it. Each edit moves a byte right by
  at most the bytes it added, and left by at most the bytes it removed. So the window is looked up
  in the pass's index, widened by those totals and by the longest span, and then each span found
  is shifted and checked.

  When a pass lands, the overlay rebases onto it and keeps only the edits made after the text that
  pass highlighted. The edits kept are at most those made while one pass ran. If passes keep
  failing, every edit past the 32nd applies the oldest one to every span: the cost before BUG-35,
  less its sort, since a shift keeps the order.

  An `:unknown` footprint (the multi-block `edit` tool) can't be shifted. It is kept, it moves
  nothing, and it doesn't advance the overlay's version, so a frame keeps the shifts the edits
  before it made. Pure.
  """

  alias Geex.Edit.Footprint
  alias Geex.Highlight.{Ranges, Span, SpanIndex}

  @max_edits 32

  @enforce_keys [:base_version, :spans, :ranges]
  defstruct [:base_version, :spans, :ranges, edits: []]

  @typedoc """
  The pass's spans and ranges, indexed (`spans`, `ranges`), at the text version their positions
  are in (`base_version`), and the edits since, newest first, each with its version.
  """
  @type t :: %__MODULE__{
          base_version: non_neg_integer(),
          spans: SpanIndex.t(),
          ranges: Ranges.index(),
          edits: [{non_neg_integer(), Footprint.t() | :unknown}]
        }

  @doc "The overlay of a pass over the text at `version`: its spans indexed, and its ranges."
  @spec new(non_neg_integer(), SpanIndex.t(), [Ranges.range()]) :: t()
  def new(version, spans, ranges),
    do: %__MODULE__{base_version: version, spans: spans, ranges: Ranges.index(ranges)}

  @doc """
  The text changed to `version` by an edit of byte `footprint` (`:unknown` when it isn't one
  splice): kept, for the frames to apply.
  """
  @spec edit(t(), non_neg_integer(), Footprint.t() | :unknown) :: t()
  def edit(%__MODULE__{edits: edits} = overlay, version, footprint) do
    edits = [{version, footprint} | edits]

    if length(edits) > @max_edits,
      do: apply_oldest(%{overlay | edits: edits}),
      else: %{overlay | edits: edits}
  end

  @doc """
  A pass over the text at `version` landed: the overlay rebases onto it, keeping the edits made
  after that text. A pass older than the overlay's own base (which only an edit applied past the
  32nd makes) changes nothing.
  """
  @spec landed(t(), non_neg_integer(), SpanIndex.t(), [Ranges.range()]) :: t()
  def landed(%__MODULE__{base_version: base, edits: edits}, version, spans, ranges)
      when version >= base,
      do: %{new(version, spans, ranges) | edits: Enum.filter(edits, fn {v, _} -> v > version end)}

  def landed(%__MODULE__{} = overlay, _version, _spans, _ranges), do: overlay

  @doc """
  The version the overlay shows: the newest edit that moved it, else its pass's.

      iex> alias Geex.Highlight.{Optimistic, SpanIndex}
      iex> Optimistic.new(3, SpanIndex.build([]), [])
      ...> |> Optimistic.edit(4, %{at: 0, removed: 0, added: 1})
      ...> |> Optimistic.edit(5, :unknown)
      ...> |> Optimistic.version()
      4
  """
  @spec version(t()) :: non_neg_integer()
  def version(%__MODULE__{base_version: base, edits: edits}),
    do: Enum.find_value(edits, base, fn {v, fp} -> if fp != :unknown, do: v end)

  @doc """
  The spans and ranges over bytes `[from, to)` of the text now, in start order: what a frame
  paints.
  """
  @spec window(t(), integer(), integer()) :: %{
          version: non_neg_integer(),
          spans: [Span.t()],
          ranges: [Ranges.range()]
        }
  def window(%__MODULE__{} = overlay, from, to) do
    case known(overlay.edits) do
      [] ->
        %{
          version: overlay.base_version,
          spans: SpanIndex.window(overlay.spans, from, to),
          ranges: Ranges.window(overlay.ranges, from, to)
        }

      footprints ->
        {added, removed} =
          Enum.reduce(footprints, {0, 0}, fn fp, {a, r} -> {a + fp.added, r + fp.removed} end)

        {_tuple, longest} = overlay.spans
        candidates = SpanIndex.starting(overlay.spans, from - added - longest, to + removed)

        ranges =
          for {s, e} <- Ranges.window(overlay.ranges, from - added, to + removed),
              span = shift(%Span{start_byte: s, end_byte: e, capture: nil}, footprints),
              span.start_byte < to and span.end_byte > from,
              do: {span.start_byte, span.end_byte}

        %{
          version: version(overlay),
          spans:
            for(
              span <- candidates,
              span = shift(span, footprints),
              span.start_byte < to and span.end_byte > from,
              do: span
            ),
          ranges: ranges
        }
    end
  end

  @doc "The whole overlay, every span and range shifted through every edit."
  @spec whole(t()) :: %{
          version: non_neg_integer(),
          spans: [Span.t()],
          ranges: [Ranges.range()]
        }
  def whole(%__MODULE__{} = overlay) do
    footprints = known(overlay.edits)

    %{
      version: version(overlay),
      spans: Enum.reduce(footprints, SpanIndex.to_list(overlay.spans), &Span.shift_all(&2, &1)),
      ranges: Enum.reduce(footprints, Tuple.to_list(overlay.ranges), &Ranges.shift(&2, &1))
    }
  end

  # The footprints that move bytes, oldest first.
  defp known(edits) do
    Enum.reduce(edits, [], fn
      {_v, :unknown}, acc -> acc
      {_v, fp}, acc -> [fp | acc]
    end)
  end

  # `span` through each footprint in turn, or nil once one deletes it.
  defp shift(span, []), do: span

  defp shift(span, [fp | rest]) do
    case Span.shift(span, fp) do
      nil -> nil
      shifted -> shift(shifted, rest)
    end
  end

  # Past @max_edits, the oldest edit is applied to every span and range. A shift keeps the spans
  # in start order, so the index is rebuilt without a sort. An `:unknown` one moves nothing.
  defp apply_oldest(%__MODULE__{edits: edits} = overlay) do
    {rest, [{version, footprint}]} = Enum.split(edits, -1)

    case footprint do
      :unknown ->
        %{overlay | edits: rest}

      fp ->
        spans =
          overlay.spans |> SpanIndex.to_list() |> Span.shift_all(fp) |> SpanIndex.from_sorted()

        ranges = overlay.ranges |> Tuple.to_list() |> Ranges.shift(fp) |> Ranges.index()
        %{overlay | base_version: version, spans: spans, ranges: ranges, edits: rest}
    end
  end
end
