defmodule Geex.Buffer.Doc do
  @moduledoc """
  The pure text model of a buffer: lines of text, and pure operations over them.

  This is the **replay-able unit** (ADR-0002, mcp-ai-integration.md §15c). It has
  no process, no I/O — `insert/3` and `delete/3` are pure functions returning a new
  `Doc`. A `Geex.Buffer` process will hold a `Doc` plus an undo history of the
  commands applied to it; replaying that command list through `Geex.Dispatch`
  reproduces the `Doc` exactly. Keeping the data model pure is what makes the
  command system testable without the terminal (§15a).

  Coordinates are `{row, col}`, both 0-based, `col` counted in **graphemes** (so
  UTF-8 is handled correctly, matching `Geex.Input.Parser`'s grapheme handling).
  v0.1 edits are single-line for `delete`; multi-line `insert` is supported
  (inserted text may contain newlines). Multi-line delete lands with range
  commands.

  A Doc keeps its byte size beside the lines (`bytes/1`), and an edit walks the list once, to
  the row it changes, sharing the lines after it (BUG-39): a whole-list walk per edit grew with
  the file's lines.
  """

  defstruct lines: [""], bytes: 0

  @type t :: %__MODULE__{lines: [String.t()], bytes: non_neg_integer()}
  @type pos :: {non_neg_integer(), non_neg_integer()}

  @doc "Build a Doc from text, splitting on newlines. Empty text is one empty line."
  @spec new(String.t()) :: t()
  def new(text \\ "") when is_binary(text),
    do: %__MODULE__{lines: String.split(text, "\n"), bytes: byte_size(text)}

  @doc "Render the Doc back to a single string."
  @spec text(t()) :: String.t()
  def text(%__MODULE__{lines: lines}), do: Enum.join(lines, "\n")

  @doc """
  The byte size of `text/1`, kept with the lines: no walk.

      iex> Geex.Buffer.Doc.new("é\\nab") |> Geex.Buffer.Doc.bytes()
      5
  """
  @spec bytes(t()) :: non_neg_integer()
  def bytes(%__MODULE__{bytes: bytes}), do: bytes

  @doc "Number of lines."
  @spec line_count(t()) :: non_neg_integer()
  def line_count(%__MODULE__{lines: lines}), do: length(lines)

  @doc "The line at `row`, or `nil` if out of range."
  @spec line(t(), non_neg_integer()) :: String.t() | nil
  def line(%__MODULE__{lines: lines}, row), do: Enum.at(lines, row)

  @doc """
  The caret nearest `{row, col}`: the row clamped to the document, the column to its line's
  graphemes. A CRLF line's trailing `\\r` is its end: the caret goes before it, never after.

      iex> Geex.Buffer.Doc.new("ab\\r\\ncd") |> Geex.Buffer.Doc.clamp({0, 9})
      {0, 2}
      iex> Geex.Buffer.Doc.new("ab\\ncd") |> Geex.Buffer.Doc.clamp({7, -1})
      {1, 0}
  """
  @spec clamp(t(), {integer(), integer()}) :: pos()
  def clamp(%__MODULE__{lines: lines}, {row, col}) do
    {row, line} = nth_or_last(lines, max(row, 0), 0)
    {row, col |> max(0) |> min(line |> String.replace_suffix("\r", "") |> Geex.Text.length())}
  end

  # The line at `row` and its index, or the last line's when the document is shorter: one walk.
  defp nth_or_last([line | _], 0, i), do: {i, line}
  defp nth_or_last([line], _row, i), do: {i, line}
  defp nth_or_last([_ | rest], row, i), do: nth_or_last(rest, row - 1, i + 1)

  @doc """
  The **byte** offset of the caret at grapheme position `{row, col}` — the number of
  bytes in `text/1` that precede it. The dual of the grapheme `{row, col}` the cursor
  and commands use; tree-sitter / `Geex.Highlight.Span` are byte-oriented, so this is
  the bridge for mapping an edit to the byte span it touched.

  `row`/`col` are clamped to the document, and a `\\n` counts as one byte between lines.
  """
  @spec byte_offset(t(), pos()) :: non_neg_integer()
  def byte_offset(%__MODULE__{lines: lines}, {row, col}) do
    {prefix, line} = offset_walk(lines, max(row, 0), 0)
    {pre, _post} = split_col(line, max(col, 0))
    prefix + byte_size(pre)
  end

  # The bytes before line `row` and that line, or the last line's when the document is shorter:
  # one walk.
  defp offset_walk([], _row, bytes), do: {bytes, ""}
  defp offset_walk([line], _row, bytes), do: {bytes, line}
  defp offset_walk([line | _], 0, bytes), do: {bytes, line}

  defp offset_walk([line | rest], row, bytes),
    do: offset_walk(rest, row - 1, bytes + byte_size(line) + 1)

  @doc """
  Insert `text` at `{row, col}`. `text` may contain newlines, which split the
  line. Returns `{:ok, doc}` or `{:error, :row_out_of_range | :col_out_of_range}`.
  """
  @spec insert(t(), pos(), String.t()) :: {:ok, t()} | {:error, atom()}
  def insert(%__MODULE__{lines: lines, bytes: bytes} = doc, {row, col}, text)
      when is_integer(row) and is_integer(col) and is_binary(text) do
    with {:ok, before, line, rest} <- take_row(lines, row),
         {:ok, pre, post} <- split_at_col(line, col) do
      lines = :lists.reverse(before, splice(String.split(text, "\n"), pre, post) ++ rest)
      {:ok, %__MODULE__{doc | lines: lines, bytes: bytes + byte_size(text)}}
    end
  end

  @doc """
  Delete up to `count` graphemes starting at `{row, col}` within one line
  (clamped to the line end). Returns `{:ok, doc}` or `{:error, reason}`.
  """
  @spec delete(t(), pos(), non_neg_integer()) :: {:ok, t()} | {:error, atom()}
  def delete(%__MODULE__{lines: lines, bytes: bytes} = doc, {row, col}, count)
      when is_integer(row) and is_integer(col) and is_integer(count) and count >= 0 do
    with {:ok, before, line, rest} <- take_row(lines, row),
         {:ok, pre, after_col} <- split_at_col(line, col) do
      {gone, kept} = split_col(after_col, count)
      lines = :lists.reverse(before, [pre <> kept | rest])
      {:ok, %__MODULE__{doc | lines: lines, bytes: bytes - byte_size(gone)}}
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
  def replace(
        %__MODULE__{lines: lines, bytes: bytes} = doc,
        {{r1, c1} = from, {r2, c2} = to},
        text
      )
      when is_integer(r1) and is_integer(c1) and is_integer(r2) and is_integer(c2) and
             is_binary(text) and r1 >= 0 and r2 >= 0 do
    with :ok <- ordered(from, to),
         {:ok, before, start_line, rest} <- take_row(lines, r1),
         {:ok, between, end_line, after_end} <- take_row([start_line | rest], r2 - r1),
         {:ok, prefix, _} <- split_at_col(start_line, c1),
         {:ok, _, suffix} <- split_at_col(end_line, c2) do
      middle = splice(String.split(text, "\n"), prefix, suffix)
      # The range's bytes: its lines' (with the newlines between them) but the kept ends.
      removed = span_bytes([end_line | between]) - byte_size(prefix) - byte_size(suffix)
      lines = :lists.reverse(before, middle ++ after_end)
      {:ok, %__MODULE__{doc | lines: lines, bytes: bytes - removed + byte_size(text)}}
    end
  end

  # A negative row: what the list functions made of it before BUG-39's walks, which `Enum.take/2`
  # and `Enum.drop/2` read from the end. Nothing documents it; a recorded command could hold it,
  # and replay must rebuild what it made (invariant 3).
  def replace(%__MODULE__{lines: lines} = doc, {{r1, c1} = from, {r2, c2} = to}, text)
      when is_integer(r1) and is_integer(c1) and is_integer(r2) and is_integer(c2) and
             is_binary(text) do
    with :ok <- ordered(from, to),
         {:ok, start_line} <- fetch_line(lines, r1),
         {:ok, end_line} <- fetch_line(lines, r2),
         {:ok, prefix, _} <- split_at_col(start_line, c1),
         {:ok, _, suffix} <- split_at_col(end_line, c2) do
      middle = splice(String.split(text, "\n"), prefix, suffix)
      replaced = Enum.take(lines, r1) ++ middle ++ Enum.drop(lines, r2 + 1)
      {:ok, %__MODULE__{doc | lines: replaced, bytes: span_bytes(replaced)}}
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
  def slice(%__MODULE__{lines: lines}, {{r1, c1} = from, {r2, c2} = to})
      when is_integer(r1) and is_integer(c1) and is_integer(r2) and is_integer(c2) do
    with :ok <- ordered(from, to),
         {:ok, start_line} <- fetch_line(lines, r1),
         {:ok, end_line} <- fetch_line(lines, r2),
         {:ok, _, first} <- split_at_col(start_line, c1),
         {:ok, last, _} <- split_at_col(end_line, c2) do
      text =
        if r1 == r2 do
          first |> split_col(c2 - c1) |> elem(0)
        else
          middle = Enum.slice(lines, r1 + 1, r2 - r1 - 1)
          Enum.join([first | middle] ++ [last], "\n")
        end

      {:ok, text}
    else
      {:error, _} = e -> e
    end
  end

  # --- helpers ---

  defp ordered(from, to) when from <= to, do: :ok
  defp ordered(_from, _to), do: {:error, :range_reversed}

  defp fetch_line(lines, row) do
    case Enum.at(lines, row) do
      nil -> {:error, :row_out_of_range}
      line when is_binary(line) -> {:ok, line}
    end
  end

  # The lines before `row` (nearest first), the line at `row` and the lines after it: one walk to
  # the row, the lines after it shared, not copied (BUG-39). A negative `row` counts from the
  # end, as `Enum.at/2` and `List.replace_at/3` did here before: nothing documents it, but a
  # recorded command could hold one, and replay must rebuild what it made (invariant 3).
  defp take_row(lines, row) when row < 0 do
    case length(lines) + row do
      from_start when from_start >= 0 -> take_row(lines, from_start, [])
      _ -> {:error, :row_out_of_range}
    end
  end

  defp take_row(lines, row), do: take_row(lines, row, [])

  defp take_row([line | rest], 0, before), do: {:ok, before, line, rest}
  defp take_row([line | rest], row, before), do: take_row(rest, row - 1, [line | before])
  defp take_row([], _row, _before), do: {:error, :row_out_of_range}

  # The byte size of `lines` (never none) joined by newlines.
  defp span_bytes(lines), do: Enum.reduce(lines, -1, &(&2 + byte_size(&1) + 1))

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
    if col <= byte_size(line) and ascii_prefix?(line, col + 1),
      do: {binary_part(line, 0, col), binary_part(line, col, byte_size(line) - col)},
      else: Geex.Text.split_at(line, col)
  end

  defp ascii_prefix?(line, k), do: Geex.Ascii.prefix?(line, k)

  # Splice inserted parts between the `pre` and `post` halves of the split line.
  defp splice([only], pre, post), do: [pre <> only <> post]

  defp splice([first | rest], pre, post) do
    {mids, [last]} = Enum.split(rest, length(rest) - 1)
    [pre <> first | mids] ++ [last <> post]
  end
end
