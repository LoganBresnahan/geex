defmodule Geex.Loop.SettingsTest do
  # The settings view, Alt+Y (ADR-0040 §7): the view itself (pure), and the loop's side (the
  # theme, the mouse, installs, what's kept in settings.json, the hint on opening a file).
  # Uses the global Session and Renderer, and its own data and settings files: not async.
  use ExUnit.Case, async: false
  @moduletag :capture_log

  alias Geex.{Installed, Loop, Screen, Session, Width}
  alias Geex.Loop.{Bindings, KeyHelp, Settings}

  doctest KeyHelp

  # A key as the loop hands it to the view: a bound key as the command it runs (ADR-0047).
  # As the loop hands it a key: translated, and a move as its motion (ADR-0052 §8).
  defp key(view, event, rows, h),
    do:
      Settings.key(
        view,
        Bindings.as_motion(Bindings.translate(event, Bindings.defaults())),
        rows,
        h
      )

  setup do
    dir = Path.join(System.tmp_dir!(), "geex_settings_#{Geex.Fixtures.uniq()}")
    File.mkdir_p!(dir)
    old = {Application.get_env(:geex, :data_dir), Application.get_env(:geex, :settings_path)}
    Application.put_env(:geex, :data_dir, Path.join(dir, "data"))
    Application.put_env(:geex, :settings_path, Path.join(dir, "settings.json"))
    # Elixir, JSON and Birds of Paradise installed locally, as the suite has them.
    Geex.Fixtures.install(Path.join(dir, "data"))
    Installed.refresh()
    for f <- ["a.txt", "b.js"], do: File.write!(Path.join(dir, f), "x\n")
    Session.set_start(dir)

    on_exit(fn ->
      Application.put_env(:geex, :data_dir, elem(old, 0))
      Application.put_env(:geex, :settings_path, elem(old, 1))
      Installed.refresh()
      System.delete_env("GEEX_CATALOG_URL")

      for %{pid: pid} <- Session.buffers(),
          do: DynamicSupervisor.terminate_child(Geex.BufferSupervisor, pid)

      Session.set_active_buffer(nil)
      File.rm_rf(dir)
    end)

    {:ok, pid} = Session.open_file(Path.join(dir, "a.txt"))
    {:noreply, state} = Loop.handle_info({:geex_active_buffer, pid}, Loop.new_state(120, 30))
    %{dir: dir, state: state}
  end

  defp send_io(state, event) do
    {:noreply, state} = Loop.handle_info({:geex_io, event}, state)
    state
  end

  defp click(state, x, y),
    do: send_io(state, {:mouse, %{action: :press, button: :left, x: x, y: y, mods: []}})

  defp frame(state) do
    {:noreply, state} = Loop.handle_info(:repaint, state)
    {state, Geex.Renderer.current()}
  end

  defp row_text(screen, y),
    do: Enum.map_join(0..(screen.w - 1), &Screen.get_cell(screen, &1, y).char) |> String.trim()

  # A row of the view as drawn: from column 1, where its text starts, to the screen's edge,
  # without the blank after it.
  defp drawn(screen, y),
    do:
      Enum.map_join(1..(screen.w - 1), &Screen.get_cell(screen, &1, y).char)
      |> String.trim_trailing()

  describe "the view" do
    test "Languages lists the catalog with sizes and status; Enter installs what's available" do
      view = Settings.open()
      rows = Settings.rows(view, %{})
      assert length(rows) == length(Geex.Catalog.grammars())

      assert %{name: "rust", cells: ["Rust", _kb, "available"]} =
               Enum.find(rows, &(&1.name == "rust"))

      assert %{cells: [_, _, "installed"]} = Enum.find(rows, &(&1.name == "elixir"))

      rust = Enum.find_index(rows, &(&1.name == "rust"))
      assert {_, {:install, "rust"}} = key(%{view | sel: rust}, {:key, :enter}, rows, 30)
      elixir = Enum.find_index(rows, &(&1.name == "elixir"))
      assert {_, :none} = key(%{view | sel: elixir}, {:key, :enter}, rows, 30)
    end

    test "Alt+J and Alt+L change tabs, and never type into the Keys search" do
      view = Settings.open()
      {view, :none} = key(view, {:alt, ?l}, [], 30)
      assert view.tab == :themes
      {view, :none} = key(view, {:alt, ?J}, [], 30)
      {view, :none} = key(view, {:alt, ?j}, [], 30)
      assert view.tab == :general
      {view, :none} = key(view, {:alt, ?j}, [], 30)
      assert {view.tab, view.query} == {:commands, ""}
      {view, :none} = key(view, {:alt, ?j}, [], 30)
      assert {view.tab, view.query} == {:keys, ""}
      {view, :none} = key(view, {:alt, ?L}, [], 30)
      assert {view.tab, view.query} == {:commands, ""}
      assert Enum.any?(Geex.Loop.KeyHelp.search("alt+j"), &(elem(&1, 0) == "Settings"))
      # The markdown preview's chord and glyph (ADR-0043 §1).
      assert {"Panes", "Alt+P", _} =
               Enum.find(Geex.Loop.KeyHelp.search("preview"), &(elem(&1, 0) == "Panes"))

      assert {"Mouse", "click " <> glyph, _} =
               Enum.find(Geex.Loop.KeyHelp.search("preview"), &(elem(&1, 0) == "Mouse"))

      assert glyph == Geex.Loop.TabBar.preview_glyph()
    end

    test "tabs, moving, closing; Keys filters as you type" do
      view = Settings.open()
      {view, :none} = key(view, {:key, :tab}, [], 30)
      assert view.tab == :themes
      {view, :none} = key(view, {:key, :left}, [], 30)
      {view, :none} = key(view, {:key, :left}, [], 30)
      assert view.tab == :general
      {view, :none} = key(view, {:key, :left}, [], 30)
      {view, :none} = key(view, {:key, :left}, [], 30)
      assert view.tab == :keys

      view =
        Enum.reduce(String.graphemes("redo"), view, fn g, v ->
          elem(key(v, {:char, g}, [], 30), 0)
        end)

      assert [%{cells: ["Alt+Z  Alt+Shift+Z", _, _]}] = Settings.rows(view, %{})
      {view, :none} = key(view, {:key, :backspace}, [], 30)
      assert view.query == "red"

      for k <- [{:key, :esc}, {:alt, ?y}],
          do: assert({_, :close} = key(view, k, [], 30))

      assert {_, :quit} = key(view, {:ctrl, ?x}, [], 30)
    end

    test "Commands lists every typed command, how it is typed, its keys, and filters as you type" do
      # Roadmap item 18.6; the keys column, ADR-0047.
      view = %{Settings.open() | tab: :commands}
      rows = Settings.rows(view, %{})
      assert length(rows) == length(Geex.Command.Catalog.all())

      assert %{cells: ["rename [PATH], mv", "", "Rename or move this file" <> _]} =
               Enum.find(rows, &(hd(&1.cells) =~ "rename"))

      assert %{cells: ["up", "Alt+I ↑", _]} = Enum.find(rows, &(hd(&1.cells) == "up"))

      assert %{cells: ["line-break, newline", "Enter", _]} =
               Enum.find(rows, &(hd(&1.cells) =~ "line-break"))

      # No key shows a tab by default (ADR-0051).
      assert %{cells: ["tab N", "", _]} = Enum.find(rows, &(hd(&1.cells) == "tab N"))

      view =
        Enum.reduce(String.graphemes("exit"), view, fn g, v ->
          elem(key(v, {:char, g}, [], 30), 0)
        end)

      assert [%{cells: ["quit, exit", "Ctrl-X Ctrl-Q Ctrl-C", "Leave the editor."]} | _] =
               Settings.rows(view, %{})

      {view, :none} = key(view, {:key, :backspace}, [], 30)
      assert view.query == "exi"
    end

    test "Commands filters by a key, and shows the keys the bindings give" do
      view = %{Settings.open() | tab: :commands, query: "alt+w"}
      assert [%{cells: ["close", "Alt+W", _]} | _] = Settings.rows(view, %{})

      # Whole keys: Alt+1 is `indent other`'s (ADR-0051); Alt+K is `down`, not the Alt+Shift+
      # keys.
      assert [%{cells: ["indent-other" | _]} | _] = Settings.rows(%{view | query: "alt+1"}, %{})
      assert [%{cells: ["down" | _]} | _] = Settings.rows(%{view | query: "alt+k"}, %{})
      assert [%{cells: ["save" | _]} | _] = Settings.rows(%{view | query: "ctrl+o"}, %{})

      # Bindings the view is handed, not the defaults: up moved to Alt+B.
      keys = Bindings.defaults() |> Map.delete({:alt, ?i}) |> Map.put({:alt, ?b}, :up)
      rows = Settings.rows(%{view | query: ""}, %{keys: keys})
      assert %{cells: ["up", "Alt+B ↑", _]} = Enum.find(rows, &(hd(&1.cells) == "up"))

      keys_rows = Settings.rows(%{view | tab: :keys, query: "up, left"}, %{keys: keys})
      assert [%{cells: ["Alt+B ↑  Alt+J ←  Alt+K ↓  Alt+L →", _, "Move"]}] = keys_rows
    end

    test "Markdown's companion is listed after it, with what it adds, not as a language" do
      # markdown_inline is no file's language: it reads a Markdown file's paragraphs (ADR-0059 §4).
      rows = Settings.rows(Settings.open(), %{})
      names = Enum.map(rows, & &1.name)
      at = Enum.find_index(names, &(&1 == "markdown"))
      assert Enum.at(names, at + 1) == "markdown_inline"
      assert [label | _] = Enum.at(rows, at + 1).cells
      assert label == "Markdown inline (emphasis, links)"
      assert hd(Enum.at(rows, at).cells) == "Markdown"
    end

    test "geex install --list labels the companion too" do
      import ExUnit.CaptureIO
      out = capture_io(fn -> assert Geex.CLI.install(["--list"]) == 0 end)

      [line] =
        out |> String.split("\n") |> Enum.filter(&String.starts_with?(&1, "markdown_inline "))

      assert line =~ "Markdown inline (emphasis, links)"
    end

    test "installed rows draw in the palette's accent, highlighted or not" do
      pal = %{Geex.Fixtures.birds().palette | accent: {:rgb, 1, 2, 3}, picked: {:rgb, 4, 5, 6}}
      fg_at = fn screen, y -> Screen.get_cell(screen, 1, y).fg end

      # Languages: Elixir is installed, Rust isn't. Rows start at screen row 2.
      view = Settings.open()
      rows = Settings.rows(view, %{})
      elixir = Enum.find_index(rows, &(&1.name == "elixir"))
      rust = Enum.find_index(rows, &(&1.name == "rust"))
      assert {Enum.at(rows, elixir).installed, Enum.at(rows, rust).installed} == {true, false}

      screen = Settings.draw(%{view | sel: rust}, rows, pal, {120, 40})
      assert fg_at.(screen, 2 + elixir) == {:rgb, 1, 2, 3}
      assert fg_at.(screen, 2 + rust) == pal.fg

      # Highlighted, it keeps the colour, on the highlight's background.
      screen = Settings.draw(%{view | sel: elixir}, rows, pal, {120, 40})
      assert %{fg: {:rgb, 1, 2, 3}, bg: bg} = Screen.get_cell(screen, 1, 2 + elixir)
      assert bg == pal.picked

      # Themes: an installed one, and the one in use even when it is built in.
      view = Settings.open(:themes, %{theme_id: "terminal"})
      rows = Settings.rows(view, %{theme_id: "terminal"})

      assert Enum.map(rows, &{&1.name, &1.installed}) |> Enum.take(2) ==
               [{"terminal", true}, {"birds-of-paradise", true}]

      rows = Settings.rows(view, %{theme_id: "birds-of-paradise"})
      assert %{installed: false} = Enum.find(rows, &(&1.name == "terminal"))
    end

    test "a row cut at the screen's edge ends in \"…\", on every tab (BUG-29)" do
      # A column is as wide as its widest cell whatever the screen's width, so a row drawn 300
      # columns wide is the whole row. Drawn narrower it is that row, or as much of it as fits
      # with "…" at the end. General's paths are cut from the left instead, to fit (ADR-0040).
      pal = Geex.Fixtures.birds().palette
      ctx = %{theme_id: "terminal"}

      for tab <- [:languages, :themes, :keys, :commands, :general], w <- [24, 63, 100, 140] do
        view = Settings.open(tab, ctx)
        rows = Settings.rows(view, ctx)
        wide = Settings.draw(view, rows, pal, {300, 40})
        narrow = Settings.draw(view, rows, pal, {w, 40})

        # The list's 36 rows, from the top.
        for {row, y} <- rows |> Enum.take(36) |> Enum.with_index(2) do
          whole = drawn(wide, y)
          shown = drawn(narrow, y)
          where = "#{tab} at #{w} columns, screen row #{y}: #{inspect(shown)}"
          assert Width.string(whole) < 299, "the whole row fits 300 columns: #{inspect(whole)}"

          cond do
            row[:left_cut] ->
              refute String.ends_with?(shown, "…"), where
              assert Width.string(shown) <= w - 1, where

            Width.string(whole) <= w - 1 ->
              assert shown == whole, where

            true ->
              assert String.ends_with?(shown, "…"), where
              assert String.starts_with?(whole, String.replace_suffix(shown, "…", "")), where
              assert Width.string(shown) in (w - 2)..(w - 1), where
          end
        end
      end
    end

    test "at 100 columns General's long descriptions end in \"…\", as do a message and the help" do
      # BUG-29's report: four descriptions stopped mid-word at the edge, read as all there was.
      pal = Geex.Fixtures.birds().palette
      view = Settings.open(:general)
      rows = Settings.rows(view, %{})
      screen = Settings.draw(view, rows, pal, {100, 30})
      y = &(2 + Enum.find_index(rows, fn row -> row.name == &1 end))

      for name <- [:tab_size, :indent_with, :trim_whitespace, :search_key] do
        assert Screen.get_cell(screen, 99, y.(name)).char == "…", "#{name}"
      end

      assert drawn(screen, y.(:tab_size)) =~
               ~r/  Tab's spaces \(a tab-indented file gets a tab\), a tab's width; …$/

      # One that fits is drawn whole.
      assert drawn(screen, y.(:mouse)) =~ ~r/  at start; Enter turns it over$/

      message = "couldn't install rust: " <> String.duplicate("the reason ", 20)
      screen = Settings.draw(Settings.say(view, message), rows, pal, {100, 30})
      assert drawn(screen, 28) == String.slice(message, 0, 98) <> "…"

      # The help line too, on a narrow screen: it no longer stops at "clo".
      screen = Settings.draw(view, rows, pal, {40, 30})
      assert row_text(screen, 29) == "Enter turns it on or off · ← → or Alt+…"
      assert Screen.get_cell(screen, 39, 29).char == "…"
    end

    test "Themes previews as you move and chooses on Enter; the one in use is marked" do
      view = Settings.open(:themes, %{theme_id: "birds-of-paradise"})
      rows = Settings.rows(view, %{theme_id: "birds-of-paradise"})

      assert %{name: "terminal", cells: ["terminal", "built in: your terminal's colours", ""]} =
               hd(rows)

      assert Enum.at(rows, view.sel).name == "birds-of-paradise"

      {view, action} = key(%{view | sel: 1}, {:key, :up}, rows, 30)
      assert {view.sel, action} == {0, {:preview_theme, "terminal"}}
      assert {_, {:choose_theme, "terminal"}} = key(view, {:key, :enter}, rows, 30)
    end

    # The maintainer's report: a previewed theme said "✓ in use" before Enter chose it.
    test "a previewed theme says so; the one in use stays the one chosen" do
      marks = fn ctx ->
        for %{name: name, cells: [_, _, mark]} <- Settings.rows(%Settings{tab: :themes}, ctx),
            mark != "",
            into: %{},
            do: {name, mark}
      end

      ctx = %{theme_id: "birds-of-paradise", theme_in_use: "terminal"}
      assert marks.(ctx) == %{"terminal" => "✓ in use", "birds-of-paradise" => "previewing"}
      assert marks.(%{ctx | theme_id: "terminal"}) == %{"terminal" => "✓ in use"}

      # Back on the tab, the highlight is on the theme on screen.
      rows = Settings.rows(%Settings{tab: :themes}, ctx)

      assert Enum.at(rows, Settings.reselect(%Settings{tab: :themes}, rows).sel).name ==
               "birds-of-paradise"
    end

    test "the mouse: a tab, a row (acting as Enter), the wheel" do
      view = Settings.open()
      rows = Settings.rows(view, %{})
      # " Languages " is columns 1-11, " Themes " 13-20.
      {view, :none} =
        Settings.mouse(view, %{action: :press, button: :left, x: 15, y: 0}, rows, {120, 30})

      assert view.tab == :themes

      view = Settings.open()
      rust = Enum.find_index(rows, &(&1.name == "rust"))
      press = %{action: :press, button: :left, x: 5, y: 2 + rust}
      assert {%{sel: ^rust}, {:install, "rust"}} = Settings.mouse(view, press, rows, {120, 30})

      {view, _} =
        Settings.mouse(view, %{action: :wheel, button: :down, x: 5, y: 5}, rows, {120, 30})

      assert view.sel == 3
    end
  end

  describe "in the editor" do
    test "Alt+Y opens it full screen and Esc or Alt+Y closes it", %{state: state} do
      state = send_io(state, {:alt, ?y})
      assert %Settings{tab: :languages} = state.settings
      {state, screen} = frame(state)
      assert row_text(screen, 0) =~ "Languages   Themes   Keys   Commands   General"
      assert :reverse in Screen.get_cell(screen, 2, 0).attrs
      assert row_text(screen, 2) =~ "Bash"

      # Keys go to the view, not the buffer.
      state = send_io(state, {:char, "z"})
      assert {:ok, %{text: "x\n"}} = Session.snapshot()

      assert send_io(state, {:key, :esc}).settings == nil
      assert send_io(state, {:alt, ?Y}).settings == nil
    end

    test "a previewed theme is put back on Esc; a chosen one is kept, and loads next start",
         %{state: state, dir: dir} do
      # The terminal theme is in use (the default); Birds of Paradise is the next row.
      state = state |> send_io({:alt, ?y}) |> send_io({:key, :tab})
      state = send_io(state, {:key, :down})
      assert state.theme_id == "birds-of-paradise"
      {state, screen} = frame(state)
      assert row_text(screen, 2) =~ ~r/^terminal .*✓ in use$/
      assert row_text(screen, 3) =~ ~r/^Birds of Paradise .*previewing$/
      state = send_io(state, {:key, :esc})
      assert state.theme_id == "terminal"

      state = state |> send_io({:alt, ?y}) |> send_io({:key, :tab}) |> send_io({:key, :down})
      state = send_io(state, {:key, :enter})
      assert state.settings.message == "theme birds-of-paradise kept"
      {state, screen} = frame(state)
      refute row_text(screen, 2) =~ "in use"
      assert row_text(screen, 3) =~ ~r/^Birds of Paradise .*✓ in use$/
      state = send_io(state, {:key, :esc})
      assert state.theme_id == "birds-of-paradise"

      assert JSON.decode!(File.read!(Path.join(dir, "settings.json"))) ==
               %{"theme" => "birds-of-paradise"}

      fresh = Loop.apply_settings(Loop.new_state(80, 24), Geex.Settings.load())
      assert {fresh.theme_id, fresh.theme.name} == {"birds-of-paradise", "Birds of Paradise"}
    end

    test "General: the mouse and the panes at start are kept", %{state: state, dir: dir} do
      state = state |> send_io({:alt, ?y}) |> send_io({:key, :left})
      assert state.settings.tab == :general
      state = send_io(state, {:key, :enter})
      assert state.mouse == false
      state = state |> send_io({:key, :down}) |> send_io({:key, :enter})
      assert state.tree_shown == false

      assert JSON.decode!(File.read!(Path.join(dir, "settings.json"))) ==
               %{"mouse" => false, "tree" => false}

      fresh = Loop.apply_settings(Loop.new_state(120, 30), Geex.Settings.load())
      assert {fresh.mouse, fresh.tree_shown} == {false, false}
      assert Loop.apply_settings(Loop.new_state(120, 30), %{"mouse" => "nonsense"}).mouse == true
      refute Loop.apply_settings(Loop.new_state(120, 30), %{"edits" => false}).edits_shown
    end

    # The maintainer's report: Enter on Themes' "update available" row only chose the theme
    # again ("theme kept"), as if it were up to date. It updates now, then chooses it.
    test "Enter on a theme with an update installs the update and shows it", %{
      state: state,
      dir: dir
    } do
      # Birds of Paradise as v0.1.0 installed it: a catalog install of the old package.
      data = Path.join(dir, "data")
      installed = Path.join([data, "themes", "birds-of-paradise", "installed.json"])
      File.write!(installed, ~s({"source":"catalog","sha256":"#{String.duplicate("0", 64)}"}))
      Installed.refresh()

      # The catalog's package as published (catalog-v5), the bytes the catalog pins. Not rebuilt from
      # the recipe: the deflated bytes depend on the zlib the VM was built with (OTP's own copy in
      # CI's runtime, the system's here), so a rebuild matches the pinned hash only on a machine
      # like the one that built the catalog.
      entry = Geex.Catalog.theme("birds-of-paradise")
      zip = File.read!(Path.join("test/fixtures/catalog", entry["asset"]))
      assert Base.encode16(:crypto.hash(:sha256, zip), case: :lower) == entry["sha256"]
      File.write!(Path.join(dir, entry["asset"]), zip)
      System.put_env("GEEX_CATALOG_URL", "file://" <> dir)

      state = state |> send_io({:alt, ?y}) |> send_io({:alt, ?l})
      rows = Settings.rows(state.settings, %{theme_id: state.theme_id})
      birds = Enum.find_index(rows, &(&1.name == "birds-of-paradise"))
      assert Enum.at(rows, birds).status == "update available"

      state = send_io(%{state | settings: %{state.settings | sel: birds}}, {:key, :enter})
      assert Map.has_key?(state.installing, "birds-of-paradise")
      assert_receive {:geex_install_done, _pid, "birds-of-paradise", {:ok, _}} = done
      {:noreply, state} = Loop.handle_info(done, state)

      assert File.read!(installed) =~ entry["sha256"]
      assert state.settings.message == "updated Birds of Paradise"
      rows = Settings.rows(state.settings, %{theme_id: state.theme_id})
      assert %{status: "installed", current: true} = Enum.at(rows, birds)
      assert state.theme.palette.accent == {:rgb, 0x86, 0xB4, 0xBB}

      # The view draws it in the new accent.
      {_state, screen} = frame(state)
      assert Screen.get_cell(screen, 1, 2 + birds).fg == {:rgb, 0x86, 0xB4, 0xBB}
    end

    test "an install from the view runs off the loop and says how it went", %{
      state: state,
      dir: dir
    } do
      # The catalog's rust asset, served from a directory holding the wrong bytes.
      entry = Geex.Catalog.grammar("rust")
      File.write!(Path.join(dir, entry["asset"]), "not it")
      System.put_env("GEEX_CATALOG_URL", "file://" <> dir)

      state = send_io(state, {:alt, ?y})
      rows = Settings.rows(state.settings, %{})
      rust = Enum.find_index(rows, &(&1.name == "rust"))
      state = click(state, 5, 2 + rust)
      assert Map.has_key?(state.installing, "rust")
      assert state.settings.message == "installing rust…"

      assert Enum.at(Settings.rows(state.settings, %{installing: MapSet.new(["rust"])}), rust).status ==
               "installing…"

      assert_receive {:geex_install_done, _pid, "rust", {:error, {:sha256_mismatch, _}}} = done

      {:noreply, state} = Loop.handle_info(done, state)
      assert state.installing == %{}
      assert state.settings.message =~ "rust: the download doesn't match"
    end

    test "opening a file the catalog can highlight says so once; Alt+Y opens on its language",
         %{state: state, dir: dir} do
      {:ok, js} = Session.open_file(Path.join(dir, "b.js"))
      {:noreply, state} = Loop.handle_info({:geex_active_buffer, js}, state)
      assert state.notice == "JavaScript highlighting available: Alt+Y"

      state = send_io(state, {:alt, ?y})
      rows = Settings.rows(state.settings, %{})
      assert Enum.at(rows, state.settings.sel).name == "javascript"
    end
  end

  # The step 6 review's findings, and the coordinator's note on General's paths.
  describe "review fixes" do
    test "an install still running doesn't choose its theme after the user chose another",
         %{state: state, dir: dir} do
      state = send_io(state, {:alt, ?y})
      pending = %{pid: self(), ref: make_ref(), then: {:choose_theme, "birds-of-paradise"}}
      state = %{state | installing: %{"birds-of-paradise" => pending}}

      # Themes highlights the theme in use, terminal; Enter keeps it.
      state = state |> send_io({:key, :tab}) |> send_io({:key, :enter})
      assert state.settings.message == "theme terminal kept"
      state = send_io(state, {:key, :esc})

      done = %{kind: :theme, name: "birds-of-paradise", display: "Birds", sha256: "x"}

      {:noreply, state} =
        Loop.handle_info({:geex_install_done, self(), "birds-of-paradise", {:ok, done}}, state)

      assert state.theme_id == "terminal"
      assert JSON.decode!(File.read!(Path.join(dir, "settings.json"))) == %{"theme" => "terminal"}
    end

    test "moving to Themes highlights the theme in use", %{state: state} do
      state = Loop.apply_settings(state, %{"theme" => "birds-of-paradise"})
      state = state |> send_io({:alt, ?y}) |> send_io({:key, :tab})
      rows = Settings.rows(state.settings, %{theme_id: state.theme_id})
      assert Enum.at(rows, state.settings.sel).name == "birds-of-paradise"
    end

    test "General shows and turns over what geex starts with, not this session's state",
         %{state: state, dir: dir} do
      File.write!(Path.join(dir, "settings.json"), ~s({"tree": true}))
      state = %{state | tree_shown: false}
      state = state |> send_io({:alt, ?y}) |> send_io({:key, :left})
      rows = Settings.rows(state.settings, %{saved: state.settings_saved})
      assert %{cells: ["File tree", "on", _]} = Enum.at(rows, 1)
      assert %{cells: ["Mouse", "on", _]} = Enum.at(rows, 0)

      state = state |> send_io({:key, :down}) |> send_io({:key, :enter})
      assert state.tree_shown == false
      assert JSON.decode!(File.read!(Path.join(dir, "settings.json"))) == %{"tree" => false}
    end

    test "General's final newline turns over, kept in settings.json (roadmap item 18.4)",
         %{state: state, dir: dir} do
      state = state |> send_io({:alt, ?y}) |> send_io({:key, :left})
      rows = Settings.rows(state.settings, %{saved: state.settings_saved})
      at = Enum.find_index(rows, &(&1.name == :final_newline))
      assert %{cells: ["Final newline", "off", _]} = Enum.at(rows, at)

      state = Enum.reduce(1..at, state, fn _, acc -> send_io(acc, {:key, :down}) end)
      state = send_io(state, {:key, :enter})
      assert state.final_newline == true

      assert JSON.decode!(File.read!(Path.join(dir, "settings.json"))) == %{
               "final_newline" => true
             }

      rows = Settings.rows(state.settings, %{saved: state.settings_saved})
      assert %{cells: ["Final newline", "on", _]} = Enum.at(rows, at)
    end

    test "General's trim whitespace turns over, kept in settings.json (ADR-0054)",
         %{state: state, dir: dir} do
      state = state |> send_io({:alt, ?y}) |> send_io({:key, :left})
      rows = Settings.rows(state.settings, %{saved: state.settings_saved})
      at = Enum.find_index(rows, &(&1.name == :trim_whitespace))
      assert %{cells: ["Trim whitespace", "on", _]} = Enum.at(rows, at)

      state = Enum.reduce(1..at, state, fn _, acc -> send_io(acc, {:key, :down}) end)
      state = send_io(state, {:key, :enter})
      assert state.trim_whitespace == false

      assert JSON.decode!(File.read!(Path.join(dir, "settings.json"))) == %{
               "trim_trailing_whitespace" => false
             }

      rows = Settings.rows(state.settings, %{saved: state.settings_saved})
      assert %{cells: ["Trim whitespace", "off", _]} = Enum.at(rows, at)
    end

    test "General's TypeScript background turns over, kept in settings.json (ADR-0056 §6)",
         %{state: state, dir: dir} do
      assert state.typescript_background == true
      state = state |> send_io({:alt, ?y}) |> send_io({:key, :left})
      rows = Settings.rows(state.settings, %{saved: state.settings_saved})
      at = Enum.find_index(rows, &(&1.name == :typescript_background))
      assert %{cells: ["TypeScript", "on", _]} = Enum.at(rows, at)

      state = Enum.reduce(1..at, state, fn _, acc -> send_io(acc, {:key, :down}) end)
      state = send_io(state, {:key, :enter})
      assert state.typescript_background == false

      assert JSON.decode!(File.read!(Path.join(dir, "settings.json"))) == %{
               "typescript_background" => false
             }

      rows = Settings.rows(state.settings, %{saved: state.settings_saved})
      assert %{cells: ["TypeScript", "off", _]} = Enum.at(rows, at)

      state = send_io(state, {:key, :enter})
      assert state.typescript_background == true

      assert JSON.decode!(File.read!(Path.join(dir, "settings.json"))) == %{
               "typescript_background" => true
             }
    end

    test "settings.json's typescript_background: false turns it off; on without, or malformed",
         %{state: state} do
      refute Loop.apply_settings(state, %{"typescript_background" => false}).typescript_background
      assert Loop.apply_settings(state, %{}).typescript_background
      assert Loop.apply_settings(state, %{"typescript_background" => "no"}).typescript_background
    end

    test "General's tab size steps 2, 4, 8 and round, kept in settings.json (roadmap item 18.7)",
         %{state: state, dir: dir} do
      state = state |> send_io({:alt, ?y}) |> send_io({:key, :left})
      rows = Settings.rows(state.settings, %{tab_size: state.tab_size})
      at = Enum.find_index(rows, &(&1.name == :tab_size))
      assert %{cells: ["Tab size", "2", _]} = Enum.at(rows, at)

      state = Enum.reduce(1..at, state, fn _, acc -> send_io(acc, {:key, :down}) end)
      state = send_io(state, {:key, :enter})
      assert state.tab_size == 4
      assert JSON.decode!(File.read!(Path.join(dir, "settings.json"))) == %{"tab_size" => 4}
      state = state |> send_io({:key, :enter}) |> send_io({:key, :enter})
      assert state.tab_size == 2
    end

    test "General's Indent with steps follow, spaces, tabs (roadmap item 19)",
         %{state: state, dir: dir} do
      state = state |> send_io({:alt, ?y}) |> send_io({:key, :left})
      rows = Settings.rows(state.settings, %{indent_with: state.indent_with})
      at = Enum.find_index(rows, &(&1.name == :indent_with))
      assert %{cells: ["Indent with", "follow the file", _]} = Enum.at(rows, at)

      state = Enum.reduce(1..at, state, fn _, acc -> send_io(acc, {:key, :down}) end)
      state = send_io(state, {:key, :enter})
      assert state.indent_with == :spaces

      assert JSON.decode!(File.read!(Path.join(dir, "settings.json"))) == %{
               "indent_with" => "spaces"
             }

      state = send_io(state, {:key, :enter})
      assert state.indent_with == :tabs
      state = send_io(state, {:key, :enter})
      assert state.indent_with == :follow
    end

    test "a settings.json that isn't JSON is left alone, and the view says so",
         %{state: state, dir: dir} do
      file = Path.join(dir, "settings.json")
      File.write!(file, ~s({"theme": "x", oops}))
      assert Geex.Settings.put("mouse", false) == {:error, :unreadable}
      state = state |> send_io({:alt, ?y}) |> send_io({:key, :left}) |> send_io({:key, :enter})
      assert state.settings.message =~ "isn't valid JSON, left alone"
      assert File.read!(file) == ~s({"theme": "x", oops})
    end

    test "a file opening while the view is open keeps its hint for later",
         %{state: state, dir: dir} do
      state = send_io(state, {:alt, ?y})
      {:ok, js} = Session.open_file(Path.join(dir, "b.js"))
      {:noreply, state} = Loop.handle_info({:geex_active_buffer, js}, state)
      assert state.hinted == []
    end

    test "on a screen too short for a list, a click on the help line acts on nothing" do
      view = Settings.open()
      rows = Settings.rows(view, %{})
      press = %{action: :press, button: :left, x: 3, y: 2}
      assert {_, :none} = Settings.mouse(view, press, rows, {80, 3})
      %Screen{} = Settings.draw(view, rows, Geex.Theme.default().palette, {10, 2})
    end

    test "General's paths show ~ and keep their file name, cut from the left", %{state: state} do
      state = %{state | w: 40} |> send_io({:alt, ?y}) |> send_io({:key, :left})
      {_state, screen} = frame(state)
      # Found by its name: General's rows above it grow (roadmap item 18).
      settings_row =
        Enum.find(0..(screen.h - 1), &String.starts_with?(row_text(screen, &1), "Settings "))
        |> then(&row_text(screen, &1))

      assert String.starts_with?(settings_row, "Settings")
      assert String.ends_with?(settings_row, "settings.json")
      assert settings_row =~ "…"
    end

    test "geex install --force alone, or with --list, is the listing" do
      import ExUnit.CaptureIO
      assert capture_io(fn -> assert Geex.CLI.install(["--force"]) == 0 end) =~ "rust"
      assert capture_io(fn -> assert Geex.CLI.install(["--list", "--force"]) == 0 end) =~ "rust"
    end
  end

  test "the Keys tab shows every key the defaults bind (ADR-0051)" do
    shown = Geex.Loop.KeyHelp.all()

    for {chord, command} <- Bindings.defaults() do
      label = Bindings.label(chord)

      assert Enum.any?(shown, fn {_group, keys, _what} -> label in String.split(keys, ~r/\s+/) end),
             "#{label} (#{inspect(command)}) is in no row of the Keys tab"
    end
  end

  test "a catalog install already up to date fetches nothing; --force would" do
    entry = Geex.Catalog.grammar("rust")
    dir = Installed.dir(:grammar, "rust")
    File.mkdir_p!(dir)

    File.write!(
      Path.join(dir, "manifest.json"),
      JSON.encode!(%{"kind" => "grammar", "name" => "rust", "display" => "Rust", "abi" => 15})
    )

    File.write!(
      Path.join(dir, "installed.json"),
      JSON.encode!(%{"source" => "catalog", "sha256" => entry["sha256"]})
    )

    Installed.refresh()
    System.put_env("GEEX_CATALOG_URL", "file:///nonexistent")

    assert {:ok, %{unchanged: true, display: "Rust"}} = Geex.Install.install("rust")
    assert {:error, {:read, :enoent}} = Geex.Install.install("rust", force: true)
  end
end
