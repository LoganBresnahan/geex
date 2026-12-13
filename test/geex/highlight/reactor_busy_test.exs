defmodule Geex.Highlight.ReactorBusyTest do
  # A grammar reads one text at a time, so a session that comes back with thirty files of one
  # language has them wait for each other (ADR-0059 §7). What of that a file's own colours wait
  # for, and for how long. Not async: the parser is everyone's (`Geex.BusyParser`).
  use ExUnit.Case, async: false

  alias Geex.{Buffer, BusyParser, Command}
  alias Geex.Command.Meta
  alias Geex.Commands.Insert
  alias Geex.Highlight.{Grammars, Reactor}

  @markdown "a *b*\n\n```json\n[1]\n```\n"
  @all [{0, 1_000}]

  setup do
    for language <- ["json", "markdown", "markdown_inline"],
        do: {:ok, _} = Grammars.handle(language)

    :ok
  end

  # A reactor that tells this process when a frame can draw more, and its buffer.
  defp start(text, language, opts) do
    id = make_ref()
    buf = start_supervised!({Buffer, text: text}, id: {:buffer, id})
    opts = [buffer: buf, language: language] ++ opts
    reactor = start_supervised!({Reactor, opts}, id: {:reactor, id})
    Reactor.subscribe(reactor)
    {buf, reactor}
  end

  defp insert(buf, line, text) do
    {:ok, cmd} = Insert.parse(%{line: line, col: 0, text: text})
    {:ok, _} = Buffer.dispatch(buf, Command.put_meta(cmd, Meta.human()))
  end

  # The numbers JSON finds in what a frame shows.
  defp numbers(reactor) do
    %{inner: inner} = Reactor.render(reactor, @all)
    for %{spans: spans} <- inner, %{capture: "number"} = span <- spans, do: span.start_byte
  end

  defp passes(reactor), do: :sys.get_state(reactor).pass_counter

  test "a file waits its turn, however long that is, and its own time begins then" do
    started = BusyParser.during(fn _ -> start("[1]", "json", timeout_ms: 5) end)
    {buf, reactor} = started
    assert_receive {:geex_highlights, ^buf, 0}
    assert %{spans: [%{capture: "number"}]} = Reactor.render(reactor, @all)
  end

  describe "a language inside whose parser is at another file" do
    # Its colours all there, and a frame that waits for nothing.
    defp shown(text \\ @markdown, opts \\ []) do
      {buf, reactor} = start(text, "markdown", [fill_ms: 0, wait_ms: 5] ++ opts)
      Geex.Wait.until(fn -> Reactor.render(reactor, @all) end)
      Geex.Wait.until(fn -> numbers(reactor) == [16] end)
      Geex.Wait.until(fn -> :sys.get_state(reactor).in_flight == nil end)
      flush(buf)
      {buf, reactor}
    end

    defp flush(buf) do
      receive do
        {:geex_highlights, ^buf, _} -> flush(buf)
      after
        0 -> :ok
      end
    end

    test "keeps the file's own changes waiting a moment only, and is read when it has its turn" do
      {buf, reactor} =
        BusyParser.during(&shown/0, fn {buf, reactor} ->
          # A block that wasn't there, and what is typed while it isn't read yet.
          insert(buf, 0, "```json\n[2]\n```\n")
          assert_receive {:geex_highlights, ^buf, 1}
          assert numbers(reactor) == [32]
          insert(buf, 0, "# b\n")
          assert_receive {:geex_highlights, ^buf, 2}
          assert %{spans: [%{start_byte: 0} | _]} = Reactor.render(reactor, @all)
          assert numbers(reactor) == [36]
          {buf, reactor}
        end)

      assert_receive {:geex_highlights, ^buf, 2}
      assert numbers(reactor) == [13, 36]
    end

    test "is tried again and again, and no frame is drawn for that" do
      {buf, reactor} =
        BusyParser.during(&shown/0, fn {buf, reactor} ->
          insert(buf, 0, "```json\n[2]\n```\n")
          assert_receive {:geex_highlights, ^buf, 1}
          assert numbers(reactor) == [32]
          tried = passes(reactor)
          Geex.Wait.until(fn -> passes(reactor) > tried + 3 end)
          refute_received {:geex_highlights, ^buf, _}
          {buf, reactor}
        end)

      assert_receive {:geex_highlights, ^buf, 1}
      assert numbers(reactor) == [9, 32]
    end

    test "keeps its colours when the text is read from nothing for a syntax error in it" do
      wrong = String.replace(@markdown, "[1]", "[1,")

      {buf, reactor} =
        BusyParser.during(fn -> shown(wrong, settle_ms: 5) end, fn {buf, reactor} ->
          insert(buf, 0, "# b\n")
          assert_receive {:geex_highlights, ^buf, 1}
          tried = passes(reactor)
          Geex.Wait.until(fn -> passes(reactor) > tried + 3 end)
          assert numbers(reactor) == [20]
          refute_received {:geex_highlights, ^buf, _}
          {buf, reactor}
        end)

      # With its turn it is, and that was the last time.
      assert_receive {:geex_highlights, ^buf, 1}
      assert numbers(reactor) == [20]
      assert :sys.get_state(reactor).settle == nil
    end

    # They may be the old one's.
    test "but not when a grammar was installed or replaced" do
      {buf, reactor} =
        BusyParser.during(&shown/0, fn {buf, reactor} ->
          Reactor.refresh(reactor)
          assert_receive {:geex_highlights, ^buf, 0}
          assert numbers(reactor) == []
          {buf, reactor}
        end)

      assert_receive {:geex_highlights, ^buf, 0}
      assert numbers(reactor) == [16]
    end

    test "and a change goes before that reading" do
      prepare = fn ->
        {buf, reactor} = start(@markdown, "markdown", fill_ms: 0, wait_ms: 20)
        Geex.Wait.until(fn -> Reactor.await(reactor, 0) end)
        flush(buf)
        {buf, reactor}
      end

      BusyParser.during(prepare, fn {buf, reactor} ->
        # A fill waits for the parser when the reading falls due, and then a change comes.
        assert numbers(reactor) == []
        send(reactor, {:settle, 0})
        insert(buf, 0, "# b\n")
        assert_receive {:geex_highlights, ^buf, 1}
      end)
    end

    test "keeps no frame waiting" do
      {_buf, reactor} =
        BusyParser.during(
          fn ->
            {buf, reactor} = start(@markdown, "markdown", fill_ms: 10, wait_ms: 5)
            Geex.Wait.until(fn -> :sys.get_state(reactor).in_flight == nil end)
            {buf, reactor}
          end,
          fn {buf, reactor} ->
            assert numbers(reactor) == []
            {buf, reactor}
          end
        )

      Geex.Wait.until(fn -> numbers(reactor) == [16] end)
    end
  end
end
