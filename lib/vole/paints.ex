defmodule Vole.Paints do
  @moduledoc false
  # The gradients, the images as paints and the colors with a name of their space, see `Vole.Items`. All of this runs in the process that shows the picture.
  #
  # `inv` and `at` bring a point of the item to the numbers of the gradient, inv * (p - at). There a line goes from x = 0 to x = 1, a circle has the radius 1, and a sweep starts at the right.
  # Of two circles, the first one is around 0 there and the second one around a point at the right. `circles` has {how far that is, the first radius, the second one less the first one, and what `form/1` says}.
  # `stops` has the bytes of its `Vole.ItemShaders.Stop`s with the alpha beside the color, and `mean` is the color for the weight of letters.
  alias Vole.{Card, Drawing, Path, Shader}
  alias Vole.Card.{Desk, Image}
  alias Vole.ItemShaders.{Paint, Stop}

  defstruct [:inv, :at, :kind, :extend, :stops, :count, :mean, image: nil, read: 0, circles: {0, 0, 0, 0}]

  @most 256
  # A line or a radius that is shorter has no colors between its ends.
  @short 1.0e-6
  # Two circles that touch from inside, with the numbers of a person who wrote five digits.
  @touch 1.0e-5
  @forms "{:line, {x, y}, {x, y}}, {:circle, {x, y}, radius}, {:circles, {x, y}, radius, {x, y}, radius} and {:sweep, {x, y}, angle}"

  @doc "A gradient, or a color when it has only one: with one stop, a radius of 0, a line with no length or a transform that makes it flat. Then it is the last stop, as in SVG. Two circles have colors only where one of the circles between them comes, so theirs stays a gradient with one stop, and is clear when they are the same."
  def new({:gradient, shape, stops, opts}) when is_list(opts) do
    o = opts |> Vole.Options.check!([at: {0, 0}, turn: 0, scale: 1, around: {0, 0}, matrix: nil, extend: :pad, mix: :srgb]) |> Map.new()
    extend = one_of(o, :extend, pad: 0, repeat: 1, mirror: 2)
    mix = one_of(o, :mix, srgb: 0, linear: 4, oklab: 0)
    {{a, b, c, d} = m, {e, f}, _} = Drawing.moved(o, opts)
    {kind, {x, y}, own, circles} = with({kind, at, own} <- form(shape), do: {kind, at, own, {0, 0, 0, 0}})
    all = stops(stops)
    stops = if(kind == 3, do: ends(all), else: all)
    det = a * d - b * c
    flat = own == nil or abs(det) < 1.0e-9
    cond do
      own == nil and kind == 5 -> {0, 0, 0, 0}
      flat or (kind != 5 and match?([_], stops)) ->
        {_, last} = List.last(if(flat, do: all, else: stops))
        ahead(last)
      true ->
        {x, y} = turned(m, {x, y})
        shown = if(o.mix == :oklab, do: kept(stops), else: stops)
        {r, g, b, _} = stops |> Enum.map(&elem(&1, 1)) |> Enum.reduce(fn c, sum -> each(c, sum, &+/2) end)
        %__MODULE__{inv: times(own, {d / det, -elem(m, 1) / det, -c / det, a / det}), at: {x + e, y + f}, kind: kind, extend: extend + mix + if(wide?(), do: 8, else: 0), count: length(shown), mean: {r / length(stops), g / length(stops), b / length(stops), 1.0}, circles: circles,
          stops: for({at, color} <- shown, into: <<>>, do: Shader.pack(%Stop{color: if(mix == 0, do: color, else: linear(color)), at: at, spare: {0, 0, 0}}))}
    end
  end
  def new(other), do: raise(ArgumentError, "a gradient is {:gradient, form, stops, options}, and not #{inspect(other, limit: 5)}")

  @doc "An image as a paint. `inv` and `at` bring a point of the item to the pixels of the image. With a transform that makes it flat it is clear."
  def pattern({:image, photo, opts}) when is_list(opts) do
    o = opts |> Vole.Options.check!([at: {0, 0}, turn: 0, scale: 1, around: {0, 0}, matrix: nil, extend: :pad, filter: :linear]) |> Map.new()
    extend = one_of(o, :extend, pad: :clamp, repeat: :repeat, mirror: :mirror)
    {{a, b, c, d}, at, _} = Drawing.moved(o, opts)
    o.filter != :cubic || raise ArgumentError, "an image as a paint takes filter: :linear or :nearest, and not :cubic, which is for an {:image, x, y, width, height, image, options}"
    {photo, _, read, mix} = image(photo, o.filter, extend)
    det = a * d - b * c
    # `count` is 1 for a smooth image and 2 for `:nearest`, and `Vole` writes 0 when the image is gone. A text has the weight of a middle gray.
    if(abs(det) < 1.0e-9, do: {0, 0, 0, 0}, else: %__MODULE__{inv: {d / det, -b / det, -c / det, a / det}, at: at, kind: 4, extend: 0, stops: <<>>, count: 2 - mix, mean: {0.5, 0.5, 0.5, 1.0}, image: photo, read: read})
  end
  def pattern(other), do: raise(ArgumentError, "an image as a paint is {:image, image, options}, and not #{inspect(other, limit: 5)}")

  @doc "The handle of an image as Vole has it, its size, the number of the sampler, and 1 when it mixes two sizes of the image. It raises when the image is gone. A handle can be made up, so only its id counts."
  def image(photo, filter, wrap \\ :clamp)
  def image(%Image{} = photo, filter, wrap) do
    filter in [:linear, :nearest, :cubic] || raise ArgumentError, "filter: is :linear, :nearest or :cubic, and not #{inspect(filter)}"
    o = Desk.object(photo)
    o.kind == :image and o.format != :depth || raise ArgumentError, "a picture shows an image with colors, and not #{inspect(photo)}"
    {%Image{id: o.id, slot: o.slot, format: o.format}, o.size, Card.sampler(filter: if(filter == :nearest, do: :nearest, else: :linear), wrap: wrap).slot, if(filter == :nearest, do: 0, else: 1)}
  end
  def image(other, _, _), do: raise(ArgumentError, "an image is what Vole.Card.image/2 gives, and not #{inspect(other, limit: 5)}")

  @doc "The same paint for an item whose point 0 stands at this point."
  def away(%__MODULE__{at: {x, y}} = p, {u, v}), do: %{p | at: {x - u, y - v}}
  def away(color, _), do: color

  @doc "The bytes of a `Vole.ItemShaders.Paint` whose stops begin at `first`. A point p of the item stands at p * scale + shift in its place."
  def record(%__MODULE__{inv: {a, b, c, d}, at: {x, y}} = p, first, {k, l}, {u, v}) do
    Shader.pack(%Paint{inv: {a / k, b / k, c / l, d / l}, at: {x * k + u, y * l + v}, kind: p.kind, extend: p.extend, first: first, count: p.count, image: if(p.image, do: p.image.slot, else: 0), read: p.read, a: p.circles})
  end

  @doc "Runs `fun`. With `true`, the colors that it makes keep what is outside of sRGB, for a target with more than 8 bits."
  def wide(wide, fun) do
    Process.put(__MODULE__, wide)
    fun.()
  after
    Process.delete(__MODULE__)
  end
  defp wide?, do: Process.get(__MODULE__) == true

  @doc "A color with the name of its space, in sRGB, cut to 0 to 1 and with the alpha in it. In `wide/2` it is cut to -100 to 100, because a half float ends at 65,504."
  def color({_, _, _, _, _} = color), do: color |> beside() |> ahead()

  # The matrix from the numbers of the item to those of the gradient, as x' = a x + c y and y' = b x + d y. Nil when nothing is between the ends.
  defp form({:line, {x, y}, {u, v}}) do
    Enum.each([x, y, u, v], &Path.number/1)
    {p, q} = {u - x, v - y}
    long = p * p + q * q
    {1, {x, y}, if(long > @short * @short, do: {p / long, 0.0, q / long, 0.0})}
  end
  defp form({:circle, {x, y}, r}) do
    Enum.each([x, y, r], &Path.number/1)
    r >= 0 || raise ArgumentError, "the radius of a gradient is not under 0, and not #{inspect(r)}"
    {2, {x, y}, if(r > @short, do: {1 / r, 0.0, 0.0, 1 / r})}
  end
  # The circles between the two have the middle d * t and the radius r + e * t. The larger of d and e is 1 here. d * d - e * e is under 0 when one circle is inside of the other, and then each point has a color.
  # When it is 0 they touch from inside. A number near to it is rounded, because the picture jumps there: with a bit more, all points before the circles get the last color.
  defp form({:circles, {x, y}, r, {u, v}, r2}) do
    Enum.each([x, y, r, u, v, r2], &Path.number/1)
    r >= 0 and r2 >= 0 || raise ArgumentError, "the radius of a gradient is not under 0, and not #{inspect(min(r, r2))}"
    {p, q, e} = {u - x, v - y, r2 - r}
    d = :math.sqrt(p * p + q * q)
    m = max(d, abs(e))
    if m > @short and max(r, r2) > 0 do
      {c, s} = if(d > 0, do: {p / d / m, q / d / m}, else: {1 / m, 0.0})
      inside = (d - e) / m * ((d + e) / m)
      {5, {x, y}, {c, -s, s, c}, if(abs(inside) < @touch, do: {abs(e) / m, r / m, e / m, 0}, else: {d / m, r / m, e / m, inside})}
    else
      {5, {x, y}, nil, nil}
    end
  end
  defp form({:sweep, {x, y}, angle}) do
    Enum.each([x, y, angle], &Path.number/1)
    {c, s} = {:math.cos(angle), :math.sin(angle)}
    {3, {x, y}, {c, -s, s, c}}
  end
  defp form(other), do: raise(ArgumentError, "the forms of a gradient are #{@forms}, and not #{inspect(other, limit: 5)}")

  defp stops([_ | _] = stops) when length(stops) <= @most do
    stops = Enum.map(stops, fn
      {at, color} when is_number(at) and at >= 0 and at <= 1 -> {at, beside(color)}
      other -> raise ArgumentError, "a stop is {place, color} with a place from 0 to 1, and not #{inspect(other, limit: 5)}"
    end)
    # The shader looks for the place of a pixel in halves, so the order must be right.
    stops |> Enum.zip(tl(stops)) |> Enum.each(fn {{a, _}, {b, _}} -> a <= b || raise(ArgumentError, "the stops of a gradient stand in their order, and #{b} comes after #{a}") end)
    stops
  end
  defp stops(other), do: raise(ArgumentError, "a gradient has a list of 1 to #{@most} stops {place, color}, and not #{inspect(other, limit: 5)}")

  # A sweep shows only what is between 0 and 1, and the shader mixes its last stop with its first one where they meet.
  defp ends([_ | [{at, _} | _] = stops]) when at == 0, do: ends(stops)
  defp ends(stops), do: with({low, high} <- Enum.split_while(stops, &(elem(&1, 0) < 1)), do: low ++ Enum.take(high, 1))

  # An item calls `new/1` in each frame, so the process keeps the stops of its last gradients. Past 32 of them it starts again.
  defp kept(stops) do
    all = Process.get({__MODULE__, :oklab}, %{})
    key = {stops, wide?()}
    case all do
      %{^key => shown} -> shown
      _ ->
        shown = between(stops)
        Process.put({__MODULE__, :oklab}, Map.put(if(map_size(all) < 32, do: all, else: %{}), key, shown))
        shown
    end
  end
  # `mix: :oklab` puts more stops between two, mixed in OKLab and written as sRGB, so the shader and the files mix short straight pieces of sRGB. A gap is cut in two where it is farthest
  # from OKLab, until it is within 1 of 255. So colors that are near get few pieces, and a file gets few stops. Two stops at one place stay a sharp border.
  # shortcut: 32 pieces for a gap at most, and 256 stops in all. With more than 7 gaps of far colors the mix is less exact. More needs a larger limit.
  defp between(stops) do
    gaps = Enum.zip(stops, tl(stops))
    most = min(32, 1 + div(@most - length(stops), max(Enum.count(gaps, fn {{p, c}, {q, d}} -> q > p and c != d end), 1)))
    [hd(stops) | Enum.flat_map(gaps, fn {{p, c}, {q, d}} -> if(q > p and c != d, do: for({t, color} <- bends(c, d, most), do: {p + (q - p) * t, color}), else: []) ++ [{q, d}] end)]
  end
  # The places from 0 to 1 and the colors inside of one gap.
  defp bends({_, _, _, first} = c, {_, _, _, last} = d, most) do
    {from, to} = {lab(c), lab(d)}
    # Between two colors of sRGB, OKLab can leave it. A window of 8 bits cuts that in each case, and here it saves a file the stops that colors outside of sRGB get.
    cut = not wide?() and Enum.all?([c, d], fn {r, g, b, _} -> Enum.all?([r, g, b], &(&1 >= 0 and &1 <= 1)) end)
    at = fn t ->
      {r, g, b} = unlab(List.to_tuple(for i <- 0..2, do: elem(from, i) + (elem(to, i) - elem(from, i)) * t))
      [r, g, b] = if(cut, do: Enum.map([r, g, b], &min(max(&1, 0.0), 1.0)), else: [r, g, b])
      {r, g, b, first + (last - first) * t}
    end
    split([piece({0, c}, {1, d}, at)], 1, most, at)
  end
  defp split(pieces, n, most, at) do
    {far, {s, _} = first, {t, _} = last} = worst = Enum.max(pieces)
    if far > 1 / 255 and n < most do
      middle = {(s + t) / 2, at.((s + t) / 2)}
      split([piece(first, middle, at), piece(middle, last, at) | List.delete(pieces, worst)], n + 1, most, at)
    else
      pieces |> Enum.map(&elem(&1, 1)) |> Enum.sort_by(&elem(&1, 0)) |> tl()
    end
  end
  # How far the straight piece is from the mix, at three places of it.
  defp piece({s, c} = first, {t, d} = last, at) do
    far = for w <- [0.25, 0.5, 0.75], {r, g, b, _} = at.(s + (t - s) * w), {x, y, z, _} = each(c, d, &(&1 + (&2 - &1) * w)), do: Enum.max([abs(r - x), abs(g - y), abs(b - z)])
    {Enum.max(far), first, last}
  end

  # Between sRGB and OKLab of Björn Ottosson. A number past 100 counts as 100 here, so no power of it is too large.
  @doc false
  def lab(color) do
    [r, g, b] = for i <- 0..2, do: light(min(max(elem(color, i), -100), 100))
    l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
    m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
    s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
    {0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s, 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s, 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s}
  end
  @doc false
  def unlab({light, a, b}) do
    l = cube(light + 0.3963377774 * a + 0.2158037573 * b)
    m = cube(light - 0.1055613458 * a - 0.0638541728 * b)
    s = cube(light - 0.0894841775 * a - 1.2914855480 * b)
    {curve(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s), curve(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s), curve(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)}
  end
  defp cbrt(v) when v < 0, do: -cbrt(-v)
  defp cbrt(v), do: :math.pow(v, 1 / 3)
  defp cube(v), do: v * v * v

  defp one_of(o, key, words), do: words[o[key]] || raise(ArgumentError, "#{key}: is one of #{inspect(Keyword.keys(words))}, and not #{inspect(o[key])}")

  # A color with its alpha beside it. A gradient mixes these, so a clear stop keeps its color.
  defp beside(<<?#, hex::binary-8>> = color), do: (_ = Drawing.color(color); beside(hex))
  defp beside(<<rgb::binary-6, alpha::binary-2>> = hex) do
    _ = Drawing.color(hex)
    put_elem(Drawing.color(rgb), 3, elem(Drawing.color("000000" <> alpha), 3))
  end
  defp beside({space, r, g, b, a} = color) when space in [:srgb, :linear, :p3] do
    Enum.each([r, g, b, a], &Path.number/1)
    a >= 0 and a <= 1 || raise ArgumentError, "the alpha of a color is from 0 to 1, and not #{inspect(color)}"
    case space do
      :srgb -> {r, g, b, a}
      :linear -> curved({r, g, b, a})
      :p3 ->
        # Display P3 has the curve of sRGB. The matrix is the one of CSS Color 4.
        {r, g, b, a} = linear({r, g, b, a})
        curved({1.2249401763 * r - 0.2249401763 * g, 1.0420569547 * g - 0.0420569547 * r, 1.0982736001 * b - 0.0786360456 * g - 0.0196375546 * r, a})
    end
  end
  defp beside(color), do: Drawing.color(color)
  # `painted/4` of the shaders cuts the colors of a gradient in the same way.
  defp ahead({r, g, b, a}) do
    {low, high} = if(wide?(), do: {-100, 100}, else: {0, 1})
    cut = &(min(max(&1, low), high) * a)
    {cut.(r), cut.(g), cut.(b), a}
  end

  # Between sRGB and light. A number under 0 is the mirror of the one over it.
  defp linear({r, g, b, a}), do: {light(r), light(g), light(b), a}
  @doc false
  def light(v) when v < 0, do: -light(-v)
  def light(v), do: if(v <= 0.04045, do: v / 12.92, else: :math.pow((v + 0.055) / 1.055, 2.4))
  defp curved({r, g, b, a}), do: {curve(r), curve(g), curve(b), a}
  @doc false
  def curve(v) when v < 0, do: -curve(-v)
  def curve(v), do: if(v <= 0.0031308, do: v * 12.92, else: 1.055 * :math.pow(v, 1 / 2.4) - 0.055)

  defp each({a, b, c, d}, {e, f, g, h}, op), do: {op.(a, e), op.(b, f), op.(c, g), op.(d, h)}
  defp turned({a, b, c, d}, {x, y}), do: {a * x + c * y, b * x + d * y}
  defp times(m, {a, b, c, d}), do: with({a, b} <- turned(m, {a, b}), {c, d} <- turned(m, {c, d}), do: {a, b, c, d})
end
