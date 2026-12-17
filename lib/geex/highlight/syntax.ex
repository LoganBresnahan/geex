defmodule Geex.Highlight.Syntax do
  @moduledoc """
  A text read as a language, kept so that any part of it can be asked about
  ([ADR-0059](../../../doc/adr/0059-keep-the-syntax-tree.md)): its syntax tree
  (`TreeSitterWasm.parse/3`), and the same for each stretch of it in another language
  (`Geex.Highlight.Injections`): the code in a Markdown file, the HEEx in an Elixir one and the
  Elixir in that.

  `read/4` with the syntax of an earlier version of the text parses what changed since. Of the
  stretches in other languages, those whose text is as it was are kept, so an edit costs the one
  it is in (all of it where that is a paragraph of Markdown). `window/3` gives the colours over
  some bytes, for what those bytes cost, whatever the file's size.

  The languages inside are read only where they are asked for, when the text is read or later
  (`fill/3`): each paragraph of a Markdown file is one, and a long file has thousands.

  It is a value: nothing in it changes, and any process can ask it. Its trees are references, so
  handing it to a process copies none of them.
  """

  alias Geex.Highlight.{Grammars, Injections, Layers, Ranges, Span, TypeScript}

  # How many languages deep a text is read: Elixir in HEEx in Elixir in Markdown is three.
  @deepest 4

  # Read from nothing after an edit. Whether a `*` in Markdown's inline markup begins an emphasis is
  # up to the text after it, and its grammar doesn't tell tree-sitter that it read on to see: a
  # kept tree would hold what is no longer so. It is a paragraph at a time.
  @afresh ["markdown_inline"]

  # A grammar's locals (ADR-0061) are worked out for all of a text with every parse, after an edit
  # too, about a query of the whole text: above this many bytes read they are left out, and the text
  # is coloured as by a grammar without them. Measured 2026-12-16 after one typed character, at
  # 2 MB they add 90 ms (Ruby) and 65 ms (JavaScript) to a reparse of 6 ms and 3 ms; at 3 MB,
  # 132 ms and about 135 ms. Which colours a file gets is the file's, never the machine's load.
  @locals_max 2_000_000

  # Ranges this near each other (bytes) are asked about as one: looking through the bytes between
  # costs no more than starting again.
  @near 128

  @default_timeout_ms 5_000

  # What a stretch has instead, and 4 ms more for each KB of it. Real files take 5 % of that at most,
  # in any of the catalog's grammars. But a few words that make no sense in one can keep its parser
  # at them for a minute, and the colours of all the file wait for the stretch that was edited.
  @stretch_timeout_ms 1_000

  # How often one is read as it is before it is left alone. The first time may have been the machine
  # that stood still meanwhile: one short of memory, or a virtual one whose host slept.
  @tries 2

  @enforce_keys [:language, :text, :parts, :tree, :injections]
  defstruct [:language, :text, :parts, :tree, :injections, inner: [], known: []]

  @typedoc """
  `parts` are the bytes of `text` read as `language`, all of them but in a stretch with holes.
  `inner` is what is known of the languages inside, in order: where each stretch lies, and its
  syntax, or `nil` if it couldn't be read (no grammar, say). One that took too long has what it
  was read as under `slow`, and how often, so that it isn't tried again and again as it is. Over the
  bytes `known`, that is all there are.
  """
  @type t :: %__MODULE__{
          language: String.t(),
          text: binary(),
          parts: [Ranges.range()],
          tree: TreeSitterWasm.tree(),
          injections: TreeSitterWasm.query() | nil,
          inner: [region()],
          known: [Ranges.range()]
        }

  @type region :: %{
          required(:from) => non_neg_integer(),
          required(:to) => non_neg_integer(),
          required(:syntax) => t() | nil,
          optional(:slow) => {String.t(), [Ranges.range()], 1..2}
        }

  @doc """
  Read `text` as `language`, with the languages inside it over the bytes `ranges`.

  Options:

    * `:after` — the syntax of an earlier version of the text: only what changed since is read.
    * `:timeout_ms` — the limit for the text (#{@default_timeout_ms}), from when it has its grammar's
      parser, which reads one at a time. A stretch inside has no more than that, and no more than
      #{@stretch_timeout_ms} and 4 for each KB of it.
    * `:wait_ms` — how long to wait for the parsers of the languages inside, all together
      (`:infinity`). The text waits for its own however long that is.
    * `:inside_ms` — how long the languages inside have, all together (`:infinity`).
    * `:compile` — whether to compile a grammar that one of them needs, which takes 100 ms or
      more (`true`).

  A stretch that isn't read for one of the last three is left unread, for a later `fill/3`. One
  that can't be read is given up: its text keeps the colours of the language around it. If it took
  too long, the next read or fill tries it once more. After that it is left until its text is
  another, or a read has no `:after`.

  Errors are `Geex.Highlight.overlay/3`'s, for the text's own language.
  """
  @spec read(String.t(), String.t(), [Ranges.range()], keyword()) ::
          {:ok, t()} | {:error, term()}
  def read(text, language, ranges, opts \\ []) when is_binary(text) and is_binary(language) do
    before = Keyword.get(opts, :after)
    own = opts |> Keyword.take([:timeout_ms]) |> context()

    with {:ok, syntax} <- parse(text, all(text), language, before, own),
         do: {:ok, inside(syntax, ranges, before, context(opts))}
  end

  @doc """
  `syntax` with the languages inside it read over the bytes `ranges` too. Options as `read/4`'s,
  which has `:after` besides.
  """
  @spec fill(t(), [Ranges.range()], keyword()) :: t()
  def fill(%__MODULE__{} = syntax, ranges, opts \\ []),
    do: inside(syntax, ranges, syntax, context(opts))

  @doc """
  `syntax` with only what it knows of the languages inside over the bytes `ranges`. The rest is
  forgotten, to be read again when it is asked for: a file scrolled through would keep all of it.
  """
  @spec only(t(), [Ranges.range()]) :: t()
  def only(%__MODULE__{} = syntax, ranges) do
    inner =
      for %{from: from, to: to, syntax: inner} = region <- syntax.inner,
          Ranges.over?(ranges, {from, to}),
          do: %{region | syntax: inner && only(inner, Ranges.move(ranges, -from))}

    %{syntax | inner: inner, known: Ranges.cut(syntax.known, ranges)}
  end

  @doc "Whether the languages inside are known all over the bytes `ranges`: none was left unread."
  @spec filled?(t(), [Ranges.range()]) :: boolean()
  def filled?(%__MODULE__{injections: nil}, _ranges), do: true

  def filled?(%__MODULE__{} = syntax, ranges) do
    ranges = Ranges.cut(ranges, all(syntax.text))

    Ranges.within?(ranges, syntax.known) and
      Enum.all?(syntax.inner, fn
        %{syntax: %__MODULE__{injections: query} = inner, from: from, to: to} when query != nil ->
          not Ranges.over?(ranges, {from, to}) or filled?(inner, Ranges.move(ranges, -from))

        _ ->
          true
      end)
  end

  @doc "Whether the text has a syntax error in it, or what is known of the languages inside has."
  @spec error?(t()) :: boolean()
  def error?(%__MODULE__{tree: tree, inner: inner}) do
    TreeSitterWasm.error?(tree) or
      Enum.any?(inner, fn %{syntax: syntax} -> syntax != nil and error?(syntax) end)
  end

  @doc """
  What is over the bytes `ranges` (in order, none overlapping). There can be spans among it that
  lie beside them.

  `{:error, :timeout}` past `timeout_ms`, since a text nested thousands deep can take seconds, or
  `{:error, :system_limit}` when the system has no thread for it.
  """
  @spec window(t(), [Ranges.range()], non_neg_integer()) ::
          {:ok, Layers.found()} | {:error, term()}
  def window(%__MODULE__{} = syntax, ranges, timeout_ms \\ @default_timeout_ms),
    do: look(syntax, ranges, deadline(timeout_ms))

  @doc "What is over the whole text, the languages inside read all over it first."
  @spec whole(t(), non_neg_integer()) :: {:ok, Layers.found()} | {:error, term()}
  def whole(%__MODULE__{text: text} = syntax, timeout_ms \\ @default_timeout_ms),
    do: syntax |> fill(all(text), timeout_ms: timeout_ms) |> window(all(text), timeout_ms)

  ## Reading

  # How long a text has, until when to wait for a parser, when all has to be done, whether to
  # compile a grammar, and how many languages deeper to read.
  defp context(opts) do
    %{
      timeout: Keyword.get(opts, :timeout_ms, @default_timeout_ms),
      turn: deadline(Keyword.get(opts, :wait_ms, :infinity)),
      until: deadline(Keyword.get(opts, :inside_ms, :infinity)),
      compile: Keyword.get(opts, :compile, true),
      deeper: @deepest
    }
  end

  defp read(parts), do: Enum.sum_by(parts, fn {from, to} -> to - from end)

  @doc false
  # For tests: the bytes read above which a text has no locals.
  def locals_max, do: @locals_max

  # A number is less than an atom.
  defp time(context), do: min(context.timeout, left(context.until))

  defp parse(text, parts, language, before, context) do
    with {:ok, %{grammar: grammar, injections: query}} <-
           Grammars.handle(language, compile: context.compile),
         {:ok, tree} <-
           TreeSitterWasm.parse(grammar, text,
             after: if(before != nil and language not in @afresh, do: before.tree),
             # Every byte is what the parser reads with no ranges given.
             ranges: if(parts != all(text), do: parts),
             locals: read(parts) <= @locals_max,
             timeout_ms: time(context),
             wait_ms: min(left(context.turn), left(context.until))
           ) do
      {:ok,
       %__MODULE__{
         language: language,
         text: text,
         parts: parts,
         tree: tree,
         injections: if(context.deeper > 0, do: query)
       }}
    else
      # The engine's own message, tagged.
      {:error, message} when is_binary(message) -> {:error, {:engine, message}}
      {:error, reason} -> {:error, reason}
    end
  end

  # `syntax` with the languages inside read over `ranges`, with what is the same in `before` (the
  # syntax of an earlier version of the text, or `syntax` itself) kept from there.
  defp inside(%__MODULE__{injections: nil} = syntax, _ranges, _before, _context), do: syntax

  defp inside(%__MODULE__{} = syntax, ranges, before, context) do
    ranges = Ranges.cut(ranges, all(syntax.text))

    if filled?(syntax, ranges), do: syntax, else: inject(syntax, ranges, before, context)
  end

  defp inject(syntax, ranges, before, context) do
    case TreeSitterWasm.matches(syntax.tree, syntax.injections, ranges, time(context)) do
      {:ok, matches} ->
        kept = kept(before)

        {read, unread} =
          matches
          |> Injections.regions(syntax.text, syntax.parts)
          |> Enum.map(&region(&1, syntax.text, ranges, kept, context))
          |> Enum.split_with(&(&1 != :unread))

        places = MapSet.new(read, & &1.from)
        others = Enum.reject(syntax.inner, &(&1.from in places))

        %{
          syntax
          | inner: Enum.sort_by(read ++ others, & &1.from),
            known: if(unread == [], do: known(syntax, ranges), else: syntax.known)
        }

      {:error, _reason} when context.until != :infinity ->
        syntax

      {:error, _reason} ->
        %{syntax | known: known(syntax, ranges)}
    end
  end

  defp known(syntax, ranges), do: Ranges.join(ranges ++ syntax.known)

  defp region(
         %{from: from, to: to, language: language, parts: parts},
         text,
         ranges,
         kept,
         context
       ) do
    text = binary_part(text, from, to - from)
    read_as = {language, parts, text}
    same = kept.same[read_as]
    before = same || kept.at[{language, from}]
    tries = Map.get(kept.slow, read_as, 0)
    context = %{context | deeper: context.deeper - 1}

    read =
      cond do
        same -> {:ok, cut_from(same, text)}
        tries == @tries -> {:error, :slow}
        true -> parse(text, parts, language, before, own(context, text, before))
      end

    case read do
      {:ok, syntax} ->
        %{from: from, to: to, syntax: inside(syntax, Ranges.move(ranges, -from), before, context)}

      {:error, reason} when reason in [:not_compiled, :busy] ->
        :unread

      {:error, :timeout} when context.until != :infinity ->
        :unread

      {:error, reason} when reason in [:timeout, :slow] ->
        %{from: from, to: to, syntax: nil, slow: {language, parts, min(tries + 1, @tries)}}

      {:error, _reason} ->
        %{from: from, to: to, syntax: nil}
    end
  end

  # What the stretch `text` has for itself. One that was edited has its colours until this is done:
  # left unread they would go, and come back with the next fill. So it waits longer for its turn.
  defp own(context, text, before) do
    limit = @stretch_timeout_ms + 4 * div(byte_size(text), 1024)
    turn = if before, do: deadline(context.timeout), else: context.turn
    %{context | timeout: min(context.timeout, limit), turn: turn}
  end

  # The languages inside an earlier version: by what they read, to find one that is unchanged
  # wherever it went, and by where they were, to find one that was edited. And how often one took
  # too long.
  defp kept(nil), do: %{same: %{}, at: %{}, slow: %{}}

  defp kept(%__MODULE__{inner: inner, text: text}) do
    read = for %{syntax: %__MODULE__{} = syntax, from: from} <- inner, do: {from, syntax}

    %{
      same: Map.new(read, fn {_, s} -> {{s.language, s.parts, s.text}, s} end),
      at: Map.new(read, fn {from, s} -> {{s.language, from}, s} end),
      slow:
        for(
          %{slow: {language, parts, tries}, from: from, to: to} <- inner,
          into: %{},
          do: {{language, parts, binary_part(text, from, to - from)}, tries}
        )
    }
  end

  # `syntax`, its texts cut from `text`, the newer one it is also in: cut from the older they
  # would keep all of that in memory.
  defp cut_from(syntax, text) do
    inner =
      for %{from: from, to: to, syntax: inner} = region <- syntax.inner,
          do: %{region | syntax: inner && cut_from(inner, binary_part(text, from, to - from))}

    %{syntax | text: text, inner: inner}
  end

  ## Looking

  defp look(syntax, ranges, until) do
    asked = syntax |> asked(ranges) |> Ranges.cut(all(syntax.text)) |> Ranges.join(@near)

    with {:ok, spans} <- TreeSitterWasm.spans(syntax.tree, asked, left(until)),
         {:ok, inner} <- look_inside(syntax.inner, ranges, until) do
      marked = TypeScript.capture()
      marks = for {from, to, ^marked} <- spans, do: {from, to}

      # A capture named with a `_` first is a query's own, for its predicates (`@_name`), and no
      # colour: tree-sitter's convention, which geex's TypeScript workarounds use.
      {:ok,
       %{
         spans:
           for(
             {from, to, capture} <- spans,
             capture != marked,
             not String.starts_with?(capture, "_"),
             do: %Span{start_byte: from, end_byte: to, capture: capture}
           ),
         ranges: Ranges.merge(marks, syntax.text) ++ Enum.flat_map(inner, & &1.ranges),
         inner: Enum.flat_map(inner, & &1.inner)
       }}
    end
  end

  # What is found in each stretch over `ranges`, at its place in the text around it.
  defp look_inside(inner, ranges, until) do
    inner
    |> Enum.filter(fn %{from: from, to: to, syntax: syntax} ->
      syntax != nil and Ranges.over?(ranges, {from, to})
    end)
    |> Enum.reduce_while({:ok, []}, fn %{from: from, syntax: syntax}, {:ok, done} ->
      case look(syntax, Ranges.move(ranges, -from), until) do
        {:ok, found} -> {:cont, {:ok, [placed(found, syntax, from) | done]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, done} -> {:ok, Enum.reverse(done)}
      error -> error
    end
  end

  defp placed(found, syntax, from) do
    own = %{over: Injections.over?(syntax.language), parts: syntax.parts, spans: found.spans}

    %{
      ranges: found.ranges |> Ranges.cut(syntax.parts) |> Ranges.move(from),
      inner:
        for layer <- [own | found.inner] do
          spans =
            for span <- layer.spans,
                do: %{
                  span
                  | start_byte: span.start_byte + from,
                    end_byte: span.end_byte + from
                }

          %{layer | parts: Ranges.move(layer.parts, from), spans: spans}
        end
    }
  end

  # Two background ranges are one when only blanks lie between (`Ranges.merge/2`), so bytes among
  # blanks are asked about with what is on both sides of those.
  defp asked(%__MODULE__{language: language, text: text}, ranges) do
    if TypeScript.query(language),
      do: for({from, to} <- ranges, do: {back(text, from) - 1, on(text, to) + 1}),
      else: ranges
  end

  defp back(text, at) when at > 0 and at <= byte_size(text),
    do: if(:binary.at(text, at - 1) in [?\s, ?\t], do: back(text, at - 1), else: at)

  defp back(_text, at), do: at

  defp on(text, at) when at >= 0 and at < byte_size(text),
    do: if(:binary.at(text, at) in [?\s, ?\t], do: on(text, at + 1), else: at)

  defp on(_text, at), do: at

  defp all(text), do: [{0, byte_size(text)}]

  defp deadline(:infinity), do: :infinity
  defp deadline(timeout_ms), do: System.monotonic_time(:millisecond) + timeout_ms

  defp left(:infinity), do: :infinity
  defp left(until), do: max(until - System.monotonic_time(:millisecond), 0)
end
