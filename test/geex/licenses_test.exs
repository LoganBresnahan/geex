defmodule Geex.LicensesTest do
  # What a release carries that others made, and their licences (BUG-68, ADR-0041's 2026-12-12
  # amendment).
  use ExUnit.Case, async: true

  alias Mix.Tasks.Geex.Licenses

  doctest Licenses

  setup_all do
    release = Mix.Release.from_config!(:geex, Mix.Project.config(), [])
    %{release: release, parts: Licenses.parts(release)}
  end

  defp part(name, license, texts),
    do: %{group: "Parts", name: name, version: "1.0", license: license, texts: texts}

  @mit "Copyright (c) 2026 Someone\n\nPermission is hereby granted, free of charge, to any person\n" <>
         "obtaining a copy of this software and associated\ndocumentation files"
  @zlib "Copyright (c) 2026 Someone Else\n\nThis software is provided 'as-is'"

  describe "problems/1" do
    test "a part needs the text of one licence of each term" do
      assert Licenses.problems([part("a", "MIT", [@mit])]) == []
      assert Licenses.problems([part("a", "Apache-2.0 OR MIT", [@mit])]) == []
      assert Licenses.problems([part("a", "MIT AND Zlib", [@mit, @zlib])]) == []

      assert Licenses.problems([part("a", "MIT AND Zlib", [@mit])]) ==
               ["no text geex knows of Zlib, for a 1.0"]

      assert Licenses.problems([part("a", "Apache-2.0 OR MIT", ["See the file LICENSE."])]) ==
               ["no text geex knows of Apache-2.0 or MIT, for a 1.0"]
    end

    test "a licence nobody has read is one, whatever text comes with it" do
      assert Licenses.problems([part("a", "SSPL-1.0", [@mit])]) ==
               ["no text geex knows of SSPL-1.0, for a 1.0"]
    end

    test "GCC's runtime asks for no text" do
      assert Licenses.problems([part("g", "GPL-3.0-or-later WITH GCC-exception-3.1", [])]) == []
      assert [_] = Licenses.problems([part("g", "GPL-3.0-or-later", [])])
    end
  end

  # The Mac's is in a release built on one, so nothing else here reads it.
  test "the texts in rel/licenses are of the licences they are kept for" do
    for {license, file} <- [
          {"Apache-2.0 WITH LLVM-exception", "Apache-2.0-LLVM-exception.txt"},
          {"Unicode-3.0", "Unicode-3.0.txt"},
          {"ISC AND MIT", "mac_listener.txt"}
        ] do
      assert Licenses.problems([part(file, license, [File.read!("rel/licenses/#{file}")])]) == []
    end
  end

  test "render/2 has each text once, under the number its parts are listed with" do
    rewrapped = @mit |> String.replace("\n", " ") |> String.replace("  ", "\r\n\r\n")

    text =
      Licenses.render(
        [part("a", "MIT", [@mit]), part("b", "Zlib AND MIT", [@zlib, rewrapped])],
        "geex 9"
      )

    assert text =~ "What others made in geex 9\n"
    assert text =~ ~r/^  a 1\.0  MIT           1$/m
    assert text =~ ~r/^  b 1\.0  Zlib AND MIT  2, 1$/m
    assert [_, _] = Regex.scan(~r/^---- \d+ -+$/m, text)
    assert [_] = Regex.scan(~r/Permission is hereby granted/, text)
    assert text =~ ~r/---- 1 -+\n\nCopyright \(c\) 2026 Someone\n/
    refute text =~ "\r"
  end

  describe "a release of this checkout" do
    # rel/build-runtime.sh keeps the licences of the runtime it builds, which CI runs on. Any other
    # OTP keeps none, and only a local build carries it.
    test "every part has the text of its licence", %{parts: parts} do
      kept? = File.exists?(Path.expand("../../licenses/otp", :code.root_dir()))
      assert Enum.reject(Licenses.problems(parts), &(not kept? and &1 =~ "Erlang/OTP")) == []
    end

    test "its parts are the packages, the crates in the NIF, and what they run on", context do
      names = MapSet.new(context.parts, & &1.name)

      for name <- ["Erlang/OTP", "Elixir", "bandit", "telemetry", "tree-sitter", "wasmtime"],
          do: assert(name in names)

      # rustc's own crates and what only builds the others aren't in the NIF.
      for name <- ["geex", "kernel", "cc", "pkg-config"], do: refute(name in names)
      assert [%{texts: [_ | _] = texts}] = for(p <- context.parts, p.name == "telemetry", do: p)
      assert Enum.any?(texts, &(&1 =~ "Chris McCord and Erlang Solutions"))
    end

    test "add/1 puts them in it, with geex's own", %{release: release} do
      dir = Path.join(System.tmp_dir!(), "geex_licenses_#{Geex.Fixtures.uniq()}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf(dir) end)

      ExUnit.CaptureIO.capture_io(fn ->
        assert %Mix.Release{} = Licenses.add(%{release | path: dir})
      end)

      for file <- ~w(LICENSE NOTICE),
          do: assert(File.read!(Path.join(dir, file)) == File.read!(file))

      assert File.read!(Path.join(dir, "licenses/rust-library.html")) =~ "Standard Library"
      text = File.read!(Path.join(dir, "licenses/THIRD-PARTY.txt"))
      assert String.valid?(text)

      # Every number in the list has its text, and every text its number.
      [list | texts] = Regex.split(~r/^---- \d+ -+$/m, text)

      listed =
        for [numbers] <- Regex.scan(~r/(?<=  )\d+(?:, \d+)*$/m, list),
            number <- String.split(numbers, ", "),
            uniq: true,
            do: String.to_integer(number)

      assert Enum.sort(listed) == Enum.to_list(1..length(texts))
    end
  end
end
