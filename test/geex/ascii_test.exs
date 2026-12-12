defmodule Geex.AsciiTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  doctest Geex.Ascii

  property "the compiled search finds what a byte scan finds" do
    check all(bin <- binary(max_length: 60), k <- integer(-2..70)) do
      bytes = :binary.bin_to_list(bin)
      assert Geex.Ascii.first_high(bin) == Enum.find_index(bytes, &(&1 >= 128))
      assert Geex.Ascii.prefix?(bin, k) == bytes |> Enum.take(max(k, 0)) |> Enum.all?(&(&1 < 128))
    end
  end
end
