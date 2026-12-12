defmodule Geex.Loop.EditsPane do
  @moduledoc """
  The edits pane's content ([ADR-0034](../../../doc/adr/0034-panes-tree-edits-hold.md) §6), as
  values: which entries it lists, and each visible row as text. `Geex.Loop` reads the entries
  (`entries/3`, which names files by the home directory and puts times in the local zone), and
  `Geex.Loop.Frame` draws them with the rest, which is pure.

  Entries, top to bottom: one **disk is newer** row per open buffer that is behind, then this
  run's `Geex.Edits` rows newest first, then an **earlier** divider and the rows kept from earlier
  runs (the newest 500), each dated. Only files under `root` are listed (all of them when `root`
  is `nil`). A row reads `file  who  HH:MM`: the file relative to `root`, who wrote it
  (`claude-code/7ccbf3d1`, the status-line author's form; `you`; or `outside`), and when geex
  learned of it (`Oct 17 14:46` for an earlier run's).
  """

  alias Geex.Width

  @earlier_max 500

  @type entry :: %{
          kind: :behind | :edit | :earlier,
          path: String.t() | nil,
          name: String.t(),
          who: String.t(),
          time: String.t(),
          row: map() | nil
        }

  @doc """
  The entries for `buffers` (`Geex.Session.buffers/0`) and `rows` (`Geex.Edits.rows/0`).

      iex> at = ~N[2026-10-15 17:21:00]
      iex> rows = [%{path: "/r/lib/a.ex", who: :you, at: at, sha256: nil, tool_use: nil},
      ...>         %{path: "/elsewhere/b.ex", who: :outside, at: at, sha256: "x", tool_use: nil}]
      iex> [e] = Geex.Loop.EditsPane.entries([], rows, "/r")
      iex> {e.kind, e.name, e.who, e.time}
      {:edit, "lib/a.ex", "you", "17:21"}
      iex> earlier = %{path: "/r/b.ex", who: :you, at: ~N[2026-10-14 09:05:00], sha256: nil, tool_use: nil, earlier: true}
      iex> Geex.Loop.EditsPane.entries([], [hd(rows), earlier], "/r") |> Enum.map(&{&1.kind, &1.time})
      [{:edit, "17:21"}, {:earlier, ""}, {:edit, "Oct 14 09:05"}]
  """
  @spec entries([map()], [map()], String.t() | nil) :: [entry()]
  def entries(buffers, rows, root) do
    behind =
      for %{path: path, behind: %{at: at}} <- buffers, is_binary(path), under?(path, root) do
        %{
          kind: :behind,
          path: path,
          name: relative(path, root),
          who: "disk is newer",
          time: hhmm(local(at)),
          row: nil
        }
      end

    {earlier, now} =
      rows |> Enum.filter(&under?(&1.path, root)) |> Enum.split_with(&Map.get(&1, :earlier))

    divider = %{kind: :earlier, path: nil, name: "", who: "", time: "", row: nil}

    earlier =
      case Enum.take(earlier, @earlier_max) do
        [] -> []
        rows -> [divider | Enum.map(rows, &entry(&1, dated(&1.at), root))]
      end

    behind ++ Enum.map(now, &entry(&1, hhmm(&1.at), root)) ++ earlier
  end

  defp entry(r, time, root) do
    name = relative(r.path, root)
    %{kind: :edit, path: r.path, name: name, who: who(r.who), time: time, row: r}
  end

  @doc """
  The `n` rows to show in a pane `w` columns wide, from entry `start` (by default scrolled so
  entry `sel` is visible): `[{text, entry, selected?}]`. The selected row starts with `▸` when
  `focused?`.

      iex> e = %{kind: :edit, path: "/r/lib/a.ex", name: "lib/a.ex", who: "you", time: "17:21", row: nil}
      iex> [{text, ^e, true}] = Geex.Loop.EditsPane.lines([e], 30, 5, 0, true)
      iex> text
      "▸ lib/a.ex  you         17:21"
  """
  @spec lines(
          [entry()],
          non_neg_integer(),
          non_neg_integer(),
          integer(),
          boolean(),
          non_neg_integer() | nil
        ) ::
          [{String.t(), entry(), boolean()}]
  def lines(entries, w, n, sel, focused?, start \\ nil) do
    {name_w, who_w} = widths(entries, w)
    start = start || sel |> Kernel.-(n - 1) |> max(0) |> min(max(length(entries) - n, 0))

    entries
    |> Enum.with_index()
    |> Enum.slice(start, max(n, 0))
    |> Enum.map(fn
      # The rows below it are from earlier runs. Never selected: the keys step over it.
      {%{kind: :earlier} = entry, _i} ->
        {Width.clip("  ── earlier " <> String.duplicate("─", w), w), entry, false}

      {entry, i} ->
        selected? = i == sel
        marker = if selected? and focused?, do: "▸ ", else: "  "
        left = marker <> fit(entry.name, name_w) <> "  " <> fit(entry.who, who_w)
        pad = max(w - Width.string(left) - Width.string(entry.time) - 1, 1)
        {left <> String.duplicate(" ", pad) <> entry.time, entry, selected?}
    end)
  end

  @doc """
  Where the who column is in `lines/6`'s rows: `{column, width}`, in display columns, so a row's
  writer can be drawn in its own colour (2026-11-13).

      iex> e = %{kind: :edit, path: "/r/lib/a.ex", name: "lib/a.ex", who: "you", time: "17:21", row: nil}
      iex> Geex.Loop.EditsPane.who_at([e], 30)
      {12, 3}
  """
  @spec who_at([entry()], non_neg_integer()) :: {non_neg_integer(), non_neg_integer()}
  def who_at(entries, w) do
    {name_w, who_w} = widths(entries, w)
    {2 + name_w + 2, who_w}
  end

  # The name column's width and the who column's (display columns: a wide character in a name
  # takes two, BUG-42).
  defp widths(entries, w) do
    name_w =
      entries |> Enum.map(&Width.string(&1.name)) |> Enum.max(fn -> 0 end) |> min(div(w, 2))

    who_w = entries |> Enum.map(&Width.string(&1.who)) |> Enum.max(fn -> 0 end) |> min(36)
    {name_w, who_w}
  end

  @doc "`path` relative to `root` when under it; else `~`-relative, or as is."
  @spec relative(String.t(), String.t() | nil) :: String.t()
  def relative(path, root) do
    cond do
      is_binary(root) and under?(path, root) ->
        Path.relative_to(path, root)

      String.starts_with?(path, System.user_home!() <> "/") ->
        "~/" <> Path.relative_to(path, System.user_home!())

      true ->
        path
    end
  end

  defp under?(_path, nil), do: true
  defp under?(path, root), do: String.starts_with?(path, String.trim_trailing(root, "/") <> "/")

  defp who(:you), do: "you"
  defp who(:outside), do: "outside"

  defp who({:agent, %{harness: harness, session: session} = who}),
    do:
      harness <>
        "/" <>
        Geex.Text.slice(session, 0, 8) <>
        if(who[:user_modified], do: ", edited by you", else: "") <>
        if(Geex.Attest.while?(who), do: " (while #{who.during})", else: "")

  # Pad, or cut with an ellipsis, to exactly `w` columns.
  defp fit(text, w) do
    text = if Width.string(text) > w, do: Width.clip(text, w - 1) <> "…", else: text
    Width.pad(text, w)
  end

  defp hhmm(%NaiveDateTime{} = at), do: Calendar.strftime(at, "%H:%M")
  defp dated(%NaiveDateTime{} = at), do: Calendar.strftime(at, "%b %d %H:%M")

  # A UTC time (the buffer's behind mark) as local wall-clock time.
  defp local(%DateTime{} = at) do
    at
    |> DateTime.to_naive()
    |> NaiveDateTime.to_erl()
    |> :calendar.universal_time_to_local_time()
    |> NaiveDateTime.from_erl!()
  end
end
