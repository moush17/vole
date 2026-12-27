# The right numbers of the shaders of `shader_groups.ex`, written by hand, and how close a number must be.
defmodule Vole.ShaderNumbers do
  @doc "The shader, its push constants without `out`, the struct that must stand in `out`, and values for its specialization constants. A subgroup of the card has `lanes` members."
  def programs(lanes \\ 32) do
    [
      {Loops, :run, %Loops.Push{n: 5}, %Loops.Out{sum: 15, odd: 4, grid: 84, made: [5.0, 6.5, 8.0, 9.5, 11.0], over: 40.0, down: 117, last: 6, empty: 7, each: [0, 5, 10],
        halted: 7, pair: 55, squares: [0, 1, 4, 9], known: 14}, []},
      {Data, :run, %Data.Push{n: 5, nodes: for(v <- [10, 20, 30], into: <<>>, do: <<v::little-32, 0::96>>)}, %Data.Out{picked: 4.0, table: 40, changed: [1.0, 2.0, 4.0, 9.0],
        pairs: [%Data.Pair{a: 5, list: [1.0, 2.0, 3.0]}, %Data.Pair{a: 1, list: [7.0, 0.0, 0.0]}], several: 500, jump: 11, both: 2, grades: {100, 200, 6}, macro: 10, vector: {1.0, 6.0, 3.0},
        swapped: {3.0, 2.0, 1.0, 1.0}, part: 4.0, bits: 1084227584, back: 1.0, chain: 30, behind: 20}, []},
      {Data, :dead, %Data.Reach{n: 5}, %Data.Last{value: 3}, []},
      {Data, :order, %Data.Turns{}, %Data.Order{count: 6, first: 1, turn: 2, made: [1, 7, 7, 7]}, []},
      {Numbers, :run, %Numbers.Push{n: 5}, %Numbers.Out{
        small: %Numbers.Small{a: 1, b: 106, c: 34464, d: -5, e: 2.5, f: {0, 1, 2, 4}, g: {1.0, 3.0, -4.0}, wide: -5, back: -1},
        large: %Numbers.Large{a: 5497558138880, b: -15000000000, c: 1.0, d: 2.2360679775, e: {2.5, 0.5}, f: 3},
        whole: %Numbers.Whole{product: {2820130816, 4}, sum: {4, 1}, less: {4294967294, 1}, rests: {-2, 3, -3, 0}, both: {4, 0, 1}, part: -1, rest: 2.5, shift: -4, cut: -2, round: 2},
        matrices: %Numbers.Matrices{mv: {4.0, 6.0}, vm: {5.0, 11.0}, mm: {{7.0, 10.0}, {15.0, 22.0}}, turned: {{1.0, 3.0}, {2.0, 4.0}}, det: -2.0, one: {1.0, 1.0}, outer: {{3.0, 6.0}, {4.0, 8.0}, {5.0, 10.0}},
          sum: {{0.5, 1.0}, {1.5, 2.0}}, column: {3.0, 4.0}, cell: 3.0, three: {1.0, 2.0, 3.0}, loaded: {3.0, 7.0}, large: {{6.25, 1.25}, {1.25, 0.25}}}}, []},
      {Maths, :run, %Maths.Push{n: 5}, %Maths.Out{angles: {3.14159265, 180.0, 0.47942554, 0.87758256}, turns: {0.54630249, 0.52359878, 1.04719755}, large: {0.46364761, 0.52109531, 1.12762597},
        more: {0.46211716, 0.48121183, 1.3169579, 0.54930614}, atan2: 0.46364761, powers: {1.64872127, 1.60943791, 1.41421356, 2.32192809}, roots: {2.23606798, 0.4472136, 2.23606798},
        whole: {-3.0, -2.0, -2.0, -2.0}, parts: {0.75, 1.0, 5.0, -1.0}, limits: {0.5, 5.0, 2.0}, steps: {0.0, 0.5, 2.0, 11.0}, lengths: {5.0, 5.09901951, 25.0},
        cross: {4.0, -3.0, 0.0}, normal: {0.6, 0.8, 0.0}, forward: {-3.0, -4.0, 0.0}, reflected: {1.0, 1.0, 0.0}, refracted: {0.0, -1.0, 0.0}, tests: {1, 1, 0, 0}, equal: {1, 0, 1}, chosen: {-1.0, 4.0, 0.0},
        bits: {2, 2684354560, 3, 2}, cut: {188, 61455}, signed: {2, 5, -1, -68}, modf: {0.25, 5.0}, frexp: 0.625, exponent: 3, ldexp: 5.0,
        packed: [16711935, 33151, 65535, 2147581951, 3221240832], four: [{1.0, 0.0, 1.0, 0.0}, {1.0, -1.0, 0.0, 0.0}], two: [{1.0, 0.0}, {1.0, -1.0}, {1.0, -2.0}]}, []},
      {Parallel, :atomics, %Parallel.Push{n: 5}, %Parallel.Out{total: 10080, added: 64, less: 4294967232, low: -63, high: 63, ored: 4294967295, xored: 4294967295, masked: 4294967040, door: 1, first: 1,
        owner: 7, winners: 1, large: 549755813888, half: 32.0, place: {7, 7, 0}, groups: {1, 1, 1}}, []},
      {Parallel, :subgroups, %Parallel.Look{}, %Parallel.Seen{size: lanes, count: div(64, lanes), right: List.duplicate(64, 16)}, []},
      {Parallel, :constants, %Parallel.Sized{}, %Parallel.Sizes{count: 5, half: 3.0, on: 1, size: 5}, [{0, <<5::little-32>>}, {1, <<1::little-32>>}]}
    ]
  end

  @doc "How close a number of a program must be on the card, for `differences/3`. Sines and arcs are not exact there."
  def limit(Maths), do: fn
    [:angles, i] when i > 1 -> ProgramWord.limits().sines
    [:turns, 0] -> ProgramWord.limits().tangent
    [name | _] when name in [:turns, :atan2] -> ProgramWord.limits().turns
    [:large, 0] -> ProgramWord.limits().turns
    _ -> ProgramWord.near()
  end
  def limit(_), do: ProgramWord.near()

  @doc "The parts of a value that are not right, as `{path, right, found}`. Whole numbers cannot differ, and floats by a part of the value and a number. `limit` is these two, or a function that gives them for a path."
  def differences(right, found, limit \\ {1.0e-5, 0.0}, path \\ []) do
    {part, more} = if is_function(limit), do: limit.(path), else: limit
    case right do
      %m{} -> for {name, _, _} <- m.__shader__(:fields), d <- differences(Map.fetch!(right, name), Map.fetch!(found, name), limit, path ++ [name]), do: d
      t when is_tuple(t) -> differences(Tuple.to_list(t), Tuple.to_list(found), limit, path)
      l when is_list(l) -> for {{a, b}, i} <- Enum.with_index(Enum.zip(l, found)), d <- differences(a, b, limit, path ++ [i]), do: d
      f when is_float(f) and is_float(found) and abs(f - found) <= part * abs(f) + more -> []
      ^found -> []
      _ -> [{path, right, found}]
    end
  end
end
