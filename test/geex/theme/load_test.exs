defmodule Geex.Theme.LoadTest do
  use ExUnit.Case, async: true

  alias Geex.{Color, Theme}

  describe "default, installed" do
    test "default/0 is the built-in terminal theme: geex ships no theme file (ADR-0040)" do
      assert %Theme{name: "terminal", palette: %{bg: :default}} = Theme.default()
    end

    test "named/1 loads an installed theme (data, not code), and errors for one that isn't" do
      {:ok, theme} = Theme.named("birds-of-paradise")
      assert theme.name == "Birds of Paradise"
      assert theme.appearance == :dark
      assert theme.palette.bg == {:rgb, 55, 39, 37}
      assert %{fg: {:rgb, 239, 93, 50}} = Theme.style_for(theme, "keyword")
      assert Theme.style_for(theme, "comment").attrs == [:italic]

      assert Theme.named("does-not-exist") == {:error, {:not_installed, "does-not-exist"}}
    end
  end

  describe "from_json/1 — validating parser" do
    @ok %{
      "name" => "T",
      "appearance" => "light",
      "palette" => %{"bg" => "#000000", "fg" => "#ffffff"},
      "syntax" => %{
        "keyword" => "#ff0000",
        "string" => %{"fg" => "#00ff00", "italic" => true, "bold" => true}
      }
    }

    test "builds a theme; bare hex = fg-only, object adds attrs" do
      assert {:ok, theme} = Theme.from_json(@ok)
      assert theme.appearance == :light
      assert Theme.style_for(theme, "keyword") == %Theme.Style{fg: {:rgb, 255, 0, 0}}
      string = Theme.style_for(theme, "string")
      assert string.fg == {:rgb, 0, 255, 0}
      assert Enum.sort(string.attrs) == [:bold, :italic]
    end

    test "flattens #RRGGBBAA palette colours against the background" do
      data = put_in(@ok, ["palette", "selection"], "#ffffff00")
      assert {:ok, theme} = Theme.from_json(data)
      # alpha 00 over black bg -> the background
      assert theme.palette.selection == {:rgb, 0, 0, 0}
    end

    test "the accent: the theme's, else a blue by its appearance" do
      data = put_in(@ok, ["palette", "accent"], "#86B4BB")
      assert {:ok, %{palette: %{accent: {:rgb, 0x86, 0xB4, 0xBB}}}} = Theme.from_json(data)

      # Unset: bright cyan on a dark theme, blue on a light one (@ok is light).
      assert {:ok, %{palette: %{accent: {:ansi, 4}}}} = Theme.from_json(@ok)
      dark = Map.put(@ok, "appearance", "dark")
      assert {:ok, %{palette: %{accent: {:ansi, 14}}}} = Theme.from_json(dark)

      bad = put_in(@ok, ["palette", "accent"], "blue")
      assert {:error, _} = Theme.from_json(bad)
    end

    test "the tree's background: the theme's, else its own a little darker; a picked row's is told from it" do
      shades = fn appearance, colours ->
        {:ok, %{palette: pal}} =
          Theme.from_json(%{@ok | "appearance" => appearance, "palette" => colours})

        {pal.panel, pal.picked}
      end

      # Nord, One Dark and One Light, as they were released. A picked row is on the current line's shade.
      # But One Dark's is about the files', and in a light theme it is about the panel's.
      nord = %{"bg" => "#2E3440", "fg" => "#D8DEE9", "active_line_bg" => "#3B4252"}
      one_dark = %{"bg" => "#282C34", "fg" => "#ABB2BF", "active_line_bg" => "#2D323C"}
      one_light = %{"bg" => "#FAFAFA", "fg" => "#383A42", "active_line_bg" => "#F0F0F1"}
      assert shades.("dark", nord) == {{:rgb, 0x25, 0x2A, 0x33}, {:rgb, 0x3B, 0x42, 0x52}}
      assert shades.("dark", one_dark) == {{:rgb, 0x20, 0x23, 0x2A}, {:rgb, 0x3C, 0x40, 0x49}}
      assert shades.("light", one_light) == {{:rgb, 0xEE, 0xEE, 0xEE}, {:rgb, 0xD3, 0xD3, 0xD4}}

      # With a panel of its own, a picked row is told from that one.
      darker = Map.put(nord, "panel", "#3B4150")
      assert {{:rgb, 0x3B, 0x41, 0x50}, picked} = shades.("dark", darker)
      assert picked != {:rgb, 0x3B, 0x42, 0x52}

      own =
        put_in(@ok, ["palette", "active_line_bg"], "#101010")
        |> put_in(["palette", "picked"], "#6B4E32")
        |> put_in(["palette", "panel"], "#2D1F1D")

      assert {:ok, %{palette: pal}} = Theme.from_json(own)
      assert {pal.picked, pal.panel} == {{:rgb, 0x6B, 0x4E, 0x32}, {:rgb, 0x2D, 0x1F, 0x1D}}
      assert pal.active_line_bg == {:rgb, 16, 16, 16}

      for slot <- ["picked", "panel"] do
        bad = put_in(@ok, ["palette", slot], "brown")
        assert Theme.from_json(bad) == {:error, {:bad_color, slot, "brown"}}
      end
    end

    test "the names of changed and new files (ADR-0060): the theme's, else a yellow and a green it draws code in" do
      names = fn syntax ->
        data = %{
          @ok
          | "palette" => %{"bg" => "#282828", "fg" => "#EBDBB2"},
            "syntax" => syntax,
            "appearance" => "dark"
        }

        {:ok, %{palette: pal}} = Theme.from_json(data)
        {pal.changed, pal.new}
      end

      # The pair of the next test, for a theme that draws code in no such colour.
      {_, green} = pair = names.(%{})

      # Gruvbox's. Its strings are in a green too, one nearer to yellow.
      gold = {:rgb, 0xFA, 0xBD, 0x2F}
      code = %{"type" => "#FABD2F", "string" => "#B8BB26", "function" => "#8EC07C"}
      assert names.(code) == {gold, {:rgb, 0x8E, 0xC0, 0x7C}}

      # A strong one before a pale one nearer to yellow, and before an orange that is stronger still.
      for other <- ["#E8DAB0", "#FF8000"],
          do: assert(names.(%{"type" => "#FABD2F", "x" => other}) == {gold, green})

      # Not the plain text's, a pale yellow here, nor another hue, nor one too dark to read.
      dark = %{"type" => "#332A00", "string" => "#002200"}

      for none <- [%{"variable" => "#EBDBB2"}, %{"keyword" => "#FB4934"}, dark],
          do: assert(names.(none) == pair)
    end

    test "the names of changed and new files, for a theme with neither: a yellow and a green that read" do
      for {appearance, bg} <- [{"dark", "#372725"}, {"light", "#FFFFFF"}] do
        data = %{@ok | "appearance" => appearance, "syntax" => %{}}
        data = put_in(data, ["palette", "bg"], bg)

        assert {:ok, %{palette: %{changed: {:rgb, r, g, b}, new: new} = pal}} =
                 Theme.from_json(data)

        # Yellow is red and green; the new one is green above all.
        assert r > b and g > b and match?({:rgb, r, g, b} when g > r and g > b, new)
        for colour <- [pal.changed, new], do: assert(Color.contrast(colour, pal.panel) > 4.5)
      end

      own =
        @ok
        |> put_in(["palette", "changed"], "#EFAC32")
        |> put_in(["palette", "new"], "#7DAF9C")

      assert {:ok, %{palette: pal}} = Theme.from_json(own)
      assert {pal.changed, pal.new} == {{:rgb, 0xEF, 0xAC, 0x32}, {:rgb, 0x7D, 0xAF, 0x9C}}

      for slot <- ["changed", "new"] do
        bad = put_in(@ok, ["palette", slot], "yellow")
        assert Theme.from_json(bad) == {:error, {:bad_color, slot, "yellow"}}
      end
    end

    # A theme brought from elsewhere keeps to its own colours.
    test "each of the catalog's themes has both, and draws code in them too; its tree is a little darker" do
      files = Path.wildcard("catalog/themes/*.json")
      assert length(files) == 15

      for file <- files do
        json = file |> File.read!() |> JSON.decode!()
        assert {:ok, theme} = Theme.from_json(json)
        drawn = for {_, style} <- theme.styles, do: style.fg
        assert theme.palette.changed in drawn, file
        assert theme.palette.new in drawn, file
        assert theme.palette.changed != theme.palette.new, file

        # Darker than the files, and a picked row can be told from both.
        %{bg: bg, panel: panel, picked: picked, fg: fg} = theme.palette
        assert Color.contrast(panel, {:rgb, 0, 0, 0}) < Color.contrast(bg, {:rgb, 0, 0, 0}), file
        for on <- [bg, panel], do: assert(Color.contrast(picked, on) > 1.1, file)
        assert Color.contrast(fg, picked) > 3, file

        # An older file of it, which names neither colour, gets the same or one near it.
        {_, older} = pop_in(json, ["palette", "changed"])
        {_, older} = pop_in(older, ["palette", "new"])
        assert {:ok, %{palette: pal}} = Theme.from_json(older)

        for {slot, hues} <- [changed: 25..65, new: 66..190],
            do: assert(Color.hue(Map.fetch!(pal, slot)) in hues, file)
      end
    end

    test "the TypeScript background (ADR-0056 §5): the theme's, else its blue mixed into the bg" do
      data = put_in(@ok, ["palette", "typescript"], "#123456")
      assert {:ok, %{palette: %{typescript: {:rgb, 0x12, 0x34, 0x56}}}} = Theme.from_json(data)

      # Unset: #3178C6 mixed 18% into the background (@ok's is black).
      assert {:ok, %{palette: %{typescript: {:rgb, 9, 22, 36}}}} = Theme.from_json(@ok)

      bad = put_in(@ok, ["palette", "typescript"], "blue")
      assert {:error, {:bad_color, "typescript", "blue"}} = Theme.from_json(bad)
    end

    test "Birds of Paradise gets #363642, the maintainer's colour, from the rule alone" do
      # Its file sets no "typescript" (the fixture keeps the catalog's file), so this is the
      # fallback: #372725 with 18% of #3178C6 (ADR-0056 §5).
      refute Map.has_key?(
               JSON.decode!(File.read!(Geex.Fixtures.birds_path()))["palette"],
               "typescript"
             )

      assert Geex.Fixtures.birds().palette.typescript == {:rgb, 0x36, 0x36, 0x42}
    end

    test "missing name / palette / palette.bg are tagged errors" do
      assert {:error, {:missing, "name"}} = Theme.from_json(Map.delete(@ok, "name"))
      assert {:error, {:missing, "palette"}} = Theme.from_json(Map.delete(@ok, "palette"))

      assert {:error, {:missing, "bg"}} =
               Theme.from_json(%{@ok | "palette" => %{"fg" => "#fff000"}})
    end

    test "a bad colour / appearance is a tagged error, not a crash" do
      assert {:error, {:bad_color, "keyword", "nothex"}} =
               Theme.from_json(put_in(@ok, ["syntax", "keyword"], "nothex"))

      assert {:error, {:bad_appearance, "mauve"}} =
               Theme.from_json(Map.put(@ok, "appearance", "mauve"))
    end

    test "a non-object is rejected" do
      assert {:error, :not_a_theme_object} = Theme.from_json("nope")
    end
  end

  describe "load/1 — file" do
    test "reports an unreadable file and bad JSON as tagged errors" do
      assert {:error, {:read, :enoent}} = Theme.load("/no/such/theme.json")

      path =
        Path.join(System.tmp_dir!(), "geex_bad_theme_#{Geex.Fixtures.uniq()}.json")

      File.write!(path, "{not json")
      on_exit(fn -> File.rm(path) end)
      assert {:error, {:bad_json, _}} = Theme.load(path)
    end
  end
end
