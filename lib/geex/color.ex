defmodule Geex.Color do
  @moduledoc """
  Parse hex colours to 24-bit truecolor and flatten alpha against a background; mix two, and measure one
  (its hue and strength) or how well it reads on another.

  Terminals have **no alpha** ([ADR-0023](../../doc/adr/0023-theming-and-extension-loading.md)),
  so an `#RRGGBBAA` colour from a theme is composited over an opaque background
  at load time and stored as a plain `{:rgb, r, g, b}` (the `Geex.Cell` colour
  shape). This is the only place colour math lives.
  """

  @type rgb :: {:rgb, 0..255, 0..255, 0..255}

  @doc """
  Parse `#RRGGBB` or `#RRGGBBAA`. An 8-digit colour is flattened against `bg`
  (an already-opaque `{:rgb, …}`); without a `bg`, alpha composites over black.
  """
  @spec from_hex(String.t(), rgb() | nil) :: rgb()
  def from_hex(hex, bg \\ nil)

  def from_hex("#" <> <<r::binary-2, g::binary-2, b::binary-2>>, _bg) do
    {:rgb, byte(r), byte(g), byte(b)}
  end

  def from_hex("#" <> <<r::binary-2, g::binary-2, b::binary-2, a::binary-2>>, bg) do
    flatten({:rgb, byte(r), byte(g), byte(b)}, byte(a), bg || {:rgb, 0, 0, 0})
  end

  @doc """
  Safe parse of `#RRGGBB` / `#RRGGBBAA` for **untrusted** theme data: returns
  `{:ok, rgb}` or `:error` (never raises). An 8-digit colour is flattened against
  `bg`. Use this over `from_hex/2` when the input is a loaded file.
  """
  @spec parse(term(), rgb() | nil) :: {:ok, rgb()} | :error
  def parse(hex, bg \\ nil)

  def parse("#" <> rest, bg) when byte_size(rest) in [6, 8] do
    if hex?(rest), do: {:ok, from_hex("#" <> rest, bg)}, else: :error
  end

  def parse(_hex, _bg), do: :error

  defp hex?(str), do: match?({_, ""}, Integer.parse(str, 16))

  @doc "Composite `fg` at alpha `a` (0..255) over opaque `bg`."
  @spec flatten(rgb(), 0..255, rgb()) :: rgb()
  def flatten({:rgb, fr, fg, fb}, a, {:rgb, br, bg, bb}) do
    blend = fn f, b -> round((f * a + b * (255 - a)) / 255) end
    {:rgb, blend.(fr, br), blend.(fg, bg), blend.(fb, bb)}
  end

  @doc """
  The colour `percent` of the way from one to another, each channel rounded half up.

      iex> Geex.Color.mix({:rgb, 0, 100, 255}, {:rgb, 255, 0, 255}, 20)
      {:rgb, 51, 80, 255}
  """
  @spec mix(rgb(), rgb(), 0..100) :: rgb()
  def mix({:rgb, r, g, b}, {:rgb, to_r, to_g, to_b}, percent) do
    blend = &div(&1 * (100 - percent) + &2 * percent + 50, 100)
    {:rgb, blend.(r, to_r), blend.(g, to_g), blend.(b, to_b)}
  end

  @doc """
  A colour's hue in whole degrees: 0 is red, 60 yellow, 120 green, 240 blue. `nil` for one so near to
  grey that it has none to speak of.

      iex> Enum.map(~w(#FF0000 #FFFF00 #00FF00 #0000FF #FF00FF), &Geex.Color.hue(Geex.Color.from_hex(&1)))
      [0, 60, 120, 240, 300]
      iex> Geex.Color.hue({:rgb, 114, 113, 105})
      nil
  """
  @spec hue(rgb()) :: 0..359 | nil
  def hue({:rgb, r, g, b} = colour) do
    case {strength(colour), max(r, max(g, b))} do
      {strength, _most} when strength < 40 -> nil
      {strength, ^r} -> Integer.mod(div(60 * (g - b), strength), 360)
      {strength, ^g} -> 120 + div(60 * (b - r), strength)
      {strength, ^b} -> 240 + div(60 * (r - g), strength)
    end
  end

  @doc """
  How far a colour is from grey: its strongest channel less its weakest.

      iex> Enum.map(["#FABD2F", "#EBDBB2", "#282828"], &Geex.Color.strength(Geex.Color.from_hex(&1)))
      [203, 57, 0]
  """
  @spec strength(rgb()) :: 0..255
  def strength({:rgb, r, g, b}) do
    {least, most} = Enum.min_max([r, g, b])
    most - least
  end

  @doc """
  How well one colour reads on another, by WCAG's measure: from 1.0, the same, to 21.0, black on white.

      iex> Geex.Color.contrast({:rgb, 0, 0, 0}, {:rgb, 255, 255, 255})
      21.0
      iex> Geex.Color.contrast({:rgb, 9, 9, 9}, {:rgb, 9, 9, 9})
      1.0
  """
  @spec contrast(rgb(), rgb()) :: float()
  def contrast(one, other) do
    {dark, light} = Enum.min_max([luminance(one), luminance(other)])
    (light + 0.05) / (dark + 0.05)
  end

  defp luminance({:rgb, r, g, b}),
    do: 0.2126 * linear(r / 255) + 0.7152 * linear(g / 255) + 0.0722 * linear(b / 255)

  defp linear(c) when c <= 0.04045, do: c / 12.92
  defp linear(c), do: :math.pow((c + 0.055) / 1.055, 2.4)

  defp byte(<<_, _>> = two_hex), do: String.to_integer(two_hex, 16)
end
