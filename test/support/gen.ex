defmodule Geex.Gen do
  @moduledoc """
  The generators geex's property tests share ([ADR-0044](../../doc/adr/0044-property-tests-with-stream-data.md)
  §3 and its 2026-11-12 amendment): the default for any property over text, weighted toward the
  text that breaks editors. An awkward case is added here once and every property picks it up:

    * line ends: CRLF, a lone `\\r`, empty lines, a missing trailing newline;
    * combining marks (precomposed and decomposed, and a mark alone), zero-width characters, a
      variation selector (VS16) on its own;
    * wide CJK, emoji with a skin tone, a ZWJ family, a flag, a keycap (`1️⃣`);
    * Prepend characters (U+0600, U+0D4E), which join the grapheme after them;
    * whitespace that isn't a space or a tab: a no-break space, a form feed, a vertical tab, an
      ideographic space (U+3000), so a rule about "blank" or "whitespace" says which it means;
    * tabs;
    * **invalid UTF-8**: a lone continuation byte, a Latin-1 `é` (`0xE9`), a truncated multibyte
      lead (`0xE2 0x82`), `0xC0`, `0xFF`. A file can hold them (BUG-15); each is one grapheme
      (`Geex.Text`). A property whose law or oracle doesn't hold for them passes `invalid: false`
      and says why;
    * **long lines**: past the 4 KB window threshold (ADR-0035's 2026-11-12 amendment), ASCII and
      not, so a window's edge falls inside words, gaps and brackets. Rare, and only in a deep run
      (`GEEX_PROPERTY_RUNS` of 1,000 or more) unless a property asks with `long: true`, so the
      default `mix test` stays quick. `long_line/1` is the generator itself.

  Pieces join across their boundaries, as they do in files: `"\\r"` then `"\\n"` is one
  grapheme, and a lone combining mark joins the grapheme before it. So a property derives
  graphemes from the string it was given (`Geex.Text.graphemes/1`, or `String.graphemes/1` with
  `invalid: false`), never from the pieces the generator built it from.

  Every generator shrinks toward plain ASCII and fewer lines, so a failure arrives as the
  smallest text that still breaks the law.

  Options, taken by every text generator and passed down: `invalid:` (default `true`), `long:`
  (default: whether this is a deep run).
  """

  import StreamData
  import ExUnitProperties, only: [gen: 2]

  alias Geex.Buffer.Doc

  @plain ~w(a b c x y)

  @awkward [
    " ",
    "\t",
    # precomposed, then decomposed (e + combining acute), then the mark alone
    "é",
    "é",
    "́",
    "λ",
    "ü",
    # wide: two display cells each
    "中",
    "文",
    "😀",
    # thumbs up + skin tone; a ZWJ family; a flag (two regional indicators)
    "\u{1F44D}\u{1F3FD}",
    "\u{1F468}‍\u{1F469}‍\u{1F467}",
    "\u{1F1EF}\u{1F1F5}",
    "\r",
    # zero width space; zero width no-break space (a BOM away from the start)
    "​",
    "﻿",
    # a keycap; VS16 alone (it joins what comes before it)
    "1\u{FE0F}\u{20E3}",
    "\u{FE0F}",
    # Prepend: Arabic number sign, Malayalam dot reph; each joins the grapheme after it
    "\u{0600}",
    "\u{0D4E}",
    # whitespace that isn't a space or a tab: no-break space, form feed, vertical tab,
    # ideographic space
    "\u{00A0}",
    "\f",
    "\v",
    "\u{3000}"
  ]

  # Bytes that aren't UTF-8 (BUG-15): a lone continuation byte, a Latin-1 é, a truncated
  # three-byte lead, an overlong lead, 0xFF.
  @invalid [<<0x80>>, <<0xE9>>, <<0xE2, 0x82>>, <<0xC0>>, <<0xFF>>]

  # Lines that recur, so two generated texts share lines and a diff or merge has something to
  # align. Simplest first: a shrink walks toward the head of the list.
  @lines [
    "a",
    "",
    "b",
    "c",
    "end",
    "  indented",
    "\tindented",
    "x\r",
    "é",
    "中文",
    "é",
    "\u{1F468}‍\u{1F469}‍\u{1F467}"
  ]

  @doc """
  A piece of a line: mostly plain ASCII, sometimes one of the awkward cases, now and then an
  invalid byte (unless `invalid: false`). Never `\\n`.
  """
  @spec piece(keyword()) :: StreamData.t(binary())
  def piece(opts \\ []) do
    if Keyword.get(opts, :invalid, true),
      do: frequency([{40, member_of(@plain)}, {10, member_of(@awkward)}, {1, invalid_byte()}]),
      else: frequency([{4, member_of(@plain)}, {1, member_of(@awkward)}])
  end

  @doc "One of the bytes that aren't UTF-8 (BUG-15), for a property about them."
  @spec invalid_byte() :: StreamData.t(binary())
  def invalid_byte, do: member_of(@invalid)

  @doc "A run of pieces with no newline in it: a line, or part of one."
  @spec fragment(keyword()) :: StreamData.t(binary())
  def fragment(opts \\ []) do
    opts
    |> piece()
    |> list_of(max_length: Keyword.get(opts, :max_length, 12))
    |> map(&Enum.join/1)
  end

  @doc """
  A line past 4 KB (the window threshold, ADR-0035's 2026-11-12 amendment): a short run of pieces
  (ASCII only, or with the awkward ones, invalid bytes as `:invalid` says) repeated past 4,096
  bytes, between a head and a tail of their own, so window edges fall in different places. Its
  own `\\r` at the end now and then, as a CRLF line.
  """
  @spec long_line(keyword()) :: StreamData.t(binary())
  def long_line(opts \\ []) do
    gen all(
          ascii? <- boolean(),
          unit <- list_of(long_piece(ascii?, opts), min_length: 1, max_length: 12),
          head <- list_of(long_piece(ascii?, opts), max_length: 30),
          tail <- list_of(long_piece(ascii?, opts), max_length: 30),
          crlf? <- frequency([{4, constant(false)}, {1, constant(true)}])
        ) do
      unit = Enum.join(unit)
      times = div(4_500, max(byte_size(unit), 1)) + 1

      Enum.join(head) <>
        String.duplicate(unit, times) <> Enum.join(tail) <> if(crlf?, do: "\r", else: "")
    end
  end

  # A long line's pieces: words, gaps and brackets, so the motions and the bracket search have
  # something to find at a window's edge; with the awkward pieces unless ASCII only.
  # Now and then a word or a gap longer than a window (1,024 graphemes), so a read runs into the
  # window's side and falls back to the whole line.
  defp long_piece(true, _opts),
    do:
      frequency([
        {8, member_of(~w(a bc xyz q))},
        {5, member_of([" ", "  ", "\t"])},
        {2, member_of(~w|( ) [ ] { } ,|)},
        {1, constant(String.duplicate("w", 1500))},
        {1, constant(String.duplicate(" ", 1500))}
      ])

  defp long_piece(false, opts),
    do: frequency([{4, long_piece(true, opts)}, {2, piece(Keyword.put(opts, :long, false))}])

  # Whether long lines come by default: in a deep run only (`GEEX_PROPERTY_RUNS`, config/runtime.exs).
  defp long?(opts),
    do:
      Keyword.get_lazy(opts, :long, fn ->
        Application.get_env(:stream_data, :max_runs, 100) >= 1000
      end)

  # What code is mostly made of where the typing assists act (roadmap item 19, the review's ask:
  # brackets, quotes, colons and the punctuation a pair closes before), with letters, a digit,
  # `_`, spaces, a tab, a backslash and now and then a combining mark.
  @code_pieces ~w|( ) [ ] { } ' " ` : ; . , = > a b x _ 1 \\| ++ [" ", " ", "\t", "\u0301"]

  @doc """
  A fragment of code-like text, up to `:max_length` (default 12) graphemes' worth of pieces
  weighted toward brackets, quotes and punctuation, so properties over the typing assists
  (ADR-0045) reach their triggers.
  """
  @spec code_fragment(keyword()) :: StreamData.t(String.t())
  def code_fragment(opts \\ []) do
    @code_pieces
    |> member_of()
    |> list_of(max_length: Keyword.get(opts, :max_length, 12))
    |> map(&Enum.join/1)
  end

  @doc "One piece of `code_fragment/1`: a key to type."
  @spec code_piece() :: StreamData.t(String.t())
  def code_piece, do: member_of(@code_pieces -- ["\u0301"])

  @doc """
  A line: usually one of a small set that recurs, sometimes a fragment, rarely (in a deep run, or
  with `long: true`) a long line.
  """
  @spec line(keyword()) :: StreamData.t(binary())
  def line(opts \\ []) do
    base = [{30, member_of(@lines)}, {10, fragment(opts)}]
    if long?(opts), do: frequency(base ++ [{1, long_line(opts)}]), else: frequency(base)
  end

  @doc """
  A text of up to `:max_lines` lines (default 8), joined by `\\n` (sometimes `\\r\\n` throughout),
  with or without a trailing newline. Lines ending in `\\r` make CRLF line ends in an LF text.
  """
  @spec text(keyword()) :: StreamData.t(binary())
  def text(opts \\ []) do
    gen all(
          lines <- list_of(line(opts), max_length: Keyword.get(opts, :max_lines, 8)),
          newline <- frequency([{4, constant("\n")}, {1, constant("\r\n")}]),
          trailing <- boolean()
        ) do
      joined = Enum.join(lines, newline)
      if trailing and lines != [], do: joined <> newline, else: joined
    end
  end

  @doc """
  A `Geex.Buffer.Doc` of a text (`text/1`'s options), cut into pieces anywhere. A new one is cut
  every 64 lines or 8 KB (ADR-0058), which a small text never reaches, and an edit must give the
  same answer however its text is cut.
  """
  @spec doc(keyword()) :: StreamData.t(Doc.t())
  def doc(opts \\ []), do: opts |> text() |> bind(&doc_of/1)

  @doc "`text` as a `Geex.Buffer.Doc` cut into pieces anywhere, as `doc/1`'s are."
  @spec doc_of(String.t()) :: StreamData.t(Doc.t())
  def doc_of(text) do
    lines = String.split(text, "\n")

    map(list_of(integer(1..4), max_length: min(length(lines), 12)), fn cuts ->
      %Doc{pieces: cut(lines, cuts), count: length(lines), bytes: byte_size(text)}
    end)
  end

  # The lines as a `Doc`'s pieces: as many in each as `cuts` says and the rest in the last, but one
  # alone where they pass the 8 KB of a new piece (a deep run's long lines).
  defp cut([], _cuts), do: []

  defp cut(lines, cuts) do
    {n, cuts} = List.pop_at(cuts, 0, length(lines))
    {piece, rest} = Enum.split(lines, n)
    text = Enum.join(piece, "\n")

    if n == 1 or byte_size(text) <= 8_192,
      do: [{length(piece), text} | cut(rest, cuts)],
      else: cut(lines, [1 | cuts])
  end

  # What the code in a Markdown text is made of, by the language its block names: lines that hold
  # other languages, lines that only make sense together, and one no grammar knows.
  @fenced %{
    "elixir" => ["def f(x), do: :ok", ~S(~H"""), "<p :if={@a}>{@b + 1}</p>", ~S("""), "# c", ""],
    "ts" => ["let x: number = 1;", "x as  const;", "interface A {", "  b?: string", "}", ""],
    "json" => [~S({"a": [1,), "true]}", ""],
    "html" => ["<p>a</p>", "<script>let a = 1</script>", "<!--", "-->", ""],
    "markdown" => ["*a* `b`", "# c", "> d", "```json", "[1]", "```", ""],
    "nosuch" => ["a b", ""],
    "" => ["a b", ""]
  }

  @doc """
  A Markdown text of up to `:max_blocks` blocks (default 6) with other languages in it: markup in
  headings, paragraphs and tables, fenced code, HTML and front matter, some of it in quotes and
  list items, whose own marks then run through it. Not all of it is well formed: a fence or a
  bracket can be left open. `:invalid` as `text/1` takes it.
  """
  @spec markdown(keyword()) :: StreamData.t(binary())
  def markdown(opts \\ []) do
    gen all(
          front <- frequency([{4, constant([])}, {1, constant(["---", "a: 1", "---"])}]),
          blocks <- list_of(block(opts), max_length: Keyword.get(opts, :max_blocks, 6)),
          newline <- frequency([{6, constant("\n")}, {1, constant("\r\n")}])
        ) do
      Enum.join(front ++ Enum.concat(blocks), newline)
    end
  end

  # A block's lines.
  defp block(opts) do
    frequency([
      {3, map(markup(opts), &["# " <> &1, ""])},
      {5, map(list_of(markup(opts), min_length: 1, max_length: 3), &(&1 ++ [""]))},
      {5, fenced()},
      {2, map(markup(opts), &["<div>", &1, "</div>", ""])},
      {1, map(markup(opts), &["| a | b |", "|---|---|", "| " <> &1 <> " | c |", ""])},
      {3, map({member_of(["> ", ">"]), fenced_or_text(opts)}, fn {q, b} -> prefix(b, q, q) end)},
      {2, map(fenced_or_text(opts), &prefix(&1, "- ", "  "))}
    ])
  end

  defp fenced_or_text(opts),
    do: one_of([fenced(), list_of(markup(opts), min_length: 1, max_length: 3)])

  defp prefix([first | rest], a, b), do: [a <> first | Enum.map(rest, &(b <> &1))]

  defp fenced do
    gen all(
          language <- member_of(Map.keys(@fenced)),
          code <- list_of(member_of(@fenced[language]), max_length: 6),
          close <- frequency([{9, constant(["```"])}, {1, constant([])}])
        ) do
      ["```" <> language | code] ++ close
    end
  end

  defp markup(opts) do
    ["a", "*b*", "**c**", "`d`", "[e](f)", "<i>", "*", "`", "_g_"]
    |> member_of()
    |> then(&frequency([{4, &1}, {1, piece(opts)}]))
    |> list_of(min_length: 1, max_length: 5)
    |> map(&Enum.join(&1, " "))
  end

  @doc "Text an edit inserts: a character, a newline, a few lines, or awkward text."
  @spec insertion(keyword()) :: StreamData.t(binary())
  def insertion(opts \\ []) do
    frequency([
      {3, member_of(["x", "\n", "yy\nz", ""])},
      {1, fragment(Keyword.put(opts, :max_length, 4))},
      {1, text(Keyword.put(Keyword.put(opts, :max_lines, 3), :long, false))}
    ])
  end

  @doc """
  The footprints of up to `max` edits, one after another, on a text of `size` bytes: each a splice
  within the text as the ones before it leave it (`Geex.Edit.Footprint`). Some carry on from the
  edit before, as typing and Backspace do.
  """
  @spec footprints(non_neg_integer(), pos_integer()) :: StreamData.t([Geex.Edit.Footprint.t()])
  def footprints(size, max) do
    gen all(
          raw <-
            list_of(
              {member_of([:anywhere, :anywhere, :typed, :backspace]), integer(0..1_000),
               integer(0..12), integer(0..12)},
              max_length: max
            )
        ) do
      {footprints, _} =
        Enum.map_reduce(raw, {size, 0}, fn {how, at, removed, added}, {size, caret} ->
          {at, removed, added} =
            case how do
              :anywhere -> {rem(at, size + 1), removed, added}
              :typed -> {caret, 0, added}
              :backspace -> {max(caret - removed, 0), min(removed, caret), 0}
            end

          removed = min(removed, size - at)
          {%{at: at, removed: removed, added: added}, {size - removed + added, at + added}}
        end)

      footprints
    end
  end

  @doc "Who wrote a command (`Geex.Command.Meta.actor()`): a person, the disk, or an agent."
  @spec actor() :: StreamData.t(Geex.Command.Meta.actor())
  def actor do
    member_of([
      :human,
      :external,
      {:agent, %{harness: "claude-code", session: "s1"}},
      {:agent, %{harness: "claude-code", session: "s2"}},
      {:llm, "model"}
    ])
  end

  # A few names, so that definitions and uses meet often, one of them a method's name too.
  @ruby_names ~w(a b x each)

  @doc """
  A Ruby program, as statements (`ruby_statement/0`), for a property about a grammar's locals
  (ADR-0061): assignments, methods with parameters, blocks with theirs, and uses of a few names,
  each statement a line or a few. Every one parses without a syntax error, so a tree read one edit
  at a time is the one read from nothing (ADR-0059 §6). Shrinks toward fewer statements.
  """
  @spec ruby() :: StreamData.t([String.t()])
  def ruby, do: list_of(ruby_statement(), max_length: 12)

  @doc "One statement of `ruby/0`, ending in a newline."
  @spec ruby_statement() :: StreamData.t(String.t())
  def ruby_statement do
    name = member_of(@ruby_names)
    use = one_of([name, map(name, &"#{&1} + 1"), map(name, &"#{&1}.size")])

    simple =
      one_of([
        map({name, use}, fn {n, v} -> "  #{n} = #{v}\n" end),
        map(use, &"  puts #{&1}\n")
      ])

    body = map(list_of(simple, max_length: 3), &Enum.join/1)

    one_of([
      map({name, use}, fn {n, v} -> "#{n} = #{v}\n" end),
      map(use, &"puts #{&1}\n"),
      map({name, name, name}, fn {r, m, a} -> "#{r}.#{m}(#{a})\n" end),
      map({name, uniq_list_of(name, max_length: 2), body}, fn {n, ps, b} ->
        "def #{n}(#{Enum.join(ps, ", ")})\n#{b}end\n"
      end),
      map({name, name, body}, fn {r, p, b} -> "#{r}.each do |#{p}|\n#{b}end\n" end)
    ])
  end
end
