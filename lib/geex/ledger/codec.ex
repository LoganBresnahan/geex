defmodule Geex.Ledger.Codec do
  @moduledoc """
  The durable ledger's line format (ADR-0033 §2): one history transition per JSON line.

  An entry, in memory:

    * `{:open, %{path, base, geex, at}}` — the first line: the base text the history starts from
    * `{:cmd, command}` — a dispatched command
    * `{:group, commands, baseline}` / `{:gap, commands, baseline}` — an atomic group, or the
      group reopening recorded for a disk change made while geex was closed. `baseline` is
      `:none` (no re-sync), `:result` (disk equals the text after the group), or the disk text
      itself (a merge that left the buffer dirty)
    * `:undo` / `:redo`
    * `{:attest, group, actor}` — an attestation took effect
    * `{:sync, sha256}` — disk now matches the buffer; the sha256 of the bytes written
    * `{:rename, path}`
    * `{:close, %{text_sha256, synced_sha256}}` — a clean close
    * `{:checkpoint, %{path, text, blame, synced, next_group, geex}}` — a compacted ledger's
      first line, in place of `open`: the text with who wrote each line, the disk text it was
      synced with (`nil` when the same), and the next reconcile group id (ADR-0033 §6)

  On disk every line is `{"v": 1, "t": <type>, "at": <ISO-8601>, …}`. Commands are values
  (ADR-0002/0004): `args` are the struct's field-spec fields, and decoding goes through the
  command's real `parse/1`. A string that isn't valid UTF-8 (a file's raw bytes can be
  anything) is stored as `{"$b64": …}` so every byte survives; a file's name, which can be any
  bytes too, as `path/1` says. Pure.

  A ledger is a file, and a damaged line can be any JSON. `decode/1` checks every value as it
  reads it: a line `encode/2` wouldn't write is an error, where replay stops
  (`Geex.Ledger.Restore`) and the file still opens. It never raises, and never puts a value of
  another type in the history, for something that reads it later to raise on (BUG-47).
  """

  alias Geex.Command
  alias Geex.Command.Meta
  alias Geex.Commands.{Delete, Edit, Insert, Replace}

  @version 1

  @commands Map.new([Insert, Delete, Replace, Edit], &{Atom.to_string(&1.__command__().name), &1})

  # A revert's scope by name: `mix geex.ledger` loads little besides this module, so the atoms are
  # its own, not whatever happens to exist.
  @scopes %{"hunk" => :hunk, "call" => :call}

  @agent_keys %{
    "harness" => :harness,
    "session" => :session,
    "turn" => :turn,
    "tool_use" => :tool_use,
    "user_modified" => :user_modified,
    "during" => :during,
    "program" => :program
  }
  @type baseline :: :none | :result | String.t()
  @type entry ::
          {:open, map()}
          | {:cmd, struct()}
          | {:group | :gap, [struct()], baseline()}
          | :undo
          | :redo
          | {:attest, pos_integer(), Meta.actor()}
          | {:sync, String.t()}
          | {:rename, String.t()}
          | {:close, map()}
          | {:checkpoint, map()}

  @doc "One ledger line for `entry`, stamped `at`, ending in a newline."
  @spec encode(entry(), DateTime.t()) :: String.t()
  def encode(entry, %DateTime{} = at) do
    entry
    |> fields()
    |> Map.merge(%{"v" => @version, "at" => DateTime.to_iso8601(at)})
    |> JSON.encode!()
    |> Kernel.<>("\n")
  end

  @doc """
  Decode one ledger line (without its newline). `{:error, reason}` for anything that isn't a
  version-1 entry this geex knows.
  """
  @spec decode(String.t()) :: {:ok, entry()} | {:error, String.t()}
  def decode(line) when is_binary(line) do
    case JSON.decode(line) do
      {:ok, %{"v" => @version, "t" => type} = map} -> entry(type, map)
      {:ok, %{"v" => v}} -> {:error, "unsupported ledger version #{inspect(v)}"}
      {:ok, _} -> {:error, "not a ledger entry"}
      {:error, _} -> {:error, "malformed JSON"}
    end
  end

  # --- encode ---

  defp fields({:open, %{path: path, base: base, geex: geex}}),
    do: Map.merge(path(path), %{"t" => "open", "base" => text(base), "geex" => geex})

  defp fields({:cmd, command}), do: %{"t" => "cmd", "cmd" => command_json(command)}

  defp fields({kind, commands, baseline}) when kind in [:group, :gap] do
    %{
      "t" => Atom.to_string(kind),
      "cmds" => Enum.map(commands, &command_json/1),
      "baseline" => baseline_json(baseline)
    }
  end

  defp fields(:undo), do: %{"t" => "undo"}
  defp fields(:redo), do: %{"t" => "redo"}

  defp fields({:attest, group, actor}),
    do: %{"t" => "attest", "group" => group, "actor" => actor_json(actor)}

  defp fields({:sync, sha256}), do: %{"t" => "sync", "sha256" => sha256}
  defp fields({:rename, path}), do: Map.put(path(path), "t", "rename")

  defp fields({:close, %{text_sha256: text, synced_sha256: synced}}),
    do: %{"t" => "close", "text_sha256" => text, "synced_sha256" => synced}

  defp fields({:checkpoint, c}) do
    Map.merge(path(c.path), %{
      "t" => "checkpoint",
      "text" => text(c.text),
      "blame" => Enum.map(c.blame, &writer_json/1),
      "synced" => if(c.synced == c.text, do: nil, else: text(c.synced)),
      "next_group" => c.next_group,
      "geex" => c.geex
    })
  end

  defp writer_json(nil), do: nil
  defp writer_json({actor, group}), do: %{"actor" => actor_json(actor), "group" => group}

  defp command_json(%module{} = command) do
    names = Enum.map(module.__fields__(), & &1.name)

    %{
      "name" => Atom.to_string(module.__command__().name),
      "args" => command |> Map.take(names) |> json_safe(),
      "meta" => meta_json(command.meta)
    }
  end

  defp meta_json(%Meta{} = meta) do
    %{
      "actor" => actor_json(meta.actor),
      "at" => meta.at && DateTime.to_iso8601(meta.at),
      "prompt_hash" => meta.prompt_hash,
      "origin" => meta.origin && %{"turn_id" => meta.origin.turn_id, "seq" => meta.origin.seq},
      "reconcile" =>
        meta.reconcile && Map.new(meta.reconcile, fn {k, v} -> {Atom.to_string(k), v} end),
      "reverts" =>
        meta.reverts &&
          %{"group" => meta.reverts.group, "scope" => Atom.to_string(meta.reverts.scope)}
    }
    # The undo step (ADR-0031's 2026-11-12 amendment), written only when there is one, so a
    # command applied alone reads as it always did.
    |> then(&if(meta.step, do: Map.put(&1, "step", meta.step), else: &1))
  end

  defp actor_json(:human), do: "human"
  defp actor_json(:external), do: "external"
  defp actor_json({:llm, model}), do: %{"llm" => model}
  defp actor_json({:extension, id}), do: %{"extension" => to_string(id)}

  defp actor_json({:agent, who}) when is_map(who),
    do: %{"agent" => Map.new(who, fn {k, v} -> {Atom.to_string(k), v} end)}

  defp baseline_json(:none), do: nil
  defp baseline_json(:result), do: "result"
  defp baseline_json(text) when is_binary(text), do: %{"text" => text(text)}

  @doc """
  The fields that say which file, any bytes as its name can be; `unpath/1` reads them back. A path
  that isn't UTF-8 is `path` as geex shows it, and its bytes in `path_b64`. geex 0.9 and before read
  `path` alone: they don't find that file by it, and go on with the rest. The kept session and the
  edits list write a path this way too.

      iex> Geex.Ledger.Codec.path("/é")
      %{"path" => "/é"}
      iex> Geex.Ledger.Codec.path(<<"/", 0xE9>>)
      %{"path" => "/\uFFFD", "path_b64" => "L+k="}
      iex> <<"/", 0xE9>> |> Geex.Ledger.Codec.path() |> Geex.Ledger.Codec.unpath()
      {:ok, <<"/", 0xE9>>}
  """
  @spec path(binary()) :: %{String.t() => String.t()}
  def path(path) do
    if String.valid?(path),
      do: %{"path" => path},
      else: %{"path" => String.replace_invalid(path), "path_b64" => Base.encode64(path)}
  end

  # A string as JSON can hold it, whatever its bytes; `untext/1` reads it back.
  defp text(binary) do
    if String.valid?(binary), do: binary, else: %{"$b64" => Base.encode64(binary)}
  end

  defp json_safe(binary) when is_binary(binary), do: text(binary)
  defp json_safe(list) when is_list(list), do: Enum.map(list, &json_safe/1)

  defp json_safe(map) when is_map(map),
    do: Map.new(map, fn {k, v} -> {to_string(k), json_safe(v)} end)

  defp json_safe(other), do: other

  # --- decode ---

  defp entry("open", %{"base" => base, "geex" => geex} = fields) when is_binary(geex) do
    with {:ok, path} <- unpath(fields),
         {:ok, base} <- untext(base),
         do: {:ok, {:open, %{path: path, base: base, geex: geex}}}
  end

  defp entry("cmd", %{"cmd" => cmd}) do
    with {:ok, command} <- command(cmd), do: {:ok, {:cmd, command}}
  end

  defp entry(kind, %{"cmds" => cmds, "baseline" => baseline}) when kind in ["group", "gap"] do
    with {:ok, commands} <- all(cmds, &command/1),
         {:ok, baseline} <- baseline(baseline) do
      {:ok, {String.to_existing_atom(kind), commands, baseline}}
    end
  end

  defp entry("undo", _), do: {:ok, :undo}
  defp entry("redo", _), do: {:ok, :redo}

  defp entry("attest", %{"group" => group, "actor" => actor})
       when is_integer(group) and group > 0 do
    with {:ok, actor} <- actor(actor), do: {:ok, {:attest, group, actor}}
  end

  defp entry("sync", %{"sha256" => sha}) when is_binary(sha), do: {:ok, {:sync, sha}}

  defp entry("rename", fields) do
    with {:ok, path} <- unpath(fields), do: {:ok, {:rename, path}}
  end

  defp entry("close", %{"text_sha256" => text, "synced_sha256" => synced})
       when is_binary(text) and is_binary(synced),
       do: {:ok, {:close, %{text_sha256: text, synced_sha256: synced}}}

  defp entry(
         "checkpoint",
         %{
           "text" => text,
           "blame" => blame,
           "next_group" => next,
           "geex" => geex
         } = c
       )
       when is_integer(next) and next > 0 and is_binary(geex) do
    with {:ok, path} <- unpath(c),
         {:ok, text} <- untext(text),
         {:ok, synced} <- if(c["synced"] == nil, do: {:ok, text}, else: untext(c["synced"])),
         {:ok, blame} <- all(blame, &writer/1) do
      {:ok,
       {:checkpoint,
        %{path: path, text: text, blame: blame, synced: synced, next_group: next, geex: geex}}}
    end
  end

  defp entry(type, _), do: {:error, "unknown or incomplete entry #{inspect(type)}"}

  defp writer(nil), do: {:ok, nil}

  defp writer(%{"actor" => actor, "group" => group}) do
    with {:ok, actor} <- actor(actor), {:ok, group} <- group(group), do: {:ok, {actor, group}}
  end

  defp writer(_), do: {:error, "malformed blame entry"}

  defp command(%{"name" => name, "args" => %{} = args, "meta" => meta})
       when not is_map_key(args, "$b64") do
    with {:ok, module} <- module(name),
         {:ok, args} <- unjson(args),
         {:ok, command} <- module.parse(args),
         {:ok, meta} <- meta(meta) do
      {:ok, Command.put_meta(command, meta)}
    end
  end

  defp command(_), do: {:error, "malformed command"}

  defp module(name) do
    case Map.fetch(@commands, name) do
      {:ok, module} -> {:ok, module}
      :error -> {:error, "unknown command #{inspect(name)}"}
    end
  end

  defp meta(%{"actor" => actor} = m) do
    with {:ok, actor} <- actor(actor),
         {:ok, at} <- datetime(m["at"]),
         {:ok, prompt_hash} <- string_or_nil(m["prompt_hash"]),
         {:ok, origin} <- origin(m["origin"]),
         {:ok, stamp} <- stamp(m["reconcile"]),
         {:ok, reverts} <- reverts(m["reverts"]),
         {:ok, step} <- step(m["step"]) do
      {:ok,
       %Meta{
         actor: actor,
         at: at,
         prompt_hash: prompt_hash,
         origin: origin,
         reconcile: stamp,
         reverts: reverts,
         step: step
       }}
    end
  end

  defp meta(_), do: {:error, "malformed meta"}
  defp step(nil), do: {:ok, nil}
  defp step(n) when is_integer(n) and n > 0, do: {:ok, n}
  defp step(_), do: {:error, "malformed step"}

  defp actor("human"), do: {:ok, :human}
  defp actor("external"), do: {:ok, :external}
  defp actor(%{"llm" => model}) when is_binary(model), do: {:ok, {:llm, model}}
  defp actor(%{"extension" => id}) when is_binary(id), do: {:ok, {:extension, id}}

  defp actor(%{"agent" => %{"harness" => _, "session" => _} = who}) do
    agent = for({k, v} <- who, key = @agent_keys[k], into: %{}, do: {key, v})

    if Enum.all?(agent, &agent_field?/1),
      do: {:ok, {:agent, while_kept(agent)}},
      else: {:error, "malformed agent"}
  end

  defp actor(other), do: {:error, "unknown actor #{inspect(other)}"}

  defp agent_field?({key, value}) when key in [:harness, :session], do: is_binary(value)
  defp agent_field?({:user_modified, value}), do: is_boolean(value)

  defp agent_field?({key, value}) when key in [:turn, :tool_use],
    do: match?({:ok, _}, string_or_nil(value))

  # A credit by time's, which `while_kept/1` reads.
  defp agent_field?({key, _value}) when key in [:during, :program], do: true

  # A credit by time stays one: a `during` that isn't a tool name (a damaged line) reads as
  # "unknown", never as absent, which would show it as authorship (ADR-0032's 2026-11-18
  # amendment). A `program` that isn't a string is dropped.
  defp while_kept(%{during: during} = agent) do
    agent = if Geex.Attest.tool?(during), do: agent, else: %{agent | during: "unknown"}
    if is_binary(agent[:program]), do: agent, else: Map.delete(agent, :program)
  end

  defp while_kept(agent), do: Map.delete(agent, :program)

  defp datetime(nil), do: {:ok, nil}

  defp datetime(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _offset} -> {:ok, dt}
      {:error, _} -> {:error, "bad timestamp"}
    end
  end

  defp datetime(_), do: {:error, "bad timestamp"}

  defp origin(nil), do: {:ok, nil}

  defp origin(%{"turn_id" => turn, "seq" => seq}) when is_binary(turn) and is_integer(seq),
    do: {:ok, %{turn_id: turn, seq: seq}}

  defp origin(_), do: {:error, "malformed origin"}

  defp stamp(nil), do: {:ok, nil}

  defp stamp(%{"group" => group, "before_sha256" => before, "sha256" => sha256} = map)
       when is_binary(before) and is_binary(sha256) do
    with {:ok, group} <- group(group),
         {:ok, before_lf} <- string_or_nil(map["before_sha256_lf"]),
         {:ok, chain} <- all(Map.get(map, "chain", []), &string_or_nil/1) do
      stamp = %{
        group: group,
        before_sha256: before,
        before_sha256_lf: before_lf,
        sha256: sha256
      }

      {:ok, if(is_map_key(map, "chain"), do: Map.put(stamp, :chain, chain), else: stamp)}
    end
  end

  defp stamp(_), do: {:error, "malformed reconcile stamp"}

  # A reconcile group's id, or none: a change that came through no group.
  defp group(nil), do: {:ok, nil}
  defp group(id) when is_integer(id) and id > 0, do: {:ok, id}
  defp group(_), do: {:error, "malformed group id"}

  defp string_or_nil(nil), do: {:ok, nil}
  defp string_or_nil(string) when is_binary(string), do: {:ok, string}
  defp string_or_nil(_), do: {:error, "expected a string"}

  defp reverts(nil), do: {:ok, nil}

  defp reverts(%{"group" => group, "scope" => scope})
       when is_integer(group) and group > 0 and is_map_key(@scopes, scope),
       do: {:ok, %{group: group, scope: @scopes[scope]}}

  defp reverts(_), do: {:error, "malformed reverts"}

  defp baseline(nil), do: {:ok, :none}
  defp baseline("result"), do: {:ok, :result}
  defp baseline(%{"text" => text}), do: untext(text)
  defp baseline(_), do: {:error, "malformed baseline"}

  @doc "The path in `fields` (`path/1`), or why there is none."
  @spec unpath(map()) :: {:ok, binary()} | {:error, String.t()}
  def unpath(%{"path" => path} = fields) when is_binary(path) do
    case fields do
      %{"path_b64" => b64} -> untext(%{"$b64" => b64})
      _utf8 -> {:ok, path}
    end
  end

  def unpath(_fields), do: {:error, "malformed path"}

  defp untext(binary) when is_binary(binary), do: {:ok, binary}

  defp untext(%{"$b64" => b64}) when is_binary(b64) do
    case Base.decode64(b64) do
      {:ok, binary} -> {:ok, binary}
      :error -> {:error, "bad base64"}
    end
  end

  defp untext(_), do: {:error, "malformed text"}

  defp unjson(%{"$b64" => _} = b64), do: untext(b64)
  defp unjson(binary) when is_binary(binary), do: {:ok, binary}
  defp unjson(list) when is_list(list), do: all(list, &unjson/1)

  defp unjson(map) when is_map(map) do
    with {:ok, pairs} <- all(Map.to_list(map), fn {k, v} -> wrap(k, unjson(v)) end),
         do: {:ok, Map.new(pairs)}
  end

  defp unjson(other), do: {:ok, other}

  defp wrap(k, {:ok, v}), do: {:ok, {k, v}}
  defp wrap(_k, error), do: error

  defp all(list, fun) when is_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn item, {:ok, acc} ->
      case fun.(item) do
        {:ok, value} -> {:cont, {:ok, [value | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      error -> error
    end
  end

  defp all(_other, _fun), do: {:error, "expected a list"}
end
