defmodule Geex.Loop.ExtentTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Geex.{Gen, Width}
  alias Geex.Loop.Extent

  doctest Extent

  defp reach(text, tab \\ 2) do
    %{lines: lines, widest: widest} = Extent.measure(text, tab)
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
      lines = String.split(text, "\n")

      assert reach(text, tab) ==
               {length(lines), lines |> Enum.map(&Width.line(&1, tab)) |> Enum.max()}
    end
  end

  defp tab_at(text, at) do
    {before, rest} = Geex.Text.split_at(text, at)
    before <> "\t" <> rest
  end

  test "the one kept serves until the text or the tab size changes" do
    view = %{text: "a\tb\nc", seq: 3}
    kept = Extent.of(nil, view, 4)
    assert {kept.lines, kept.widest} == {2, 5}

    # The clock says the text is the same one, so it isn't read.
    assert Extent.of(kept, %{view | text: "not read"}, 4) == kept
    assert %{widest: 9} = Extent.of(kept, view, 8)
    assert %{lines: 1} = Extent.of(kept, %{text: "ab", seq: 4}, 4)
  end
end
