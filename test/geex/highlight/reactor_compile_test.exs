defmodule Geex.Highlight.ReactorCompileTest do
  # A highlighter that comes to a language inside a file whose grammar isn't compiled yet, which
  # takes 100 ms or more (ADR-0059 §4). Neither a frame nor the file's own colours wait for that.
  # It forgets compiled grammars, so not async.
  use ExUnit.Case, async: false

  alias Geex.{Buffer, Command}
  alias Geex.Highlight.{Grammars, Reactor}

  @text "```json\n[1]\n```\n"

  setup do
    {:ok, _} = Grammars.handle("json")
    buf = start_supervised!({Buffer, text: @text})
    reactor = start_supervised!({Reactor, buffer: buf, language: "markdown"})
    Reactor.subscribe(reactor)
    Geex.Wait.until(fn -> passes(reactor) == {1, nil} end, "the first pass never landed")
    Grammars.forget("json")
    %{buf: buf, reactor: reactor}
  end

  # How many passes and fills there were, and what is running.
  defp passes(reactor) do
    %{pass_counter: n, in_flight: running, overlay: %{pass: pass}} = :sys.get_state(reactor)
    if pass, do: {n, running}
  end

  defp layers(reactor), do: length(Reactor.render(reactor, [{0, byte_size(@text)}]).inner)

  defp drain do
    receive do
      {:geex_highlights, _, _} -> drain()
    after
      0 -> :ok
    end
  end

  test "a frame goes without it, and is told once it is read", %{buf: buf, reactor: reactor} do
    drain()
    assert layers(reactor) == 0
    assert_receive {:geex_highlights, ^buf, 0}
    assert layers(reactor) == 1
    assert {:ok, _} = Grammars.handle("json", compile: false)
  end

  test "the pass after an edit lands without it, and a fill reads it", context do
    %{buf: buf, reactor: reactor} = context
    assert layers(reactor) == 0
    Geex.Wait.until(fn -> passes(reactor) == {2, nil} end, "the fill never landed")
    assert layers(reactor) == 1
    Grammars.forget("json")

    {:ok, cmd} = Geex.Commands.Insert.parse(%{line: 1, col: 1, text: "2, "})
    {:ok, _} = Buffer.dispatch(buf, Command.put_meta(cmd, Command.Meta.human()))
    {:ok, _} = Reactor.await(reactor, 1)
    Geex.Wait.until(fn -> passes(reactor) == {4, nil} end, "there was no fill after the pass")
    assert layers(reactor) == 1
  end

  # A text with a syntax error is read from nothing once it is left alone, and lands that only if
  # all of it was read.
  test "one whose grammar can't be read doesn't have the text read for ever" do
    wasm = Path.join(Geex.Installed.dir(:grammar, "json"), "parser.wasm")
    File.rename!(wasm, wasm <> ".away")
    on_exit(fn -> File.rename!(wasm <> ".away", wasm) end)
    {:ok, _} = Grammars.handle("elixir")

    buf = start_supervised!({Buffer, text: @text <> "```elixir\ndef a(\n```\n"}, id: :wrong)
    opts = [buffer: buf, language: "markdown", settle_ms: 5]
    reactor = start_supervised!({Reactor, opts}, id: :settles)
    {:ok, _} = Reactor.await(reactor, 0)
    Reactor.render(reactor, [{0, 100}])
    Geex.Wait.until(fn -> passes(reactor) == {2, nil} end, "the fill never landed")

    {:ok, cmd} = Geex.Commands.Insert.parse(%{line: 4, col: 5, text: "b"})
    {:ok, _} = Buffer.dispatch(buf, Command.put_meta(cmd, Command.Meta.human()))
    # The pass after the edit, the fill that tries the grammar, and the pass that settles it.
    settled? = fn -> passes(reactor) == {5, nil} and :sys.get_state(reactor).settle == nil end
    Geex.Wait.until(settled?, "it was read again and again")
  end
end
