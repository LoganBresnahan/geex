defmodule Geex.Highlight do
  @moduledoc """
  Syntax highlighting — geex's **host-in capability**
  ([ADR-0021](../../doc/adr/0021-capability-connections.md) /
  [ADR-0023](../../doc/adr/0023-theming-and-extension-loading.md)).

  Unlike LSP (a *connect-out* network capability), highlighting is an **engine
  hosted in geex's VM**: the native tree-sitter runtime that loads portable
  grammar `.wasm` (`TreeSitterWasm`). This module is the single seam where
  geex's world touches that engine; it produces `Geex.Highlight.Span`s — capture
  spans — and knows nothing about colour. Mapping captures → colour is the
  theme's job ([ADR-0023](../../doc/adr/0023-theming-and-extension-loading.md)).

  The compiled grammar is cached per language (`Geex.Highlight.Grammars`), and a text that is
  read is kept as its syntax tree (`Geex.Highlight.Syntax`,
  [ADR-0059](../../doc/adr/0059-keep-the-syntax-tree.md)); every parse and look-up
  has a limit, so a pathological text can't keep a core at it.
  *When* highlighting runs, after each change and off the command path, is the
  reactor's job (`Geex.Highlight.Reactor`,
  [ADR-0022](../../doc/adr/0022-capability-reactor.md)).
  """

  alias Geex.Highlight.{Grammars, Layers, Syntax}

  # Generous: it only guards against pathological input.
  @default_timeout_ms 5_000

  @doc """
  What is highlighted in `text`, read as `language` (a grammar's name, e.g. `"elixir"`): the
  syntax spans of its own language, the languages inside it, and the ranges under geex's
  TypeScript query's captures (ADR-0056 §3), which aren't syntax and are in neither
  (`t:Geex.Highlight.Layers.found/0`). For a text read once: an editor's buffer is kept read by its
  reactor.

  The text has `timeout_ms` to be read in (default #{@default_timeout_ms} ms), and so has the look-up.
  A stretch of another language has a second or so (`Geex.Highlight.Syntax.read/4`).

  Returns `{:ok, found}` or `{:error, reason}`:

    * `{:unknown_language, name}` — no grammar for it
    * `{:abi, version}` — its grammar is built for an ABI this geex doesn't load
    * `{:grammar_read, posix}` — grammar files unreadable
    * `:timeout` — reading it, or the look-up, took longer than that
    * `{:engine, message}` — the engine rejected the grammar/query (never a crash)
  """
  @spec overlay(String.t(), String.t(), non_neg_integer()) ::
          {:ok, Layers.found()} | {:error, term()}
  def overlay(text, language, timeout_ms \\ @default_timeout_ms)
      when is_binary(text) and is_binary(language) and is_integer(timeout_ms) and timeout_ms >= 0 do
    all = [{0, byte_size(text)}]

    with {:ok, syntax} <- Syntax.read(text, language, all, timeout_ms: timeout_ms),
         do: Syntax.window(syntax, all, timeout_ms)
  end

  @doc """
  The language for a file path, from the grammars there are (`Geex.Installed`: their manifests'
  file names and endings, ADR-0040 §4), or `:error` if geex has no grammar for it, or has one
  built for an ABI it doesn't load. The reactor uses this to pick a language; the
  `mix geex.highlight` task uses it too.
  """
  @spec language_for_path(String.t()) :: {:ok, String.t()} | :error
  def language_for_path(path) when is_binary(path) do
    case grammar_status(path) do
      {:ok, lang} -> {:ok, lang}
      _ -> :error
    end
  end

  @doc """
  What geex can do for a file's highlighting:

    * `{:ok, lang}` — a grammar is here and loads;
    * `{:needs_update, display}` — the grammar here is built for a tree-sitter ABI this geex
      doesn't load: plain text, and the catalog's build is the fix (ADR-0040 §5);
    * `{:available, display}` — none here, but the catalog has one;
    * `:none`.
  """
  @spec grammar_status(String.t()) ::
          {:ok, String.t()} | {:needs_update, String.t()} | {:available, String.t()} | :none
  def grammar_status(path) when is_binary(path) do
    case Geex.Installed.for_path(path) do
      %{"name" => lang} = manifest ->
        abi = manifest["abi"]

        if is_integer(abi) and abi in Grammars.abi(),
          do: {:ok, lang},
          else:
            {:needs_update,
             if(is_binary(manifest["display"]), do: manifest["display"], else: lang)}

      nil ->
        case Geex.Catalog.for_path(path) do
          %{"display" => display} -> {:available, display}
          nil -> :none
        end
    end
  end
end
