defmodule Geex.ThemeTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Geex.{Ansi, Color, Highlight, Theme}
  alias Geex.Highlight.Span

  defp theme, do: Geex.Fixtures.birds()

  doctest Geex.Color
  doctest Geex.Theme
  doctest Geex.Theme.Terminal

  # ADR-0040 §1: the built-in theme that is the terminal's own colours.
  describe "Geex.Theme.Terminal" do
    test "styles every capture the reference theme does, in default or the 16 ANSI colours" do
      {:ok, json} = File.read(Geex.Fixtures.birds_path())
      captures = Map.keys(JSON.decode!(json)["syntax"])
      t = Theme.Terminal.theme(nil)

      for capture <- captures do
        assert %Theme.Style{fg: fg} = Theme.style_for(t, capture), capture
        assert fg == :default or match?({:ansi, n} when n in 0..15, fg), capture
      end
    end

    test "draws in SGR 30-37/90-97 and the terminal's default, never truecolor" do
      t = Theme.Terminal.theme(nil)
      assert Ansi.sgr(Theme.style_for(t, "keyword")) == "\e[35m"
      assert Ansi.sgr(Theme.style_for(t, "comment")) == "\e[2;3m"
      assert Ansi.sgr(Theme.style_for(t, "variable")) == ""
    end

    test "light or dark from the background, and the tint follows" do
      assert Theme.Terminal.theme({:rgb, 250, 250, 245}).appearance == :light
      assert Theme.Terminal.theme({:rgb, 30, 30, 46}).appearance == :dark
      pal = Theme.Terminal.theme({:rgb, 30, 30, 46}).palette
      # A search's other matches are half as far from it as the selection.
      assert {pal.selection, pal.search} == {{:rgb, 80, 80, 92}, {:rgb, 55, 55, 69}}
    end

    test "the tree and a picked row are shaded from the terminal's background, once it is known" do
      shades = fn bg ->
        pal = Theme.Terminal.theme(bg).palette
        {pal.panel, if(pal.picked == pal.active_line_bg, do: :line, else: pal.picked)}
      end

      assert shades.(nil) == {:default, :line}
      assert shades.({:rgb, 30, 30, 46}) == {{:rgb, 24, 24, 37}, :line}
      # A page, and Windows Terminal's near black, where nothing darker shows: lighter.
      assert shades.({:rgb, 255, 255, 255}) == {{:rgb, 242, 242, 242}, {:rgb, 206, 206, 206}}
      assert shades.({:rgb, 12, 12, 12}) == {{:rgb, 24, 24, 24}, {:rgb, 59, 59, 59}}
      # A deep blue isn't near black.
      assert {{:rgb, 0, 0, 34}, _} = shades.({:rgb, 0, 0, 43})
    end

    test "the TypeScript background: the blue mixed into the terminal's, none without it" do
      assert Theme.Terminal.theme(nil).palette.typescript == nil

      assert Theme.Terminal.theme({:rgb, 0x37, 0x27, 0x25}).palette.typescript ==
               {:rgb, 0x36, 0x36, 0x42}

      assert Theme.Terminal.theme({:rgb, 255, 255, 255}).palette.typescript ==
               Theme.typescript_bg({:rgb, 255, 255, 255})
    end

    test "changed and new files are in the terminal's yellow and green" do
      for bg <- [nil, {:rgb, 30, 30, 46}, {:rgb, 250, 250, 245}] do
        pal = Theme.Terminal.theme(bg).palette
        assert {pal.changed, pal.new} == {{:ansi, 3}, {:ansi, 2}}
      end
    end

    test "the accent: bright cyan, the terminal's light blue; blue on a light background" do
      assert Theme.Terminal.theme(nil).palette.accent == {:ansi, 14}
      assert Theme.Terminal.theme({:rgb, 30, 30, 46}).palette.accent == {:ansi, 14}
      assert Theme.Terminal.theme({:rgb, 250, 250, 245}).palette.accent == {:ansi, 4}
    end

    test "names/0 starts with the built-in one" do
      assert ["terminal" | installed] = Theme.names()
      assert "birds-of-paradise" in installed
    end
  end

  describe "Geex.Color" do
    test "parses #RRGGBB to truecolor rgb" do
      assert Color.from_hex("#EF5D32") == {:rgb, 239, 93, 50}
      assert Color.from_hex("#6C99BB") == {:rgb, 108, 153, 187}
    end

    test "flattens #RRGGBBAA against the background (no terminal alpha)" do
      bg = {:rgb, 55, 39, 37}
      assert Color.from_hex("#00000000", bg) == bg, "alpha 0 -> background"
      assert Color.from_hex("#000000FF", bg) == {:rgb, 0, 0, 0}, "alpha 255 -> foreground"
    end

    property "a mix is between its two colours, and is each of them at its end" do
      check all({one, other} <- {colour(), colour()}, percent <- integer(0..100)) do
        assert {Color.mix(one, other, 0), Color.mix(one, other, 100)} == {one, other}
        {:rgb, r, g, b} = Color.mix(one, other, percent)
        {{:rgb, r1, g1, b1}, {:rgb, r2, g2, b2}} = {one, other}

        for {from, mixed, to} <- [{r1, r, r2}, {g1, g, g2}, {b1, b, b2}],
            do: assert(mixed in min(from, to)..max(from, to))
      end
    end
  end

  # ADR-0023's 2026-12-13 amendment: what a theme that names neither gets, with light text on a dark
  # page or dark text on a light one. (Between two strong colours as bright as each other, purple and
  # green say, a mix changes the hue and not how bright it is.)
  property "a picked row can be told from the files and the panel, and the panel from the files" do
    check all(
            {dark, light} <- {colour(0..80), colour(170..255)},
            appearance <- member_of([:dark, :light]),
            {page, text} = if(appearance == :dark, do: {dark, light}, else: {light, dark}),
            line <- colour(0..255)
          ) do
      panel = Theme.panel_bg(page, appearance)
      assert panel != page
      picked = Theme.picked_bg(page, panel, line, text)
      for on <- [page, panel], do: assert(Color.contrast(picked, on) > 1.05)
    end
  end

  defp colour(channel \\ 0..255),
    do:
      map({integer(channel), integer(channel), integer(channel)}, fn {r, g, b} ->
        {:rgb, r, g, b}
      end)

  describe "Theme.style_for/2 (longest-prefix)" do
    test "exact capture hit" do
      assert %{fg: {:rgb, 239, 93, 50}} = Theme.style_for(theme(), "keyword")
      assert %{fg: {:rgb, 190, 115, 253}} = Theme.style_for(theme(), "string.escape")
    end

    test "carries font attrs from the Zed port" do
      assert Theme.style_for(theme(), "string").attrs == [:italic]
      assert Theme.style_for(theme(), "title").attrs == [:bold]
    end

    test "unstyled specific capture falls back to its prefix" do
      # constant.builtin -> constant; comment.unused -> comment (italic)
      assert Theme.style_for(theme(), "constant.builtin") == Theme.style_for(theme(), "constant")
      assert Theme.style_for(theme(), "comment.unused").attrs == [:italic]
      assert Theme.style_for(theme(), "comment.doc.__attribute__").fg == {:rgb, 107, 78, 50}
    end

    test "Markdown's markup is styled by a theme that has Zed's names for it, and by its own" do
      fg = fn theme, name -> with %{fg: fg} <- Theme.style_for(theme, name), do: fg end
      birds = theme()
      assert fg.(birds, "text.title") == {:rgb, 0xEF, 0xAC, 0x32}
      assert Theme.style_for(birds, "text.strong") == Theme.style_for(birds, "emphasis.strong")
      assert Theme.style_for(birds, "text.emphasis") == Theme.style_for(birds, "emphasis")
      assert fg.(birds, "text.uri") == nil

      own = put_in(birds.styles["text.title"], %Theme.Style{fg: {:rgb, 1, 2, 3}})
      assert fg.(own, "text.title") == {:rgb, 1, 2, 3}

      # A theme with neither: a plainer name for all of it still counts.
      plain = %{birds | styles: %{"text" => %Theme.Style{fg: {:rgb, 4, 5, 6}}}}
      assert fg.(plain, "text.title") == {:rgb, 4, 5, 6}

      # The built-in theme draws each apart from plain text.
      for name <- ~w(text.title text.emphasis text.strong text.literal text.uri text.reference) do
        assert Theme.style_for(Theme.default(), name) not in [nil, %Theme.Style{}], name
      end
    end

    # Ruby's regexes took `string.special`'s colour, a symbol's, in every theme; and Birds of
    # Paradise, styled by Zed's names only, drew an escape in no colour and `self` as a variable.
    test "a regex, an escape and `self` take the colours a theme has for them under Zed's names" do
      fg = fn theme, name -> with %{fg: fg} <- Theme.style_for(theme, name), do: fg end
      birds = theme()
      assert fg.(birds, "string.special.regex") == {:rgb, 0x88, 0x56, 0xD2}
      assert fg.(birds, "string.special.regex") == fg.(birds, "string.regex")
      assert fg.(birds, "escape") == {:rgb, 0xBE, 0x73, 0xFD}
      assert fg.(birds, "variable.builtin") == {:rgb, 0xC6, 0x99, 0xBB}

      # A theme that styles the grammar's name keeps its own colour for it.
      own =
        for {name, rgb} <- [{"escape", {:rgb, 1, 2, 3}}, {"variable.builtin", {:rgb, 4, 5, 6}}],
            reduce: birds do
          t -> put_in(t.styles[name], %Theme.Style{fg: rgb})
        end

      assert fg.(own, "escape") == {:rgb, 1, 2, 3}
      assert fg.(own, "variable.builtin") == {:rgb, 4, 5, 6}

      # A theme with neither name: the plainer names still count.
      plain = %{birds | styles: Map.take(birds.styles, ~w(string variable))}
      assert fg.(plain, "string.special.regex") == fg.(birds, "string")
      assert fg.(plain, "variable.builtin") == fg.(birds, "variable")

      # One that names `string.special` but neither of Zed's names: a regex is still a special string,
      # and an escape has no colour of its own, so it takes what it is in (a string's, a regex's).
      special = %{birds | styles: Map.take(birds.styles, ~w(string string.special variable))}
      assert fg.(special, "string.special.regex") == fg.(birds, "string.special")
      assert Theme.style_for(special, "escape") == nil

      # The built-in theme too.
      for name <- ~w(string.special.regex escape variable.builtin) do
        assert Theme.style_for(Theme.default(), name) not in [nil, %Theme.Style{}], name
      end
    end

    test "nil when neither the capture nor any prefix is styled" do
      assert Theme.style_for(theme(), "totally.unknown.capture") == nil
    end
  end

  describe "Ansi.sgr/1" do
    test "truecolor fg + italic" do
      assert Ansi.sgr(%Theme.Style{fg: {:rgb, 217, 215, 98}, attrs: [:italic]}) ==
               "\e[3;38;2;217;215;98m"
    end

    test "a style that paints nothing is empty" do
      assert Ansi.sgr(%Theme.Style{}) == ""
    end
  end

  describe "Ansi.highlight/3 — render stage" do
    test "narrower (more specific) span wins its bytes — escape inside a string" do
      text = "abcde"

      spans = [
        %Span{start_byte: 0, end_byte: 5, capture: "string"},
        %Span{start_byte: 2, end_byte: 4, capture: "string.escape"}
      ]

      out = Ansi.highlight(theme(), text, spans)
      # "ab" string-yellow-italic, "cd" escape-purple, "e" string again
      assert out =~ "\e[3;38;2;217;215;98mab"
      assert out =~ "\e[38;2;190;115;253mcd"
    end

    test "equal-width overlap: the more specific capture wins" do
      spans = [
        %Span{start_byte: 0, end_byte: 3, capture: "string"},
        %Span{start_byte: 0, end_byte: 3, capture: "string.special"}
      ]

      out = Ansi.highlight(theme(), "abc", spans)
      # string.special (#6C99BB italic), not string (#D9D762)
      assert out =~ "\e[3;38;2;108;153;187mabc"
      refute out =~ "217;215;98"
    end

    test "unstyled bytes keep the default (no escape emitted around them)" do
      assert Ansi.highlight(theme(), "  ", []) == "  "
    end

    test "end-to-end: real elixir highlighting renders truecolor" do
      {:ok, highlighted} = Highlight.overlay("def f, do: :ok\n", "elixir")
      out = Ansi.highlight(theme(), "def f, do: :ok\n", highlighted)
      # `def` is a keyword (#EF5D32)
      assert out =~ "38;2;239;93;50"
      # and the bytes survive round-trip (strip SGR -> original text)
      assert strip_ansi(out) == "def f, do: :ok\n"
    end
  end

  defp strip_ansi(s), do: String.replace(s, ~r/\e\[[0-9;]*m/, "")
end
