defmodule Geex.Edit.Footprint do
  @moduledoc """
  The **byte footprint** of an edit command against the *pre-edit* document — the
  splice `%{at, removed, added}` (all byte counts) that turns the old text into the
  new one: at byte `at`, `removed` bytes are replaced by `added` bytes.

  It exists to shift a byte-oriented highlight overlay
  ([`Geex.Highlight.Span`](../highlight/span.ex)) across an edit *optimistically* —
  before the async re-highlight lands — so the tail of an edited line stays colour-
  aligned and doesn't flicker ([ADR-0022](../../../doc/adr/0022-capability-reactor.md)).
  The buffer computes it at dispatch (it has the pre-edit `Doc` + the command) and
  carries it on the change event; `Geex.Edit.Shift` puts a run of them together.

  `:unknown` for any command whose byte footprint isn't a single contiguous splice
  (today: the multi-block `edit` tool) — the consumer then falls back to re-highlight
  with no optimistic shift (one stale frame, acceptable off the interactive path).
  """

  alias Geex.Buffer.Doc
  alias Geex.Commands.{Delete, Insert, Replace}

  @type t :: %{at: non_neg_integer(), removed: non_neg_integer(), added: non_neg_integer()}

  @doc """
  The byte footprint **between two documents** — the minimal single splice that turns the text of
  `before` into `later`'s: what their longest common start, in bytes, and then their longest
  common end leave between them.

      iex> [before, later] = Enum.map(["one\\ntwo", "one\\ntoo"], &Geex.Buffer.Doc.new/1)
      iex> Geex.Edit.Footprint.between(before, later)
      %{at: 5, removed: 1, added: 1}

  Used for undo/redo ([ADR-0031](../../../doc/adr/0031-undo-redo-history-operations.md)),
  which take the document from another state rather than run a command with a known
  `of/2` footprint. The reactor shifts its overlay by this splice just like a forward edit, so an
  undo doesn't flash uncoloured while the re-highlight catches up. A step of several commands (a
  fast-forward's hunks) gives one splice around them all, the lines between them included.
  The footprint is expressed in `before`'s byte frame (the frame the live overlay is in).

  Found from the lines they share (`Geex.Buffer.Doc.shared/2`), so it costs the lines that changed,
  not the two texts.
  """
  @spec between(Doc.t(), Doc.t()) :: t()
  def between(%Doc{} = before, %Doc{} = later) do
    {first, last} = Doc.shared(before, later)
    {old, new} = {Doc.line_count(before) - last, Doc.line_count(later) - last}
    least = min(Doc.bytes(before), Doc.bytes(later))

    # One whose lines are all at the other's start ends there. Else they part within a line.
    at =
      if first == min(Doc.line_count(before), Doc.line_count(later)),
        do: least,
        else:
          Doc.byte_offset(before, {first, 0}) +
            :binary.longest_common_prefix([Doc.line(before, first), Doc.line(later, first)])

    # Never more than the start leaves of the shorter ("aa" to "aaa" is one byte more at 2), which is
    # what it comes to where one of them has no line of its own.
    ending = min(least - at, common_end(before, old, later, new))

    %{
      at: at,
      removed: Doc.bytes(before) - at - ending,
      added: Doc.bytes(later) - at - ending
    }
  end

  # The bytes two texts end with that are the same: the lines from row `old` of one and `new` of the
  # other on, the newline before those, and what the lines before that end with.
  defp common_end(before, old, later, new) do
    lines =
      if old == Doc.line_count(before),
        do: 0,
        else: Doc.bytes(before) - Doc.byte_offset(before, {old, 0}) + 1

    lines +
      :binary.longest_common_suffix([Doc.line(before, old - 1), Doc.line(later, new - 1)])
  end

  @doc "The byte footprint of `command` applied to the pre-edit `doc`, or `:unknown`."
  @spec of(Doc.t(), struct()) :: t() | :unknown
  def of(%Doc{} = doc, %Insert{line: line, col: col, text: text}),
    do: %{at: Doc.byte_offset(doc, {line, col}), removed: 0, added: byte_size(text)}

  def of(%Doc{} = doc, %Delete{line: line, col: col, count: count}) do
    at = Doc.byte_offset(doc, {line, col})
    %{at: at, removed: Doc.byte_offset(doc, {line, col + count}) - at, added: 0}
  end

  def of(%Doc{} = doc, %Replace{
        start_line: sl,
        start_col: sc,
        end_line: el,
        end_col: ec,
        text: text
      }) do
    s = Doc.byte_offset(doc, {sl, sc})
    e = Doc.byte_offset(doc, {el, ec})
    %{at: s, removed: e - s, added: byte_size(text)}
  end

  def of(%Doc{}, _command), do: :unknown
end
