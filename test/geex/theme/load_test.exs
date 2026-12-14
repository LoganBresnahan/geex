defmodule Geex.Theme.LoadTest do
  use ExUnit.Case, async: true

  alias Geex.Theme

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

    test "a picked row's background and the tree's: the theme's, else the current line's and the bg" do
      data = put_in(@ok, ["palette", "active_line_bg"], "#101010")
      assert {:ok, %{palette: pal}} = Theme.from_json(data)
      assert {pal.picked, pal.panel} == {{:rgb, 16, 16, 16}, {:rgb, 0, 0, 0}}

      own =
        data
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

    test "the names of changed and new files (ADR-0060): the theme's, else a yellow and a green that read" do
      for {appearance, bg} <- [{"dark", "#372725"}, {"light", "#FFFFFF"}] do
        data = @ok |> Map.put("appearance", appearance) |> put_in(["palette", "bg"], bg)

        assert {:ok, %{palette: %{changed: {:rgb, r, g, b}, new: new} = pal}} =
                 Theme.from_json(data)

        # Yellow is red and green; the new one is green above all.
        assert r > b and g > b and match?({:rgb, r, g, b} when g > r and g > b, new)
        for colour <- [pal.changed, new], do: assert(contrast(colour, pal.bg) > 4.5)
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

    # WCAG 2's: 4.5 is what it asks of a text.
    defp contrast(one, other) do
      [dark, light] = Enum.sort([luminance(one), luminance(other)])
      (light + 0.05) / (dark + 0.05)
    end

    defp luminance({:rgb, r, g, b}) do
      [r, g, b] =
        for c <- [r, g, b], c = c / 255 do
          if c <= 0.04045, do: c / 12.92, else: :math.pow((c + 0.055) / 1.055, 2.4)
        end

      0.2126 * r + 0.7152 * g + 0.0722 * b
    end

    # A theme brought from elsewhere keeps to its own colours.
    test "each of the catalog's themes has both, and draws code in them too" do
      files = Path.wildcard("catalog/themes/*.json")
      assert length(files) == 15

      for file <- files do
        json = file |> File.read!() |> JSON.decode!()
        assert {:ok, theme} = Theme.from_json(json)
        drawn = for {_, style} <- theme.styles, do: style.fg
        assert theme.palette.changed in drawn, file
        assert theme.palette.new in drawn, file
        assert theme.palette.changed != theme.palette.new, file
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
