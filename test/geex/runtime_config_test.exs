defmodule Geex.RuntimeConfigTest do
  # config/runtime.exs as a start reads it: in a VM of its own, before any application of geex's.
  use ExUnit.Case, async: true

  setup do
    root = Path.join(System.tmp_dir!(), "geex_runtime_config_#{Geex.Fixtures.uniq()}")
    on_exit(fn -> File.rm_rf(root) end)
    File.mkdir_p!(Path.join(root, "here/sub"))
    %{root: root}
  end

  # A VM that loads its code as it goes, as this one does and a release doesn't, can't start in a
  # folder with such a name: it is in `here/sub` when `here` is given the name. `+fnu` is
  # rel/vm.args.eex's.
  defp read_below(name, root) do
    here = Path.join(root, "here")

    code = """
    File.cd!(#{inspect(Path.join(here, "sub"))})
    File.rename!(#{inspect(here)}, #{inspect(Path.join(root, name), limit: :infinity)})
    Config.Reader.read!(#{inspect(Path.expand("config/runtime.exs"))}, env: :prod)
    IO.puts("read")
    """

    System.cmd("elixir", ["--erl", "+fnu", "-e", code], stderr_to_stdout: true)
  end

  test "in a folder whose path isn't UTF-8 it says so and ends the start", %{root: root} do
    assert {out, 1} = read_below("caf" <> <<0xE9>>, root)
    assert out =~ ~r/\Ageex: the folder you are in, or one above it, .* isn't UTF-8.*\n.*\n\z/
  end

  test "in any other it reads on", %{root: root} do
    assert {"read\n", 0} = read_below("café 日本", root)
  end
end
