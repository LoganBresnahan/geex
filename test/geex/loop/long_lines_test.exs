defmodule Geex.Loop.LongLinesTest do
  # BUG-12, BUG-53: on a long line `Geex.Loop.Keymap` reads only around the cursor (an ASCII
  # line by bytes), so a key costs the same near the end of a 2 MB line as at its start. The
  # properties hold its answers to the whole-line ones (written out here, reading the line whole
  # as the code did before); the counts hold the cost.
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Geex.Buffer.Doc
  alias Geex.Commands.Replace
  alias Geex.Loop.Keymap

  # A line long enough to be read through a window (over 4 KB): the shared generator's
  # (`Geex.Gen.long_line/1`, ADR-0044's 2026-11-12 amendment), with words, gaps and brackets
  # everywhere, the awkward pieces and invalid bytes, and now and then a word or a gap longer than
  # the window.
  defp long_line, do: Geex.Gen.long_line()

  defp body(l), do: String.replace_suffix(l, "\r", "")
  defp space?(g), do: g in [" ", "\t"]

  defp trim_st(gs),
    do:
      gs
      |> Enum.drop_while(&space?/1)
      |> Enum.reverse()
      |> Enum.drop_while(&space?/1)
      |> Enum.reverse()

  # The whole-line answers, as Keymap computed them before BUG-12's window.
  defp ref_word_forward(gs, col) do
    n = length(gs)
    rest = Enum.drop(gs, min(col, n))
    word = Enum.take_while(rest, &(not space?(&1)))
    gap = rest |> Enum.drop(length(word)) |> Enum.take_while(&space?/1)
    min(col, n) + length(word) + length(gap)
  end

  defp ref_word_back(gs, col) do
    before = gs |> Enum.take(min(col, length(gs))) |> Enum.reverse()
    gap = Enum.take_while(before, &space?/1)
    word = before |> Enum.drop(length(gap)) |> Enum.take_while(&(not space?(&1)))
    min(col, length(gs)) - length(gap) - length(word)
  end

  defp ref_word_at(gs, col) do
    t = List.to_tuple(gs)
    n = tuple_size(t)
    word? = &(not space?(elem(t, &1)))

    start =
      cond do
        col < n and word?.(col) -> col
        i = Enum.find(col..(n - 1)//1, word?) -> i
        i = Enum.find((min(col, n) - 1)..0//-1, word?) -> i
        true -> nil
      end

    if start do
      a = Enum.find(start..0//-1, &(&1 == 0 or not word?.(&1 - 1)))
      b = Enum.find(start..n//1, &(&1 == n or not word?.(&1)))
      {a, b}
    end
  end

  property "on a long line the word motions and Alt+8 answer as reading it whole would" do
    check all(l <- long_line(), seed <- integer(0..1_000_000)) do
      gs = Geex.Text.graphemes(body(l))
      col = rem(seed, length(gs) + 1)
      text = "first\n" <> l <> "\nlast"

      assert Keymap.resolve({:cmd, :word_forward}, {1, col}, Doc.new(text)) ==
               {:move, {1, ref_word_forward(gs, col)}}

      assert Keymap.resolve({:cmd, :word_back}, {1, col}, Doc.new(text)) ==
               {:move, {1, ref_word_back(gs, col)}}

      want =
        case ref_word_at(gs, col) do
          nil -> nil
          {a, b} when a == b -> nil
          {a, b} -> {{1, a}, {1, b}}
        end

      assert Keymap.select_more(:word, Doc.new(text), {1, col}, nil) == want
    end
  end

  property "on a long line a move keeps the text whole, and a character move comes back" do
    check all(
            l <- long_line(),
            seed <- integer(0..1_000_000),
            len <- integer(1..8),
            how <- member_of([:left, :right, :word_back, :word_forward])
          ) do
      b_gs = Geex.Text.graphemes(body(l))
      a = rem(seed, max(length(b_gs) - len, 1))
      b = min(a + len, length(b_gs))
      text = "first\n" <> l <> "\nlast"

      with {%Replace{} = cmd, {1, f}, {1, t}} <-
             Keymap.move_text(Doc.new(text), {{1, a}, {1, b}}, how) do
        moved = run(text, cmd)
        [_, new_l, _] = String.split(moved, "\n")
        assert String.ends_with?(new_l, if(String.ends_with?(l, "\r"), do: "\r", else: ""))
        new_gs = Geex.Text.graphemes(body(new_l))
        # The bytes are kept. Graphemes can join or part where the moved text meets new
        # neighbours (a Prepend character joins what follows it, a lone combining mark what
        # precedes it), so their positions are compared only where the segmentation is unchanged.
        assert Enum.sort(:binary.bin_to_list(new_l)) == Enum.sort(:binary.bin_to_list(l))
        same_segments? = Enum.sort(new_gs) == Enum.sort(b_gs)

        # The words moved, without the spaces and tabs at the selection's ends (ADR-0052 §7).
        if same_segments?,
          do:
            assert(
              trim_st(Enum.slice(new_gs, f..(t - 1)//1)) ==
                trim_st(Enum.slice(b_gs, a..(b - 1)//1))
            )

        if how in [:left, :right] and same_segments? do
          back = if how == :left, do: :right, else: :left
          {cmd2, {1, ^a}, {1, ^b}} = Keymap.move_text(Doc.new(moved), {{1, f}, {1, t}}, back)
          assert run(moved, cmd2) == text
        end
      end
    end
  end

  @closes %{"(" => ")", "[" => "]", "{" => "}"}
  @opens Map.new(@closes, fn {open, close} -> {close, open} end)

  # The column Alt+\ goes to from `col`, reading the line's graphemes whole: the pair of the
  # bracket at the cursor or just before it, else the bracket that opens the pair around it.
  defp ref_bracket(gs, col) do
    {before, rest} = Enum.split(gs, col)

    case {rest, Enum.reverse(before)} do
      {[g | rest], _} when is_map_key(@closes, g) -> ref_pair(rest, g, @closes[g], col + 1, 1)
      {[g | _], before} when is_map_key(@opens, g) -> ref_pair(before, g, @opens[g], col - 1, -1)
      {rest, [g | _]} when is_map_key(@closes, g) -> ref_pair(rest, g, @closes[g], col, 1)
      {_, [g | before]} when is_map_key(@opens, g) -> ref_pair(before, g, @opens[g], col - 2, -1)
      {_, before} -> ref_around(before, col - 1, 0)
    end
  end

  defp ref_pair(gs, same, other, from, step) do
    gs
    |> Enum.with_index(&{&1, from + step * &2})
    |> Enum.reduce_while(1, fn
      {^same, _c}, depth -> {:cont, depth + 1}
      {^other, c}, 1 -> {:halt, {:at, c}}
      {^other, _c}, depth -> {:cont, depth - 1}
      _, depth -> {:cont, depth}
    end)
    |> then(&with({:at, c} <- &1, do: c, else: (_ -> nil)))
  end

  defp ref_around([], _c, _open), do: nil

  defp ref_around([g | before], c, open) when is_map_key(@opens, g),
    do: ref_around(before, c - 1, open + 1)

  defp ref_around([g | _], c, 0) when is_map_key(@closes, g), do: c

  defp ref_around([g | before], c, open) when is_map_key(@closes, g),
    do: ref_around(before, c - 1, open - 1)

  defp ref_around([_ | before], c, open), do: ref_around(before, c - 1, open)

  property "on a long line Alt+\\ answers as reading it whole would" do
    check all(
            l <- long_line(),
            times <- integer(1..4),
            seed <- integer(0..1_000_000),
            at_bracket? <- boolean()
          ) do
      l = body(String.duplicate(l, times))
      gs = Geex.Text.graphemes(l)
      brackets = for {g, c} <- Enum.with_index(gs), g in ~w|( ) [ ] { }|, do: c
      columns = if at_bracket? and brackets != [], do: brackets, else: Enum.to_list(0..length(gs))
      col = Enum.at(columns, rem(seed, length(columns)))
      want = ref_bracket(gs, col)

      assert Keymap.matching_bracket({1, col}, Doc.new("x\n" <> l <> "\ny")) ==
               (want && {1, want})
    end
  end

  describe "a 2 MB line costs what a short one does" do
    setup do
      line = String.duplicate("ab, cd ", 300_000)
      n = String.length(line)
      %{doc: Doc.new("x(\n" <> line <> "\n)\n"), c: n - 10}
    end

    # Counted in reductions, the work this process does, not in wall-clock time, which also
    # counts waiting for a scheduler and failed CI under load (ADR-0057, BUG-31). Each of these
    # reads a window of the line: about 7,000–14,000 reductions (OTP 28), where one walk of the
    # line costs about 2.1 million; before BUG-12's window each took 0.3–0.7 s.
    defp cheap(fun, bound \\ 500_000) do
      {reductions, _} = Geex.Cost.reductions(fun)
      assert reductions < bound, "#{reductions} reductions"
    end

    test "Alt+O, Alt+U, Alt+8 and Alt+8 again near its end", %{doc: doc, c: c} do
      cheap(fn -> Keymap.resolve({:cmd, :word_forward}, {1, c}, doc) end)
      cheap(fn -> Keymap.resolve({:cmd, :word_back}, {1, c}, doc) end)
      cheap(fn -> Keymap.select_more(:word, doc, {1, c}, nil) end)
      cheap(fn -> Keymap.select_more(:word, doc, {1, c}, {{1, c - 3}, {1, c}}) end)
    end

    test "the sideways moves near its end", %{doc: doc, c: c} do
      for how <- [:left, :right, :word_back, :word_forward] do
        cheap(fn -> Keymap.move_text(doc, {{1, c - 3}, {1, c - 1}}, how) end)
      end
    end

    test "Alt+\\ near its end, and from the line below it", %{doc: doc, c: c} do
      # Alt+\\ may read its whole 200,000-character budget (ADR-0052 §4), so it costs that, not a
      # window: about 3.2 million reductions (OTP 28). Without the budget it reads the whole
      # line, about 33 million, and before BUG-12's fix it took 0.66–0.9 s.
      cheap(fn -> Keymap.matching_bracket({1, c}, doc) end, 10_000_000)
      cheap(fn -> Keymap.matching_bracket({2, 0}, doc) end, 10_000_000)
    end

    test "Alt+\\ near its end, with an accent at its start" do
      # 830,000, most of it counting the 2 MB's characters up to the cursor. It was 10 million:
      # the last 800 KB were read whole, however near the pair (BUG-53).
      line = "é" <> String.duplicate(~s({"id":12345,"on":true},), 90_000)
      doc = Doc.new(line)
      last = String.length(line) - 2
      cheap(fn -> Keymap.matching_bracket({0, last}, doc) end, 3_000_000)
      cheap(fn -> Keymap.matching_bracket({0, last - 8}, doc) end, 3_000_000)
    end

    test "Alt+O, Alt+U and Alt+8 in a word of 20,000 characters" do
      # 390,000, and 1.5 million with an accent before it. It was 10 million: a word longer than
      # the window had the whole line read (BUG-53).
      for start <- ["", "é"] do
        words = String.duplicate("ab, cd ", 150_000)
        doc = Doc.new(start <> words <> String.duplicate("QUJD", 5_000) <> " " <> words)
        at = {0, String.length(words) + 10_000}
        cheap(fn -> Keymap.resolve({:cmd, :word_forward}, at, doc) end, 4_000_000)
        cheap(fn -> Keymap.resolve({:cmd, :word_back}, at, doc) end, 4_000_000)
        cheap(fn -> Keymap.select_more(:word, doc, at, nil) end, 4_000_000)
      end
    end
  end

  test "backward through a long line that isn't ASCII, a pair many chunks away" do
    inside = String.duplicate("ab é, ", 20_000)
    doc = Doc.new("x(" <> inside <> ") y")
    close = 2 + String.length(inside)
    assert Keymap.matching_bracket({0, close}, doc) == {0, 1}
    assert Keymap.matching_bracket({0, close - 50}, doc) == {0, 1}
    assert Keymap.matching_bracket({0, 1}, doc) == {0, close}
  end

  test "backward, no character is cut where the line is" do
    # U+0600 takes in the character after it, and U+0301 joins the one before: each pair is one
    # character, and the line has no two plain ones to cut it between.
    for pair <- ["\u{0600}a", "a\u{0301}"] do
      doc = Doc.new("(" <> String.duplicate(pair, 5_000) <> ")")
      assert Keymap.matching_bracket({0, 5_001}, doc) == {0, 0}
      assert Keymap.matching_bracket({1, 0}, Doc.new(Doc.text(doc) <> "\n")) == nil

      assert Keymap.matching_bracket(
               {1, 0},
               Doc.new("x" <> Doc.text(doc) <> "(" <> pair <> "\n)")
             ) == {0, 5_003}
    end
  end

  test "backward, a long line not read to its start ends the search" do
    # 18 bytes a character, so the 800 KB read end before the 200,000 characters do. The bracket
    # at the line's start isn't read, and the one above it isn't the nearest.
    line = "(" <> String.duplicate("👨‍👩‍👧", 50_000)
    assert Keymap.matching_bracket({1, 50_001}, Doc.new("(\n" <> line)) == nil
    assert Keymap.matching_bracket({1, 30_000}, Doc.new("(\n" <> line)) == {1, 0}
  end

  test "from past a line's end, the bracket around its end" do
    for line <- ["(ab", "é(ab", "é" <> String.duplicate("ab ", 3_000) <> "(ab"] do
      at = String.length(line) - 3
      assert Keymap.matching_bracket({0, String.length(line)}, Doc.new(line)) == {0, at}
      assert Keymap.matching_bracket({0, String.length(line) + 50}, Doc.new(line)) == {0, at}
    end
  end

  test "backward, a pair at the end of a 1 MB line above the cursor's is found" do
    text = String.duplicate("a", 1_000_000) <> "(\n)"
    assert Keymap.matching_bracket({1, 0}, Doc.new(text)) == {0, 1_000_000}
    assert Keymap.matching_bracket({0, 1_000_000}, Doc.new(text)) == {1, 0}
    # From inside the pair, the bracket around.
    assert Keymap.matching_bracket({1, 2}, Doc.new("(\n  x)")) == {0, 0}
    long = String.duplicate("a", 1_000_000) <> "(\n  x)"
    assert Keymap.matching_bracket({1, 2}, Doc.new(long)) == {0, 1_000_000}
  end

  test "a combining mark just past an ASCII window joins the character before it" do
    # The window around column 4000 ends at byte 5024, where the mark joins the space before it
    # into one character that isn't a space: the word runs on through it.
    line =
      String.duplicate("x", 3990) <>
        " " <>
        String.duplicate("x", 1032) <>
        " \u0301" <>
        String.duplicate("y", 10)

    assert Keymap.select_more(:word, Doc.new(line), {0, 4000}, nil) ==
             {{0, 3991}, {0, String.length(line)}}
  end

  test "a bracket a combining mark joins isn't a bracket, read by bytes or not" do
    # `(` with a combining acute is one character, `(́`, and not a bracket.
    assert Keymap.matching_bracket({0, 1}, Doc.new("x(\u0301)")) == nil
    assert Keymap.matching_bracket({0, 2}, Doc.new("x(\u0301")) == nil
  end

  test "backward, in a long CRLF line above the cursor's, the column counts from its CR" do
    doc = Doc.new(String.duplicate("é", 500_000) <> "(ab\r\nx")
    assert Keymap.matching_bracket({1, 1}, doc) == {0, 500_000}
  end

  test "a non-ASCII long line: the pair at its end is found, counted from its end" do
    text = String.duplicate("é", 900_000) <> "(\n)"
    assert Keymap.matching_bracket({1, 0}, Doc.new(text)) == {0, 900_000}
  end

  defp run(text, %Replace{} = cmd) do
    range = {{cmd.start_line, cmd.start_col}, {cmd.end_line, cmd.end_col}}
    {:ok, doc} = Doc.replace(Doc.new(text), range, cmd.text)
    Doc.text(doc)
  end
end
