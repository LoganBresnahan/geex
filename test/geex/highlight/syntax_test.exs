defmodule Geex.Highlight.SyntaxTest do
  # A text kept read, the languages inside it too (ADR-0059). The law: what any bytes are asked to
  # be is what the whole text says of them, whatever was read of it and in what order. What an
  # edit makes it read again is counted by the parser's own work (`TreeSitterWasm.work/1`), never
  # timed. Some tests forget a compiled grammar, so not async.
  use ExUnit.Case, async: false
  use ExUnitProperties

  alias Geex.{BusyParser, Cost, Gen}
  alias Geex.Highlight.{Grammars, Optimistic, Ranges, Syntax}

  defp everything(text), do: [{0, byte_size(text)}]

  defp read(text, language, ranges, opts \\ []) do
    {:ok, syntax} = Syntax.read(text, language, ranges, opts)
    syntax
  end

  defp read_all(text, language, opts \\ []), do: read(text, language, everything(text), opts)

  # What `found` says of `ranges` alone: the answer can hold what lies beside them.
  defp over(found, ranges) do
    overlay = Optimistic.new() |> Optimistic.started(0) |> Optimistic.landed(0, nil)
    shown = Optimistic.show(overlay, found, ranges)
    %{shown | ranges: Ranges.cut(shown.ranges, ranges) |> Enum.sort()}
  end

  # The languages inside, as `{language, text}` for each, outer before inner, the text being the
  # parts that are its own.
  defp inside(%{inner: inner}) do
    Enum.flat_map(inner, fn
      %{syntax: nil} -> [:unread]
      %{syntax: syntax} -> [{syntax.language, own(syntax)} | inside(syntax)]
    end)
  end

  defp own(%{text: text, parts: parts}),
    do: Enum.map_join(parts, fn {from, to} -> slice(text, from, to) end)

  defp slice(text, from, to), do: binary_part(text, from, to - from)

  describe "the languages inside" do
    test "a Markdown file's markup, code, HTML and front matter, without a quote's own marks" do
      text = """
      ---
      a: 1
      ---

      # A *title*

      > two
      > lines
      >
      > ```elixir
      > def f, do: 1
      >
      > # c
      > ```

      - ```json
        [1]
        ```

      | a | `b` |
      |---|---|

      <p>
      x
      </p>
      """

      assert inside(read_all(text, "markdown")) == [
               # YAML, which no test grammar reads.
               :unread,
               {"markdown_inline", "A *title*"},
               {"markdown_inline", "two\nlines"},
               {"elixir", "def f, do: 1\n\n# c\n"},
               {"json", "[1]\n"},
               {"markdown_inline", "a "},
               {"markdown_inline", "`b` "},
               {"html", "<p>\nx\n</p>\n"}
             ]

      # The marks aren't left out of the colours only: JSON would have no place for them.
      refute Syntax.error?(read_all("> ```json\n> [1,\n> 2]\n> ```\n", "markdown"))
    end

    test "HEEx in Elixir in Markdown, and Elixir in that" do
      text = ~S'''
      ```ex
      ~H"""
      <p :if={@a}>{@b}</p>
      """
      ~s(<p>)
      ```
      '''

      assert [
               {"elixir", "~H" <> _},
               {"heex", "\n<p :if={@a}>{@b}</p>\n"},
               {"elixir", "@a"},
               {"elixir", "@b"}
             ] = inside(read_all(text, "markdown"))
    end

    # What a byte looks like is up to the innermost of the languages that have it, and Markdown's
    # markup adds to the heading it is in (`Geex.Highlight.Layers`).
    test "come after the one around them, code in the place of its colours, markup over them" do
      text = ~s|# a *b*\n\n```ex\n~H"<p>{@c}</p>"\n```\n|
      {:ok, %{inner: inner}} = text |> read_all("markdown") |> Syntax.whole()

      assert for(%{over: over, parts: [{from, to}]} <- inner, do: {over, slice(text, from, to)}) ==
               [
                 {true, "a *b*"},
                 {false, ~s|~H"<p>{@c}</p>"\n|},
                 {false, "<p>{@c}</p>"},
                 {false, "@c"}
               ]
    end

    test "a script and a style in HTML" do
      # Neither has a test grammar, so they aren't read, but where they are is known.
      text = "<script>let a</script>\n<style>p {}</style>\n"
      syntax = read_all(text, "html")
      assert [%{from: 8, to: 13, syntax: nil}, %{from: 30, to: 34, syntax: nil}] = syntax.inner
      assert Syntax.filled?(syntax, everything(text))
    end

    test "a language nobody has a grammar for keeps the colours around it" do
      text = "```nosuch\na\n```\n"
      {:ok, found} = text |> read_all("markdown") |> Syntax.whole()
      assert found.inner == []
      assert Enum.any?(found.spans, &(&1.capture == "text.literal" and &1.end_byte > 11))
    end

    test "languages in languages stop being read some way down" do
      nested =
        Enum.reduce(1..9, "*a*\n", fn i, text ->
          fence = String.duplicate("`", 12 - i)
          "#{fence}markdown\n#{text}#{fence}\n"
        end)

      depth = fn depth, %{inner: inner} ->
        1 + Enum.max([0 | for(%{syntax: %{} = s} <- inner, do: depth.(depth, s))])
      end

      nested = read_all(nested |> String.replace("", ""), "markdown")
      assert depth.(depth, nested) == 5
      assert Syntax.filled?(nested, everything(nested.text))
    end

    test "the TypeScript background is drawn under code in Markdown too" do
      text = "> ```ts\n> let a: number;\n> let b: {\n>   c: string };\n> a as const;\n> ```\n"
      {:ok, %{ranges: ranges}} = text |> read_all("markdown") |> Syntax.whole()

      # A type over two lines isn't drawn under the quote's own mark between them.
      assert for({from, to} <- ranges, do: slice(text, from, to)) ==
               [": number", ": {\n", "  c: string }", "as const"]
    end

    test "bytes that aren't UTF-8 are read past" do
      text = <<"def f, do: :a # ", 0xFF, 0xC0, "\ndef g, do: :b\n">>
      {:ok, %{spans: spans}} = text |> read_all("elixir") |> Syntax.whole()
      keywords = for %{capture: "keyword", start_byte: at} <- spans, uniq: true, do: at
      assert keywords == [0, 19]
      assert Enum.any?(spans, &(&1.capture == "comment" and &1.end_byte == 18))
    end
  end

  describe "a window" do
    property "says of its bytes what the whole text does, whatever of it was read, and when" do
      check all(
              text <- Gen.markdown(),
              older <- one_of([constant(nil), Gen.markdown()]),
              shown <- list_of(tuple({integer(0..400), integer(1..80)}), max_length: 3)
            ) do
        # Read in pieces, after some other text, the trees can differ from a fresh read's: not
        # from each other's.
        opts = if older, do: [after: read_all(older, "markdown")], else: []
        ranges = Ranges.join(for {from, len} <- shown, do: {from, from + len})

        all = read_all(text, "markdown", opts)
        {:ok, whole} = Syntax.window(all, everything(text))

        for syntax <- [
              all,
              read(text, "markdown", ranges, opts),
              Enum.reduce(ranges, read(text, "markdown", [], opts), &Syntax.fill(&2, [&1], opts)),
              Syntax.only(all, ranges),
              all |> Syntax.only([]) |> Syntax.fill(ranges, opts)
            ] do
          assert Syntax.filled?(syntax, ranges)
          {:ok, found} = Syntax.window(syntax, ranges)
          assert over(found, ranges) == over(whole, ranges)
        end
      end
    end

    # Two captures with blanks between are one range (`Ranges.merge/2`), so what is in the blanks
    # is only known from what is on both sides of them: a frame scrolled sideways starts anywhere.
    test "says of the blanks in a TypeScript background what the whole text does" do
      text = "let a = b as  \t  const;\n"
      syntax = read_all(text, "typescript")
      {:ok, whole} = Syntax.window(syntax, everything(text))
      assert for({from, to} <- whole.ranges, do: slice(text, from, to)) == ["as  \t  const"]

      for from <- 0..(byte_size(text) - 1), to <- (from + 1)..byte_size(text) do
        {:ok, found} = Syntax.window(syntax, [{from, to}])
        assert over(found, [{from, to}]) == over(whole, [{from, to}])
      end
    end

    test "finds only the languages inside that it shows" do
      syntax = read_all(paragraphs(1..100), "markdown")
      assert {:ok, %{inner: [_]}} = Syntax.window(syntax, [{0, 10}])
      assert {:ok, %{inner: [_, _]}} = Syntax.window(syntax, [{20, 40}])
    end

    test "on the whole text reads the languages inside all over it first" do
      text = paragraphs(1..20)
      assert {:ok, %{inner: inner} = whole} = Syntax.whole(read_all(text, "markdown"))
      assert length(inner) == 20
      assert Syntax.whole(read(text, "markdown", [])) == {:ok, whole}
    end

    test "gives up at its deadline" do
      text = String.duplicate("def f(a), do: a\n", 20_000)
      assert Syntax.window(read_all(text, "elixir"), everything(text), 0) == {:error, :timeout}
    end
  end

  describe "read after an edit" do
    # Each its own text, so each its own tree.
    defp paragraph(i, more \\ ""), do: "Some *text* with `code` #{i}.#{more}\n\n"
    defp paragraphs(range, more \\ ""), do: Enum.map_join(range, &paragraph(&1, more))

    defp trees(%{inner: inner}), do: for(%{syntax: syntax} <- inner, do: syntax.tree)

    test "reads what changed, and keeps the rest of the languages inside" do
      text =
        Enum.map_join(1..40, &(paragraph(&1) <> "```elixir\ndef f#{&1}(a), do: a\n```\n\n"))

      before = read_all(text, "markdown")
      assert length(before.inner) == 80

      # One character typed in the tenth block's code.
      {at, _} = text |> :binary.matches("def") |> Enum.at(9)
      edited = binary_part(text, 0, at) <> "x" <> binary_part(text, at, byte_size(text) - at)
      now = read_all(edited, "markdown", after: before)

      same = Enum.zip_with(trees(before), trees(now), &(&1 == &2))
      assert Enum.find_index(same, &(not &1)) == 19
      assert Enum.count(same, & &1) == 79
      assert inside(now) == inside(read_all(edited, "markdown"))
    end

    # Kept, Markdown's inline grammar finds no emphasis here: the code it began in the first text
    # isn't any in the second, and it doesn't tell the parser that it read on to find out.
    test "finds in a paragraph what reading it from nothing finds" do
      before = read_all(" *`\n", "markdown")
      assert inside(before) == [{"markdown_inline", " *`"}]

      edited = read_all(" *`*\n", "markdown", after: before)
      assert {:ok, %{inner: [%{spans: spans}]}} = Syntax.whole(edited)
      assert "text.emphasis" in Enum.map(spans, & &1.capture)
      assert Syntax.whole(edited) == Syntax.whole(read_all(" *`*\n", "markdown"))
    end

    test "keeps what is the same wherever it went, though the text before it changed" do
      text = paragraphs(1..3)
      before = read_all(text, "markdown")
      now = read_all("# New\n\nMore.\n\n" <> text, "markdown", after: before)
      assert [_, _ | kept] = trees(now)
      assert kept == trees(before)
    end

    test "reads one long stretch of another language as it reads a file: only what changed" do
      code = String.duplicate("def f(a), do: {a, :b}\n", 2_000)
      text = "```elixir\n" <> code <> "```\n"
      before = read_all(text, "markdown")
      half = 10 + div(byte_size(code), 2)

      edited =
        binary_part(text, 0, half) <> "z" <> binary_part(text, half, byte_size(text) - half)

      now = read_all(edited, "markdown", after: before)

      # 161 steps of 1,181.
      [whole, again] = for tree <- trees(before) ++ trees(now), do: TreeSitterWasm.work(tree)
      assert again < whole / 4
    end

    # What is under 65 bytes is copied, whatever it is cut from: these are longer.
    test "lets go of the text before it, however deep" do
      long = String.duplicate(" long", 20)
      code = "~H\"\"\"\n<p>{@a + #{String.duplicate("1 + ", 20)}1}#{long}</p>\n\"\"\"\n"
      text = paragraphs(1..50, long) <> "```ex\n" <> code <> "```\n"
      before = read_all(text, "markdown")
      edited = "x" <> text
      now = read_all(edited, "markdown", after: before)

      # All but the first paragraph is as it was, its text cut from the newer one.
      assert [_ | same] = Enum.zip_with(trees(before), trees(now), &(&1 == &2))
      assert Enum.all?(same)
      texts = texts(now)
      assert length(texts) == 53

      assert Enum.uniq(for text <- texts, do: :binary.referenced_byte_size(text)) ==
               [:binary.referenced_byte_size(edited)]

      refute :binary.referenced_byte_size(edited) == :binary.referenced_byte_size(text)
    end

    defp texts(%{inner: inner}),
      do: Enum.flat_map(inner, fn %{syntax: syntax} -> [syntax.text | texts(syntax)] end)
  end

  describe "what is left unread" do
    setup do
      # Compiled for the test before, perhaps: as a file's first language inside finds it.
      Grammars.forget("json")
      :ok
    end

    @json "a *b*\n\n```json\n[1]\n```\n"

    test "a grammar that isn't compiled, if asked to: a fill then reads it" do
      left = read(@json, "markdown", everything(@json), compile: false)
      refute Syntax.filled?(left, everything(@json))
      refute {"json", "[1]\n"} in inside(left)

      # It isn't compiled by a frame's fill either, which tells what it couldn't read.
      again = Syntax.fill(left, everything(@json), compile: false)
      refute Syntax.filled?(again, everything(@json))
      assert {:error, :not_compiled} = Grammars.handle("json", compile: false)

      now = Syntax.fill(left, everything(@json))
      assert Syntax.filled?(now, everything(@json))
      assert {"json", "[1]\n"} in inside(now)
      assert {:ok, _} = Grammars.handle("json", compile: false)
    end

    test "one whose grammar isn't compiled, two languages down" do
      text = "```ex\n~H\"<p>a</p>\"\n```\n"
      {:ok, _} = Grammars.handle("elixir")
      Grammars.forget("heex")

      left = read(text, "markdown", everything(text), compile: false)
      assert inside(left) == [{"elixir", "~H\"<p>a</p>\"\n"}]
      refute Syntax.filled?(left, everything(text))
      assert Syntax.filled?(left, [{0, 4}])

      now = Syntax.fill(left, everything(text))
      assert Syntax.filled?(now, everything(text))
      assert {"heex", "<p>a</p>"} in inside(now)
    end

    test "but never the text's own language" do
      opts = [compile: false, wait_ms: 0, inside_ms: 0]
      assert {:ok, %{language: "json"}} = Syntax.read("[1]", "json", [], opts)

      # Nor has it to come free by then.
      reading = fn _ -> Task.async(fn -> Syntax.read("[1]", "json", [], opts) end) end
      assert {:ok, %{language: "json"}} = reading |> BusyParser.during() |> Task.await(:infinity)
    end

    test "nothing is read again where all is known" do
      text = paragraphs(1..200)
      unread = read(text, "markdown", [])
      {first, syntax} = Cost.reductions(fn -> Syntax.fill(unread, everything(text)) end)
      {again, same} = Cost.reductions(fn -> Syntax.fill(syntax, everything(text)) end)
      assert same == syntax
      # 670 of 58,000; 41,000 if it looked for what is inside again and found all of it known.
      assert again * 10 < first
    end

    test "one that takes longer than all of them have; by itself too long, it is given up" do
      json = "[" <> String.duplicate("1,\n", 20_000) <> "1]"
      text = "```json\n" <> json <> "\n```\n"
      {:ok, _} = Grammars.handle("json")
      unread = read(text, "markdown", [])

      left = Syntax.fill(unread, everything(text), inside_ms: 0)
      refute Syntax.filled?(left, everything(text))

      given_up = Syntax.fill(unread, everything(text), timeout_ms: 0)
      assert Syntax.filled?(given_up, everything(text))
      refute Enum.any?(inside(given_up), &match?({"json", _}, &1))
    end

    # Where they are is asked of the tree, which can take as long.
    test "nor has the search for them more than that" do
      unread = read(@json, "markdown", [])
      {:ok, _} = Grammars.handle("json")

      limits = fn opts ->
        looks = fn :matches, [_tree, _query, _ranges, ms] -> ms end
        fill = fn -> Syntax.fill(unread, everything(@json), opts) end
        {limits, _filled} = Cost.calls([self()], [{TreeSitterWasm, :matches, 4}], looks, fill)
        limits
      end

      assert [ms] = limits.(inside_ms: 20)
      assert ms <= 20
      assert limits.([]) == [5_000]
      assert limits.(timeout_ms: 10, inside_ms: 60_000) == [10]
    end

    # One word to Markdown, so where the code is takes no time to find, and 250,000 values to
    # JSON, which take 7 times as long to read as there is.
    test "or no time for once it is found" do
      text = "```json\n" <> String.duplicate("true", 250_000) <> "\n```\n"
      {:ok, _} = Grammars.handle("json")
      unread = read(text, "markdown", [])

      left = Syntax.fill(unread, everything(text), inside_ms: 20)
      refute Syntax.filled?(left, everything(text))

      given_up = Syntax.fill(unread, everything(text), timeout_ms: 20)
      assert Syntax.filled?(given_up, everything(text))
      refute Enum.any?(inside(given_up), &match?({"json", _}, &1))
    end

    # What each text was given to be read in, by its size.
    defp limits(work) do
      keep = fn :parse, [_grammar, text, opts] -> {byte_size(text), opts[:timeout_ms]} end
      {limits, result} = Cost.calls([self()], [{TreeSitterWasm, :parse, 3}], keep, work)
      {Map.new(limits), result}
    end

    # A few words that make no sense in a language can keep its parser at them for a minute, and what
    # is typed elsewhere would have its colours only after that, each time.
    test "one that took too long is tried once more, then once it is another text, or from nothing" do
      {:ok, _} = Grammars.handle("json")
      long = String.duplicate("true", 250_000)
      file = fn above, json -> above <> "\n\n```json\n" <> json <> "\n```\n" end
      size = byte_size(long) + 1

      text = file.("one", long)
      fill = &Syntax.fill(%{&1 | known: []}, everything(text), timeout_ms: 20)
      once = fill.(read(text, "markdown", []))
      refute Enum.any?(inside(once), &match?({"json", _}, &1))

      # The machine may have stood still meanwhile: a key typed above it brings it back.
      typed = read_all(file.("one more", long), "markdown", after: once)
      assert {"json", long <> "\n"} in inside(typed)

      # Too long again. Typed above it, twice, and a frame's look: it is there, and nothing reads it.
      now =
        for above <- ["one more", "two"], reduce: fill.(once) do
          before ->
            text = file.(above, long)
            {limits, now} = limits(fn -> read_all(text, "markdown", after: before) end)
            refute Map.has_key?(limits, size)
            assert Syntax.filled?(now, everything(text))
            assert :unread in inside(now)
            now
        end

      text = file.("two", long)
      look = fn -> Syntax.fill(%{now | known: []}, everything(text), inside_ms: 60_000) end
      {limits, looked} = limits(look)
      refute Map.has_key?(limits, size)
      assert Syntax.filled?(looked, everything(text))

      {limits, again} = limits(fn -> read_all(text, "markdown") end)
      assert Map.has_key?(limits, size)
      assert {"json", long <> "\n"} in inside(again)

      text = file.("two", long <> "1")
      assert {"json", long <> "1\n"} in inside(read_all(text, "markdown", after: now))
    end

    test "a stretch has a second, and more the longer it is, where the text has five" do
      {:ok, _} = Grammars.handle("json")
      json = String.duplicate("[1]\n", 2_560)
      text = "```json\n" <> json <> "```\n"
      read = fn opts -> elem(limits(fn -> read_all(text, "markdown", opts) end), 0) end

      assert read.([]) == %{byte_size(text) => 5_000, 10_240 => 1_040}
      assert read.(timeout_ms: 900) == %{byte_size(text) => 900, 10_240 => 900}
      assert read.(timeout_ms: 2_000) == %{byte_size(text) => 2_000, 10_240 => 1_040}
    end

    test "one whose grammar's parser is at another text, past the time there is to wait" do
      {:ok, _} = Grammars.handle("json")
      all = everything(@json)
      unread = read(@json, "markdown", [])

      for {limit, ms} <- [wait_ms: 0, wait_ms: 10, inside_ms: 10] do
        left = BusyParser.during(fn _ -> Syntax.fill(unread, all, [{limit, ms}]) end)
        refute Syntax.filled?(left, all)
        # What comes before it is read all the same.
        if limit == :wait_ms, do: assert(inside(left) == [{"markdown_inline", "a *b*"}])
        assert {"json", "[1]\n"} in inside(Syntax.fill(left, all))
      end

      # With no limit to it, it waits its turn, and its own time begins then.
      fill = fn _ -> Task.async(fn -> Syntax.fill(unread, all, timeout_ms: 5) end) end
      now = fill |> BusyParser.during() |> Task.await(:infinity)
      assert {"json", "[1]\n"} in inside(now)
    end

    # It has its colours until the pass is done, so they would go, and come back with the next fill.
    test "but not one that was edited: it is waited for" do
      before = read_all(@json, "markdown")
      read_after = &read_all(&1, "markdown", after: before, wait_ms: 0)

      edited = String.replace(@json, "[1]", "[12]")
      reading = fn _ -> Task.async(fn -> read_after.(edited) end) end
      now = reading |> BusyParser.during() |> Task.await(:infinity)
      assert {"json", "[12]\n"} in inside(now)

      # But no longer than it has to be read in then.
      read = fn _ -> read_all(edited, "markdown", after: before, wait_ms: 0, timeout_ms: 20) end
      refute Syntax.filled?(BusyParser.during(read), everything(edited))

      more = @json <> "\n```json\n[2]\n```\n"
      now = BusyParser.during(fn _ -> read_after.(more) end)
      assert {"json", "[1]\n"} in inside(now)
      refute {"json", "[2]\n"} in inside(now)
    end

    test "only what is asked about is read" do
      text = paragraphs(1..100)
      syntax = read(text, "markdown", [{0, 60}])
      assert length(syntax.inner) == 3
      assert Syntax.filled?(syntax, [{0, 60}])
      refute Syntax.filled?(syntax, [{0, 200}])

      more = Syntax.fill(syntax, [{1_000, 1_060}])
      assert length(more.inner) in 5..7
      assert Syntax.filled?(more, [{0, 60}, {1_000, 1_060}])
      refute Syntax.filled?(more, [{500, 520}])
    end

    test "what was read is forgotten where it is no longer wanted, however deep" do
      code = Enum.map_join(1..50, "\n", &"~H\"<p>{@a#{&1}}</p>\"")
      text = "a `b`\n\n```elixir\n" <> code <> "\n```\n\nc `d`\n"
      {at, _} = :binary.match(text, "~H\"<p>{@a25}")
      whole = read_all(text, "markdown")
      assert length(inside(whole)) == 103

      near = Syntax.only(whole, [{at, at + 10}])
      assert [{"elixir", _}, {"heex", "<p>{@a25}</p>"}, {"elixir", "@a25"}] = inside(near)
      assert Syntax.filled?(near, [{at, at + 10}])
      refute Syntax.filled?(near, [{at, at + 30}])
      refute Syntax.filled?(near, [{0, 5}])
      assert inside(Syntax.fill(near, everything(text))) == inside(whole)
    end
  end

  test "error?/1 is about the text and what is known of the languages inside" do
    good = "a\n\n```elixir\ndef f, do: 1\n```\n"
    bad = String.replace(good, "do: 1", "do: (")
    refute Syntax.error?(read_all(good, "markdown"))
    assert Syntax.error?(read_all(bad, "markdown"))
    refute Syntax.error?(read(bad, "markdown", [{0, 2}]))
    assert Syntax.error?(read("def f(", "elixir", []))
  end

  test "errors are the text's own language's" do
    assert Syntax.read("a", "cobol", []) == {:error, {:unknown_language, "cobol"}}
    big = "[" <> String.duplicate("0,", 200_000) <> "0]"
    assert Syntax.read(big, "json", [], timeout_ms: 0) == {:error, :timeout}
  end
end
