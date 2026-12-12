defmodule Geex.Loop.ExtentTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Geex.{Cost, Gen, Width}
  alias Geex.Buffer.Doc
  alias Geex.Loop.Extent

  doctest Extent

  defp reach(text, tab \\ 2) do
    %{lines: lines, widest: widest} = Extent.measure(Doc.new(text), tab)
    {lines, widest}
  end

  test "every line counts, and the widest by its columns, not its bytes" do
    assert reach("") == {1, 0}
    assert reach("ab\ncdef\ngh\nijklmno") == {4, 7}
    # Nine bytes drawn in six columns, and seven in seven.
    assert reach("中文字\nabcdefg") == {2, 7}
    assert reach("abc\n中文字") == {2, 6}
  end

  test "a tab counts to its stop" do
    assert reach("\tx\nab\ty", 4) == {2, 5}
    assert reach("ab\n\t\tx", 4) == {2, 9}
    # Two lines of a tab each: the one whose tab stops after a column is the narrower.
    assert reach("a\tbc\n\tdefg", 8) == {2, 12}
  end

  property "the widest line is the widest of them all" do
    check all(
            text <- Gen.text(max_lines: 30),
            tabs <- list_of(integer(0..200), max_length: 10),
            tab <- integer(1..8)
          ) do
      # A tab here and there, in lines that need not have any.
      text = Enum.reduce(tabs, text, &tab_at(&2, &1))
      assert reach(text, tab) == reach_of(Doc.new(text), tab)
    end
  end

  # The plain walk: every line measured.
  defp reach_of(doc, tab) do
    lines = Doc.lines(doc)
    {length(lines), lines |> Enum.map(&Width.line(&1, tab)) |> Enum.max()}
  end

  # The widest line made narrower, cut or taken out among them: the next widest may be in any
  # piece. And the tab size changed now and then.
  property "the one kept through edits reaches as far as the text does" do
    check all(
            doc <- Gen.doc(max_lines: 12),
            edits <-
              list_of(tuple({rows(), Gen.insertion(), member_of([2, 2, 2, 8])}), max_length: 8)
          ) do
      Enum.reduce(edits, {doc, Extent.of(nil, %{doc: doc, seq: 0}, 2)}, fn {rows, text, tab},
                                                                           {doc, kept} ->
        [first, last] = rows |> Enum.map(&rem(&1, Doc.line_count(doc))) |> Enum.sort()
        ending = Geex.Text.length(Doc.line(doc, last))
        {:ok, doc} = Doc.replace(doc, {{first, 0}, {last, ending}}, text)
        kept = Extent.of(kept, %{doc: doc, seq: kept.seq + 1}, tab)
        assert {kept.lines, kept.widest} == reach_of(doc, tab)
        {doc, kept}
      end)
    end
  end

  defp rows, do: list_of(integer(0..40), length: 2)

  # It has more bytes than columns, so its size doesn't say it is as wide as it could be.
  test "a long line that isn't ASCII is measured once" do
    line = String.duplicate("déjà vu ", 20_000)
    {one, width} = Cost.reductions(fn -> Width.line(line, 4) end)
    {file, extent} = Cost.reductions(fn -> Extent.measure(Doc.new(line), 4) end)
    assert extent.widest == width
    assert file < 1.5 * one, "#{file} reductions, #{one} for the line"
  end

  # BUG-40's rest: a typed character measured every line of the file again. Here it is one piece
  # of about 300.
  test "a character typed in a big file measures the lines around it, not the file" do
    doc = Doc.new(Enum.map_join(1..20_000, "\n", &"line #{&1} of the file"))
    {whole, kept} = Cost.reductions(fn -> Extent.of(nil, %{doc: doc, seq: 0}, 2) end)
    {:ok, typed} = Doc.insert(doc, {10_000, 3}, "x")
    {after_one, extent} = Cost.reductions(fn -> Extent.of(kept, %{doc: typed, seq: 1}, 2) end)

    assert {kept.widest, extent.widest, extent.lines} == {22, 23, 20_000}
    assert after_one < whole / 10, "#{after_one} reductions, #{whole} for the whole file"
  end

  defp tab_at(text, at) do
    {before, rest} = Geex.Text.split_at(text, at)
    before <> "\t" <> rest
  end

  test "the one kept serves until the text or the tab size changes" do
    view = %{doc: Doc.new("a\tb\nc"), seq: 3}
    kept = Extent.of(nil, view, 4)
    assert {kept.lines, kept.widest} == {2, 5}

    # The clock says the text is the same one, so it isn't read.
    assert Extent.of(kept, %{view | doc: :not_read}, 4) == kept
    assert %{widest: 9} = Extent.of(kept, view, 8)
    assert %{lines: 1} = Extent.of(kept, %{doc: Doc.new("ab"), seq: 4}, 4)
  end
end
