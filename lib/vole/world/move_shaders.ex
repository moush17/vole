defmodule Vole.World.MoveShaders do
  @moduledoc false
  # The movement of `Vole.World`, two compute passes in each frame: how the nodes and joints of each thing stand now, and where its corners are. `lib/vole/model.ex` has the tables that they read.
  # Both write into the one buffer of the window. All places in it are in the world, so the matrix of the thing is in them.
  # A file can have any numbers. `tame/1` keeps those of a matrix so small that no product of two is endless, and so no NaN comes from them.
  use Vole.Shader
  import Vole.World.Shaders, only: [way: 2]
  alias Vole.World.Shaders.Head

  @none 0xFFFFFFFF
  @most 1.0e18

  # `floats` and `words` are the buffer of the model, `rows` and `clips` the values of `live:`, and `clock`, `out` and `weights` the buffer of the window.
  # A pose has `stride` times 16 bytes: its clock, three rows for each node and for each joint, then the weights of the targets. The one of the first thing is at `first`.
  # A thing in `live:` has 11 times 16 bytes from `things` on: its matrix, then four clips, see `clip/1` in `Vole.World`.
  defgpustruct Pose, floats: address(f32), words: address(u32), head: address(Head), rows: address(vec4), clips: address(uvec4), clock: address(uvec4), out: address(vec4), weights: address(f32), time: address(u32),
    first: u32, stride: u32, things: u32, nodes: uvec2, joints: uvec2, shapes: uvec2
  defgpustruct Rows, a: vec4, b: vec4, c: vec4
  # What one clip makes of a node. `row` is its next channel, and `shown` the one for the weights of the targets.
  defgpustruct One, place: vec3, turn: vec4, scale: vec3, row: u32, shown: u32
  # What all clips make of it. `side` is the turn of the first clip, and `next` has the next channel of each clip.
  defgpustruct Sum, place: vec3, turn: vec4, scale: vec3, side: vec4, all: f32, next: uvec4
  # Where a time lies in a channel: the values of the keys before and after it, how far it is between them, and how long that takes. `kind` is 1 when the first value counts alone.
  defgpustruct Key, a: u32, b: u32, size: u32, kind: u32, t: f32, long: f32

  defshader :compute, pose(p :: push(Pose)), size: 1 do
    thing = p.things + 11 * global_id().x
    out = p.first + p.stride * global_id().x
    now = now(p.clock[out], p.head[0].now, p.time[0])
    store(p.clock[out], uvec4(p.head[0].now.x, now, 0))
    times = vec4(time(p, thing + 3, now), time(p, thing + 5, now), time(p, thing + 7, now), time(p, thing + 9, now))
    # The channels of a clip have the order of the nodes, so each clip needs only the number of its next one.
    _ = for i <- 0..(i32(p.nodes.y) - 1), reduce: uvec4(0) do
      next -> node(p, thing, out, times, u32(i), next)
    end
    for i <- 0..(i32(p.joints.y) - 1) do
      at = p.joints.x + 2 * u32(i)
      put(p, out + 1 + 3 * (p.nodes.y + u32(i)), times(rows(p.out, out + 1 + 3 * p.words[at]), bind(p, p.words[at + 1])))
    end
  end

  # The clock of the card has 32 bits and starts again after 71 minutes. So the pose keeps the time with 64 bits, and it begins with `shown`, the time of the last `show/2`.
  # That time can be a bit after the one of the frame, and the clock never goes back.
  # shortcut: a window that has no frame for 71 minutes loses that time, and a clip then goes on at another moment. So does a lost card more than 71 minutes after the last `show/2`.
  # To change it, the frame has to write a time of 64 bits.
  defgpup now(kept :: uvec4, shown :: uvec2, time :: u32) do
    from = if kept.x == shown.x, do: kept.yz, else: shown
    if from.x - time < 1_000_000, do: from, else: uvec2(time, if(time < from.x, do: from.y + 1, else: from.y))
  end

  # The second of a clip at `now`. The rest of a number with 64 bits comes bit by bit, because not each card can divide one.
  defgpup time(p :: Pose, at :: u32, now :: uvec2) do
    period = p.clips[at].z
    start = p.clips[at + 1].xy
    {low, borrow} = sub_borrow(now.x, start.x)
    high = now.y - start.y - borrow
    rest = for i <- 0..(63 - i32(min(p.clips[at].w, 63))), reduce: 0 do
      rest ->
        bit = 63 - u32(i)
        next = rest * 2 + if(bit >= 32, do: high >>> (bit - 32) &&& 1, else: low >>> bit &&& 1)
        if next >= period, do: next - period, else: next
    end
    rate = bitcast(p.clips[at + 1].w, f32)
    cond do
      period == 0 -> rate
      high >= 0x80000000 -> 0.0
      true -> f32(rest) * rate
    end
  end

  # Writes the matrix of node `i` and its weights, and gives the next channel of each clip.
  defgpup node(p :: Pose, thing :: u32, out :: u32, times :: vec4, i :: u32, next :: uvec4) do
    at = p.nodes.x + 16 * i
    {parent, count} = {p.words[at], p.words[at + 3]}
    # A driver can load the first number of a loop also when the loop has no run. So with no weights, both places are ones that are there.
    {rest, first} = {if(count == 0, do: p.nodes.x, else: p.shapes.x + p.words[at + 2]), if(count == 0, do: 4 * out, else: 4 * (out + 1 + 3 * (p.nodes.y + p.joints.y)) + p.words[at + 2])}
    still = %One{place: three(p.floats, at + 4), turn: four(p.floats, at + 7), scale: three(p.floats, at + 11), row: 0, shown: @none}
    # At rest, no clip has a weight.
    idle = uvec4(p.clips[thing + 4].z, p.clips[thing + 6].z, p.clips[thing + 8].z, p.clips[thing + 10].z) == uvec4(0)
    for j <- 0..(i32(count) - 1), do: store(p.weights[first + u32(j)], if(idle, do: p.floats[rest + u32(j)], else: 0.0))
    sum = for c <- 0..3, reduce: %Sum{place: vec3(0), turn: vec4(0), scale: vec3(0), side: still.turn, all: 0.0, next: next} do
      sum ->
        w = bitcast(p.clips[thing + 4 + 2 * u32(c)].z, f32)
        if w > 0 do
          one = clip(p, p.clips[thing + 3 + 2 * u32(c)].xy, times[c], i, %{still | row: sum.next[c]})
          key = key(p, one.shown, times[c])
          for j <- 0..(i32(count) - 1) do
            to = first + u32(j)
            store(p.weights[to], clamp(p.weights[to] + w * if(one.shown == @none, do: p.floats[rest + u32(j)], else: value(p, key, u32(j))), -1.0e12, 1.0e12))
          end
          side = if sum.all == 0, do: one.turn, else: sum.side
          %{put_in(sum.next[c], one.row) | place: sum.place + w * one.place, turn: sum.turn + one.turn * if(dot(side, one.turn) < 0, do: -w, else: w), scale: sum.scale + w * one.scale, side: side, all: sum.all + w}
        else
          sum
        end
    end
    own = cond do
      p.words[at + 1] == 1 -> bind(p, at + 4)
      sum.all > 0 -> matrix(sum.place, turned(sum.turn, sum.side), sum.scale)
      true -> matrix(still.place, turned(still.turn, vec4(0, 0, 0, 1)), still.scale)
    end
    above = if parent < i, do: rows(p.out, out + 1 + 3 * parent), else: rows(p.rows, thing)
    put(p, out + 1 + 3 * i, times(above, own))
    sum.next
  end

  # What the channels of one clip make of node `i`. A node has at most four of them, one after the other.
  defgpup clip(p :: Pose, rows :: uvec2, time :: f32, i :: u32, still :: One) do
    Enum.reduce_while(0..3, still, fn _, one ->
      row = rows.x + 8 * one.row
      if one.row < rows.y and p.words[row] == i do
        way = p.words[row + 1]
        one = %{one | row: one.row + 1}
        if way == 3 do
          {:cont, %{one | shown: row}}
        else
          key = key(p, row, time)
          v = vec4(value(p, key, 0), value(p, key, 1), value(p, key, 2), if(way == 1, do: value(p, key, 3), else: 0.0))
          {:cont, case way do
            0 -> %{one | place: v.xyz}
            1 -> %{one | turn: if(key.kind == 0, do: slerp(four(p.floats, key.a), four(p.floats, key.b), key.t), else: turned(v, four(p.floats, key.a)))}
            _ -> %{one | scale: v.xyz}
          end}
        end
      else
        {:halt, one}
      end
    end)
  end

  # Before the first key and after the last one, the value of that key counts.
  defgpup key(p :: Pose, row :: u32, time :: f32) do
    if row == @none do
      %Key{a: 0, b: 0, size: 0, kind: 1, t: 0.0, long: 0.0}
    else
      {kind, keys, times, size} = {p.words[row + 2], p.words[row + 3], p.words[row + 4], p.words[row + 6]}
      # The last key that is not after the time.
      {k, _} = Enum.reduce_while(0..31, {0, max(keys, 1)}, fn _, {low, high} ->
        middle = low + (high - low >>> 1)
        cond do
          high - low < 2 -> {:halt, {low, high}}
          p.floats[times + middle] <= time -> {:cont, {middle, high}}
          true -> {:cont, {low, middle}}
        end
      end)
      a = p.words[row + 5] + if(kind == 2, do: size * (3 * k + 1), else: size * k)
      if k + 1 >= keys or kind == 1 or time <= p.floats[times] do
        %Key{a: a, b: a, size: size, kind: 1, t: 0.0, long: 0.0}
      else
        long = p.floats[times + k + 1] - p.floats[times + k]
        %Key{a: a, b: a + if(kind == 2, do: 3 * size, else: size), size: size, kind: kind, t: saturate((time - p.floats[times + k]) / long), long: long}
      end
    end
  end

  # Number `j` of the value there.
  defgpup value(p :: Pose, key :: Key, j :: u32) do
    a = p.floats[key.a + j]
    t = key.t
    case key.kind do
      1 -> a
      0 -> mix(a, p.floats[key.b + j], t)
      _ ->
        # The tangent after the first key, and the one before the second.
        {after_a, before_b} = {p.floats[key.a + key.size + j], p.floats[key.b - key.size + j]}
        (1 + 2 * t) * (1 - t) ** 2 * a + key.long * t * (1 - t) ** 2 * after_a + t ** 2 * (3 - 2 * t) * p.floats[key.b + j] + key.long * t ** 2 * (t - 1) * before_b
    end
  end

  # The short way around: a turn and its negative are the same turn.
  defgpup slerp(a :: vec4, far :: vec4, t :: f32) do
    b = if dot(a, far) < 0, do: -far, else: far
    d = dot(a, b)
    angle = acos(min(d, 0.9995))
    turned(if(d > 0.9995, do: mix(a, b, t), else: a * sin(angle * (1 - t)) + b * sin(angle * t)), a)
  end
  # With the length 1, or `other` when it has none.
  defgpup turned(q :: vec4, other :: vec4) do
    k = max(max(abs(q.x), abs(q.y)), max(abs(q.z), abs(q.w)))
    if k < 1.0e-6, do: normalize(if(dot(other, other) < 1.0e-12, do: vec4(0, 0, 0, 1), else: other)), else: normalize(q / k)
  end

  defgpup matrix(at :: vec3, q :: vec4, s :: vec3) do
    {x, y, z, w} = {q.x, q.y, q.z, q.w}
    tame(%Rows{a: vec4((1 - 2 * (y * y + z * z)) * s.x, 2 * (x * y - z * w) * s.y, 2 * (x * z + y * w) * s.z, at.x),
      b: vec4(2 * (x * y + z * w) * s.x, (1 - 2 * (x * x + z * z)) * s.y, 2 * (y * z - x * w) * s.z, at.y),
      c: vec4(2 * (x * z - y * w) * s.x, 2 * (y * z + x * w) * s.y, (1 - 2 * (x * x + y * y)) * s.z, at.z)})
  end
  defgpup tame(m :: Rows), do: %Rows{a: clamp(m.a, -@most, @most), b: clamp(m.b, -@most, @most), c: clamp(m.c, -@most, @most)}
  defgpup times(m :: Rows, n :: Rows), do: tame(%Rows{a: row(m.a, n), b: row(m.b, n), c: row(m.c, n)})
  defgpup row(m :: vec4, n :: Rows), do: m.x * n.a + m.y * n.b + m.z * n.c + vec4(0, 0, 0, m.w)
  defgpup rows(from :: address(vec4), at :: u32), do: tame(%Rows{a: from[at], b: from[at + 1], c: from[at + 2]})
  # A matrix in the buffer of the model.
  defgpup bind(p :: Pose, at :: u32), do: tame(%Rows{a: four(p.floats, at), b: four(p.floats, at + 4), c: four(p.floats, at + 8)})
  defgpup put(p :: Pose, at :: u32, m :: Rows) do
    store(p.out[at], m.a)
    store(p.out[at + 1], m.b)
    store(p.out[at + 2], m.c)
  end
  defgpup three(from :: address(f32), at :: u32), do: vec3(from[at], from[at + 1], from[at + 2])
  defgpup four(from :: address(f32), at :: u32), do: vec4(from[at], from[at + 1], from[at + 2], from[at + 3])

  # One part of a model, for all its things. `rows`, `weights` and `out` are the buffer of the window. The joints of the first thing are at `joints` there, its weights at `shapes`, and `stride` leads to those of the next one.
  # `places`, `normals`, `tangents`, `skin` and `targets` are first words in the model. A part with no normals or tangents has `@none`, one with no skin has 0 `sets`, and one with no targets has the `count` 0. A thing gets `size` floats from `into` on: all places, then all normals, then all tangents (4), as far as the part has them.
  defgpustruct Bend, floats: address(f32), words: address(u32), rows: address(vec4), weights: address(f32), out: address(f32), corners: u32, places: u32, normals: u32, tangents: u32,
    skin: u32, sets: u32, targets: u32, count: u32, joints: u32, shapes: u32, stride: u32, into: u32, size: u32

  # The groups of `x` are at most 65,535, and `z` goes on from there. `y` is the number of the thing.
  # The corners of a part with a skin are in the world. Those of one with targets alone still need the matrix of the node.
  defshader :compute, bend(p :: push(Bend)), size: 64 do
    i = global_id().x + 65_535 * 64 * global_id().z
    if i < p.corners do
      thing = global_id().y
      {place, normal, tangent} = {shaped(p, 0, p.places + 3 * i, i, thing), if(p.normals == @none, do: vec3(0), else: shaped(p, 1, p.normals + 3 * i, i, thing)),
        if(p.tangents == @none, do: vec3(0), else: shaped(p, 2, p.tangents + 4 * i, i, thing))}
      m = skin(p, i, thing)
      k = max(max(large(m.a.xyz), large(m.b.xyz)), max(large(m.c.xyz), 1.0e-30))
      {a, b, c} = {m.a.xyz / k, m.b.xyz / k, m.c.xyz / k}
      into = p.into + p.size * thing
      at = vec4(place, 1)
      place(p, into + 3 * i, vec3(dot(m.a, at), dot(m.b, at), dot(m.c, at)))
      # As in `Vole.World.Shaders`: the cofactors turn a normal, and the shader of the corners turns it around in a mirror.
      if p.normals != @none do
        n = way(normal, vec3(0))
        place(p, into + 3 * p.corners + 3 * i, way(vec3(dot(cross(b, c), n), dot(cross(c, a), n), dot(cross(a, b), n)), vec3(0)))
      end
      if p.tangents != @none do
        t = way(tangent, vec3(0))
        to = into + if(p.normals == @none, do: 3, else: 6) * p.corners + 4 * i
        place(p, to, way(vec3(dot(a, t), dot(b, t), dot(c, t)), vec3(0)))
        store(p.out[to + 3], p.floats[p.tangents + 4 * i + 3])
      end
    end
  end

  # The numbers at `at` with those of all targets. `kind` is 0 for places, 1 for normals and 2 for tangents.
  defgpup shaped(p :: Bend, kind :: u32, at :: u32, i :: u32, thing :: u32) do
    v = for k <- 0..(i32(p.count) - 1), reduce: clamp(three(p.floats, at), -@most, @most) do
      v ->
        w = p.weights[p.shapes + 4 * p.stride * thing + u32(k)]
        add = p.words[p.targets + 3 * u32(k) + kind]
        if w == 0 or add == @none, do: v, else: v + w * clamp(three(p.floats, add + 3 * i), -@most, @most)
    end
    clamp(v, -@most, @most)
  end

  # The sum of the joints of a corner, each with its weight. All weights add up to 1.
  defgpup skin(p :: Bend, i :: u32, thing :: u32) do
    if p.sets == 0 do
      %Rows{a: vec4(1, 0, 0, 0), b: vec4(0, 1, 0, 0), c: vec4(0, 0, 1, 0)}
    else
      for j <- 0..(4 * i32(p.sets) - 1), reduce: %Rows{a: vec4(0), b: vec4(0), c: vec4(0)} do
        m ->
          at = p.skin + 6 * (p.sets * i + (u32(j) >>> 2))
          one = u32(j) &&& 3
          joint = p.words[at + (one >>> 1)] >>> (16 * (one &&& 1)) &&& 0xFFFF
          w = p.floats[at + 2 + one]
          from = p.joints + p.stride * thing + 3 * joint
          if w == 0, do: m, else: %Rows{a: m.a + w * p.rows[from], b: m.b + w * p.rows[from + 1], c: m.c + w * p.rows[from + 2]}
      end
    end
  end
  defgpup place(p :: Bend, at :: u32, v :: vec3) do
    store(p.out[at], v.x)
    store(p.out[at + 1], v.y)
    store(p.out[at + 2], v.z)
  end
  defgpup large(v :: vec3), do: max(abs(v.x), max(abs(v.y), abs(v.z)))
end
