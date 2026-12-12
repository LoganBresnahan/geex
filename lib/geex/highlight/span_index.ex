defmodule Geex.Highlight.SpanIndex do
  @moduledoc """
  A highlight pass's spans, kept for frames to look up
  ([ADR-0035](../../../doc/adr/0035-the-loop-never-waits.md)): in start order, packed into one
  binary, with the longest span's length. The spans over a byte window (the rows on screen) are
  found by binary search, not a walk over the whole file's. Built once per pass, in the pass's own
  process, so nobody waits for the sort (BUG-35).

  A binary this size lives outside every process's heap. So however many spans a file has, the
  highlighter's process collects its garbage without walking them, and a pass hands them to it
  without a copy: as terms on its heap, a frame waited for both (BUG-45). Pure.
  """

  alias Geex.Highlight.Span

  # A span is 12 bytes: its start and its end, 40 bits each, and its capture's place in
  # `captures`, 16. (`Geex.Edit.Shift` counts on the 40.)
  @size 12

  @enforce_keys [:packed, :captures, :longest]
  defstruct [:packed, :captures, :longest]

  @type t :: %__MODULE__{packed: binary(), captures: tuple(), longest: non_neg_integer()}

  @doc """
  Index `spans`.

      iex> alias Geex.Highlight.{Span, SpanIndex}
      iex> index = SpanIndex.build([%Span{start_byte: 5, end_byte: 9, capture: "b"}, %Span{start_byte: 0, end_byte: 2, capture: "a"}])
      iex> {Enum.map(SpanIndex.to_list(index), & &1.capture), index.longest}
      {["a", "b"], 4}
  """
  @spec build([Span.t()]) :: t()
  def build(spans) do
    {packed, places, longest} =
      spans
      |> Enum.sort_by(& &1.start_byte)
      |> Enum.reduce({<<>>, %{}, 0}, fn span, {packed, places, longest} ->
        %Span{start_byte: from, end_byte: to, capture: capture} = span
        places = Map.put_new(places, capture, map_size(places))
        place = Map.fetch!(places, capture)
        {<<packed::binary, from::40, to::40, place::16>>, places, max(longest, to - from)}
      end)

    captures = places |> Enum.sort_by(&elem(&1, 1)) |> Enum.map(&elem(&1, 0)) |> List.to_tuple()
    %__MODULE__{packed: packed, captures: captures, longest: longest}
  end

  @doc "The indexed spans, in start order."
  @spec to_list(t()) :: [Span.t()]
  def to_list(%__MODULE__{packed: packed, captures: captures}), do: unpack(packed, captures, -1)

  @doc """
  The spans that overlap bytes `[from, to)`, in start order.

      iex> alias Geex.Highlight.{Span, SpanIndex}
      iex> index = SpanIndex.build(for {s, e} <- [{0, 2}, {3, 30}, {10, 12}, {40, 44}], do: %Span{start_byte: s, end_byte: e, capture: "c"})
      iex> SpanIndex.window(index, 11, 20) |> Enum.map(&{&1.start_byte, &1.end_byte})
      [{3, 30}, {10, 12}]
      iex> SpanIndex.window(index, 44, 50)
      []
  """
  @spec window(t(), integer(), integer()) :: [Span.t()]
  def window(%__MODULE__{packed: packed, captures: captures, longest: longest}, from, to) do
    # A span overlapping the window starts before `to`, and (being at most `longest` long) no
    # earlier than `from - longest`.
    first = first_at_or_after(packed, from - longest)
    count = max(first_at_or_after(packed, to) - first, 0)
    packed |> binary_part(first * @size, count * @size) |> unpack(captures, from)
  end

  # The packed spans that end past `from`.
  defp unpack(packed, captures, from) do
    for <<s::40, e::40, place::16 <- packed>>,
        e > from,
        do: %Span{start_byte: s, end_byte: e, capture: elem(captures, place)}
  end

  # How many spans start before `byte`.
  defp first_at_or_after(packed, byte), do: search(packed, byte, 0, div(byte_size(packed), @size))

  defp search(_packed, _byte, lo, hi) when lo >= hi, do: lo

  defp search(packed, byte, lo, hi) do
    mid = div(lo + hi, 2)
    before = mid * @size
    <<_::binary-size(^before), start::40, _::binary>> = packed

    if start < byte,
      do: search(packed, byte, mid + 1, hi),
      else: search(packed, byte, lo, mid)
  end
end
