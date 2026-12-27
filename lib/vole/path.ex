defmodule Vole.Path do
  @moduledoc """
  A shape of lines and curves, made one time and ready for the card. A path is a plain struct: you can keep it, send it to another process and use it many times.

      heart = Vole.Path.new(from: {50, 30}, curve: {{50, 0}, {0, 0}, {0, 35}}, curve: {{0, 65}, {50, 80}, {50, 100}},
                            curve: {{50, 80}, {100, 65}, {100, 35}}, curve: {{100, 0}, {50, 0}, {50, 30}}, close: true)
      Vole.Path.box(heart)                     # about {0, 8.1, 100, 100}
      Vole.Path.inside?(heart, {50, 60})       # true

  A path is a list of steps. x goes to the right and y goes down, in pixels.

  | Step | What it does |
  |---|---|
  | `from: {x, y}` | starts a part. The first step of each path is this one |
  | `line: {x, y}` | a straight line to this point |
  | `curve: {c, p}` | a curve to the point `p`, pulled to the point `c` (quadratic) |
  | `curve: {c1, c2, p}` | a curve to the point `p` that leaves toward `c1` and comes from `c2` (cubic) |
  | `arc: {center, radius, a, b}` | a part of a circle, from the angle `a` to the angle `b` in radians. 0 is to the right, and a larger angle goes with the clock. A straight line goes to its start |
  | `close: true` | a straight line back to the start of the part. A next step without `from:` goes on from there |

  A path can have many parts. An open part is filled as if it was closed. `Vole.Text.path/1` gives the letters of a text as a path.

  ## What is inside

  A path can cross itself, and a part can lie in another part. With the rule `:nonzero` a point is inside when the lines around it go around it, counted with their direction. So a hole is a part that goes the other way.
  With `:even_odd` each second layer is a hole, in any direction.

  ## Limits

  The steps can come from a stranger. A wrong step raises an `ArgumentError`, and a path always takes a limited time and a limited amount of memory.

  - Each number is at most 1,048,576 from 0. The whole circle of an `arc:` stays in this range too.
  - A path has at most 65,536 curves. A line is one curve, and Vole cuts long and bent curves into more.
  """
  import Kernel, except: [length: 1]
  alias Vole.Path.{Clean, Measure, Ops, Stroke}

  @far 1_048_576
  @curves 65_536
  # After the cleaning, see `Vole.Path.Clean`.
  @most @curves * 4 + 1024
  @more "a path or the outline of a stroke has at most #{@curves} curves, and this one has more"

  # `key` is the md5 of the steps. `step` is the largest scale for which the path is exact. `count` is the number of curves, and `fullest` the number of curves in the fullest row of the last level.
  # `clean: false` says that some part can lie over another part, so the card must count the points. `block` has the bytes for the card, see `block/3`.
  defstruct [:steps, :key, :step, :rule, clean: true, box: {0.0, 0.0, 0.0, 0.0}, count: 0, fullest: 0, block: <<>>]

  @doc """
  Makes a path from its steps. The table above has all of them.

      Vole.Path.new(from: {0, 0}, line: {40, 0}, curve: {{40, 30}, {0, 30}}, close: true)
      Vole.Path.new(from: {100, 50}, arc: {{50, 50}, 50, 0, 2 * :math.pi()}, close: true)

  A path with nothing inside, such as one line, is right too. It fills nothing.
  """
  def new(steps), do: steps |> Vole.Options.proper!("the steps of a path are a list") |> new(1)
  defp new(steps, step), do: fit(%__MODULE__{steps: steps, key: :erlang.md5(:erlang.term_to_binary(steps))}, step, :nonzero)

  @doc """
  A path of straight lines from point to point.

      Vole.Path.points([{0, 0}, {40, 10}, {80, 0}])
  """
  def points([]), do: new([])
  def points([first | rest]), do: new([{:from, first} | Enum.map(Vole.Options.proper!(rest, "the points are a list of {x, y}"), &{:line, &1})])

  @doc """
  The smallest rectangle around all that is inside: `{left, top, right, bottom}`. It is `{0.0, 0.0, 0.0, 0.0}` when nothing is inside.

      Vole.Path.box(Vole.Path.new(from: {10, 20}, line: {50, 20}, line: {10, 60}))      # {10.0, 20.0, 50.0, 60.0}
  """
  def box(%__MODULE__{box: box}), do: box

  @doc """
  Is this point inside of the path? For example, to find out if the mouse is on a shape.

      path = Vole.Path.new(from: {0, 0}, line: {40, 0}, line: {0, 40})
      Vole.Path.inside?(path, {10, 10})      # true
      Vole.Path.inside?(path, {30, 30})      # false

  The third argument is the rule, `:nonzero` or `:even_odd`.
  """
  def inside?(path, point, rule \\ :nonzero)
  def inside?(%__MODULE__{}, point, _) when not (tuple_size(point) == 2 and is_number(elem(point, 0)) and is_number(elem(point, 1))), do: raise(ArgumentError, "a point is {x, y}, and not #{inspect(point, limit: 5)}")
  def inside?(%__MODULE__{box: {left, top, right, bottom}} = path, {x, y}, rule) when rule in [:nonzero, :even_odd] do
    # What is inside with `:even_odd` is inside with `:nonzero` too, so the box of `:nonzero` holds for both.
    if path.rule == :nonzero and (x < left or x > right or y < top or y > bottom) do
      false
    else
      sum = for {_, a, _, _, _, b} = curve <- path |> parts(near(path)) |> Enum.concat(), a <= y != b <= y, elem(Clean.on_line(curve, y), 0) < x, reduce: 0, do: (n -> if(b > a, do: n + 1, else: n - 1))
      Clean.inside?(sum, rule)
    end
  end

  @doc """
  The outline of a line along the path, as a new path. Fill it to draw the line, or ask `inside?/2` if the mouse is on the line.

      line = Vole.Path.points([{10, 40}, {60, 10}, {110, 40}])
      Vole.Path.stroke(line, {6, []})
      Vole.Path.stroke(line, {6, join: :round, cap: :round, dash: [12, 9]})

  The first value is the width in pixels, and the second one is a list of options:

  | Option | What it does |
  |---|---|
  | `join:` | a corner: `:miter` (sharp, the default), `:round` or `:bevel` (cut off) |
  | `miter:` | the longest sharp corner, in widths of the line, 4 when nothing is given. A longer corner is cut off as with `:bevel` |
  | `cap:` | an end of a line: `:butt` (stops at the last point, the default), `:round` or `:square`. The last two go on for half of the width |
  | `start_cap:`, `end_cap:` | another form for the start or the end only |
  | `dash:` | the length of a dash, then of a gap, then of the next dash, and so on. The list starts again at its end. At most 16 numbers |
  | `offset:` | how far in this list the line starts. A larger one moves the dashes back to the start of the line |

  A part with `close: true` has no ends. Each dash has two. A part with only one point is a dot with the caps `:round` and `:square`, and nothing with `:butt`.
  So `dash: [0, 14], cap: :round` is a row of dots.

  The outline is exact for the scale 1. The limits of a path hold for it too, and a stroke has at most 65,536 dashes.
  """
  def stroke(path, stroke), do: stroke(path, stroke, 1)

  @doc false
  # The outline for scales up to `step`.
  def stroke(%__MODULE__{steps: steps}, stroke, step), do: steps |> Stroke.new(stroke, near(%__MODULE__{steps: steps, step: step})) |> new(step)

  @doc """
  All that is inside of the first path or of the second one, as a new path.

      a = Vole.Path.new(from: {0, 0}, line: {40, 0}, line: {40, 40}, line: {0, 40}, close: true)
      b = Vole.Path.new(from: {20, 0}, line: {60, 0}, line: {60, 40}, line: {20, 40}, close: true)
      Vole.Path.box(Vole.Path.union(a, b))             # {0.0, 0.0, 60.0, 40.0}
      Vole.Path.box(Vole.Path.intersection(a, b))      # {20.0, 0.0, 40.0, 40.0}
      Vole.Path.box(Vole.Path.difference(a, b))        # {0.0, 0.0, 20.0, 40.0}

  The same holds for `union/3`, `intersection/3`, `difference/3`, `xor/3` and `simplify/2`:

  - The last argument is the rule for what is inside of the paths that you give, `:nonzero` or `:even_odd`, as for `inside?/3`. When the two paths have different rules, call `simplify/2` with one of them first.
  - No part of the result lies over another part, and a hole goes the other way. So the result looks the same with both rules.
  - Edges can touch, cross and lie on each other, also when they are only almost equal. The size of both paths together counts here: edges and points that are nearer than 1/260,000 to 1/130,000 of it are equal, and what is thinner than that goes away.
    For paths of 1,000 pixels, this is 0.004 pixels. Beside a path of 2,000,000 pixels, 8 pixels count as nothing. So do not use a huge rectangle for "everywhere".
  - The result has lines and quadratic curves (`curve: {c, p}`). A cubic curve or an arc becomes some of them, at most 1/130,000 of its size away and never more than 1/64.
  - A result can be the input of the next operation. It is made for no scale: enlarged, the distances above grow with it. For a large zoom, do the operation on the enlarged paths.
  - The outer edge of a result goes against the clock on the screen, and a hole goes with it, whatever the directions of the paths were. Where a part starts and which part comes first are not fixed.
  - An open part counts as closed.

  An operation costs much more than a picture of the path: about 1 ms for two rectangles, 10 ms for curves that cross, and 50 ms for a word in a shape. So keep the result.
  It raises an `ArgumentError` when it is too much work, or when its own check, 64 lines through both paths and the result, finds a wrong place.

  The paths and the result have at most 65,536 pieces of curves each. A line or a quadratic curve is one piece, also a very small one. A circle has about 40 pieces, a quarter of a circle as a cubic curve 15, and a cubic curve in the form of an S 35.
  Curves over 2,000 pixels have more. So 1,500 round dots are near the limit, and in one level row they are too much work. More dots can go through `simplify/2` in groups, or stand as they are in a path for a picture.
  """
  def union(%__MODULE__{} = a, %__MODULE__{} = b, rule \\ :nonzero), do: operation(a, b, &(&1 or &2), rule)

  @doc "What is inside of both paths, as a new path. See `union/3`, which has the rules for all operations."
  def intersection(%__MODULE__{} = a, %__MODULE__{} = b, rule \\ :nonzero), do: operation(a, b, &(&1 and &2), rule)

  @doc "What is inside of the first path and not of the second one, as a new path. See `union/3`, which has the rules for all operations."
  def difference(%__MODULE__{} = a, %__MODULE__{} = b, rule \\ :nonzero), do: operation(a, b, &(&1 and not &2), rule)

  @doc "What is inside of one of the two paths, and not of both, as a new path. `MapSet` calls this `symmetric_difference`. See `union/3`, which has the rules for all operations."
  def xor(%__MODULE__{} = a, %__MODULE__{} = b, rule \\ :nonzero), do: operation(a, b, &(&1 != &2), rule)

  @doc """
  The same shape with no edge that crosses another one, and nothing that lies over another part. See `union/3`, which has the rules for all operations.

      star = Vole.Path.points([{50, 0}, {80, 90}, {0, 35}, {100, 35}, {20, 90}])
      Vole.Path.simplify(star)                 # the outline of the star, with 10 points
      Vole.Path.simplify(star, :even_odd)      # five triangles, with nothing in the middle

  With `stroke/2` this is the true outline of a line, for example for a cutter or a plotter:

      star |> Vole.Path.stroke({6, join: :round}) |> Vole.Path.simplify()
  """
  def simplify(%__MODULE__{} = path, rule \\ :nonzero), do: operation(path, nil, fn a, _ -> a end, rule)

  defp operation(a, b, op, rule) do
    for %__MODULE__{steps: steps} <- [a, b], do: reach(steps)
    a |> Ops.new(b, op, rule) |> new()
  rescue
    # The limit of `enough/1`, for the pieces of the paths or for the result.
    e in ArgumentError -> if e.message == @more, do: raise(ArgumentError, "an operation on paths has at most #{@curves} pieces of curves, and these paths or their result have more. The docs of Vole.Path.union/3 say how many pieces a curve has"), else: reraise(e, __STACKTRACE__)
  end

  @doc """
  How long all lines of the path are together, in pixels. The line of a `close: true` counts, and the way from one part to the next one does not.

      Vole.Path.length(Vole.Path.points([{0, 0}, {30, 40}, {30, 100}]))      # 110.0
  """
  def length(%__MODULE__{} = path), do: path |> pieces() |> Measure.sum()
  # A path can come from a stranger, as a struct with any steps in it.
  defp pieces(%__MODULE__{steps: steps}), do: (reach(steps); Measure.parts(steps))

  @doc """
  The point at a distance from the start of the path, and the direction of the path there: `{{x, y}, {u, v}}`. The direction has the length 1.

      road = Vole.Path.new(from: {0, 0}, line: {100, 0}, curve: {{150, 0}, {150, 50}})
      {{x, y}, {u, v}} = Vole.Path.at(road, 60)       # {{60.0, 0.0}, {1.0, 0.0}}
      angle = :math.atan2(v, u)                       # to turn an arrow or a car along the road

  A distance under 0 gives the start, and one over the length gives the end. In a corner, the direction is the one from which the path comes. The path needs at least one line.

  Each call measures the whole path again. So 500 letters on a path of 1,000 curves cost 500,000 curves: keep the places, and do not ask for them in each picture.
  """
  def at(%__MODULE__{} = path, distance), do: (path |> pieces() |> Measure.at(distance(distance)) || raise(ArgumentError, "this path has no length, so it has no place with a direction"))

  @doc """
  The piece of the path between two distances from its start, as a new path. For example, to draw a line that grows:

      Vole.Path.part(road, 0, Vole.Path.length(road) * share)

  Both numbers are distances: `part(road, 10, 30)` goes from the distance 10 to the distance 30, so it is 20 long. It is empty when `to` is not over `from`.

  Its steps are of the same kind as those of the path. It ends open, but a closed part of the path that is in it as a whole stays closed.
  It does not go on over the start of a closed part. For a piece across the start of a circle, take the piece before it and the piece after it, and draw both. They have no joint between them.
  """
  def part(%__MODULE__{} = path, from, to), do: path |> pieces() |> Measure.cut(distance(from), distance(to)) |> new()
  # A path can be much longer than the largest number of a point. The end of this range is over each length, and a float can hold it.
  defp distance(v) when is_number(v), do: v |> max(0) |> min(1.0e300)
  defp distance(v), do: raise(ArgumentError, "not a number, but a distance along a path is one: #{inspect(v)}")

  @doc false
  # The path for scales up to `step` and for this rule. `new/1` makes the step 1.
  def fit(path, step, rule) when rule in [:nonzero, :even_odd] do
    path = %__MODULE__{steps: path.steps, key: path.key, step: step, rule: rule}
    parts = parts(path, near(path))
    case Clean.new(parts, grid(path), rule) do
      :hard -> block(path, Enum.concat(parts), if(rule == :even_odd, do: 3, else: 2))
      curves -> block(path, curves, 0)
    end
  end

  @doc false
  # `fit/3` for a circle, or for two around one center: the outer one goes from a full turn to 0, and the inner one the other way. No part of them is thinner than `thin`. When this is more than what a curve can be away from its circle,
  # they are clean already, and the search for places where they cross, which takes most of the time, does not run.
  def rings(path, step, thin) do
    path = %__MODULE__{steps: path.steps, key: path.key, step: step, rule: :nonzero}
    near = near(path)
    if thin > 5 * near, do: block(path, path |> parts(near) |> Enum.concat(), 0), else: fit(path, step, :nonzero)
  end

  @doc false
  # The curves of each closed part, with no cleaning, for `Vole.Sums`. With a stroke they are those of its outline, in short pieces.
  def parts(%__MODULE__{} = path, stroke, step) do
    path = %__MODULE__{steps: path.steps, step: step}
    if(stroke, do: %{path | steps: Stroke.new(path.steps, stroke, near(path), 4)}, else: path) |> then(&parts(&1, near(&1)))
  end

  # The steps of the grid in one unit. One pixel has 256 steps at the scale `step`. No number is over 2^24 steps, so the card has each point of the grid exactly.
  defp grid(path), do: grid(256 * path.step, reach(path.steps))
  defp grid(grid, reach) when grid * reach > 16_777_216, do: grid(grid / 2, reach)
  defp grid(grid, _), do: grid

  # How far a curve can be from the true one: 0.05 pixels.
  defp near(path), do: 12.8 / grid(path)

  # ---- The steps

  # Checks all steps, and gives the largest distance of a point from 0.
  defp reach(steps) when is_list(steps), do: Enum.reduce(steps, 0, &max(far(&1), &2))
  defp reach(steps), do: raise(ArgumentError, "a path is a list of steps, and not #{inspect(steps)}")
  defp far({kind, p}) when kind in [:from, :line], do: point(p)
  defp far({:curve, {c, p}}), do: max(point(c), point(p))
  defp far({:curve, {c, d, p}}), do: max(point(c), max(point(d), point(p)))
  defp far({:arc, {center, radius, a, b}}) do
    Enum.each([a, b], &number/1)
    number(radius) == radius || raise ArgumentError, "the radius of an arc is not under 0, and not #{inspect(radius)}"
    reach = point(center) + radius
    reach <= @far || raise ArgumentError, "an arc is at most #{@far} from 0, also the rest of its circle. So its radius plus each number of its center is not over that"
    reach
  end
  defp far({:close, true}), do: 0
  defp far(other), do: raise(ArgumentError, "not a step of a path: #{inspect(other, limit: 5, printable_limit: 80)}. A step is from: {x, y}, line: {x, y}, curve: {control, to}, curve: {control, control, to}, arc: {center, radius, from, to} or close: true")
  defp point({x, y}), do: max(number(x), number(y))
  defp point(other), do: raise(ArgumentError, "not a point of a path: #{inspect(other, limit: 5, printable_limit: 80)}. A point is {x, y}")
  @doc false
  # An error does not show a number that is too large, because it can have a million digits.
  def number(v) when is_number(v) and abs(v) <= @far, do: abs(v)
  def number(v) when is_number(v), do: raise(ArgumentError, "a number of an item, a path or a stroke is at most #{@far} from 0, and this one has a larger one")
  def number(v), do: raise(ArgumentError, "not a number: #{inspect(v, limit: 5, printable_limit: 80)}. The places, sizes and turns of items, paths and strokes are numbers")

  # The curves of each part, `{x0, y0, x1, y1, x2, y2}`, each closed. Each curve goes one way in x and in y. Level lines stay, because they count in a turned pixel.
  defp parts(path, near) do
    {parts, last, at, start, n} = Enum.reduce(path.steps, {[], [], nil, nil, 0}, &step(&1, &2, near))
    parts = for part <- [closed(last, at, start) | parts], part != [], do: part |> Enum.reverse() |> Enum.flat_map(&one_way/1)
    enough(n)
    parts |> Enum.map(&Kernel.length/1) |> Enum.sum() |> enough()
    Enum.reverse(parts)
  end
  defp enough(n), do: n <= @curves || raise(ArgumentError, @more)

  @doc false
  # The state has the parts before, the curves of this part from the last to the first, the point where it is, its start, and the number of curves so far.
  def step({:from, p}, {parts, part, at, start, n}, _), do: {[closed(part, at, start) | parts], [], p, p, n}
  def step(step, {_, _, nil, _, _}, _), do: raise(ArgumentError, "the first step of a path is from:, and not #{inspect(step)}")
  def step({:close, true}, {parts, part, at, start, n}, _), do: {[closed(part, at, start) | parts], [], start, start, n}
  def step({:line, p}, {parts, part, at, start, n}, _), do: {parts, line(part, at, p), p, start, more(n, 1)}
  def step({:curve, {{a, b}, {c, d} = p}}, {parts, part, {x, y}, start, n}, _), do: {parts, [{x, y, a, b, c, d} | part], p, start, more(n, 1)}
  # Equal pieces. The distance to one curve is under sqrt(3) / 36 of the third difference, and it falls with the third power of the number of pieces.
  def step({:curve, {{x1, y1}, {x2, y2}, {x3, y3} = p}}, {parts, part, {x0, y0}, start, n}, near) do
    size = max(abs(x3 - 3 * x2 + 3 * x1 - x0), abs(y3 - 3 * y2 + 3 * y1 - y0)) * :math.sqrt(2)
    count = max(ceil(:math.pow(size * 0.04812 / near, 1 / 3)), 1)
    n = more(n, count)
    at = fn
      t, a, _, _, _ when t == 0 -> a
      t, _, _, _, d when t == 1 -> d
      t, a, b, c, d -> (s = 1 - t; s * s * s * a + 3 * s * s * t * b + 3 * s * t * t * c + t * t * t * d)
    end
    speed = fn t, a, b, c, d -> 3 * ((1 - t) * (1 - t) * (b - a) + 2 * (1 - t) * t * (c - b) + t * t * (d - c)) end
    middle = fn s, t, a, b, c, d -> (at.(s, a, b, c, d) + at.(t, a, b, c, d)) / 2 + (speed.(s, a, b, c, d) - speed.(t, a, b, c, d)) * (t - s) / 4 end
    part = for i <- 1..count, reduce: part do
      part ->
        {s, t} = {(i - 1) / count, i / count}
        [{at.(s, x0, x1, x2, x3), at.(s, y0, y1, y2, y3), middle.(s, t, x0, x1, x2, x3), middle.(s, t, y0, y1, y2, y3), at.(t, x0, x1, x2, x3), at.(t, y0, y1, y2, y3)} | part]
    end
    {parts, part, p, start, n}
  end
  # Equal pieces. With half of the angle of a piece as h, its curve is at most radius * h^4 / 6 away, for h up to a quarter of pi.
  def step({:arc, {{x, y}, radius, a, b}}, {parts, part, at, start, n}, near) do
    half = if radius > 0, do: min(:math.pi() / 4, :math.pow(6 * near / radius, 0.25)), else: 1.0
    count = max(ceil(abs(b - a) / 2 / half), 1)
    n = more(n, count + 1)
    half = (b - a) / 2 / count
    on = fn angle, radius -> {x + radius * :math.cos(angle), y + radius * :math.sin(angle)} end
    # A full circle ends where the part starts, and not a rounding away from it.
    from = on.(a, radius) |> same(at, near)
    {part, p} = for i <- 1..count, reduce: {line(part, at, from), from} do
      {part, {u, v}} ->
        {c, d} = on.(a + (2 * i - 1) * half, radius / :math.cos(half))
        {g, h} = p = on.(a + 2 * i * half, radius) |> then(&if(i == count, do: same(&1, start, near), else: &1))
        {[{u, v, c, d, g, h} | part], p}
    end
    {parts, part, p, start, n}
  end
  @doc false
  # Stops before a step makes too many.
  def more(n, count), do: (enough(n + count); n + count)
  defp same({x, y} = p, {u, v} = q, near), do: if(abs(x - u) < near / 64 and abs(y - v) < near / 64, do: q, else: p)
  defp line(part, {x, y}, {a, b}), do: if(a == x and b == y, do: part, else: [{x, y, (x + a) / 2, (y + b) / 2, a, b} | part])
  defp closed([], _, _), do: []
  defp closed(part, at, start), do: line(part, at, start)

  @doc false
  # Cuts one curve where it turns around, into 1 to 3 curves.
  def one_way({x0, y0, x1, y1, x2, y2}) do
    cuts = Enum.sort(turn(x0, x1, x2) ++ turn(y0, y1, y2))
    {out, _} = Enum.flat_map_reduce(cuts ++ [1.0], 0.0, fn
      t, from when t <= from -> {[], from}
      t, from ->
        {ax, bx, cx} = cut(x0, x1, x2, from, t)
        {ay, by, cy} = cut(y0, y1, y2, from, t)
        {[{ax, ay, bx, by, cx, cy}], t}
    end)
    out
  end
  defp turn(a, b, c) do
    under = a - 2 * b + c
    t = if under == 0, do: 0.0, else: (a - b) / under
    if t > 0 and t < 1, do: [t], else: []
  end
  # The part from `s` to `t` in one coordinate. The control point must not leave the box of its curve, also after rounding.
  defp cut(p, q, r, s, t) do
    at = fn a, b -> u = p + (q - p) * a; v = q + (r - q) * a; u + (v - u) * b end
    {a, b, c} = {at.(s, s), at.(s, t), at.(t, t)}
    {a, min(max(b, min(a, c)), max(a, c)), c}
  end

  @doc false
  # A path can come from a stranger, as a struct with any bytes in it, and the card must not read or count beyond its block. Raises then, else the number of curves in the fullest row of the last level.
  def fullest(%__MODULE__{block: <<_::binary-16, count::little-32, rows::little-32, levels::little-32, flags::little-32, 0::128, rest::binary>>})
      when levels in 1..9 and rows == Bitwise.bsl(1, levels) - 1 and count in 1..@most and flags < 4 and byte_size(rest) >= count * 24 + rows * 8 do
    last = 2 ** (levels - 1)
    <<_::binary-size(^count * 24), first::binary-size((^rows - ^last) * 8), last::binary-size(^last * 8), entries::binary>> = rest
    n = div(byte_size(entries), 4)
    good = for(<<at::little-32, many::little-32 <- first <> last>>, reduce: true, do: (good -> good and at + many <= n)) and rem(byte_size(entries), 4) == 0 and
      for(<<e::little-32 <- entries>>, reduce: true, do: (good -> good and div(e, 2) < count))
    good || wrong()
    for <<_::32, many::little-32 <- last>>, reduce: 0, do: (most -> max(most, many))
  end
  def fullest(%__MODULE__{block: ""}), do: 0
  def fullest(_), do: wrong()
  defp wrong, do: raise(ArgumentError, "a path has wrong bytes. Vole.Path.new/1 makes a path from its steps")

  # ---- The bytes for the card, 4 for each number, little endian:
  #   the box, how many curves, how many rows in all levels, how many levels, the flags (1 is `:even_odd`, 2 is "count the points"), 16 bytes of 0
  #   24 bytes for each curve
  #   8 bytes for each row: the number of its first entry, and how many it has. The levels have 1, 2, 4 ... rows
  #   4 bytes for each entry: the number of the curve times 2, plus 1 when the curve starts in this row. The curve with the smallest left side comes first
  defp block(path, [], _), do: path
  defp block(path, curves, flags) do
    {{left, right}, {top, bottom}} = Clean.box(curves)
    if left == right or top == bottom, do: path, else: block(path, curves, flags, {left, top, right, bottom})
  end
  defp block(path, curves, flags, {left, top, right, bottom}) do
    {count, high} = {Kernel.length(curves), bottom - top}
    order = curves |> Enum.with_index(fn {a, b, _, _, c, d}, i -> {min(a, c), i, min(b, d), max(b, d)} end) |> Enum.sort()
    levels = levels(order, Clean.how_many(count, high, order |> Enum.map(fn {_, _, a, b} -> b - a end) |> Enum.sum(), 256), top, high, 1)
    {rows, _} = levels |> Enum.concat() |> Enum.map_reduce(0, fn row, at -> (n = Kernel.length(row); {<<at::little-32, n::little-32>>, at + n}) end)
    block = [
      <<left::float-little-32, top::float-little-32, right::float-little-32, bottom::float-little-32, count::little-32, Kernel.length(rows)::little-32, Kernel.length(levels)::little-32, flags::little-32, 0::128>>,
      for({a, b, c, d, e, f} <- curves, into: <<>>, do: <<a::float-little-32, b::float-little-32, c::float-little-32, d::float-little-32, e::float-little-32, f::float-little-32>>),
      rows, for(level <- levels, row <- level, e <- row, into: <<>>, do: <<e::little-32>>)
    ]
    %{path | clean: flags == 0, box: {left / 1, top / 1, right / 1, bottom / 1}, count: count, fullest: levels |> List.last() |> Enum.map(&Kernel.length/1) |> Enum.max(), block: IO.iodata_to_binary(block)}
  end

  defp levels(order, most, top, high, n) do
    row = fn y -> min(n - 1, max(0, floor((y - top) / high * n))) end
    rows = for {_, i, a, b} <- order, first = row.(a), r <- first..row.(b), reduce: %{} do
      rows -> (e = if(r == first, do: i * 2 + 1, else: i * 2); Map.update(rows, r, [e], &[e | &1]))
    end
    level = for r <- 0..(n - 1), do: Enum.reverse(Map.get(rows, r, []))
    if n >= most, do: [level], else: [level | levels(order, most, top, high, n * 2)]
  end
end
