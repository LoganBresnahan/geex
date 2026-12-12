defmodule Geex.Loop.Extent do
  @moduledoc """
  How far a file's text reaches: how many lines it has, and how many columns its widest one takes.
  The scroll bars are sized by it (`Geex.Loop.ScrollBar`), and the mouse scrolls no further. Pure.

  Finding it reads the whole text, so the loop keeps one for each file on screen
  (`Geex.Loop.State`), and a text is measured once for each change to it, not once a frame (BUG-40).
  """

  alias Geex.Width

  @enforce_keys [:lines, :widest]
  defstruct [:lines, :widest, :seq, :tab]

  @typedoc """
  A text's `lines` and `widest`, in display columns. `seq` is the buffer's change clock and `tab`
  the tab size it was measured at.
  """
  @type t :: %__MODULE__{
          lines: pos_integer(),
          widest: non_neg_integer(),
          seq: non_neg_integer() | nil,
          tab: pos_integer() | nil
        }

  @doc """
  The extent of the file read as `view` (`Geex.Buffer.view/2`), its tabs `tab` columns wide: `last`,
  the one kept, while the file is as it was then.
  """
  @spec of(t() | nil, %{required(:text) => String.t(), required(:seq) => term()}, pos_integer()) ::
          t()
  def of(%__MODULE__{seq: seq, tab: tab} = last, %{seq: seq}, tab), do: last
  def of(_last, %{text: text, seq: seq}, tab), do: %{measure(text, tab) | seq: seq, tab: tab}

  @doc """
  The extent of `text`.

      iex> Geex.Loop.Extent.measure("ab\\n\\tc\\n文档", 4) |> Map.take([:lines, :widest])
      %{lines: 3, widest: 5}
  """
  @spec measure(String.t(), pos_integer()) :: t()
  def measure(text, tab) do
    lines = lines(text, tab)
    {bound, _, _} = longest = Enum.max(lines)
    width = width(text, longest, tab)

    # Nothing beats a line as wide as its bound: one line measured, in ASCII text. Else those that
    # still could.
    widest =
      if width == bound,
        do: width,
        else:
          Enum.reduce(lines, width, fn {bound, _, _} = line, widest ->
            if bound > widest, do: max(widest, width(text, line, tab)), else: widest
          end)

    %__MODULE__{lines: length(lines), widest: widest}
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
