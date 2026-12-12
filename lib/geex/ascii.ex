defmodule Geex.Ascii do
  @moduledoc """
  Finding, natively, where a binary stops being plain ASCII: what lets a long line be cut by its
  bytes (BUG-12, ADR-0035's 2026-11-12 amendment). The byte pattern is compiled once
  (`:binary.compile_pattern/1`) and kept in `:persistent_term`; a pattern given as a plain list
  would be compiled again on every call, which costs more than the search on a short line.
  """

  @high for b <- 128..255, do: <<b>>

  @doc """
  The offset of the first byte of `bin` that isn't ASCII (128 or above), or `nil`.

      iex> {Geex.Ascii.first_high("abé"), Geex.Ascii.first_high("abc")}
      {2, nil}
  """
  @spec first_high(binary()) :: non_neg_integer() | nil
  def first_high(bin), do: first_high(bin, byte_size(bin))

  @doc """
  Whether the first `k` bytes of `bin` (all of it, when shorter) are ASCII.

      iex> {Geex.Ascii.prefix?("abé", 2), Geex.Ascii.prefix?("abé", 3)}
      {true, false}
  """
  @spec prefix?(binary(), integer()) :: boolean()
  def prefix?(bin, k), do: first_high(bin, k |> max(0) |> min(byte_size(bin))) == nil

  defp first_high(_bin, 0), do: nil

  defp first_high(bin, k) do
    case :binary.match(bin, high(), scope: {0, k}) do
      {at, 1} -> at
      :nomatch -> nil
    end
  end

  defp high do
    with nil <- :persistent_term.get(__MODULE__, nil) do
      compiled = :binary.compile_pattern(@high)
      :persistent_term.put(__MODULE__, compiled)
      compiled
    end
  end
end
