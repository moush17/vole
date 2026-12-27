defmodule Vole.Path.Ops do
  @moduledoc false
  # Operations on the insides of two paths: union, intersection, difference, xor. The steps of the result have no part that lies over another part.
  #
  # The work happens on a grid with 2^22 steps for the size of both paths, so the unit of the path and its place do not count.
  # `Vole.Path.Weld` makes almost equal edges equal, and `Vole.Path.Clean` keeps each edge that has the inside of the result on one side only.
  alias Vole.Path
  alias Vole.Path.{Clean, Weld}

  @steps 4_194_304
  # How near is equal, in steps of the grid.
  @near 16
  # The pieces of a cubic curve or an arc lie at most this part of its size away from it, and at most 1/64. So a circle that touches an edge does not go over it by more than @near.
  # This does not look at the other path, so one curve has the same pieces in each operation.
  @fine 131_072
  @far 1_048_576

  @doc "The steps of the result. The second path can be nil. `op` gets two booleans, see `Vole.Path.Clean.both/7`."
  def new(a, b, op, rule) when rule in [:nonzero, :even_odd] do
    {a, b} = {parts(a), parts(b)}
    case Enum.concat(a ++ b) do
      [] -> []
      all ->
        {{left, right}, {top, bottom}} = Clean.box(all)
        # The grid lies on the whole numbers. So they, their halves and so on stay as they are.
        grid = @steps / 2 ** ceil(:math.log2(max(max(right - left, bottom - top), 0.001)))
        {u, v} = {floor(left * grid), floor(top * grid)}
        work = :counters.new(1, [])
        [a, b] = for parts <- [a, b], do: for(part <- parts, do: for({x0, y0, x1, y1, x2, y2} <- part, do: {x0 * grid - u, y0 * grid - v, x1 * grid - u, y1 * grid - v, x2 * grid - u, y2 * grid - v}))
        case result(a, b, op, rule, work) do
          :hard -> raise ArgumentError, "this operation on paths is too much work or not exact enough. Fewer curves that cross each other, or smaller pieces, can help"
          parts ->
            # An end that did not move has the numbers of its path again, and not those of the grid.
            old = Map.new(all, fn {x, y, _, _, _, _} -> {{round(x * grid - u) / 1, round(y * grid - v) / 1}, {x, y}} end)
            Enum.flat_map(parts, &steps(&1, old, fn {x, y} -> {(x + u) / grid, (y + v) / grid} end))
        end
    end
  end
  def new(_, _, _, rule), do: raise(ArgumentError, "the rule of a path is :nonzero or :even_odd, and not #{inspect(rule)}")

  defp result(a, b, op, rule, work) do
    {first, second} = (a ++ b) |> Weld.new(@near, work) |> Enum.split(length(a))
    Clean.both(first, second, [{Enum.concat(a), 1}, {Enum.concat(b), 1_048_576}], op, rule, {@near, 3 * @near}, work)
  catch
    :hard -> :hard
  end

  # The closed parts of a path as curves that go one way.
  defp parts(nil), do: []
  defp parts(%Path{steps: steps}) do
    {parts, _, _, _, _} = Enum.reduce(if(steps == [], do: [], else: steps ++ [close: true]), {[], [], nil, nil, 0}, &Path.step(&1, &2, near(&1, &2)))
    for part <- Enum.reverse(parts), part != [], do: part |> Enum.reverse() |> Enum.flat_map(&Path.one_way/1)
  end
  defp near({:curve, {c, d, p}}, {_, _, {_, _} = at, _, _}) do
    {{l, r}, {t, b}} = {[at, c, d, p] |> Enum.map(&elem(&1, 0)) |> Enum.min_max(), [at, c, d, p] |> Enum.map(&elem(&1, 1)) |> Enum.min_max()}
    fine(max(r - l, b - t))
  end
  defp near({:arc, {_, radius, _, _}}, _), do: fine(radius)
  defp near(_, _), do: 1.0
  defp fine(size), do: (size / @fine) |> min(1 / 64) |> max(1.0e-9)

  # ---- The steps of one part

  defp steps(part, old, back) do
    lines = Enum.map(part, fn {a, b, x, y, c, d} -> {{a, b}, if(x == (a + c) / 2 and y == (b + d) / 2, do: nil, else: {x, y}), {c, d}} end)
    [first | rest] = Enum.reduce(lines, [], &on/2) |> Enum.reverse()
    # The part can start in the middle of a line.
    [{from, _, _} | _] = lines = case rest != [] && on(first, [List.last(rest)]) do
      [one] -> [one | Enum.drop(rest, -1)]
      _ -> [first | rest]
    end
    out = fn p -> old |> Map.get_lazy(p, fn -> back.(p) end) |> inside() end
    steps = Enum.map(lines, fn {_, nil, q} -> {:line, out.(q)}; {_, m, q} -> {:curve, {inside(back.(m)), out.(q)}} end)
    steps = if match?({:line, _}, List.last(steps)), do: Enum.drop(steps, -1), else: steps
    [{:from, out.(from)} | steps] ++ [close: true]
  end
  # A piece of an arc can go a little over its circle, and so over the largest number of a path.
  defp inside({x, y}), do: {Clean.between(x, -@far, @far), Clean.between(y, -@far, @far)}
  # A line that goes on in the same direction is one line.
  defp on({{x, y} = p, nil, {c, d} = q}, [{{a, b} = o, nil, p} | rest] = all),
    do: if((x - a) * (d - y) == (y - b) * (c - x) and (x - a) * (c - x) + (y - b) * (d - y) > 0, do: [{o, nil, q} | rest], else: [{p, nil, q} | all])
  defp on(line, all), do: [line | all]
end
