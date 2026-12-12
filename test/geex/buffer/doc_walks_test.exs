defmodule Geex.Buffer.DocWalksTest do
  # BUG-39: an edit walks the list of lines once, to the row it changes, and shares the lines
  # after it; a Doc keeps its byte size; `Geex.Blame.step/4` finds the common suffix without
  # reversing the lists. Held here to the list functions they replaced, kept below as they were
  # at 342b7ba, on every input: negative and out-of-range rows and columns too, since a recorded
  # command could hold one and replay must rebuild what it made (invariant 3).
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Geex.Blame
  alias Geex.Buffer.Doc
  alias Geex.Gen

  defmodule Was do
    @moduledoc false
    # `Geex.Buffer.Doc` and `Geex.Blame.step/4` before BUG-39, on plain lists of lines.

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
    n = length(doc.lines)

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
      line = Enum.at(doc.lines, row) || ""
      {row, if(from_end?, do: Geex.Text.length(line) + offset, else: col)}
    end
  end

  defp doc, do: Gen.text(max_lines: 12) |> map(&Doc.new/1)

  # The edit agrees with the list functions, and the Doc it makes knows its own size.
  defp agrees(result, was) do
    case result do
      {:ok, %Doc{lines: lines} = doc} ->
        assert {:ok, ^lines} = was
        assert Doc.bytes(doc) == byte_size(Doc.text(doc))

      {:error, _} = error ->
        assert error == was
    end
  end

  property "insert/3 makes what the list functions made, on any row and column" do
    check all(
            doc <- doc(),
            at <- pos(doc),
            text <- Gen.insertion()
          ) do
      agrees(Doc.insert(doc, at, text), Was.insert(doc.lines, at, text))
    end
  end

  property "delete/3 makes what the list functions made, on any row and column" do
    check all(
            doc <- doc(),
            at <- pos(doc),
            count <- integer(0..6)
          ) do
      agrees(Doc.delete(doc, at, count), Was.delete(doc.lines, at, count))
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
      agrees(Doc.replace(doc, range, text), Was.replace(doc.lines, range, text))
    end
  end

  property "byte_offset/2 is what the list functions counted, clamped the same" do
    check all(doc <- doc(), at <- pos(doc)) do
      assert Doc.byte_offset(doc, at) == Was.byte_offset(doc.lines, at)
    end
  end

  property "a Doc's bytes is its text's size after any edits" do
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
        assert Doc.bytes(doc) == byte_size(Doc.text(doc))
        doc
      end)
    end
  end

  # A caret in `doc` from two seeds: its row, then a column within that line.
  defp at(doc, {row_seed, col_seed}) do
    row = rem(row_seed, length(doc.lines))
    {row, rem(col_seed, Geex.Text.length(Enum.at(doc.lines, row)) + 1)}
  end

  property "Blame.step/4 is what it was, after an edit and between any two documents" do
    check all(
            before <- doc(),
            kind <- member_of([:edit, :other, :same, :appended]),
            other <- doc(),
            from <- pos(before),
            to <- pos(before),
            text <- Gen.insertion(),
            # One entry per line before, as a blame has; or any length, which none should have.
            extra <- frequency([{3, constant(0)}, {1, integer(-3..3)}]),
            entries <- list_of(Gen.actor(), max_length: 3)
          ) do
      # An edit's lines share what follows the edit with the lines before it, as the buffer's do;
      # the same lines, or lines added after them, are common all the way down.
      after_lines =
        case {kind, Doc.replace(before, Enum.min_max([from, to]), text)} do
          {:edit, {:ok, doc}} -> doc.lines
          {:same, _} -> before.lines
          {:appended, _} -> before.lines ++ other.lines
          _ -> other.lines
        end

      blame =
        Stream.cycle([nil | Enum.map(entries, &{&1, nil})])
        |> Enum.take(max(length(before.lines) + extra, 0))

      writer = {:human, nil}

      assert Blame.step(blame, before.lines, after_lines, writer) ==
               Was.step(blame, before.lines, after_lines, writer)
    end
  end

  test "byte_offset/2 clamps a row past the end to the last line, and keeps the column" do
    doc = Doc.new("ab\ncd")
    assert Doc.byte_offset(doc, {9, 1}) == 4
    assert Doc.byte_offset(doc, {9, 9}) == 5
    assert Doc.byte_offset(doc, {-4, 1}) == 1
  end

  # A blame should have one entry per line; one that hasn't still steps as it did.
  test "Blame.step/4 on a blame shorter or longer than the lines is what it was" do
    w = {:human, nil}
    a = {:external, 1}

    for {blame, before, after_lines} <- [
          {[a], ["a", "b", "c"], ["a", "b", "c", "d"]},
          {[a], ["a", "b", "c"], ["a", "b", "c"]},
          {[], ["a", "b"], ["a", "X", "b"]},
          {[a, nil, a, nil], ["a", "b"], ["a", "X", "b"]},
          {[a, nil, a, nil], ["a", "b"], ["b"]},
          {[a, a], ["a", "b", "c", "d"], ["a", "b", "C", "d"]}
        ] do
      assert Blame.step(blame, before, after_lines, w) == Was.step(blame, before, after_lines, w),
             inspect({blame, before, after_lines})
    end
  end

  test "an edit shares the lines after it with the Doc it was made from" do
    doc = Doc.new(Enum.map_join(1..50, "\n", &"line #{&1}"))
    {:ok, edited} = Doc.insert(doc, {20, 2}, "x")
    assert :erts_debug.same(Enum.drop(doc.lines, 21), Enum.drop(edited.lines, 21))
    {:ok, deleted} = Doc.delete(doc, {20, 2}, 1)
    assert :erts_debug.same(Enum.drop(doc.lines, 21), Enum.drop(deleted.lines, 21))
    {:ok, replaced} = Doc.replace(doc, {{10, 0}, {12, 3}}, "a\nb")
    assert :erts_debug.same(Enum.drop(doc.lines, 13), Enum.drop(replaced.lines, 12))
  end
end
