defmodule Geex.Highlight.GrammarsCacheTest do
  # Where compiled grammars are cached, on disk (ADR-0040 §8) and in memory. Changes the app env,
  # XDG_CACHE_HOME and an installed grammar, so not async.
  use ExUnit.Case, async: false

  alias Geex.Highlight.Grammars
  alias Geex.Installed

  setup do
    xdg = System.get_env("XDG_CACHE_HOME")

    on_exit(fn ->
      Application.put_env(:geex, :wasm_cache, false)
      if xdg, do: System.put_env("XDG_CACHE_HOME", xdg), else: System.delete_env("XDG_CACHE_HOME")
    end)
  end

  test "off under test; otherwise $XDG_CACHE_HOME/geex/wasm, or ~/.cache/geex/wasm" do
    assert Grammars.cache_dir() == nil

    Application.put_env(:geex, :wasm_cache, true)
    System.put_env("XDG_CACHE_HOME", "/somewhere/cache")
    assert Grammars.cache_dir() == "/somewhere/cache/geex/wasm"

    System.put_env("XDG_CACHE_HOME", "")
    assert Grammars.cache_dir() == Path.expand("~/.cache/geex/wasm")
  end

  describe "in memory" do
    setup do
      path = Path.join(Installed.dir(:grammar, "json"), "parser.wasm")
      wasm = File.read!(path)
      Grammars.forget("json")

      on_exit(fn ->
        File.write!(path, wasm)
        Grammars.forget("json")
      end)

      %{path: path, wasm: wasm}
    end

    # As files of one language opened together do. A tree by one of them is no use to a parse with
    # another, so each file's first edit read all of it again.
    test "of two processes that compile a grammar at once, both get the first one's" do
      tasks = for _ <- 1..4, do: Task.async(fn -> Grammars.handle("json") end)
      [{:ok, _} = first | others] = Task.await_many(tasks, :infinity)
      assert others == [first, first, first]
      assert Grammars.handle("json") == first
    end

    test "one the engine rejects isn't loaded again, until it is installed again", context do
      File.write!(context.path, "no wasm")
      assert {:error, {:engine, _}} = rejected = Grammars.handle("json")

      File.write!(context.path, context.wasm)
      assert Grammars.handle("json") == rejected
      assert Grammars.handle("json", compile: false) == rejected

      Grammars.forget("json")
      assert {:ok, _} = Grammars.handle("json")
    end

    # A code block in a Markdown file can name any language. Said to be uncompiled, each would have
    # been read for once more.
    test "one there is no grammar for is no matter of compiling" do
      for opts <- [[], [compile: false]],
          do: assert(Grammars.handle("nobody", opts) == {:error, {:unknown_language, "nobody"}})
    end

    test "one whose files can't be read is tried again", context do
      File.rm!(context.path)
      assert Grammars.handle("json") == {:error, {:grammar_read, :enoent}}
      File.write!(context.path, context.wasm)
      assert {:ok, _} = Grammars.handle("json")
    end
  end
end
