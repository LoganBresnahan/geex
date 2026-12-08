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

  The compiled grammar is cached per language (`Geex.Highlight.Grammars`); the
  parse is bounded by a deadline so a pathological buffer can't pin a scheduler.
  *When* highlighting fires — debounced, async, viewport-first off the command
  stream — is the reactor's job
  ([ADR-0022](../../doc/adr/0022-capability-reactor.md)), built as its own slice;
  this is the function the reactor will call.
  """

  alias Geex.Highlight.{Grammars, Ranges, Span, TypeScript}

  # Generous default parse deadline; only guards against pathological input.
  @default_timeout_ms 5_000

  @doc """
  Capture spans for `text` in `language` (a grammar's name, e.g. `"elixir"`),
  bounding the parse to `timeout_ms` (default #{@default_timeout_ms} ms).

  The syntax spans only: the `typescript` captures of geex's own query (ADR-0056) aren't syntax
  and are left out, so nothing that colours by capture draws them.

  Returns `{:ok, [Span.t()]}` or `{:error, reason}`:

    * `{:unknown_language, name}` — no grammar for it
    * `{:abi, version}` — its grammar is built for an ABI this geex doesn't load
    * `{:grammar_read, posix}` — grammar files unreadable
    * `:timeout` — the parse exceeded the deadline
    * `{:engine, message}` — the engine rejected the grammar/query (never a crash)
  """
  @spec spans(String.t(), String.t(), non_neg_integer()) ::
          {:ok, [Span.t()]} | {:error, term()}
  def spans(text, language, timeout_ms \\ @default_timeout_ms)
      when is_binary(text) and is_binary(language) and is_integer(timeout_ms) and timeout_ms >= 0 do
    with {:ok, %{spans: spans}} <- overlay(text, language, timeout_ms), do: {:ok, spans}
  end

  @doc """
  What the highlight pass keeps for `text` in `language`: the syntax spans (`spans/3`'s) and the
  ranges under geex's TypeScript query's captures (ADR-0056 §3), merged by
  `Geex.Highlight.Ranges.merge/2` (sorted, none overlapping, a same-line gap of spaces or tabs
  joined). `ranges` is `[]` for a grammar geex keeps no such query for. Errors as `spans/3`'s.
  """
  @spec overlay(String.t(), String.t(), non_neg_integer()) ::
          {:ok, %{spans: [Span.t()], ranges: [Ranges.range()]}} | {:error, term()}
  def overlay(text, language, timeout_ms \\ @default_timeout_ms)
      when is_binary(text) and is_binary(language) and is_integer(timeout_ms) and timeout_ms >= 0 do
    with {:ok, grammar} <- Grammars.handle(language),
         {:ok, raw} <- engine_highlight(grammar, text, timeout_ms) do
      ts = TypeScript.capture()

      {marked, syntax} = Enum.split_with(raw, fn {_s, _e, capture} -> capture == ts end)
      spans = for {s, e, c} <- syntax, do: %Span{start_byte: s, end_byte: e, capture: c}
      ranges = Ranges.merge(for({s, e, _} <- marked, do: {s, e}), text)

      {:ok, %{spans: spans, ranges: ranges}}
    end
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

  defp engine_highlight(grammar, text, timeout_ms) do
    case TreeSitterWasm.highlight(grammar, text, timeout_ms) do
      {:ok, raw} -> {:ok, raw}
      {:error, :timeout} -> {:error, :timeout}
      # Normalize the engine's human-readable string into a tagged reason.
      {:error, message} when is_binary(message) -> {:error, {:engine, message}}
    end
  end
end
