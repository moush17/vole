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
    mix = one_of(o, :mix, srgb: 0, linear: 4)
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
        n = length(stops)
        {r, g, b, _} = stops |> Enum.map(&elem(&1, 1)) |> Enum.reduce(fn c, sum -> each(c, sum, &+/2) end)
        %__MODULE__{inv: times(own, {d / det, -elem(m, 1) / det, -c / det, a / det}), at: {x + e, y + f}, kind: kind, extend: extend + mix + if(wide?(), do: 8, else: 0), count: n, mean: {r / n, g / n, b / n, 1.0}, circles: circles,
          stops: for({at, color} <- stops, into: <<>>, do: Shader.pack(%Stop{color: if(mix == 0, do: color, else: linear(color)), at: at, spare: {0, 0, 0}}))}
    end
  end
  def new(other), do: raise(ArgumentError, "a gradient is {:gradient, form, stops, options}, and not #{inspect(other, limit: 5)}")

  @doc "An image as a paint. `inv` and `at` bring a point of the item to the pixels of the image. With a transform that makes it flat it is clear."
  def pattern({:image, photo, opts}) when is_list(opts) do
    o = opts |> Vole.Options.check!([at: {0, 0}, turn: 0, scale: 1, around: {0, 0}, matrix: nil, extend: :pad, filter: :linear]) |> Map.new()
    extend = one_of(o, :extend, pad: :clamp, repeat: :repeat, mirror: :mirror)
    {{a, b, c, d}, at, _} = Drawing.moved(o, opts)
    {photo, _, read, mix} = image(photo, o.filter, extend)
    det = a * d - b * c
    # `count` is 1 for a smooth image and 2 for `:nearest`, and `Vole` writes 0 when the image is gone. A text has the weight of a middle gray.
    if(abs(det) < 1.0e-9, do: {0, 0, 0, 0}, else: %__MODULE__{inv: {d / det, -b / det, -c / det, a / det}, at: at, kind: 4, extend: 0, stops: <<>>, count: 2 - mix, mean: {0.5, 0.5, 0.5, 1.0}, image: photo, read: read})
  end
  def pattern(other), do: raise(ArgumentError, "an image as a paint is {:image, image, options}, and not #{inspect(other, limit: 5)}")

  @doc "The handle of an image as Vole has it, its size, the number of the sampler, and 1 when it mixes two sizes of the image. It raises when the image is gone. A handle can be made up, so only its id counts."
  def image(photo, filter, wrap \\ :clamp)
  def image(%Image{} = photo, filter, wrap) do
    filter in [:linear, :nearest] || raise ArgumentError, "filter: is :linear or :nearest, and not #{inspect(filter)}"
    o = Desk.object(photo)
    o.kind == :image and o.format != :depth || raise ArgumentError, "a picture shows an image with colors, and not #{inspect(photo)}"
    {%Image{id: o.id, slot: o.slot, format: o.format}, o.size, Card.sampler(filter: filter, wrap: wrap).slot, if(filter == :linear, do: 1, else: 0)}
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
