defmodule Vole.Profile do
  @moduledoc false
  # Color profiles of picture files (ICC.1, versions 2 and 4): what the numbers of a file mean. A profile with one curve for each color and a matrix says it with a few numbers, and one for gray has one curve.
  # The pixels become those of sRGB with 8 bits. A color that sRGB does not have gets the nearest number for each of red, green and blue.
  # A profile can also have tables from any color to any other. They are not read, and the pixels of a file that has only them stay as they are.
  import Bitwise
  require Logger
  alias Vole.Paints

  # So many steps go from black to white in the sums of light. Near black one step of 8 bits is about 5 of them.
  @one 16_384
  # Three sums are one number of 19 bits each, with 8 whites more in each, so none is under 0.
  @under 8 * @one
  @bytes List.to_tuple(for i <- 0..@one, do: round(Paints.curve(i / @one) * 255))
  @piece 1_000_000
  # From the light of ICC (XYZ with the white D50) to the light of red, green and blue in sRGB.
  @srgb [{3.1338561, -1.6168667, -0.4906146}, {-0.9787684, 1.9161415, 0.0334540}, {0.0719453, -0.2289914, 1.4052427}]

  @doc "The pixels (red, green, blue, alpha) of the file `path` in sRGB. `icc` is the profile, or nothing, and `gray` says if the file has gray pixels."
  def srgb(pixels, none, _, _) when none in [nil, false], do: pixels
  def srgb(pixels, icc, gray, path) do
    case read(icc, gray) do
      {:gray, all} -> if(far?(Enum.map(all, &{&1, &1, &1}), for(i <- 0..255, do: {i, i, i})), do: pieces(pixels, &gray(&1, List.to_tuple(all), <<>>)), else: pixels)
      {:rgb, curves, matrix} ->
        some = for(i <- 0..255, do: {i, i, i}) ++ for(r <- 0..255//51, g <- 0..255//51, b <- 0..255//51, do: {r, g, b})
        # Most profiles are sRGB itself.
        if(far?(Enum.map(some, &color(&1, curves, matrix)), some), do: (sums = sums(curves, matrix); pieces(pixels, &colors(&1, sums, <<>>))), else: pixels)
      why ->
        Logger.warning("#{path} has a color profile that Vole does not use (#{why}), so its numbers are taken as sRGB")
        pixels
    end
  end

  defp far?(all, same), do: Enum.zip_with(all, same, fn {a, b, c}, {r, g, b2} -> max(abs(a - r), max(abs(b - g), abs(c - b2))) end) |> Enum.max() > 2

  defp pieces(pixels, fun) when byte_size(pixels) <= @piece, do: fun.(pixels)
  defp pieces(pixels, fun) do
    0..div(byte_size(pixels) - 1, @piece)
    |> Task.async_stream(&fun.(binary_part(pixels, &1 * @piece, min(@piece, byte_size(pixels) - &1 * @piece))), max_concurrency: min(System.schedulers_online(), 8), timeout: :infinity)
    |> Enum.map(fn {:ok, part} -> part end) |> IO.iodata_to_binary()
  end

  defp gray(<<v, _, _, a, rest::binary>>, all, out), do: (v = elem(all, v); gray(rest, all, <<out::binary, v, v, v, a>>))
  defp gray(<<>>, _, out), do: out

  defp colors(<<r, g, b, a, rest::binary>>, {reds, greens, blues} = sums, out) do
    v = elem(reds, r) + elem(greens, g) + elem(blues, b)
    colors(rest, sums, <<out::binary, byte(v >>> 38), byte(v >>> 19 &&& 0x7FFFF), byte(v &&& 0x7FFFF), a>>)
  end
  defp colors(<<>>, _, out), do: out
  @compile {:inline, byte: 1}
  defp byte(v) when v <= @under, do: 0
  defp byte(v) when v >= @under + @one, do: 255
  defp byte(v), do: elem(@bytes, v - @under)

  # For each number of each color what it adds to the three sums. A sum below 0 borrows from the one above it, and `@under` pays it back.
  defp sums(curves, matrix) do
    under = @under <<< 38 ||| @under <<< 19 ||| @under
    for {curve, i} <- Enum.with_index(curves) do
      for(light <- curve, do: matrix |> Enum.zip([1 <<< 38, 1 <<< 19, 1]) |> Enum.reduce(if(i == 0, do: under, else: 0), fn {row, place}, sum -> sum + round(elem(row, i) * light * @one) * place end)) |> List.to_tuple()
    end |> List.to_tuple()
  end
  # One color without the tables.
  defp color(rgb, curves, matrix) do
    light = Enum.zip_with(curves, Tuple.to_list(rgb), &Enum.at/2)
    for(row <- matrix, do: dot(Tuple.to_list(row), light) |> number()) |> List.to_tuple()
  end
  defp number(light), do: round(Paints.curve(light |> max(0.0) |> min(1.0)) * 255)
  defp dot(a, b), do: Enum.zip_with(a, b, &*/2) |> Enum.sum()

  ## The file of a profile: a head of 128 bytes, and then a list of parts with their places

  defp read(<<_::binary-16, space::binary-4, target::binary-4, _::binary-12, "acsp", _::binary-88, n::32, list::binary>> = icc, gray) when n <= 1000 do
    parts = for <<name::binary-4, at::32, size::32 <- binary_part(list, 0, min(n * 12, byte_size(list)))>>, at + size <= byte_size(icc), into: %{}, do: {name, binary_part(icc, at, size)}
    case {space, target, parts} do
      {"GRAY", _, %{"kTRC" => curve}} when gray ->
        # With "Lab " the curve gives how bright the gray looks, and else its light.
        light = if(target == "Lab ", do: fn v -> if(v > 0.08, do: :math.pow((v + 0.16) / 1.16, 3), else: v * 2700 / 24_389) end, else: & &1)
        with([_ | _] = all <- curve(curve), do: {:gray, Enum.map(all, &number(light.(&1)))})
      # shortcut: with a matrix and tables, the matrix counts. Other programs can take the tables first, so read them when such files look different.
      {"RGB ", "XYZ ", %{"rXYZ" => r, "gXYZ" => g, "bXYZ" => b, "rTRC" => rc, "gTRC" => gc, "bTRC" => bc}} when not gray ->
        with [_ | _] = rows <- places([r, g, b]), [_, _, _] = curves <- Enum.reduce_while([bc, gc, rc], [], fn c, all -> case curve(c) do [_ | _] = one -> {:cont, [one | all]}; why -> {:halt, why} end end) do
          matrix = for {a, b, c} <- @srgb, do: rows |> Enum.map(&dot([a, b, c], &1)) |> List.to_tuple()
          # Light adds up to 1. With numbers far from that, a sum would leave its bits.
          if(Enum.all?(matrix, fn row -> row |> Tuple.to_list() |> Enum.sum_by(&abs/1) < 7 end), do: {:rgb, curves, matrix}, else: "its matrix is wrong")
        end
      {space, _, _} when space not in ["GRAY", "RGB "] or gray != (space == "GRAY") -> "it is for other pixels than those of the file"
      _ -> "it has no matrix and no curves"
    end
  rescue
    ArithmeticError -> "a curve is wrong"
  end
  defp read(_, _), do: "it is broken"

  defp places(parts), do: with([_, _, _] = all <- for(<<"XYZ ", _::32, x::signed-32, y::signed-32, z::signed-32, _::binary>> <- parts, do: [x / 65_536, y / 65_536, z / 65_536]), do: all, else: (_ -> "its matrix is wrong"))

  # The light from 0 to 1 for each number of 8 bits.
  defp curve(<<"curv", _::32, 0::32, _::binary>>), do: each(& &1)
  defp curve(<<"curv", _::32, 1::32, g::16, _::binary>>), do: each(&:math.pow(&1, g / 256))
  defp curve(<<"curv", _::32, n::32, all::binary-size(n * 2), _::binary>>) do
    at = fn i -> <<v::16>> = binary_part(all, i * 2, 2); v / 65_535 end
    each(fn v -> i = min(trunc(v * (n - 1)), n - 2); at.(i) + (at.(i + 1) - at.(i)) * (v * (n - 1) - i) end)
  end
  defp curve(<<"para", _::32, kind::16, _::16, all::binary>>) when kind in 0..4 and byte_size(all) >= elem({4, 12, 16, 20, 28}, kind) do
    all = for <<v::signed-32 <- binary_part(all, 0, elem({4, 12, 16, 20, 28}, kind))>>, do: v / 65_536
    up = fn v, g -> :math.pow(max(v, 0.0), g) end
    case all do
      [g] -> each(&up.(&1, g))
      [g, a, b] -> each(&up.(a * &1 + b, g))
      [g, a, b, c] -> each(&(up.(a * &1 + b, g) + c))
      [g, a, b, c, d] -> each(&if(&1 >= d, do: up.(a * &1 + b, g), else: c * &1))
      [g, a, b, c, d, e, f] -> each(&if(&1 >= d, do: up.(a * &1 + b, g) + e, else: c * &1 + f))
    end
  end
  defp curve(_), do: "a curve is wrong"
  defp each(fun), do: for(i <- 0..255, do: fun.(i / 255) |> max(0.0) |> min(1.0))
end
