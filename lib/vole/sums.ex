defmodule Vole.Sums do
  @moduledoc false
  # The way `:sum` to draw a path. It needs no cleaning, so it is for a path that is new in each picture, and for a path with many curves above each other.
  #
  # 1. Each curve is one rectangle from its left side to the right side of its closed part. It adds its area to an image with 4 x 4 numbers for each pixel. The sum of all curves is the winding number.
  # 2. The item reads the 16 numbers of each pixel, makes 0 to 1 of each one by its rule, and takes the middle.
  #
  # For a long line of points with a width, `line/3` gives only the points to the card, and the vertex shader `Vole.ItemShaders.joint/1` makes the curves of its outline.
  #
  # Each item has a place of its own in the image, so half transparent items keep their order. When the image is full, the card draws the items that are in it, and the image starts again.
  # This module makes the bytes of the curves, guesses the work of the card, and gives the places in the image. `Vole.Paint` makes the passes.
  # A clean path with more curves than this in its fullest row takes this way, when it costs the card less too. Else it takes `:area`.
  @border 256
  # A longer part is cut into parts of so many curves.
  @short 16
  # What the rectangles of the curves cost for each pixel that they cover, and one pixel of the item, both in curves that a pixel of `:area` reads.
  @weight 3
  @pixel 6
  # The curves of all items of a picture in this way, 32 MB.
  @edges 1_048_576
  # How many items of a picture take this way at most. Each new picture of its window needs the places of all of them again, about 0.4 us of Vole for each one, and 1 us with another item between each two.
  @items 1024
  # How many images the items of a picture fill at most. Each one is two passes, 26 to 40 us of Vole, and the card makes all of it empty first, also for a few thin items.
  @images 32

  @doc "The paths with more curves in the fullest row can take this way."
  def border, do: @border
  @doc "At most so many items, curves and images of one picture take this way."
  def most, do: {@items, @edges, @images}

  @doc """
  The curves of closed parts: `{{:sum, bytes}, size}`, or nil when nothing is inside. The bytes are the box, and then 28 for each curve, an `Edge` with no `sum`.
  `size` is the number of the curves, and the sums of the areas, the widths and the heights of their rectangles.
  """
  def new(parts) do
    {bytes, size, box} = parts |> Enum.flat_map(&short/1) |> Enum.reduce({[], {0, 0, 0, 0}, nil}, fn part, all ->
      right = part |> Enum.reduce(hd(part) |> elem(0), fn {a, _, _, _, b, _}, right -> max(right, max(a, b)) end)
      Enum.reduce(part, all, fn
        {x, y, _, _, x, y}, all -> all
        {x0, y0, x1, y1, x2, y2}, {bytes, {n, area, wide, high}, box} ->
          {left, top, bottom} = {min(x0, x2), min(y0, y2), max(y0, y2)}
          {w, h} = {right - left, bottom - top}
          box = with({l, t, r, b} <- box, do: {min(l, left), min(t, top), max(r, right), max(b, bottom)}) || {left, top, right, bottom}
          {[bytes | <<x0::float-little-32, y0::float-little-32, x1::float-little-32, y1::float-little-32, x2::float-little-32, y2::float-little-32, right::float-little-32>>], {n + 1, area + w * h, wide + w, high + h}, box}
      end)
    end)
    with {l, t, r, b} when l < r and t < b <- box, do: {{:sum, IO.iodata_to_binary([<<l::float-little-32, t::float-little-32, r::float-little-32, b::float-little-32>> | bytes])}, size}, else: (_ -> nil)
  end
  # Each curve fills its rows up to the right side of its part, so a part as wide as the picture would cost too much. Winding numbers add up:
  # a long part is the sum of short ones, each closed by a straight line, and of the part that all these lines make in the other direction.
  defp short(part) do
    if Enum.drop(part, 2 * @short) == [] do
      [part]
    else
      {parts, lines} = part |> Enum.chunk_every(@short) |> Enum.map(fn some ->
        {{a, b, _, _, _, _}, {_, _, _, _, c, d}} = {hd(some), List.last(some)}
        {x, y} = {(a + c) / 2, (b + d) / 2}
        {[{c, d, x, y, a, b} | some], {a, b, x, y, c, d}}
      end) |> Enum.unzip()
      parts ++ short(lines)
    end
  end
  # A shorter line that stays costs less with the outline that `Vole.Drawing` keeps, because each line here is one more draw.
  @long 16
  # Larger numbers need more than the 32 bits of the card.
  @far 65_536
  @wide 10_000
  # So many cuts of a circle leave no curve over 0.01 pixels away from it, up to a radius in pixels. A line with nothing round has none.
  @cuts [{2.5, 8}, {40, 16}, {650, 32}, {@wide, 64}]

  @doc """
  The same for a long line with a width, whose curves the card makes from its points: `{{line, bytes}, size}`. It is nil for all other steps and strokes, and for wrong numbers, which raise in `Vole.Path`.
  The bytes are the box, and then 8 for each point. `line` is the part of `Vole.ItemShaders.LinePush` from `last` to `end_cap`, and `size` is a guess.
  """
  def line([{:from, {x, y}} | rest], {width, opts}, step) when is_number(x) and is_number(y) and abs(x) <= @far and abs(y) <= @far and is_number(width) and width >= 0 and width <= @far do
    with {:ok, o} <- Keyword.validate(opts, [:start_cap, :end_cap, join: :miter, miter: 4, cap: :butt, dash: [], offset: 0]),
         {[], offset, join, miter} when is_number(offset) and abs(offset) <= 1_048_576 and is_number(miter) and miter >= 1 and miter <= @far <- {o[:dash], o[:offset], o[:join], o[:miter]},
         miter when miter != nil <- %{miter: miter, round: -1, bevel: 0}[join],
         [cap, start_cap, end_cap] = caps when cap != nil and start_cap != nil and end_cap != nil <- for(key <- [:cap, :start_cap, :end_cap], do: %{butt: 0, round: 1, square: 2}[Keyword.get(o, key, o[:cap])]),
         [_ | _] <- Enum.drop(rest, @long - 2),
         reach = width / 2 * max(miter, if(2 in caps, do: 1.42, else: 1)),
         {_, cuts} <- Enum.find(@cuts, fn {r, _} -> reach * step <= r end),
         cuts = if(miter < 0 or 1 in caps, do: cuts, else: 0),
         # `Vole.Path.Stroke` leaves out the same points.
         {bytes, n, {l, t, r, b}, {area, wide, high}} when n >= @long <- points(rest, x, y, 0.05 / step / 64, 2 * reach, <<x::float-little-32, y::float-little-32>>, 1, x, y, x, y, {0, 0}, 0, 0, 0) do
      box = <<l - reach::float-little-32, t - reach::float-little-32, r + reach::float-little-32, b + reach::float-little-32>>
      line = <<n - 1::little-32, width / 2::float-little-32, miter::float-little-32, cuts::little-32, start_cap::little-32, end_cap::little-32>>
      {{line, box <> bytes}, {n * (div(cuts, 2) + 9), 2 * area, 4 * wide, 2 * high}}
    else
      _ -> nil
    end
  end
  def line(_, _, _), do: nil
  # The piece of a point has half of the line before it, which was `{pw, ph}` large, and half of the one after it. Its box can be much larger than both: at the corner of a large rectangle.
  defp points([{:line, {x, y}} | rest], u, v, near, more, bytes, n, l, t, r, b, {pw, ph} = last, area, wide, high) when is_number(x) and is_number(y) and x >= -@far and x <= @far and y >= -@far and y <= @far do
    {w, h} = {abs(x - u), abs(y - v)}
    # Points that are equal in 32 bits are one point too.
    least = near + (abs(x) + abs(y)) * 1.2e-7
    if w < least and h < least do
      points(rest, u, v, near, more, bytes, n, l, t, r, b, last, area, wide, high)
    else
      {w, h} = {w + more, h + more}
      points(rest, x, y, near, more, <<bytes::binary, x::float-little-32, y::float-little-32>>, n + 1, min(l, x), min(t, y), max(r, x), max(b, y), {w, h}, area + (pw + w) * (ph + h) / 4, wide + w, high + h)
    end
  end
  defp points([], _, _, _, _, bytes, n, l, t, r, b, _, area, wide, high), do: {bytes, n, {l, t, r, b}, {area, wide, high}}
  defp points(_, _, _, _, _, _, _, _, _, _, _, _, _, _, _), do: nil

  @doc "The same for the block of a clean `Vole.Path`."
  def block(<<_::binary-16, count::little-32, _::binary-28, rest::binary>>) do
    all = for <<a::float-little-32, b::float-little-32, c::float-little-32, d::float-little-32, e::float-little-32, f::float-little-32 <- binary_part(rest, 0, count * 24)>>, do: {a, b, c, d, e, f}
    parts = Enum.chunk_while(all, [], fn
      {x, y, _, _, _, _} = curve, [{_, _, _, _, x, y} | _] = part -> {:cont, [curve | part]}
      curve, [] -> {:cont, [curve]}
      curve, part -> {:cont, Enum.reverse(part), [curve]}
    end, &{:cont, Enum.reverse(&1), []})
    # The curves of a block can stand in another order.
    closed? = fn part -> with({x, y, _, _, _, _} <- hd(part), {_, _, _, _, c, d} <- List.last(part), do: {x, y} == {c, d}) end
    new(if(Enum.all?(parts, closed?), do: parts, else: [all]))
  end
  @doc "The `Edge`s of the item with this number. For a long line it is `{how many, the part of the push for it, its points}`."
  def edges({{:sum, <<_::binary-16, edges::binary>>}, _}, n), do: for(<<e::binary-28 <- edges>>, into: <<>>, do: <<e::binary, n::little-32>>)
  def edges({{line, <<_::binary-16, points::binary>>}, {count, _, _, _}}, n), do: {count, <<n::little-32, line::binary>>, points}
  @doc "How many curves it has. Those that the card makes need less room, so two of them count as one."
  def count({{line, _}, size}) when is_binary(line), do: div(elem(size, 0), 2)
  def count({_, size}), do: elem(size, 0)

  @doc """
  About what the card needs, in curves that a pixel of `:area` reads. `{x, y}` is half of the largest width and height of a pixel in the path, and `seen` is how many pixels of the picture the item can touch.
  shortcut: with a very large scale the curves outside of the picture count too, up to the whole picture for each one.
  """
  def cost({_, {n, area, wide, high}}, {a, b, c, d}, {x, y}, seen), do: @weight * min(abs(a * d - b * c) * (area + y * wide + x * high + n * x * y), n * seen) + @pixel * seen

  # ---- The image

  @doc "How many numbers for each pixel in one direction: 4, or less when the card has no image so large. A clean path is exact with 1 too."
  def grid({w, h}, most), do: Enum.find([4, 2, 1], 1, &(max(w, h) * &1 <= most))

  @doc "How many numbers a picture of this size needs in each direction."
  def image({w, h} = size, most), do: with(n <- grid(size, most), do: {w * n, h * n})

  @doc "The pixels of the picture that the box of an item covers: `{left, top, width, height}`, all 0 when it is outside."
  def pixels({l, t, r, b}, {w, h}) do
    {l, t, r, b} = {max(floor(l), 0), max(floor(t), 0), min(ceil(r), w), min(ceil(b), h)}
    if r > l and b > t, do: {l, t, r - l, b - t}, else: {0, 0, 0, 0}
  end

  @doc "A place for so many pixels, in rows as in the image of the letters: `{number of the image, place, shelf}`. The number grows when the image was full. `shelf` starts as `{0, 0, 0, 0}`."
  def place({n, x, y, tall}, {w, h}, {wide, high} = size) do
    cond do
      x + w > wide -> place({n, 0, y + tall, 0}, {w, h}, size)
      y + h > high -> place({n + 1, 0, 0, 0}, {w, h}, size)
      true -> {n, {x, y}, {n, x + w, y, max(tall, h)}}
    end
  end
end
