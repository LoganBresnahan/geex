defmodule Geex.Buffer.DocWalksTest do
  # A Doc keeps its text in pieces of whole lines, and a blame its lines in runs (BUG-39,
  # ADR-0058). Held here to the functions on plain lists that they replaced, kept below as they
  # were at 342b7ba, on every input: however the text is cut, and negative and out-of-range rows
  # and columns too, since a recorded command could hold one and replay must rebuild what it made
  # (invariant 3).
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Geex.{Blame, Cost, Gen}
  alias Geex.Buffer.Doc
  alias Geex.Edit.Footprint

  defmodule Was do
    @moduledoc false
    # `Geex.Buffer.Doc` and `Geex.Blame.step/4` before BUG-39, on plain lists of lines, and
    # `Geex.Edit.Footprint.between/2` as it was on two texts.

    def byte_offset(lines, {row, col}) do
      row = row |> max(0) |> min(length(lines) - 1)
      prefix = lines |> Enum.take(row) |> Enum.reduce(0, fn l, acc -> acc + byte_size(l) + 1 end)
      {pre, _post} = lines |> Enum.at(row, "") |> Geex.Text.split_at(max(col, 0))
      prefix + byte_size(pre)
    end

    def insert(lines, {row, col}, text) do
      with {:ok, line} <- fetch_line(lines, row),
           {:ok, pre, post} <- split_at_col(line, col) do
        new_lines = splice(String.split(text, "\n"), pre, post)
        {:ok, lines |> List.replace_at(row, new_lines) |> List.flatten()}
      end
    end

    def delete(lines, {row, col}, count) do
      with {:ok, line} <- fetch_line(lines, row),
           {:ok, pre, rest} <- split_at_col(line, col) do
        {_gone, kept} = Geex.Text.split_at(rest, count)
        {:ok, List.replace_at(lines, row, pre <> kept)}
      end
    end

    def replace(lines, {{r1, c1} = from, {r2, c2} = to}, text) do
      with :ok <- if(from <= to, do: :ok, else: {:error, :range_reversed}),
           {:ok, start_line} <- fetch_line(lines, r1),
           {:ok, end_line} <- fetch_line(lines, r2),
           {:ok, prefix, _} <- split_at_col(start_line, c1),
           {:ok, _, suffix} <- split_at_col(end_line, c2) do
        middle = splice(String.split(text, "\n"), prefix, suffix)
        {:ok, Enum.take(lines, r1) ++ middle ++ Enum.drop(lines, r2 + 1)}
      end
    end

    def step(blame, before, after_lines, writer) do
      {prefix, old_rest, new_rest} = split_common_prefix(before, after_lines, 0)
      suffix = count_equal(Enum.reverse(old_rest), Enum.reverse(new_rest), 0)
      old_mid = length(old_rest) - suffix
      new_mid = length(new_rest) - suffix
      {head, rest} = Enum.split(blame, prefix)

      middle =
        if old_mid == new_mid do
          [Enum.take(old_rest, old_mid), Enum.take(new_rest, new_mid), Enum.take(rest, old_mid)]
          |> Enum.zip_with(fn [old, new, was] -> if old == new, do: was, else: writer end)
        else
          List.duplicate(writer, new_mid)
        end

      head ++ middle ++ Enum.take(rest, -suffix)
    end

    def between(before, later) do
      first = :binary.longest_common_prefix([before, later])
      left = min(byte_size(before), byte_size(later)) - first
      last = min(:binary.longest_common_suffix([before, later]), left)

      %{
        at: first,
        removed: byte_size(before) - first - last,
        added: byte_size(later) - first - last
      }
    end

    defp fetch_line(lines, row) do
      case Enum.at(lines, row) do
        nil -> {:error, :row_out_of_range}
        line -> {:ok, line}
      end
    end

    defp split_at_col(_line, col) when col < 0, do: {:error, :col_out_of_range}

    defp split_at_col(line, col) do
      {pre, post} = Geex.Text.split_at(line, col)

      if post != "" or Geex.Text.length(pre) == col,
        do: {:ok, pre, post},
        else: {:error, :col_out_of_range}
    end

    defp splice([only], pre, post), do: [pre <> only <> post]

    defp splice([first | rest], pre, post) do
      {mids, [last]} = Enum.split(rest, length(rest) - 1)
      [pre <> first | mids] ++ [last <> post]
    end

    defp split_common_prefix([line | before], [line | after_lines], n),
      do: split_common_prefix(before, after_lines, n + 1)

    defp split_common_prefix(before, after_lines, n), do: {n, before, after_lines}

    defp count_equal([line | before], [line | after_lines], n),
      do: count_equal(before, after_lines, n + 1)

    defp count_equal(_before, _after_lines, n), do: n
  end

  # A position in `doc`, or near it: any row from before the first (negative rows count from the
  # end in the list functions) to past the last, and a column counted from the line's start or,
  # as often, from its end, both sides of it.
  defp pos(doc) do
    n = Doc.line_count(doc)

    gen all(
          row <-
            frequency([
              {4, integer(0..(n - 1))},
              {1, integer(-(n + 2)..-1)},
              {1, integer(n..(n + 2))}
            ]),
          from_end? <- boolean(),
          col <- integer(-2..8),
          offset <- integer(-3..3)
        ) do
      line = doc |> Doc.lines() |> Enum.at(row) || ""
      {row, if(from_end?, do: Geex.Text.length(line) + offset, else: col)}
    end
  end

  defp doc, do: Gen.doc(max_lines: 12)

  # The edit agrees with the list functions, and the Doc it makes is sound.
  defp agrees(result, was) do
    case result do
      {:ok, doc} ->
        assert {:ok, lines} = was
        assert Doc.lines(doc) == lines
        sound(doc)

      {:error, _} = error ->
        assert error == was
    end
  end

  # A Doc's pieces count their own lines, joined they are its text, the counts it keeps are right,
  # and no piece is over twice a new one's size (one line can be).
  defp sound(doc) do
    text = Doc.text(doc)
    assert Enum.map_join(doc.pieces, "\n", &elem(&1, 1)) == text
    assert Doc.bytes(doc) == byte_size(text)
    assert Doc.line_count(doc) == length(String.split(text, "\n"))

    for {lines, piece} <- doc.pieces do
      assert lines == length(String.split(piece, "\n"))
      assert lines == 1 or (lines <= 128 and byte_size(piece) <= 16_384)
    end
  end

  property "insert/3 makes what the list functions made, on any row and column" do
    check all(
            doc <- doc(),
            at <- pos(doc),
            text <- Gen.insertion()
          ) do
      agrees(Doc.insert(doc, at, text), Was.insert(Doc.lines(doc), at, text))
    end
  end

  property "delete/3 makes what the list functions made, on any row and column" do
    check all(
            doc <- doc(),
            at <- pos(doc),
            count <- integer(0..6)
          ) do
      agrees(Doc.delete(doc, at, count), Was.delete(Doc.lines(doc), at, count))
    end
  end

  property "replace/3 makes what the list functions made, on any range, reversed ones too" do
    check all(
            doc <- doc(),
            from <- pos(doc),
            to <- frequency([{3, pos(doc)}, {1, constant(from)}]),
            reversed? <- frequency([{4, constant(false)}, {1, constant(true)}]),
            text <- frequency([{1, constant("")}, {3, Gen.insertion()}])
          ) do
      {first, last} = Enum.min_max([from, to])
      range = if reversed?, do: {last, first}, else: {first, last}
      agrees(Doc.replace(doc, range, text), Was.replace(Doc.lines(doc), range, text))
    end
  end

  # Pieces as a file's are: cut by their size, and cut again by an edit that outgrows one. The lines
  # are short (64 fill a piece) or long (8 KB does), some longer than a piece.
  property "replace/3 makes what the list functions made, on texts of many pieces" do
    check all(
            unit <- list_of(member_of(["", "ab", "中文", l(300), l(9_000)]), length: 1..4),
            [times, more] <- list_of(integer(0..150), length: 2),
            [a, b] <- list_of(tuple({integer(0..1_000), integer(0..1_000)}), length: 2)
          ) do
      lines = fn n -> unit |> Stream.cycle() |> Enum.take(n) |> Enum.join("\n") end
      doc = Doc.new(lines.(times))
      sound(doc)
      {first, last} = Enum.min_max([at(doc, a), at(doc, b)])
      text = lines.(more)

      agrees(
        Doc.replace(doc, {first, last}, text),
        Was.replace(Doc.lines(doc), {first, last}, text)
      )
    end
  end

  defp l(bytes), do: String.duplicate("x", bytes)

  property "text?/2 is whether the text is that one" do
    check all({a, b} <- two(), at <- integer(0..1_000), byte <- member_of([?\n, ?x])) do
      [text, other] = for doc <- [a, b], do: Doc.text(doc)
      assert Doc.text?(a, text)
      assert Doc.text?(a, other) == (text == other)

      # One of the same size, a byte of it another.
      if text != "" do
        {before, <<_, rest::binary>>} = :erlang.split_binary(text, rem(at, byte_size(text)))
        near = before <> <<byte>> <> rest
        assert Doc.text?(a, near) == (text == near)
      end
    end
  end

  property "byte_offset/2 is what the list functions counted, clamped the same" do
    check all(doc <- doc(), at <- pos(doc)) do
      assert Doc.byte_offset(doc, at) == Was.byte_offset(Doc.lines(doc), at)
    end
  end

  property "line/2 and lines/3 are the list's" do
    check all(doc <- doc(), {row, _col} <- pos(doc), n <- integer(0..14)) do
      lines = doc |> Doc.text() |> String.split("\n")
      assert Doc.lines(doc) == lines
      assert Doc.line(doc, row) == Enum.at(lines, row)
      assert Doc.lines(doc, max(row, 0), n) == Enum.slice(lines, max(row, 0), n)
    end
  end

  property "lines_from/2 and lines_back/2 are the list's, with their rows, from any row on" do
    check all(doc <- doc(), row <- integer(0..14)) do
      rows = doc |> Doc.text() |> String.split("\n") |> Enum.with_index()
      assert Enum.to_list(Doc.lines_from(doc, row)) == Enum.drop(rows, row)

      assert Enum.to_list(Doc.lines_back(doc, row)) ==
               rows |> Enum.take(row + 1) |> Enum.reverse()
    end
  end

  test "lines_from/2 and lines_back/2 read no further than they are taken" do
    cost = fn lines ->
      doc = Doc.new(Enum.map_join(1..lines, "\n", &"line #{&1}"))

      for read <- [&Doc.lines_from/2, &Doc.lines_back/2] do
        {count, taken} =
          Cost.reductions(fn -> doc |> read.(div(lines, 2)) |> Enum.take(3) end)

        assert length(taken) == 3
        count
      end
    end

    # The long one has 160 times as many pieces, half of them passed over.
    for {short, long} <- Enum.zip(cost.(1_000), cost.(160_000)),
        do: assert(long < short + 5_000, "#{long} reductions, #{short} for 1,000 lines")
  end

  property "slice/2 is the text from caret to caret" do
    check all(doc <- doc(), a <- pos(doc), b <- pos(doc)) do
      {from, to} = Enum.min_max([a, b])

      case Doc.slice(doc, {from, to}) do
        {:ok, text} ->
          start = Doc.byte_offset(doc, from)
          assert text == binary_part(Doc.text(doc), start, Doc.byte_offset(doc, to) - start)

        # The range a `replace/3` refuses, it refuses with the same error, and any before the first
        # line, where `replace/3` counts back from the last (invariant 3).
        {:error, _} = error when elem(from, 0) >= 0 ->
          assert Doc.replace(doc, {from, to}, "") == error

        error ->
          assert error == {:error, :row_out_of_range}
      end
    end
  end

  property "a Doc is sound after any edits" do
    check all(
            doc <- doc(),
            edits <-
              list_of(
                tuple({member_of([:insert, :delete, :replace]), Gen.insertion(), integer(0..4)}),
                max_length: 20
              ),
            seeds <- list_of(tuple({integer(0..1000), integer(0..1000)}), length: 40)
          ) do
      Enum.zip(edits, Enum.chunk_every(seeds, 2))
      |> Enum.reduce(doc, fn {{kind, text, count}, [a, b]}, doc ->
        result =
          case kind do
            :insert -> Doc.insert(doc, at(doc, a), text)
            :delete -> Doc.delete(doc, at(doc, a), count)
            :replace -> Doc.replace(doc, Enum.min_max([at(doc, a), at(doc, b)]), text)
          end

        assert {:ok, doc} = result
        sound(doc)
        doc
      end)
    end
  end

  # A caret in `doc` from two seeds: its row, then a column within that line.
  defp at(doc, {row_seed, col_seed}) do
    row = rem(row_seed, Doc.line_count(doc))
    {row, rem(col_seed, Geex.Text.length(Doc.line(doc, row)) + 1)}
  end

  # Two documents to compare: one and what an edit made of it, which shares its other pieces; the
  # same text cut another way; that and more; or another altogether.
  defp two do
    gen all(
          before <- doc(),
          kind <- member_of([:edit, :edit, :recut, :appended, :other]),
          other <- doc(),
          from <- pos(before),
          to <- pos(before),
          text <- Gen.insertion()
        ) do
      later =
        case {kind, Doc.replace(before, Enum.min_max([from, to]), text)} do
          {:edit, {:ok, doc}} -> doc
          {:recut, _} -> Doc.new(Doc.text(before))
          {:appended, _} -> Doc.new(Doc.text(before) <> "\n" <> Doc.text(other))
          _ -> other
        end

      {before, later}
    end
  end

  property "shared/2 is how many lines two documents start with, then end with" do
    check all({a, b} <- two()) do
      {first, last} = Doc.shared(a, b)
      {a, b} = {Doc.lines(a), Doc.lines(b)}

      equal = fn a, b ->
        a |> Enum.zip(b) |> Enum.take_while(fn {x, y} -> x == y end) |> length()
      end

      assert first == equal.(a, b)
      left = min(length(a), length(b)) - first
      assert last == min(left, equal.(Enum.reverse(a), Enum.reverse(b)))
    end
  end

  property "Footprint.between/2 is the splice between the two texts" do
    check all({a, b} <- two()) do
      assert Footprint.between(a, b) == Was.between(Doc.text(a), Doc.text(b))
    end
  end

  # What the extent of a file is kept by (`Geex.Loop.Extent`): an edit asks for the pieces it changed.
  property "by_piece/3 answers for every piece, asking only for those between the shared ends" do
    check all({a, b} <- two()) do
      answer = fn text -> {:answer, text} end
      last = Doc.by_piece(a, [], answer)
      assert last == for({_lines, text} = piece <- a.pieces, do: {piece, answer.(text)})

      asked = fn text ->
        send(self(), {:asked, text})
        answer.(text)
      end

      now = Doc.by_piece(b, last, asked)
      assert now == Doc.by_piece(b, [], answer)

      first = Enum.zip(a.pieces, b.pieces) |> Enum.take_while(fn {x, y} -> x == y end) |> length()
      [left_a, left_b] = for d <- [a, b], do: d.pieces |> Enum.drop(first) |> Enum.reverse()
      ending = Enum.zip(left_a, left_b) |> Enum.take_while(fn {x, y} -> x == y end) |> length()

      for {_lines, text} <- left_b |> Enum.drop(ending) |> Enum.reverse(),
          do: assert_received({:asked, ^text})

      refute_received {:asked, _}
    end
  end

  # What the history keeps of a document (ADR-0058 §4): the pieces the state before it has are that
  # one's own, and what is counted is the rest of it.
  property "share/2 is the document, and counts what of it isn't the other's memory" do
    check all({other, doc} <- two()) do
      {shared, bytes} = doc |> copied() |> Doc.share(other)
      assert shared == doc

      own = Enum.reject(shared.pieces, &held?(&1, other.pieces))
      cells = Enum.reject(tails(shared.pieces), &held?(&1, tails(other.pieces)))
      texts = Enum.sum_by(own, fn {_lines, text} -> 80 + byte_size(text) end)
      assert bytes == 16 * length(cells) + texts
    end
  end

  # Every edit leaves something of its own in the piece it makes, so no piece is another's equal.
  property "share/2 finds every piece the edits since left as it was" do
    check all(
            lines <- integer(1..40),
            other <- Gen.doc_of(Enum.map_join(1..lines, "\n", &"line #{&1}")),
            edits <- list_of({pair(), pair(), boolean()}, max_length: 8)
          ) do
      doc =
        for {{a, b, split?}, n} <- Enum.with_index(edits), reduce: other do
          doc ->
            text = if split?, do: "<#{n}\n>", else: "<#{n}>"
            {:ok, doc} = Doc.replace(doc, Enum.min_max([at(doc, a), at(doc, b)]), text)
            doc
        end

      {shared, _bytes} = doc |> copied() |> Doc.share(other)
      own = Enum.reject(shared.pieces, &held?(&1, other.pieces))
      assert own == Enum.reject(doc.pieces, &(&1 in other.pieces))
    end
  end

  defp pair, do: {integer(0..1_000), integer(0..1_000)}

  # The same value with none of its memory.
  defp copied(term), do: term |> :erlang.term_to_binary() |> :erlang.binary_to_term()

  defp tails(list), do: Enum.map(0..(length(list) - 1), &Enum.drop(list, &1))
  defp held?(term, terms), do: Enum.any?(terms, &:erts_debug.same(&1, term))

  test "share/2 looks a little way ahead for a piece, so it costs the pieces" do
    cost = fn lines ->
      [a, b] = for mark <- ["a", "b"], do: Doc.new(Enum.map_join(1..lines, "\n", &"#{mark}#{&1}"))
      {count, {^a, _bytes}} = Cost.reductions(fn -> Doc.share(a, b) end)
      count
    end

    # 16 times the pieces, every one of them changed.
    assert cost.(160_000) < 20 * cost.(10_000)
  end

  property "Blame.step/4 is what it was, after an edit and between any two documents" do
    check all({before, later} <- two(), writers <- list_of(Gen.actor(), max_length: 3)) do
      lines = Doc.line_count(before)
      entries = [nil | Enum.map(writers, &{&1, nil})] |> Stream.cycle() |> Enum.take(lines)
      writer = {:human, nil}
      blame = entries |> Blame.from_entries(lines) |> Blame.step(before, later, writer)

      assert Blame.entries(blame) ==
               Was.step(entries, Doc.lines(before), Doc.lines(later), writer)

      assert_fewest(Blame.runs(blame))
    end
  end

  # A blame is open at the line of the last command (BUG-52), and the next can be above or below it.
  property "a blame taken along any edits, and read anywhere, is what it was" do
    check all(
            doc <- doc(),
            edits <-
              list_of({pair(), pair(), Gen.text(max_lines: 3), Gen.actor()}, max_length: 12),
            {from, n} <- {integer(0..12), integer(0..12)}
          ) do
      start = {doc, Blame.new(doc), List.duplicate(nil, Doc.line_count(doc))}

      Enum.reduce(edits, start, fn {a, b, text, actor}, {doc, blame, entries} ->
        {:ok, later} = Doc.replace(doc, Enum.min_max([at(doc, a), at(doc, b)]), text)
        writer = {actor, nil}
        blame = Blame.step(blame, doc, later, writer)
        entries = Was.step(entries, Doc.lines(doc), Doc.lines(later), writer)

        assert Blame.entries(blame) == entries
        assert Blame.entries(blame, from, n) == Enum.slice(entries, from, n)
        assert_fewest(Blame.runs(blame))
        {later, blame, entries}
      end)
    end
  end

  # Runs as few as they can be: none empty, no two neighbours alike.
  defp assert_fewest(runs) do
    assert Enum.all?(runs, fn {lines, _} -> lines > 0 end)
    assert runs == Enum.dedup_by(runs, &elem(&1, 1))
  end

  test "byte_offset/2 clamps a row past the end to the last line, and keeps the column" do
    doc = Doc.new("ab\ncd")
    assert Doc.byte_offset(doc, {9, 1}) == 4
    assert Doc.byte_offset(doc, {9, 9}) == 5
    assert Doc.byte_offset(doc, {-4, 1}) == 1
  end

  # 300 lines: five pieces.
  test "an edit rebuilds the piece it is in and shares the others" do
    doc = Doc.new(Enum.map_join(1..300, "\n", &"line #{&1}"))
    assert length(doc.pieces) == 5
    {:ok, edited} = Doc.insert(doc, {130, 2}, "x")

    same = fn a, b -> Enum.zip_with(a.pieces, b.pieces, &:erts_debug.same/2) end
    assert same.(doc, edited) == [true, true, false, true, true]
    # The pieces after it are the same list, too.
    assert :erts_debug.same(Enum.drop(doc.pieces, 3), Enum.drop(edited.pieces, 3))

    {:ok, joined} = Doc.replace(doc, {{60, 0}, {130, 3}}, "a\nb")
    assert [{_, _}, _, _] = joined.pieces
    assert :erts_debug.same(Enum.drop(doc.pieces, 3), Enum.drop(joined.pieces, 1))
  end

  test "a line longer than a piece is one of its own, which an edit beside it shares" do
    long = String.duplicate("x", 10_000)
    doc = Doc.new("a\n" <> long <> "\nb")
    assert doc.pieces == [{1, "a"}, {1, long}, {1, "b"}]
    {:ok, edited} = Doc.insert(doc, {0, 1}, "\n!")
    assert [{2, "a\n!"}, same, {1, "b"}] = edited.pieces
    assert :erts_debug.same(same, Enum.at(doc.pieces, 1))
  end
end
