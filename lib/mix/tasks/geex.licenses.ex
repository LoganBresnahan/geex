defmodule Mix.Tasks.Geex.Licenses do
  @shortdoc "List what a geex release carries from others, and their licences (ADR-0041)"
  @moduledoc """
  What a geex release carries that others made, and under which licences
  ([ADR-0041](../../../doc/adr/0041-release-without-burrito.md)).

      MIX_ENV=prod mix geex.licenses    list what a release built here would carry

  Most of those licences ask for their text to go with every copy. So a release has geex's own
  `LICENSE` and `NOTICE`, and a `licenses/` folder, which the release step `add/1` writes:

    * `THIRD-PARTY.txt`: each part with its version and its licence, then each licence text once;
    * `rust-library.html`: the notices of Rust's standard library, as Rust gives them.

  The parts are Erlang/OTP with what it took from others and what it is linked to, Elixir, the Hex
  packages, and the Rust crates in tree_sitter_wasm's library. Each says itself what its licence
  is, so a new one, or a new version, needs nothing here. A part under a licence that isn't in
  `@licenses`, or without its text, stops a release build (`GEEX_RELEASE=1`); a local build says so.
  """
  use Mix.Task

  alias Mix.Tasks.Geex.Deploy

  @typedoc """
  Something others made: which group of the list it is in, its name and version, its licence (an
  SPDX expression), and the texts that go with it.
  """
  @type part :: %{
          group: String.t(),
          name: String.t(),
          version: String.t(),
          license: String.t(),
          texts: [String.t()]
        }

  # The licences geex takes code under, each with words that are in every copy of its text and in no
  # other licence's. `nil` asks for no text to go with a program. Read a new one before adding it.
  @licenses %{
    "Apache-2.0" => "Apache License Version 2.0",
    "Apache-2.0 WITH LLVM-exception" => "LLVM Exceptions to the Apache 2.0 License",
    "BSD-2-Clause" => "Redistribution and use in source and binary forms",
    "BSD-3-Clause" => "Redistribution and use in source and binary forms",
    "BSL-1.0" => "Boost Software License",
    "GPL-3.0-or-later WITH GCC-exception-3.1" => nil,
    "ISC" => "for any purpose with or without fee is hereby granted",
    "LicenseRef-RSA-PKCS3" => "This document and translations of it may be copied and furnished",
    "LicenseRef-RSA-PKCS5v2-0" => "License to copy this document is granted",
    "MIT" => "a copy of this software and associated documentation files",
    "TCL" => "The authors hereby grant permission to use, copy, modify, distribute",
    "Unicode-3.0" => "UNICODE LICENSE V3",
    "Unlicense" => "This is free and unencumbered software released into the public domain",
    "X11-distribute-modifications-variant" => "distribute, distribute with modifications",
    "Zlib" => "This software is provided 'as-is'"
  }

  # The licences whose text is the same for everyone, for a part that says it is under one and comes
  # without the text, as many crates do. (The MIT licence's has the owner's name in it.)
  @standard %{
    "Apache-2.0" => "LICENSE",
    "Apache-2.0 WITH LLVM-exception" => "rel/licenses/Apache-2.0-LLVM-exception.txt",
    "Unicode-3.0" => "rel/licenses/Unicode-3.0.txt"
  }

  @impl true
  def run(_args) do
    Mix.Task.run("compile")
    # What `mix release` itself starts from: it assembles nothing.
    parts = parts(Mix.Release.from_config!(:geex, Mix.Project.config(), []))
    Mix.shell().info(list(parts, fn _part -> "" end))
    for problem <- problems(parts), do: Mix.shell().error("geex licenses: #{problem}")
  end

  @doc """
  A release step, between `Mix.Tasks.Geex.Deploy.trim_release/1` and `package/1`: put geex's
  licence and those of everything else in the release.
  """
  @spec add(Mix.Release.t()) :: Mix.Release.t()
  def add(%Mix.Release{path: path, version: version} = release) do
    parts = parts(release)
    dir = Path.join(path, "licenses")
    File.mkdir_p!(dir)
    for file <- ~w(LICENSE NOTICE), do: File.cp!(file, Path.join(path, file))
    text = render(parts, "geex #{version}, #{Deploy.target()}")
    File.write!(Path.join(dir, "THIRD-PARTY.txt"), text)
    page = rust_notices(nif_crate())

    problems =
      case File.cp(page, Path.join(dir, "rust-library.html")) do
        :ok -> problems(parts)
        {:error, _} -> ["no #{page}, for Rust's standard library" | problems(parts)]
      end

    if problems != [], do: Deploy.problem(Enum.join(problems, "; "))
    release
  end

  @doc """
  What in `release` others made, each with the texts of its licence: those it comes with, and the
  standard one (`@standard`) for a licence it names without its text.
  """
  @spec parts(Mix.Release.t()) :: [part()]
  def parts(%Mix.Release{applications: apps}) do
    runtime = runtime(Path.expand("../../licenses", :code.root_dir()), apps)
    packages = [elixir() | packages(apps)]

    for {group, parts} <- [
          {"Erlang/OTP, with what it took from others and what it is linked to", runtime},
          {"Elixir, and the Hex packages", packages},
          {"The crates in tree_sitter_wasm's library", crates(nif_crate())}
        ],
        {name, version, license, texts} <-
          Enum.sort_by(parts, &{String.downcase(elem(&1, 0)), to_string(elem(&1, 1))}) do
      missing = for options <- terms(license), not has_text?(options, texts), do: options
      known = for options <- missing, id = Enum.find(options, &@standard[&1]), do: @standard[id]
      texts = texts ++ Enum.map(known, &File.read!/1)
      %{group: group, name: name, version: to_string(version), license: license, texts: texts}
    end
  end

  @doc "The licences of `parts` that geex doesn't know (`@licenses`) or whose text isn't there."
  @spec problems([part()]) :: [String.t()]
  def problems(parts) do
    for part <- parts, options <- terms(part.license), not has_text?(options, part.texts) do
      "no text geex knows of #{Enum.join(options, " or ")}, for #{part.name} #{part.version}"
    end
  end

  # Whether `texts` has the text of one of the licences `options`.
  defp has_text?(options, texts) do
    Enum.any?(options, fn id ->
      case @licenses do
        %{^id => nil} -> true
        %{^id => words} -> Enum.any?(texts, &String.contains?(squeeze(&1), words))
        _ -> false
      end
    end)
  end

  @doc """
  What an SPDX expression asks for: the licences it names with AND, each as the ones it offers with
  OR (or, in old crates, `/`).

      iex> Mix.Tasks.Geex.Licenses.terms("(MIT OR Apache-2.0) AND Unicode-3.0")
      [["MIT", "Apache-2.0"], ["Unicode-3.0"]]

      iex> Mix.Tasks.Geex.Licenses.terms("MIT/Apache-2.0")
      [["MIT", "Apache-2.0"]]
  """
  @spec terms(String.t()) :: [[String.t()]]
  def terms(license) do
    for term <- String.split(license, " AND ") do
      term |> String.split([" OR ", "/"]) |> Enum.map(&(String.trim(&1, "(") |> String.trim(")")))
    end
  end

  # The parts of the runtime rel/build-runtime.sh built, which kept their licences in `dir`, beside it.
  # Another OTP, as in a local build, keeps none, so all there is to say is that they are missing.
  defp runtime(dir, apps) do
    case Path.wildcard(Path.join(dir, "**/vendor.info")) do
      [] ->
        version = :erlang.system_info(:otp_release)
        [{"Erlang/OTP", version, "Apache-2.0 AND the licences of what it is built from", []}]

      files ->
        shipped = Enum.filter(files, &shipped?(Path.relative_to(&1, dir), apps))
        Enum.flat_map(shipped, &vendored/1) ++ Enum.flat_map(apps, &marked(dir, &1))
    end
  end

  # Not what came with an OTP application that isn't in the release.
  defp shipped?(file, apps) do
    case Path.split(file) do
      ["otp", "lib", app | _] -> Enum.any?(apps, fn {name, _} -> Atom.to_string(name) == app end)
      _ -> true
    end
  end

  # The parts a `vendor.info` names: OTP's JSON for what it took from others, under a comment. The
  # licence files are beside it. (A version can be a commit, which is cut short here.)
  defp vendored(file) do
    beside = Path.wildcard(Path.join(Path.dirname(file), "*")) -- [file]
    texts = for text <- beside, File.regular?(text), do: File.read!(text)
    json = file |> File.read!() |> String.replace(~r{^\s*//.*$}m, "") |> JSON.decode!()

    for %{"name" => name, "versionInfo" => version, "licenseDeclared" => license} <-
          List.wrap(json),
        do: {name, String.slice(version, 0, 16), license, texts}
  end

  # The files of an OTP application that aren't under OTP's licence, by the one each names. Their
  # terms are in the comment at the top, which is all that was kept of them.
  defp marked(dir, {app, spec}) do
    mark = ~r/%CopyrightBegin%(.*?SPDX-License-Identifier: ([^\n]+).*?)%CopyrightEnd%/s

    for file <- Path.wildcard(Path.join([dir, "otp/lib", "#{app}", "{asn1,include,src}/**"])),
        File.regular?(file),
        [_, comment, license] when license != "Apache-2.0" <- [Regex.run(mark, File.read!(file))] do
      {license, Path.basename(file), String.replace(comment, ~r/^(%+|--) ?/m, "")}
    end
    |> Enum.group_by(&elem(&1, 0))
    |> Enum.sort()
    |> Enum.map(fn {license, files} ->
      name =
        case files do
          [{_, name, _}] -> "#{name}, in #{app}"
          _ -> "#{length(files)} files in #{app}"
        end

      {name, spec[:vsn], license, Enum.map(files, &elem(&1, 2))}
    end)
  end

  # Its tables of Unicode's characters are under Unicode's licence.
  defp elixir do
    license = Path.expand("../../LICENSE", :code.lib_dir(:elixir))
    {"Elixir", System.version(), "Apache-2.0 AND Unicode-3.0", [File.read!(license)]}
  end

  # The Hex packages, by what each says in its metadata. One that names two licences offers both.
  defp packages(apps) do
    for {app, dir} <- Mix.Project.deps_paths(), spec = apps[app] do
      case :file.consult(Path.join(dir, "hex_metadata.config")) do
        {:ok, about} ->
          {"licenses", ids} = List.keyfind!(about, "licenses", 0)

          {to_string(app), spec[:vsn], Enum.join(ids, " OR "),
           licence_files(Path.join(dir, "**"))}

        # tree_sitter_wasm, a folder beside geex's, by the same author.
        {:error, :enoent} ->
          {to_string(app), spec[:vsn], "Apache-2.0", licence_files(dir)}
      end
    end ++ mac_listener(apps[:file_system])
  end

  # file_system's program for macOS, which its package doesn't say is made from others' code.
  defp mac_listener(spec) do
    if :os.type() == {:unix, :darwin} do
      text = File.read!("rel/licenses/mac_listener.txt")
      [{"mac_listener, in file_system", spec[:vsn], "ISC AND MIT", [text]}]
    else
      []
    end
  end

  # What the crate in `dir` is compiled from, by cargo: its dependencies and theirs, without those
  # that only a build script or a test uses.
  defp crates(dir) do
    {about, 0} = System.cmd("rustc", ["-vV"], cd: dir)
    [_, host] = Regex.run(~r/^host: (.+)$/m, about)
    args = ["metadata", "--format-version", "1", "--locked", "--filter-platform", host]
    {json, 0} = System.cmd("cargo", args, cd: dir)
    %{"packages" => packages, "resolve" => resolve} = JSON.decode!(json)

    needs =
      Map.new(resolve["nodes"], fn %{"id" => id, "deps" => deps} ->
        {id, for(dep <- deps, linked?(dep), do: dep["pkg"])}
      end)

    ids = reach(needs[resolve["root"]], needs, MapSet.new())

    for crate <- packages, crate["id"] in ids do
      license = crate["license"] || "a licence only its files name"
      texts = licence_files(Path.join(Path.dirname(crate["manifest_path"]), "**"))
      {crate["name"], crate["version"], license, texts}
    end
  end

  defp linked?(dep), do: Enum.any?(dep["dep_kinds"], &(&1["kind"] == nil))

  defp reach([], _needs, seen), do: seen

  defp reach([id | rest], needs, seen) do
    if id in seen,
      do: reach(rest, needs, seen),
      else: reach(needs[id] ++ rest, needs, MapSet.put(seen, id))
  end

  # The licence files in the folders `dirs`, a wildcard. A COPYING isn't among them: where there is
  # one, it says which of the others apply, or is the GPL that zstd offers instead of its own.
  defp licence_files(dirs) do
    for file <- Path.wildcard(Path.join(dirs, "{COPYRIGHT,LICENCE,LICENSE,NOTICE,UNLICENSE}*")),
        File.regular?(file),
        do: File.read!(file)
  end

  defp nif_crate,
    do: Path.join(Mix.Project.deps_paths()[:tree_sitter_wasm], "native/tree_sitter_wasm")

  # The page Rust installs with its compiler, about the library it compiles into every program.
  defp rust_notices(dir) do
    {sysroot, 0} = System.cmd("rustc", ["--print", "sysroot"], cd: dir)
    Path.join(String.trim(sysroot), "share/doc/rust/COPYRIGHT-library.html")
  end

  @doc """
  `THIRD-PARTY.txt` for `release` (what to call it): the parts, each with the numbers of its texts,
  then the texts, each once however many parts it goes with.
  """
  @spec render([part()], String.t()) :: String.t()
  def render(parts, release) do
    texts = parts |> Enum.flat_map(& &1.texts) |> Enum.uniq_by(&squeeze/1)
    number = texts |> Enum.map(&squeeze/1) |> Enum.with_index(1) |> Map.new()

    numbers = fn part ->
      part.texts |> Enum.map(&number[squeeze(&1)]) |> Enum.uniq() |> Enum.join(", ")
    end

    """
    What others made in #{release}

    geex is under the Apache License 2.0: LICENSE and NOTICE, in the folder above this one. It carries
    the parts listed here, each under its own licence. The numbers at the end of a line are its texts,
    which follow the list.

    The crates are compiled with Rust's standard library, whose notices are in rust-library.html. The
    crates it makes its backtraces with, addr2line, adler2, memchr, miniz_oxide and object, aren't all
    in there. Each is under the Apache License 2.0 or the Unlicense, and both texts are here.

    #{list(parts, numbers)}
    """ <>
      Enum.map_join(Enum.with_index(texts, 1), fn {text, n} ->
        "\n#{String.pad_trailing("---- #{n} ", 100, "-")}\n\n" <>
          (text |> String.replace("\r\n", "\n") |> String.trim("\n")) <> "\n"
      end)
  end

  # The parts under their groups, in columns: the name and version, the licence, and what `more` says.
  defp list(parts, more) do
    name = &"#{&1.name} #{&1.version}"
    wide = parts |> Enum.map(&String.length(name.(&1))) |> Enum.max()
    wider = parts |> Enum.map(&String.length(&1.license)) |> Enum.max()

    parts
    |> Enum.chunk_by(& &1.group)
    |> Enum.map_join("\n\n", fn [%{group: group} | _] = parts ->
      lines =
        for part <- parts do
          part_name = String.pad_trailing(name.(part), wide)
          license = String.pad_trailing(part.license, wider)
          String.trim_trailing("  #{part_name}  #{license}  #{more.(part)}")
        end

      Enum.join([group | lines], "\n")
    end)
  end

  # A text's words, however its lines are broken.
  defp squeeze(text), do: text |> String.split() |> Enum.join(" ")
end
