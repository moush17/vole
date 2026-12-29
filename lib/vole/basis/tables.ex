defmodule Vole.Basis.Tables do
  @moduledoc false
  # The numbers of the UASTC LDR 4x4 specification and of BC7, for `Vole.Basis.Uastc`. All of this runs when Vole is compiled.
  import Bitwise

  @doc "The mode for the first 7 bits of a block. 8 is one color, and 19 is no mode."
  def kinds do
    codes = [{0x1, 4}, {0x35, 6}, {0x1D, 5}, {0x3, 5}, {0x13, 5}, {0xB, 5}, {0x1B, 5}, {0x7, 5}, {0x17, 5}, {0xF, 5}, {0x2, 3}, {0x0, 2}, {0x6, 3}, {0x1F, 5}, {0xD, 5}, {0x5, 7}, {0x15, 6}, {0x25, 6}, {0x9, 4}, {0x45, 7}]
    tuple(0..127, fn first -> Enum.find_index(codes, fn {code, size} -> (first &&& (1 <<< size) - 1) == code end) end)
  end

  # The mode, the bits of its code and its hints, the bits of its pattern or of the channel of its second plane, how the ends are packed, the bits of each end and their number, the bits of a weight, and the planes.
  def modes do
    [{0, 19, 0, :trits, 6, 6, 4, 1}, {1, 21, 0, :bits, 8, 6, 2, 1}, {2, 20, 5, :bits, 4, 12, 3, 1}, {3, 20, 4, :trits, 2, 18, 2, 1}, {4, 20, 5, :quints, 3, 12, 2, 1}, {5, 20, 0, :bits, 8, 6, 3, 1},
     {6, 20, 2, :quints, 5, 6, 2, 2}, {7, 20, 5, :quints, 3, 12, 2, 1}, {9, 28, 5, :bits, 4, 16, 2, 1}, {10, 20, 0, :trits, 4, 8, 4, 1}, {11, 19, 2, :trits, 4, 8, 2, 2}, {12, 20, 0, :trits, 6, 8, 3, 1},
     {13, 28, 2, :bits, 8, 8, 1, 2}, {14, 28, 0, :bits, 8, 8, 2, 1}, {15, 30, 0, :bits, 8, 4, 4, 1}, {16, 29, 5, :bits, 8, 8, 2, 1}, {17, 29, 0, :bits, 8, 4, 2, 2}, {18, 19, 0, :bits, 5, 6, 5, 1}]
  end

  @doc "How many numbers one group of trits or quints has, the bits of a group with so many of them, and the numbers of each group."
  def group(:trits), do: {5, {0, 2, 4, 5, 7, 8}, tuple(0..255, fn n -> tuple([1, 3, 9, 27, 81], &rem(div(n, &1), 3)) end)}
  def group(:quints), do: {3, {0, 3, 5, 7}, tuple(0..127, fn n -> tuple([1, 5, 25], &rem(div(n, &1), 5)) end)}

  @doc "From the number of an end in the block to 0..255, as in the section \"Endpoint Unquantization\" of ASTC."
  def ends(:bits, 8), do: nil
  def ends(:bits, 4), do: tuple(0..15, &(&1 * 17))
  def ends(:bits, 5), do: tuple(0..31, &(&1 <<< 3 ||| &1 >>> 2))
  def ends(kind, bits) do
    # C and B of its table. `n` is the number without its trit or quint and without its lowest bit.
    {many, c, b} = case {kind, bits} do
      {:trits, 2} -> {3, 93, fn n -> n * 0b100010110 end}
      {:trits, 4} -> {3, 22, fn n -> n <<< 6 ||| n end}
      {:trits, 6} -> {3, 5, fn n -> n <<< 4 ||| n >>> 4 end}
      {:quints, 3} -> {5, 26, fn n -> n <<< 7 ||| n <<< 1 ||| n >>> 1 end}
      {:quints, 5} -> {5, 6, fn n -> n <<< 5 ||| n >>> 3 end}
    end
    tuple(0..(many <<< bits) - 1, fn all ->
      low = (all &&& 1) * 0x1FF
      (low &&& 0x80) ||| bxor((all >>> bits) * c + b.((all &&& (1 <<< bits) - 1) >>> 1), low) >>> 2
    end)
  end

  @doc "How much of 64 the second color of a pair gets, for each weight. BC7 has others for 4 bits."
  def shares(1), do: {0, 64}
  def shares(2), do: {0, 21, 43, 64}
  def shares(3), do: {0, 9, 18, 27, 37, 46, 55, 64}
  def shares(4), do: {0, 4, 8, 12, 17, 21, 25, 29, 35, 39, 43, 47, 52, 56, 60, 64}
  def shares(5), do: {0, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24, 26, 28, 30, 34, 36, 38, 40, 42, 44, 46, 48, 50, 52, 54, 56, 58, 60, 62, 64}

  @doc "From two weights of a block to two weights of BC7 with 4 bits."
  def pairs(bits) do
    to = case bits do
      2 -> {0, 5, 10, 15}
      3 -> {0, 2, 4, 6, 9, 11, 13, 15}
      5 -> {0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 6, 7, 8, 9, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13, 14, 14, 15, 15}
    end
    tuple(0..(1 <<< 2 * bits) - 1, &(elem(to, &1 &&& (1 <<< bits) - 1) ||| elem(to, &1 >>> bits) <<< 4))
  end

  @doc "From 0..255 to so many bits, for BC7 without last bits."
  def rounded(bits), do: tuple(0..255, &div(&1 * ((1 <<< bits) - 1) + 127, 255))

  @doc "For BC7 with a last bit: the bits before it, at the place 2 * value + last bit, and how much worse the last bit 0 is than 1."
  def last(bits) do
    near = fn v, last -> min(div(v * ((2 <<< bits) - 1) + 255 * (1 - last), 510), (1 <<< bits) - 1) end
    far = fn v, last -> (all = near.(v, last) <<< 1 ||| last; (all <<< (7 - bits) ||| all >>> (2 * bits - 6)) - v) ** 2 end
    {tuple(0..511, &near.(&1 >>> 1, &1 &&& 1)), tuple(0..255, &(far.(&1, 0) - far.(&1, 1)))}
  end

  @doc "The two ends that give one color best, for each value: with the weight 5 of the mode 6, for each last bit and with its error, and with the weight 1 of the mode 5."
  def six, do: tuple(0..255, fn v -> {best(v, first(&(&1 <<< 1), 21)), best(v, first(&(&1 <<< 1 ||| 1), 21))} end)
  def five, do: tuple(0..255, fn v -> elem(best(v, first(&(&1 <<< 1 ||| &1 >>> 6), 21)), 1) end)
  defp first(value, share) do
    for l <- 0..127, h <- 0..127, reduce: %{} do
      all -> Map.put_new(all, (value.(l) * (64 - share) + value.(h) * share + 32) >>> 6, {l, h})
    end
  end
  defp best(v, all, far \\ 0) do
    case for(at <- [v - far, v + far], ends = all[at], do: ends) do
      [] -> best(v, all, far + 1)
      found -> {far * far, Enum.min(found)}
    end
  end

  # The patterns that ASTC and BC7 share: the number in BC7, the part of UASTC that each of the 16 pixels is in, and the pixel where the second part of BC7 has its short weight.
  @two """
  0:0011001100110011:f 1:0001000100010001:f 2:1000100010001000:f 3:0001001100110111:f 4:1111111011101100:f 5:0011011101111111:f
  6:1110110010000000:f 7:1111111011001000:f 8:0000000000010011:f 9:1100100000000000:f 10:0000000101111111:f 11:1111111111101000:f
  12:1110100000000000:f 13:1111111100000000:f 14:0000111111111111:f 15:1111111111110000:f 17:1000111011111111:2 18:1111111101110001:8
  19:0111001100010000:2 20:0011000100000000:2 21:0000100011001110:8 22:1111111101110011:8 23:1000110011001110:f 24:0011000100010000:2
  25:1111011101110011:8 26:0110011001100110:2 29:1111000000001111:8 32:1010101010101010:f 33:1111000011110000:f 52:1001001101101100:f
  """
  # Three parts. In front of the pixels with a short weight is the part of BC7 of each pixel, because it numbers them in another way.
  @three """
  4:0000000011221122:0000000011221122:8f 8:1111111100002222:0000000011112222:8f 9:1111000000002222:0000111111112222:8f
  10:1111222200000000:0000111122222222:6f 11:1120112011201120:0012001200120012:6f 12:0112011201120112:0112011201120112:6f
  13:0211021102110211:0122012201220122:5f 20:2000200021112111:0111011102220222:3f 35:2012201220122012:0120012001200120:5a
  36:1111000022221111:0000111122220000:6a 57:0022001100110022:0022001100110022:af
  """
  # Two parts of UASTC that are three of BC7.
  @seven """
  10:0000111100000000:0000111122222222:6f 11:0010001000100010:0012001200120012:6f 0:1100110010000000:0011001102212222:3f
  2:0000000100110011:0000200122112211:f8 8:1111111100001111:0000000011112222:8f 13:0100010001000100:0122012201220122:5f
  1:0001001111111111:0001001122112221:38 33:0111001100110011:0222002200120011:f3 40:1100000000111100:0011112222000011:f6
  20:0111011100000000:0111011102220222:3f 21:0000000011101110:0001000122212221:38 58:1100000000001100:0022112211220022:8f
  3:0111001100000000:0222002200110111:f3 32:0000000111111111:0000000211221222:8f 59:1111111111110110:0000000000002112:df
  34:1100110011001000:0011001200220222:3f 20:1111111110001000:0111011102220222:3f 14:0011011011001000:0011011211221222:3f
  31:1111011100000000:0000200022112221:f8
  """

  @doc """
  The patterns of a mode with parts, for weights with so many bits. One is `{number, parts, short, sets, cut}`:

  - `parts` has the part of each pixel, and `short` the bits that the weights of the block leave out, the lowest first
  - `sets` has `{part, bit, all}` for each part of BC7: the part of UASTC with its ends, the bit that must be 0, and all bits of its weights
  - `cut` are the bits that BC7 leaves out, the highest first
  """
  # The mode 1 has one part, and the mode of BC7 for it has two, which get the same ends.
  def patterns(1, bits), do: {pattern("0:0000000000000000:0011001100110011:f", bits)}
  def patterns(3, bits), do: tuple(String.split(@three), &pattern(&1, bits))
  def patterns(7, bits), do: tuple(String.split(@seven), &pattern(&1, bits))
  def patterns(_, bits), do: tuple(String.split(@two), &pattern(&1, bits))
  defp pattern(row, bits) do
    [number, parts | more] = String.split(row, ":")
    parts = digits(parts)
    # With two parts, the one of the first pixel is always the first in BC7.
    {theirs, last} = case more do
      [last] -> {Enum.map(parts, &if(&1 == hd(parts), do: 0, else: 1)), last}
      [theirs, last] -> {digits(theirs), last}
    end
    top = fn pixel -> pixel * bits + bits - 1 end
    last = [0 | digits(last)]
    sets = for {pixel, k} <- Enum.with_index(last) do
      own = for {^k, at} <- Enum.with_index(theirs), do: at
      {Enum.at(parts, hd(own)), 1 <<< top.(pixel), Enum.sum_by(own, &((1 <<< bits) - 1 <<< &1 * bits))}
    end
    short = for part <- Enum.uniq(parts), do: top.(Enum.find_index(parts, &(&1 == part)))
    {String.to_integer(number), parts, short, sets, last |> Enum.map(top) |> Enum.sort(:desc)}
  end
  defp digits(text), do: for(<<c::binary-1 <- text>>, do: String.to_integer(c, 16))

  defp tuple(list, fun), do: list |> Enum.map(fun) |> List.to_tuple()
end
