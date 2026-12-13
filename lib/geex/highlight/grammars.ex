defmodule Geex.Highlight.Grammars do
  @moduledoc """
  Resolves a language name to a **compiled, cached** tree-sitter grammar handle.

  The grammars are what `Geex.Installed` lists ([ADR-0040](../../../doc/adr/0040-bare-geex-and-the-catalog.md)
  §4): the ones installed from the catalog or a local package; geex ships none (§1). Each is a
  directory with `parser.wasm`,
  `highlights.scm` and `manifest.json`. Compiling a grammar (wasm + query) is the expensive
  step, so the resulting `TreeSitterWasm` handle is compiled **once per language** and memoized
  in `:persistent_term`, a process-independent, read-many cache for an immutable handle;
  `forget/1` drops one when its package is replaced. The compiled wasm is also kept on disk
  across starts (`cache_dir/0`, ADR-0040 §8).

  A grammar built for a tree-sitter language ABI the NIF doesn't load (ADR-0040 §5) is never
  handed to the engine: it is `{:error, {:abi, version}}`, and the file shows as plain text.

  The directory's name is the language name passed to the engine, which resolves the
  `tree_sitter_<name>` export inside `parser.wasm`.
  """

  require Logger

  alias Geex.Highlight.{Injections, Once, TypeScript}
  alias Geex.Installed

  # The language ABIs the NIF's tree-sitter (0.26.9) loads.
  @abi 13..15

  @doc "The tree-sitter language ABIs this geex loads."
  @spec abi() :: Range.t()
  def abi, do: @abi

  @doc "The languages there are grammars for: the installed ones."
  @spec available() :: [String.t()]
  def available, do: Enum.map(Installed.grammars(), & &1["name"])

  @doc """
  The installed grammars that are file languages: `available/0` without a companion such as
  `markdown_inline`, which highlights no file of its own (ADR-0043 §7). For lists shown as
  languages.
  """
  @spec languages() :: [String.t()]
  def languages, do: for(g <- Installed.grammars(), !g["for"], do: g["name"])

  @typedoc """
  A compiled grammar with its highlight query, and geex's query for the languages inside it
  (`Geex.Highlight.Injections`), `nil` where it keeps none.
  """
  @type handle :: %{
          grammar: TreeSitterWasm.grammar(),
          injections: TreeSitterWasm.query() | nil
        }

  @doc """
  A cached, compiled grammar for `language`. Compiles + memoizes on first use; later calls return
  the same handle, since a tree parsed with one is no use to a parse with another. That the engine
  rejected it is kept too, until its package is replaced (`forget/1`).

  Its highlight query is the package's `highlights.scm`, and for `typescript` and `tsx` geex's
  TypeScript query after it (`Geex.Highlight.TypeScript`, ADR-0056 §2), whose captures are named
  `typescript`. If the engine rejects the two together, the handle is compiled from
  `highlights.scm` alone and a warning is logged. A grammar that doesn't take geex's query for the
  languages inside it goes without it, with a warning too.

  Returns `{:ok, handle}` or `{:error, reason}`:

    * `{:unknown_language, name}` — no grammar for it
    * `{:abi, version}` — built for a language ABI this geex doesn't load
    * `:not_compiled` — with `compile: false`, when it would have to be
    * `{:grammar_read, posix}` — grammar files unreadable
    * `{:engine, message}` — the engine rejected the grammar/query
    * `:system_limit` — the system had no thread to load it on
  """
  @spec handle(String.t(), keyword()) :: {:ok, handle()} | {:error, term()}
  def handle(language, opts \\ []) when is_binary(language) do
    # The handle is cached with the build it came from (an install's sha256), so one compiled
    # from a package since replaced is never used, even if its compile finished after the
    # replacement's `forget/1`.
    {key, build} = {{__MODULE__, language}, build(Installed.grammar(language))}

    if Keyword.get(opts, :compile, true) do
      keep(key, build, fn -> compile_handle(language) end)
    else
      with :none <- kept(key, build),
           {:ok, _dir} <- loadable(language),
           do: {:error, :not_compiled}
    end
  end

  defp compile_handle(language) do
    with {:ok, grammar} <- compile_highlights(language),
         {:ok, injections} <- injections(grammar, language),
         do: {:ok, %{grammar: grammar, injections: injections}}
  end

  # What is kept under `key` of the build `tag`, or `:none`.
  defp kept(key, tag) do
    case :persistent_term.get(key, :none) do
      {^tag, result} -> result
      _none_or_stale -> :none
    end
  end

  # What is kept, or what `compile` gives, which is done once however many processes want it.
  defp keep(key, tag, compile) do
    with :none <- kept(key, tag) do
      Once.run({key, tag}, fn ->
        # Another may have done it since that was asked.
        with :none <- kept(key, tag) do
          result = compile.()
          if keep?(result), do: :persistent_term.put(key, {tag, result})
          result
        end
      end)
    end
  end

  # That the engine rejected a grammar is kept as well: a language inside a file is asked for again
  # and again, and each try took 10 to 50 ms.
  defp keep?({:ok, _handle}), do: true
  defp keep?({:error, {:engine, _message}}), do: true
  defp keep?({:error, _reason}), do: false

  @doc false
  # `query` is a test's, which the grammar rejects.
  @spec injections(TreeSitterWasm.grammar(), String.t(), String.t() | nil) ::
          {:ok, TreeSitterWasm.query() | nil} | {:error, term()}
  def injections(grammar, language, query \\ nil) do
    query = query || Injections.query(language)

    case if(query, do: TreeSitterWasm.load_query(grammar, query), else: {:ok, nil}) do
      {:error, message} when is_binary(message) ->
        Logger.warning(
          "geex highlight: #{language} doesn't load geex's query for the languages inside " <>
            "it, highlighting without them: #{message}"
        )

        {:ok, nil}

      result ->
        result
    end
  end

  @doc false
  # The package's `highlights.scm`, with `extra` (geex's TypeScript query for the grammars it keeps
  # one for, ADR-0056 §2) after it. If the engine rejects the two together (a later grammar that
  # renamed a node the query names), the handle is the package's query alone: the colours never
  # depend on geex's. Uncached; public so a test can hand it a query the grammar rejects.
  @spec compile_highlights(String.t(), String.t() | nil) ::
          {:ok, TreeSitterWasm.grammar()} | {:error, term()}
  def compile_highlights(language, extra \\ nil) do
    case extra || TypeScript.query(language) do
      nil ->
        compile(language)

      extra ->
        with_extra = fn dir ->
          with {:ok, scm} <- File.read(Path.join(dir, "highlights.scm")),
               do: {:ok, scm <> "\n" <> extra}
        end

        case compile(language, with_extra) do
          {:error, {:engine, message}} ->
            # Only the package's query alone tells whose fault it was: a package that doesn't
            # load by itself is its own error, with nothing said about geex's query.
            with {:ok, grammar} <- compile(language) do
              Logger.warning(
                "geex highlight: #{language} doesn't load geex's TypeScript query, " <>
                  "highlighting without it: #{message}"
              )

              {:ok, grammar}
            end

          result ->
            result
        end
    end
  end

  defp build(%{"installed" => %{"sha256" => sha}}), do: sha
  defp build(%{"dir" => dir}), do: dir
  defp build(nil), do: nil

  @doc """
  A cached handle for `language` loaded with `query`, geex's own query instead of the package's
  `highlights.scm`: the markdown preview's render handles ([ADR-0043](../../../doc/adr/0043-markdown-preview.md)
  §4). Cached as `handle/1` caches, under its own key, tagged with the install's sha256 and the
  query, checked against `abi/0` first, and dropped by `forget/1`. Errors as `handle/1`'s.
  """
  @spec render_handle(String.t(), String.t()) ::
          {:ok, TreeSitterWasm.grammar()} | {:error, term()}
  def render_handle(language, query) when is_binary(language) and is_binary(query) do
    tag = {build(Installed.grammar(language)), :erlang.phash2(query)}

    keep({__MODULE__, :render, language}, tag, fn ->
      compile(language, fn _ -> {:ok, query} end)
    end)
  end

  @doc """
  Drop `language`'s cached handles (the highlight handle and the render handle), so the next use
  compiles the package now installed.
  """
  @spec forget(String.t()) :: :ok
  def forget(language) do
    _ = :persistent_term.erase({__MODULE__, language})
    _ = :persistent_term.erase({__MODULE__, :render, language})
    # A replaced Markdown package gets another chance at the preview's queries.
    if language in Geex.Markdown.grammars(), do: :persistent_term.erase({Geex.Markdown, :broken})
    :ok
  end

  defp compile(language, query \\ &File.read(Path.join(&1, "highlights.scm"))) do
    with {:ok, dir} <- loadable(language),
         {:ok, wasm} <- File.read(Path.join(dir, "parser.wasm")),
         {:ok, scm} <- query.(dir) do
      load_grammar(wasm, language, scm)
    else
      {:error, posix} when is_atom(posix) -> {:error, {:grammar_read, posix}}
      {:error, _} = tagged -> tagged
    end
  end

  # The directory of `language`'s grammar, if there is one, of an ABI this geex loads.
  defp loadable(language) do
    case Installed.grammar(language) do
      %{"dir" => dir, "abi" => abi} when abi in @abi -> {:ok, dir}
      %{} = manifest -> {:error, {:abi, manifest["abi"]}}
      nil -> {:error, {:unknown_language, language}}
    end
  end

  # Compiled grammars are kept in `$XDG_CACHE_HOME/geex/wasm` (ADR-0040 §8), so a later start
  # loads them in a few ms instead of compiling them again. Off under test (`wasm_cache`).
  defp load_grammar(wasm, name, scm) do
    opts = if cache_dir = cache_dir(), do: [cache_dir: cache_dir], else: []

    case TreeSitterWasm.load_grammar(wasm, name, scm, opts) do
      {:error, message} when is_binary(message) -> {:error, {:engine, message}}
      result -> result
    end
  end

  @doc "Where compiled grammars are cached, or `nil` when the cache is off."
  @spec cache_dir() :: Path.t() | nil
  def cache_dir do
    if Application.get_env(:geex, :wasm_cache, true) do
      case System.get_env("XDG_CACHE_HOME") do
        empty when empty in [nil, ""] -> Path.expand("~/.cache/geex/wasm")
        dir -> Path.join([dir, "geex", "wasm"])
      end
    end
  end
end
