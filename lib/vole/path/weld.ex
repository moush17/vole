defmodule Vole.Path.Weld do
  @moduledoc false
  # Makes almost equal things of closed parts equal, so that `Vole.Path.Clean` finds one edge there and not a chain of very thin parts. All numbers are steps of the grid.
  #
  # 1. Ends that are at most `near` apart become one point. The points that stay are more than `near` apart.
  # 2. An end that lies at most half of that from a curve cuts the curve there.
  # 3. An almost straight curve becomes a line. Curves with the same ends and almost the same form become the same curve.
  #
  # This is only a help. What it does not find stays as it is, and `Clean` is exact for it.
  alias Vole.Path.Clean

  # The most points in a tile with no tiles in it.
  @many 32
  # The work, in the steps of `Clean.work/2`: one look at a tile, at a point in it, a search for the place of a point on a curve, and one look at a curve with the same ends.
  @tile 15
  @look 10
  @on 300
  @form 10

  @doc "The parts with whole numbers as the ends of each curve, and each still closed. Throws `:hard` when the work is too large."
  def new(parts, near, work) do
    parts = for part <- parts, do: for({a, b, x, y, c, d} <- part, do: {{a, b}, {round(a), round(b)}, {x, y}, {c, d}, {round(c), round(d)}})
    all = for part <- parts, {_, p, _, _, _} <- part, uniq: true, do: p
    Clean.work(work, length(all) * 100)
    {to, kept} = one_point(all, near)
    # The ends of the old curves that moved, and how far, move the middle point too.
    parts = for part <- parts do
      for {p, a, m, q, b} <- part, {a, b} = {Map.fetch!(to, a), Map.fetch!(to, b)}, a != b, do: moved(m, p, q, a, b)
    end
    tiles = tiles(kept, near)
    {parts, _} = Enum.map_reduce(parts, %{}, fn part, forms -> part |> Enum.flat_map(&cut(&1, tiles, near / 2, work)) |> Enum.map_reduce(forms, &one_form(&1, &2, near, work)) end)
    parts
  end

  # ---- 1. The ends

  defp one_point(all, near) do
    {to, cells} = for {x, y} = p <- Enum.sort(all), reduce: {%{}, %{}} do
      {to, cells} ->
        {i, j} = {Integer.floor_div(x, near), Integer.floor_div(y, near)}
        beside = for u <- (i - 1)..(i + 1), v <- (j - 1)..(j + 1), q <- Map.get(cells, {u, v}, []), far = far(p, q), far <= near * near, do: {far, q}
        case beside do
          [] -> {Map.put(to, p, p), Map.update(cells, {i, j}, [p], &[p | &1])}
          _ -> {Map.put(to, p, beside |> Enum.min() |> elem(1)), cells}
        end
    end
    {to, cells |> Map.values() |> Enum.concat()}
  end
  defp far({x, y}, {a, b}), do: (x - a) * (x - a) + (y - b) * (y - b)

  # The curve from `a` to `b` that was one from `p` to `q`.
  defp moved({x, y}, {px, py}, {qx, qy}, {ax, ay}, {bx, by}),
    do: {ax, ay, Clean.between(x + (ax - px + bx - qx) / 2, ax, bx), Clean.between(y + (ay - py + by - qy) / 2, ay, by), bx, by}

  # ---- 2. The ends on a curve

  # The points stand in tiles, about one or two in each when they are spread well: `{size of a tile, box of the points, tiles}`. A tile with many points has tiles in it again.
  defp tiles([], _), do: []
  defp tiles(points, near) do
    {{l, r}, {t, b}} = {points |> Enum.map(&elem(&1, 0)) |> Enum.min_max(), points |> Enum.map(&elem(&1, 1)) |> Enum.min_max()}
    size = max(near, ceil(max(r - l, b - t) / min(256, ceil(:math.sqrt(length(points))))))
    tiles = Enum.group_by(points, fn {x, y} -> {Integer.floor_div(x, size), Integer.floor_div(y, size)} end)
    {size, {l, r, t, b}, if(size > near, do: Map.new(tiles, fn {key, points} -> {key, if(Enum.drop(points, @many) == [], do: points, else: tiles(points, near))} end), else: tiles)}
  end
  # The points in a box. Each look counts before it happens, because many curves can look at many points.
  defp in_box({size, {l, r, t, b}, tiles}, {left, right, top, bottom} = box, work) do
    {is, js} = {floor(max(left, l) / size)..floor(min(right, r) / size)//1, floor(max(top, t) / size)..floor(min(bottom, b) / size)//1}
    Clean.work(work, Range.size(is) * Range.size(js) * @tile)
    for i <- is, j <- js, %{{^i, ^j} => tile} <- [tiles], p <- in_box(tile, box, work), do: p
  end
  defp in_box(points, {left, right, top, bottom}, work) do
    Clean.work(work, length(points) * @look)
    for {x, y} = p <- points, x >= left and x <= right and y >= top and y <= bottom, do: p
  end
  defp cut({a, b, x, y, c, d} = curve, tiles, near, work) do
    box = {min(a, c) - near, max(a, c) + near, min(b, d) - near, max(b, d) + near}
    # The curve lies between the straight line of its ends and a line beside it. This is how far they are apart, times the length of the straight line.
    {u, v} = {c - a, d - b}
    {high, room} = {((x - a) * v - (y - b) * u) / 2, near * (abs(u) + abs(v)) + 1}
    points = for {g, h} = p <- in_box(tiles, box, work), away = (g - a) * v - (h - b) * u, away >= min(high, 0) - room and away <= max(high, 0) + room, p != {a, b} and p != {c, d}, do: p
    Clean.work(work, length(points) * @on)
    cuts = for p <- points, t = on(curve, p, near), do: {t, p}
    case Enum.sort(cuts) do
      [] -> [curve]
      cuts ->
        {out, _} = Enum.map_reduce(cuts ++ [{1.0, {c, d}}], {0.0, {a, b}}, fn {t, q} = to, {s, p} ->
          {moved({Clean.mixed(a, x, c, s, t), Clean.mixed(b, y, d, s, t)}, at(curve, s), at(curve, t), p, q), to}
        end)
        out
    end
  end
  defp at({a, b, x, y, c, d}, t), do: {Clean.mixed(a, x, c, t, t), Clean.mixed(b, y, d, t, t)}

  # Where the curve is nearest to the point, or nil when that is farther than `near` or at an end. The curve goes one way, so its places at the height of the point and at the x of the point are good starts.
  defp on({a, b, x, y, c, d} = curve, {u, v} = p, near) do
    starts = for {{_, t}, one, two} <- [{Clean.on_line(curve, v), b, d}, {Clean.on_line({b, a, y, x, d, c}, u), a, c}], one != two, do: t |> max(0.0) |> min(1.0)
    {far, t} = starts |> Enum.map(&{far(at(curve, &1), p), &1}) |> Enum.min()
    # One coordinate of the place is right. So the curve is not near when it is far even for a steep turn.
    if far > 64 * near * near and far > 0.01 * far({a, b}, {c, d}) do
      nil
    else
      {far, t} = Enum.reduce(1..4, {far, t}, fn _, best -> nearer(curve, p, best) end)
      if far <= near * near and t > 0 and t < 1, do: t
    end
  end
  # One step of Newton toward the place where the line to the point stands square on the curve.
  defp nearer({a, b, x, y, c, d} = curve, {u, v} = p, {far, t}) do
    {{px, py}, sx, sy} = {at(curve, t), (x - a) * (1 - t) + (c - x) * t, (y - b) * (1 - t) + (d - y) * t}
    under = 2 * (sx * sx + sy * sy) + (px - u) * (a - 2 * x + c) + (py - v) * (b - 2 * y + d)
    s = if under > 0, do: (t - ((px - u) * sx + (py - v) * sy) / under) |> max(0.0) |> min(1.0), else: t
    min({far, t}, {far(at(curve, s), p), s})
  end

  # ---- 3. The same form

  # `forms` has the middle points of the curves so far by their two ends.
  defp one_form({a, b, x, y, c, d}, forms, near, work) do
    {u, v} = {c - a, d - b}
    long = :math.sqrt(u * u + v * v)
    middle = {(a + c) / 2, (b + d) / 2}
    # Along the straight line between the ends and across it.
    turned = fn {x, y} -> {((x - elem(middle, 0)) * u + (y - elem(middle, 1)) * v) / long, ((x - elem(middle, 0)) * v - (y - elem(middle, 1)) * u) / long} end
    {along, across} = turned.({x, y})
    m = if abs(across) <= near / 2, do: middle, else: {x, y}
    key = {min({a, b}, {c, d}), max({a, b}, {c, d})}
    others = Map.get(forms, key, [])
    Clean.work(work, length(others) * @form)
    same = Enum.find(others, fn other ->
      {s, t} = turned.(other)
      abs(t - across) <= 2 * near and abs(s - along) * max(abs(t), abs(across)) <= near * long
    end)
    {x, y} = same || m
    {{a, b, x, y, c, d}, if(same, do: forms, else: Map.put(forms, key, [m | others]))}
  end
end
