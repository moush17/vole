# How a model of `Vole.Gltf.read/3` stands at a time, worked out in Elixir from its buffer as `lib/vole/model.ex` describes it. The tests compare the shaders with it.
#
#     {:ok, model} = Vole.Gltf.read(path, max)
#     pose = Pose.at(model, [{"Walk", 0.5, 0.3}, {"Run", 1.2, 0.7}])
#     {x, y, z} = Pose.corner(model, part, pose, i)
defmodule Vole.Test.Pose do
  @none 0xFFFFFFFF
  @here [1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0]

  @doc """
  `clips` are `{name, seconds, weight}`, and none is the pose at rest. A time over the length of a clip stands at its end.
  In a mix each weight counts for its part of all of them, and what a clip does not move goes in as it is at rest. Turns of a mix are added on the side of the first one, and then have the length 1 again.
  Gives `nodes` and `joints`, tuples of matrices with three rows of four, and `weights`, a tuple.
  """
  def at(%{bytes: b, move: %{nodes: {first, count}, joints: {joints, bones}, weights: {weights, shapes}} = move}, clips) do
    all = clips |> Enum.map(&elem(&1, 2)) |> Enum.sum()
    clips = for {name, time, weight} <- clips, weight > 0, {row, n} = Map.fetch!(move.clips, name), do: {weight / all, for(i <- 0..(n - 1)//1, into: %{}, do: channel(b, row + 8 * i, time))}
    mix = fn node, way, rest ->
      case for {k, moves} <- clips, do: {k, moves[{node, way}] || rest} do
        [] -> rest
        [{_, value}] -> value
        [{_, one} | _] = values -> for({k, v} <- values, do: scale(v, if(way == 1 and dot(one, v) < 0, do: -k, else: k))) |> sum() |> then(&if(way == 1, do: way(&1, one), else: &1))
      end
    end
    {nodes, moved} = Enum.reduce(0..(count - 1), {%{@none => @here}, []}, fn i, {nodes, moved} ->
      [parent, kind, at, n] = words(b, first + 16 * i, 4)
      own = floats(b, first + 16 * i + 4, 12)
      own = if kind == 1, do: own, else: with([x, y, z, q, r, s, t, u, v, w, _, _] <- own, do: matrix(mix.(i, 0, [x, y, z]), mix.(i, 1, [q, r, s, t]), mix.(i, 2, [u, v, w])))
      {Map.put(nodes, i, times(Map.fetch!(nodes, parent), own)), if(n > 0, do: [{at, mix.(i, 3, floats(b, weights + at, n))} | moved], else: moved)}
    end)
    moved = Enum.reverse(moved)
    # The numbers of the nodes and the order of the weights belong together.
    ^shapes = Enum.reduce(moved, 0, fn {at, all}, at -> at + length(all) end)
    joints = for i <- 0..(bones - 1)//1, [node, bind] = words(b, joints + 2 * i, 2), do: times(nodes[node], floats(b, bind, 12))
    %{nodes: List.to_tuple(for(i <- 0..(count - 1), do: nodes[i])), joints: List.to_tuple(joints), weights: moved |> Enum.flat_map(&elem(&1, 1)) |> List.to_tuple()}
  end

  @doc "The place of corner `i` of a part, after its targets and its joints."
  def corner(%{bytes: b}, part, pose, i) do
    place = floats(b, part.places + 3 * i, 3)
    place = case part.targets do
      nil -> place
      %{first: first, count: n, weights: weights} -> sum([place | for(k <- 0..(n - 1), [at, _, _] = words(b, first + 3 * k, 3), at != @none, do: scale(floats(b, at + 3 * i, 3), elem(pose.weights, weights + k)))])
    end
    case part do
      %{skin: %{joints: joints, first: first, sets: sets}} ->
        sum(for set <- 0..(sets - 1), at = first + 6 * (sets * i + set), {joint, w} <- Enum.zip(halves(b, at), floats(b, at + 2, 4)), do: elem(pose.joints, joints + joint) |> move(place) |> scale(w))
      %{node: nil} -> move(Tuple.to_list(part.matrix), place)
      %{node: node} -> move(elem(pose.nodes, node), place)
    end |> List.to_tuple()
  end

  defp channel(b, row, time) do
    [node, way, kind, keys, times, values, size, 0] = words(b, row, 8)
    times = floats(b, times, keys)
    # The last key that is not after the time.
    k = max(Enum.count(times, &(&1 <= time)) - 1, 0)
    # `part` is 0 for the tangent before a key, 1 for the value and 2 for the tangent after it.
    get = fn k, part -> floats(b, values + if(kind == 2, do: size * (3 * k + part), else: size * k), size) end
    value = if k == keys - 1 or kind == 1 or time <= hd(times) do
      get.(k, 1)
    else
      long = Enum.at(times, k + 1) - Enum.at(times, k)
      t = (time - Enum.at(times, k)) / long
      case {kind, way} do
        {2, _} -> sum([scale(get.(k, 1), 2 * t ** 3 - 3 * t ** 2 + 1), scale(get.(k, 2), long * (t ** 3 - 2 * t ** 2 + t)), scale(get.(k + 1, 1), 3 * t ** 2 - 2 * t ** 3), scale(get.(k + 1, 0), long * (t ** 3 - t ** 2))])
        {0, 1} -> slerp(get.(k, 1), get.(k + 1, 1), t)
        {0, _} -> sum([scale(get.(k, 1), 1 - t), scale(get.(k + 1, 1), t)])
      end
    end
    {{node, way}, if(way == 1, do: way(value, get.(k, 1)), else: value)}
  end

  # The short way around: a turn and its negative are the same turn.
  defp slerp(a, b, t) do
    d = dot(a, b)
    {b, d} = if(d < 0, do: {scale(b, -1), -d}, else: {b, d})
    if d > 0.9995, do: sum([scale(a, 1 - t), scale(b, t)]), else: with(angle <- :math.acos(d), do: scale(sum([scale(a, :math.sin(angle * (1 - t))), scale(b, :math.sin(angle * t))]), 1 / :math.sin(angle)))
  end
  # With the length 1, or that of `other` when it has none.
  defp way(v, other), do: with(long <- :math.sqrt(dot(v, v)), do: if(long < 1.0e-6, do: scale(other, 1 / :math.sqrt(dot(other, other))), else: scale(v, 1 / long)))
  defp dot(a, b), do: Enum.zip_with(a, b, &*/2) |> Enum.sum()
  defp scale(v, k), do: Enum.map(v, &(&1 * k))
  defp sum(all), do: Enum.zip_with(all, &Enum.sum/1)

  defp matrix([x, y, z], [a, b, c, d], [p, q, r]) do
    [(1 - 2 * (b * b + c * c)) * p, 2 * (a * b - c * d) * q, 2 * (a * c + b * d) * r, x,
     2 * (a * b + c * d) * p, (1 - 2 * (a * a + c * c)) * q, 2 * (b * c - a * d) * r, y,
     2 * (a * c - b * d) * p, 2 * (b * c + a * d) * q, (1 - 2 * (a * a + b * b)) * r, z]
  end
  defp times(m, [a, b, c, x, d, e, f, y, g, h, i, z]) do
    for [p, q, r, s] <- Enum.chunk_every(m, 4), v <- [p * a + q * d + r * g, p * b + q * e + r * h, p * c + q * f + r * i, p * x + q * y + r * z + s], do: v
  end
  defp move(m, [x, y, z]), do: for([a, b, c, d] <- Enum.chunk_every(m, 4), do: a * x + b * y + c * z + d)

  def words(b, at, n), do: for(<<v::little-32 <- binary_part(b, 4 * at, 4 * n)>>, do: v)
  def floats(b, at, n), do: for(<<v::float-little-32 <- binary_part(b, 4 * at, 4 * n)>>, do: v)
  def halves(b, at), do: for(<<v::little-16 <- binary_part(b, 4 * at, 8)>>, do: v)
end
