defmodule Geex.Buffer.Doc do
  @moduledoc """
  The pure text model of a buffer, and pure operations over it.

  This is the **replay-able unit** (ADR-0002, mcp-ai-integration.md §15c). It has
  no process, no I/O: `insert/3`, `delete/3` and `replace/3` are pure functions returning a new
  `Doc`. A `Geex.Buffer` process holds a `Doc` plus an undo history of the
  commands applied to it; replaying that command list through `Geex.Runner`
  reproduces the `Doc` exactly. Keeping the data model pure is what makes the
  command system testable without the terminal (§15a).

  Coordinates are `{row, col}`, both 0-based, `col` counted in **graphemes** (so
  UTF-8 is handled correctly, matching `Geex.Input.Parser`'s grapheme handling).

  **The text is kept in pieces** ([ADR-0058](../../../doc/adr/0058-the-document-in-pieces-undo-from-a-kept-state.md)):
  runs of whole lines, each one binary with its count of lines, with a newline between one piece
  and the next. A row is found by the counts; an edit rebuilds the piece it is in and shares the
  others; the text is the pieces joined. So an edit costs a piece, whatever the file's size, where
  a list of lines cost every line before it (BUG-39).

  Only this module knows of the pieces. Everything else asks for a line (`line/2`), some of them
  (`lines/3`), those from one on until it has what it looks for (`lines_from/2`, `lines_back/2`),
  all of them (`lines/1`) or the text (`text/1`), or works something out piece by piece and keeps
  it through an edit (`by_piece/3`). How a text is cut follows from the text it was loaded from and
  the edits since, so replaying the same commands makes an equal `Doc`. Two that hold the same text
  may still be cut differently: compare their texts.
  """

  # A new piece has as many whole lines as fit in both, and at least one. An edit may take a piece
  # to twice either before it is cut again.
  @lines 64
  @bytes 8_192

  defstruct pieces: [{1, ""}], count: 1, bytes: 0

  @typep piece :: {lines :: pos_integer(), text :: String.t()}

  @opaque t :: %__MODULE__{
            pieces: [piece(), ...],
            count: pos_integer(),
            bytes: non_neg_integer()
          }

  @type pos :: {non_neg_integer(), non_neg_integer()}

  @doc "Build a Doc from text, splitting on newlines. Empty text is one empty line."
  @spec new(String.t()) :: t()
  def new(text \\ "") when is_binary(text) do
    pieces = cut(text)
    count = Enum.reduce(pieces, 0, fn {lines, _text}, count -> count + lines end)
    %__MODULE__{pieces: pieces, count: count, bytes: byte_size(text)}
  end

  @doc "Render the Doc back to a single string."
  @spec text(t()) :: String.t()
  def text(%__MODULE__{pieces: [{_lines, text}]}), do: text

  def text(%__MODULE__{pieces: pieces}),
    do: pieces |> Enum.map_intersperse("\n", &elem(&1, 1)) |> IO.iodata_to_binary()

  @doc """
  Whether `text/1` is `text`, told piece by piece: nothing is joined, and two sizes that differ are
  the whole answer.

      iex> doc = Geex.Buffer.Doc.new("a\\nb")
      iex> {Geex.Buffer.Doc.text?(doc, "a\\nb"), Geex.Buffer.Doc.text?(doc, "a\\nc")}
      {true, false}
  """
  @spec text?(t(), String.t()) :: boolean()
  def text?(%__MODULE__{pieces: pieces, bytes: bytes}, text),
    do: bytes == byte_size(text) and text?(pieces, text, 0)

  defp text?([{_lines, last}], text, at), do: binary_part(text, at, byte_size(last)) == last

  defp text?([{_lines, piece} | rest], text, at) do
    stop = at + byte_size(piece)

    binary_part(text, at, byte_size(piece)) == piece and :binary.at(text, stop) == ?\n and
      text?(rest, text, stop + 1)
  end

  @doc """
  The byte size of `text/1`, kept with the pieces: no walk.

      iex> Geex.Buffer.Doc.new("é\\nab") |> Geex.Buffer.Doc.bytes()
      5
  """
  @spec bytes(t()) :: non_neg_integer()
  def bytes(%__MODULE__{bytes: bytes}), do: bytes

  @doc "Number of lines, kept with the pieces: no walk."
  @spec line_count(t()) :: pos_integer()
  def line_count(%__MODULE__{count: count}), do: count

  @doc """
  The line at `row`, or `nil` if out of range. A negative row counts from the end.

      iex> doc = Geex.Buffer.Doc.new("a\\nb\\nc")
      iex> Enum.map([0, 2, 3, -1, -4], &Geex.Buffer.Doc.line(doc, &1))
      ["a", "c", nil, "c", nil]
  """
  @spec line(t(), integer()) :: String.t() | nil
  def line(%__MODULE__{} = doc, row) do
    case find(doc, from_start(doc, row)) do
      {:ok, at} -> line_of(at)
      {:error, :row_out_of_range} -> nil
    end
  end

  @doc "Every line, in a list made for the call."
  @spec lines(t()) :: [String.t(), ...]
  def lines(%__MODULE__{pieces: pieces}), do: Enum.flat_map(pieces, &split/1)

  @doc """
  The `n` lines from row `from` on, fewer past the end.

      iex> doc = Geex.Buffer.Doc.new("a\\nb\\nc")
      iex> for {from, n} <- [{1, 1}, {1, 9}, {3, 1}], do: Geex.Buffer.Doc.lines(doc, from, n)
      [["b"], ["b", "c"], []]
  """
  @spec lines(t(), non_neg_integer(), non_neg_integer()) :: [String.t()]
  def lines(%__MODULE__{pieces: pieces}, from, n) when from >= 0 and n >= 0,
    do: take_lines(pieces, from, n)

  defp take_lines([], _skip, _n), do: []
  defp take_lines(_pieces, _skip, 0), do: []

  defp take_lines([{lines, _text} | rest], skip, n) when skip >= lines,
    do: take_lines(rest, skip - lines, n)

  defp take_lines([{lines, _text} = piece | rest], skip, n) do
    here = min(lines - skip, n)
    (piece |> split() |> Enum.slice(skip, here)) ++ take_lines(rest, 0, n - here)
  end

  @doc """
  The lines from row `from` on, each with its row. They are read a piece at a time as they are
  taken, so looking for something costs the lines up to it, not the file's.

      iex> doc = Geex.Buffer.Doc.new("a\\nb\\nc")
      iex> doc |> Geex.Buffer.Doc.lines_from(1) |> Enum.to_list()
      [{"b", 1}, {"c", 2}]
  """
  @spec lines_from(t(), non_neg_integer()) :: Enumerable.t()
  def lines_from(%__MODULE__{pieces: pieces}, from) when from >= 0,
    do: lines_from(pieces, from, 0)

  defp lines_from([{lines, _text} | rest], from, row) when row + lines <= from,
    do: lines_from(rest, from, row + lines)

  defp lines_from(pieces, from, row),
    do: pieces |> Stream.flat_map(&split/1) |> Stream.with_index(row) |> Stream.drop(from - row)

  @doc """
  The lines from row `from` back to the first, each with its row, read as `lines_from/2`'s are.

      iex> doc = Geex.Buffer.Doc.new("a\\nb\\nc")
      iex> doc |> Geex.Buffer.Doc.lines_back(1) |> Enum.to_list()
      [{"b", 1}, {"a", 0}]
  """
  @spec lines_back(t(), non_neg_integer()) :: Enumerable.t()
  def lines_back(%__MODULE__{pieces: pieces}, from) when from >= 0 do
    {pieces, last} = back_from(pieces, from, [], -1)

    pieces
    |> Stream.flat_map(&(&1 |> split() |> Enum.reverse()))
    |> Stream.transform(last, fn line, row -> {[{line, row}], row - 1} end)
    |> Stream.drop(max(last - from, 0))
  end

  # The pieces up to the one row `from` is in, that one first, and the row of its last line.
  defp back_from([{lines, _text} = piece | rest], from, before, last) do
    if last + lines < from,
      do: back_from(rest, from, [piece | before], last + lines),
      else: {[piece | before], last + lines}
  end

  defp back_from([], _from, before, last), do: {before, last}

  @doc """
  The caret nearest `{row, col}`: the row clamped to the document, the column to its line's
  graphemes. A CRLF line's trailing `\\r` is its end: the caret goes before it, never after.

      iex> Geex.Buffer.Doc.new("ab\\r\\ncd") |> Geex.Buffer.Doc.clamp({0, 9})
      {0, 2}
      iex> Geex.Buffer.Doc.new("ab\\ncd") |> Geex.Buffer.Doc.clamp({7, -1})
      {1, 0}
  """
  @spec clamp(t(), {integer(), integer()}) :: pos()
  def clamp(%__MODULE__{} = doc, {row, col}) do
    row = nearest_row(doc, row)
    line = doc |> line(row) |> String.replace_suffix("\r", "")
    {row, col |> max(0) |> min(Geex.Text.length(line))}
  end

  @doc """
  The **byte** offset of the caret at grapheme position `{row, col}` — the number of
  bytes in `text/1` that precede it. The dual of the grapheme `{row, col}` the cursor
  and commands use; tree-sitter / `Geex.Highlight.Span` are byte-oriented, so this is
  the bridge for mapping an edit to the byte span it touched.

  `row`/`col` are clamped to the document, and a `\\n` counts as one byte between lines.
  """
  @spec byte_offset(t(), {integer(), integer()}) :: non_neg_integer()
  def byte_offset(%__MODULE__{} = doc, {row, col}) do
    {:ok, at} = find(doc, nearest_row(doc, row))
    {pre, _post} = at |> line_of() |> split_col(max(col, 0))
    at.offset + at.from + byte_size(pre)
  end

  @doc """
  Insert `text` at `{row, col}`. `text` may contain newlines, which split the
  line. Returns `{:ok, doc}` or `{:error, :row_out_of_range | :col_out_of_range}`.
  """
  @spec insert(t(), pos(), String.t()) :: {:ok, t()} | {:error, atom()}
  def insert(%__MODULE__{} = doc, {row, col}, text)
      when is_integer(row) and is_integer(col) and is_binary(text) do
    with {:ok, at} <- find(doc, from_start(doc, row)),
         {:ok, pre, _post} <- at |> line_of() |> split_at_col(col) do
      byte = at.from + byte_size(pre)
      {:ok, splice(doc, {at, byte}, {at, byte}, text)}
    end
  end

  @doc """
  Delete up to `count` graphemes starting at `{row, col}` within one line
  (clamped to the line end). Returns `{:ok, doc}` or `{:error, reason}`.
  """
  @spec delete(t(), pos(), non_neg_integer()) :: {:ok, t()} | {:error, atom()}
  def delete(%__MODULE__{} = doc, {row, col}, count)
      when is_integer(row) and is_integer(col) and is_integer(count) and count >= 0 do
    with {:ok, at} <- find(doc, from_start(doc, row)),
         {:ok, pre, post} <- at |> line_of() |> split_at_col(col) do
      {gone, _kept} = split_col(post, count)
      byte = at.from + byte_size(pre)
      {:ok, splice(doc, {at, byte}, {at, byte + byte_size(gone)}, "")}
    end
  end

  @doc """
  Replace the (grapheme-indexed, 0-based) range `{{r1, c1}, {r2, c2}}` with `text`,
  which may be empty or contain newlines. The general range edit: an empty range is a
  point insert, an empty `text` is a (multi-line) delete, otherwise an edit. Start must
  not be after end. Returns `{:ok, doc}` or `{:error, :range_reversed |
  :row_out_of_range | :col_out_of_range}`.
  """
  @spec replace(t(), {pos(), pos()}, String.t()) :: {:ok, t()} | {:error, atom()}
  def replace(%__MODULE__{} = doc, {{r1, c1} = from, {r2, c2} = to}, text)
      when is_integer(r1) and is_integer(c1) and is_integer(r2) and is_integer(c2) and
             is_binary(text) and r1 >= 0 and r2 >= 0 do
    with :ok <- ordered(from, to),
         {:ok, first} <- find(doc, r1),
         {:ok, last} <- if(r2 == r1, do: {:ok, first}, else: find(doc, r2)),
         {:ok, pre, _} <- first |> line_of() |> split_at_col(c1),
         {:ok, upto, _} <- last |> line_of() |> split_at_col(c2) do
      first = {first, first.from + byte_size(pre)}
      {:ok, splice(doc, first, {last, last.from + byte_size(upto)}, text)}
    end
  end

  # A negative row: what the list functions made of it before BUG-39, which `Enum.take/2` and
  # `Enum.drop/2` read from the end. Nothing documents it; a recorded command could hold it, and
  # replay must rebuild what it made (invariant 3).
  def replace(%__MODULE__{} = doc, {{r1, c1} = from, {r2, c2} = to}, text)
      when is_integer(r1) and is_integer(c1) and is_integer(r2) and is_integer(c2) and
             is_binary(text) do
    with :ok <- ordered(from, to),
         {:ok, first} <- find(doc, from_start(doc, r1)),
         {:ok, last} <- find(doc, from_start(doc, r2)),
         {:ok, pre, _} <- first |> line_of() |> split_at_col(c1),
         {:ok, _, post} <- last |> line_of() |> split_at_col(c2) do
      lines = lines(doc)
      made = Enum.take(lines, r1) ++ [pre <> text <> post] ++ Enum.drop(lines, r2 + 1)
      {:ok, made |> Enum.join("\n") |> new()}
    end
  end

  @doc """
  The text in the (grapheme-indexed, 0-based) **half-open** range `{{r1, c1}, {r2, c2}}`
  — the read-only sibling of `replace/3` (same range model, so `slice` then `replace`
  with `""` is a cut). The grapheme at the start caret is included, the one at the end is
  not; an empty range yields `""`. Returns `{:ok, text}` or the same `{:error, …}` as
  `replace/3`. This is what `copy`/`cut` read ([ADR-0029](../../../doc/adr/0029-selection-primitive.md)).
  """
  @spec slice(t(), {pos(), pos()}) :: {:ok, String.t()} | {:error, atom()}
  def slice(%__MODULE__{} = doc, {{r1, c1} = from, {r2, c2} = to})
      when is_integer(r1) and is_integer(c1) and is_integer(r2) and is_integer(c2) do
    with :ok <- ordered(from, to),
         {:ok, first} <- find(doc, r1),
         {:ok, last} <- find(doc, r2),
         {:ok, _, post} <- first |> line_of() |> split_at_col(c1),
         {:ok, upto, _} <- last |> line_of() |> split_at_col(c2) do
      if r1 == r2 do
        {text, _} = split_col(post, c2 - c1)
        {:ok, text}
      else
        {:ok, Enum.join([post | lines(doc, r1 + 1, r2 - r1 - 1)] ++ [upto], "\n")}
      end
    end
  end

  @doc """
  How many lines `a` and `b` both start with, then how many they both end with, none counted
  twice: `{first, last}`. The lines between are what differs, the ones `Geex.Blame` gives to the
  command that made `b` of `a`.

      iex> doc = Geex.Buffer.Doc.new("a\\nb\\nc\\nd")
      iex> Geex.Buffer.Doc.shared(doc, Geex.Buffer.Doc.new("a\\nB\\nc\\nd"))
      {1, 2}
      iex> # The line added is the second "b": both documents start with the first.
      iex> Geex.Buffer.Doc.shared(doc, Geex.Buffer.Doc.new("a\\nb\\nb\\nc\\nd"))
      {2, 2}
  """
  @spec shared(t(), t()) :: {non_neg_integer(), non_neg_integer()}
  def shared(%__MODULE__{} = a, %__MODULE__{} = b) do
    first = shared_first(a.pieces, b.pieces, 0)

    case min(a.count, b.count) - first do
      0 -> {first, 0}
      left -> {first, min(left, shared_last(Enum.reverse(a.pieces), Enum.reverse(b.pieces), 0))}
    end
  end

  # The walk from the start. A piece in both is passed over whole (the pieces an edit left are the
  # same terms), and the bytes two others share are found natively. The pieces of two documents
  # needn't end together: one that is all in the other, up to a line end there, is passed over too.
  defp shared_first([piece | a], [piece | b], n), do: shared_first(a, b, n + elem(piece, 0))

  # One line each, and not the same one. It can be a long one.
  defp shared_first([{1, _} | _], [{1, _} | _], n), do: n

  defp shared_first([{lines, text} | a], [{others, other} | b], n) do
    same = :binary.longest_common_prefix([text, other])

    cond do
      same == byte_size(text) and :binary.at(other, same) == ?\n ->
        shared_first(a, [{others - lines, after_line(other, same)} | b], n + lines)

      same == byte_size(other) and :binary.at(text, same) == ?\n ->
        shared_first([{lines - others, after_line(text, same)} | a], b, n + others)

      true ->
        n + newlines(binary_part(text, 0, same))
    end
  end

  defp shared_first(_a, _b, n), do: n

  # The walk from the end, over the pieces reversed.
  defp shared_last([piece | a], [piece | b], n), do: shared_last(a, b, n + elem(piece, 0))
  defp shared_last([{1, _} | _], [{1, _} | _], n), do: n

  defp shared_last([{lines, text} | a], [{others, other} | b], n) do
    same = :binary.longest_common_suffix([text, other])

    cond do
      same == byte_size(text) and :binary.at(other, byte_size(other) - same - 1) == ?\n ->
        shared_last(a, [{others - lines, before_line(other, same)} | b], n + lines)

      same == byte_size(other) and :binary.at(text, byte_size(text) - same - 1) == ?\n ->
        shared_last([{lines - others, before_line(text, same)} | a], b, n + others)

      true ->
        n + newlines(binary_part(text, byte_size(text), -same))
    end
  end

  defp shared_last(_a, _b, n), do: n

  # `text` after the newline at byte `at`, and `text` before the newline its last `n` bytes follow.
  defp after_line(text, at), do: binary_part(text, at + 1, byte_size(text) - at - 1)
  defp before_line(text, n), do: binary_part(text, 0, byte_size(text) - n - 1)

  @doc """
  What `fun` answers for each piece of the text, a run of whole lines, in order: a list of
  `{piece, answer}`. `last` is such a list for the document as it was before (`[]` for none): the
  pieces both start with and both end with keep their answer, and `fun` is asked for the others.
  So what depends on every line costs an edit the piece it is in (`Geex.Loop.Extent`).

      iex> alias Geex.Buffer.Doc
      iex> answers = fn doc, last -> Doc.by_piece(doc, last, &byte_size/1) end
      iex> doc = Doc.new("ab\\ncd")
      iex> was = answers.(doc, [])
      iex> {:ok, doc} = Doc.insert(doc, {1, 2}, "e")
      iex> Enum.map([was, answers.(doc, was)], fn [{_piece, bytes}] -> bytes end)
      [5, 6]
  """
  @spec by_piece(t(), [{piece(), answer}], (String.t() -> answer)) :: [{piece(), answer}, ...]
        when answer: term()
  def by_piece(%__MODULE__{pieces: pieces}, last, fun) do
    {first, pieces, last} = same(pieces, last, [])
    {ending, changed, _gone} = same(Enum.reverse(pieces), Enum.reverse(last), [])

    changed
    |> Enum.reduce(ending, fn {_lines, text} = piece, after_it ->
      [{piece, fun.(text)} | after_it]
    end)
    |> then(&:lists.reverse(first, &1))
  end

  # The answers of the pieces both lists start with, the last one first, and what each has after.
  defp same([piece | pieces], [{piece, _answer} = known | last], acc),
    do: same(pieces, last, [known | acc])

  defp same(pieces, last, acc), do: {acc, pieces, last}

  # What a list takes for each thing in it, and a piece for itself beside its text, in bytes; and
  # how many pieces ahead `share/2` looks for one.
  @cell 16
  @piece 80
  @ahead 64

  @doc """
  `doc` with `other`'s own pieces for the ones they both have, and about how many bytes it takes
  beside `other`, once both are held (`Geex.History` keeps some): the text of the pieces only `doc`
  has, and the list up to where the two end alike. A piece can be equal and not be the same memory,
  as after a letter typed and taken back. One that has moved past more than #{@ahead} others since
  isn't found, and counts.

      iex> other = Geex.Buffer.Doc.new(String.duplicate("twelve bytes\\n", 10_000))
      iex> {:ok, doc} = Geex.Buffer.Doc.insert(other, {5_000, 0}, "a")
      iex> {^doc, bytes} = Geex.Buffer.Doc.share(doc, other)
      iex> {Geex.Buffer.Doc.bytes(doc), bytes}
      {130_001, 2_176}
  """
  @spec share(t(), t()) :: {t(), non_neg_integer()}
  def share(%__MODULE__{} = doc, %__MODULE__{} = other) do
    {mine, theirs} = unlike(Enum.reverse(doc.pieces), Enum.reverse(other.pieces))

    {pieces, {_theirs, bytes}} =
      doc.pieces
      |> Enum.take(mine)
      |> Enum.map_reduce({other.pieces, 0}, fn {_lines, text} = piece, {theirs, bytes} ->
        case find_piece(theirs, piece, @ahead) do
          nil -> {piece, {theirs, bytes + @cell + @piece + byte_size(text)}}
          {same, theirs} -> {same, {theirs, bytes + @cell}}
        end
      end)

    {%{doc | pieces: pieces ++ Enum.drop(other.pieces, theirs)}, bytes}
  end

  # How many pieces each of two lists has after those both start with.
  defp unlike([piece | a], [piece | b]), do: unlike(a, b)
  defp unlike(a, b), do: {length(a), length(b)}

  # `piece` as one of the next `n` of `pieces`, and the pieces after that one.
  defp find_piece([same | rest], piece, _n) when same == piece, do: {same, rest}
  defp find_piece([_ | rest], piece, n) when n > 1, do: find_piece(rest, piece, n - 1)
  defp find_piece(_pieces, _piece, _n), do: nil

  # --- pieces ---

  # `text` cut at line ends, each piece as many lines as fit.
  defp cut(text) do
    ends = for({at, 1} <- :binary.matches(text, "\n"), do: at) ++ [byte_size(text)]
    cut(ends, text, 0, 0, 0)
  end

  # The piece being filled starts at byte `from`, and has `lines` lines up to byte `upto`.
  defp cut([stop | ends], text, from, _upto, lines)
       when lines == 0 or (lines < @lines and stop - from <= @bytes),
       do: cut(ends, text, from, stop, lines + 1)

  defp cut(ends, text, from, upto, lines) do
    piece = {lines, binary_part(text, from, upto - from)}
    if ends == [], do: [piece], else: [piece | cut(ends, text, upto + 1, upto + 1, 0)]
  end

  # A piece's lines, and where its newlines are. One line alone can be a long one, with no newline
  # in it to look for.
  defp split({1, text}), do: [text]
  defp split({_lines, text}), do: String.split(text, "\n")

  defp ends({1, _text}), do: []
  defp ends({_lines, text}), do: :binary.matches(text, "\n")

  # Where line `row` is: its piece (`lines`, `text`), the pieces before that (nearest first) and
  # after it, the byte of the document it starts at (`offset`), which of its lines the row is
  # (`nth`), and where in the piece the line starts (`from`) and its bytes (`size`).
  defp find(%__MODULE__{pieces: pieces, count: count}, row) when row >= 0 and row < count,
    do: {:ok, pieces |> find(row, [], 0) |> Map.put(:row, row)}

  defp find(_doc, _row), do: {:error, :row_out_of_range}

  defp find([{lines, text} = piece | rest], nth, before, offset) when nth >= lines,
    do: find(rest, nth - lines, [piece | before], offset + byte_size(text) + 1)

  defp find([{lines, text} = piece | rest], nth, before, offset) do
    {from, size} = piece |> ends() |> span(nth, 0, byte_size(text))

    %{
      before: before,
      rest: rest,
      lines: lines,
      text: text,
      offset: offset,
      nth: nth,
      from: from,
      size: size
    }
  end

  # Where line `nth` starts, and its bytes, in a text of `bytes` with these newlines.
  defp span([{stop, 1} | _], 0, from, _bytes), do: {from, stop - from}
  defp span([], 0, from, bytes), do: {from, bytes - from}
  defp span([{stop, 1} | ends], nth, _from, bytes), do: span(ends, nth - 1, stop + 1, bytes)

  defp line_of(%{text: text, from: from, size: size}), do: binary_part(text, from, size)

  # `text` in place of everything from byte `a` of `first`'s piece up to byte `b` of `last`'s. What
  # that leaves of the two pieces becomes one with it, the pieces between them go, and those before
  # and after are shared.
  defp splice(%__MODULE__{} = doc, {first, a}, {last, b}, text) do
    stop = binary_part(last.text, b, byte_size(last.text) - b)
    piece = IO.iodata_to_binary([binary_part(first.text, 0, a), text, stop])
    added = newlines(text)
    lines = first.nth + added + last.lines - last.nth

    %__MODULE__{
      pieces: :lists.reverse(first.before, recut(lines, piece, last.rest)),
      count: doc.count + added - (last.row - first.row),
      bytes: doc.bytes + byte_size(text) - (last.offset + b - first.offset - a)
    }
  end

  # An edited piece in front of the pieces after it, cut again when it grew past twice a new one.
  defp recut(lines, text, rest)
       when lines == 1 or (lines <= 2 * @lines and byte_size(text) <= 2 * @bytes),
       do: [{lines, text} | rest]

  defp recut(_lines, text, rest), do: cut(text) ++ rest

  defp newlines(text), do: text |> :binary.matches("\n") |> length()

  # --- rows and columns ---

  defp ordered(from, to) when from <= to, do: :ok
  defp ordered(_from, _to), do: {:error, :range_reversed}

  # A negative row counts from the end, as `Enum.at/2` has it: nothing documents that of an edit,
  # but a recorded command could hold one, and replay must rebuild what it made (invariant 3).
  defp from_start(%__MODULE__{count: count}, row) when row < 0, do: count + row
  defp from_start(_doc, row), do: row

  defp nearest_row(%__MODULE__{count: count}, row), do: row |> max(0) |> min(count - 1)

  # `line`'s first `col` graphemes and the rest, `{:ok, pre, post}`, or
  # `{:error, :col_out_of_range}` when `col` is negative or past the line's end.
  defp split_at_col(_line, col) when col < 0, do: {:error, :col_out_of_range}

  defp split_at_col(line, col) do
    {pre, post} = split_col(line, col)

    if post != "" or Geex.Text.length(pre) == col,
      do: {:ok, pre, post},
      else: {:error, :col_out_of_range}
  end

  # The first `col` graphemes of `line` (all of it when shorter) and the rest, without splitting
  # the whole of a long line into graphemes (BUG-13): an ASCII prefix is cut by its bytes (the
  # byte at `col` ASCII too, so no combining mark there belongs to the grapheme before it), any
  # other walked by `String.split_at/2`.
  defp split_col(line, col) do
    if col <= byte_size(line) and Geex.Ascii.prefix?(line, col + 1),
      do: {binary_part(line, 0, col), binary_part(line, col, byte_size(line) - col)},
      else: Geex.Text.split_at(line, col)
  end
end
