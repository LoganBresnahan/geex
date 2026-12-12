defmodule Geex.Loop.Extent do
  @moduledoc """
  How far a file's text reaches: how many lines it has, and how many columns its widest one takes.
  The scroll bars are sized by it (`Geex.Loop.ScrollBar`), and the mouse scrolls no further. Pure.

  Finding it reads the whole text, so the loop keeps one for each file on screen
  (`Geex.Loop.State`): a frame whose text is the last one's measures nothing, and a change measures
  the lines around it, the widest of each other piece of the text being kept (BUG-40, ADR-0058).
  """

  alias Geex.Buffer.Doc
  alias Geex.Width

  @enforce_keys [:lines, :widest]
  defstruct [:lines, :widest, :seq, :tab, pieces: []]

  @typedoc """
  A text's `lines` and `widest`, in display columns. `seq` is the buffer's change clock and `tab`
  the tab size it was measured at, and `pieces` how wide each piece of it is
  (`Geex.Buffer.Doc.by_piece/3`).
  """
  @type t :: %__MODULE__{
          lines: pos_integer(),
          widest: non_neg_integer(),
          seq: non_neg_integer() | nil,
          tab: pos_integer() | nil,
          pieces: [{term(), non_neg_integer()}]
        }

  @doc """
  The extent of the file read as `view` (`Geex.Buffer.view/2`), its tabs `tab` columns wide, from
  `last`, the one kept: as it is while the file is as it was then, and what a change left of it
  after one.
  """
  @spec of(t() | nil, %{required(:doc) => Doc.t(), required(:seq) => term()}, pos_integer()) ::
          t()
  def of(%__MODULE__{seq: seq, tab: tab} = last, %{seq: seq}, tab), do: last

  def of(last, %{doc: doc, seq: seq}, tab) do
    known = if match?(%__MODULE__{tab: ^tab}, last), do: last.pieces, else: []
    %{measure(doc, tab, known) | seq: seq, tab: tab}
  end

  @doc """
  The extent of `doc`, `known` the width of its pieces already measured.

      iex> doc = Geex.Buffer.Doc.new("ab\\n\\tc\\n文档")
      iex> Geex.Loop.Extent.measure(doc, 4) |> Map.take([:lines, :widest])
      %{lines: 3, widest: 5}
  """
  @spec measure(Doc.t(), pos_integer(), [{term(), non_neg_integer()}]) :: t()
  def measure(doc, tab, known \\ []) do
    pieces = Doc.by_piece(doc, known, &widest(&1, tab))
    widest = pieces |> Enum.map(&elem(&1, 1)) |> Enum.max()
    %__MODULE__{lines: Doc.line_count(doc), widest: widest, pieces: pieces}
  end

  # The columns the widest line of `text` takes.
  defp widest(text, tab) do
    lines = lines(text, tab)
    {bound, _, _} = longest = Enum.max(lines)
    width = width(text, longest, tab)

    # Nothing beats a line as wide as its bound: one line measured, in ASCII text. Else the others
    # that still could.
    if width == bound,
      do: width,
      else:
        Enum.reduce(lines, width, fn {bound, _, _} = line, widest ->
          if bound > widest and line != longest,
            do: max(widest, width(text, line, tab)),
            else: widest
        end)
  end

  # Every line as `{bound, start, bytes}`, where `bound` is the most columns it could take: one for
  # each byte, and for a tab up to the whole tab size. The newlines and tabs are found natively, so
  # no line is copied out (ADR-0035).
  defp lines(text, tab) do
    ends = :binary.matches(text, "\n") ++ [{byte_size(text), 1}]
    lines(ends, 0, :binary.matches(text, "\t"), tab - 1)
  end

  defp lines([], _start, _tabs, _extra), do: []

  defp lines([{stop, 1} | ends], start, tabs, extra) do
    {mine, tabs} = Enum.split_while(tabs, fn {at, 1} -> at < stop end)
    bytes = stop - start
    [{bytes + length(mine) * extra, start, bytes} | lines(ends, stop + 1, tabs, extra)]
  end

  defp width(text, {_bound, start, bytes}, tab),
    do: text |> binary_part(start, bytes) |> Width.line(tab)
end
