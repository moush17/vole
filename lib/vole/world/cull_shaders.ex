defmodule Vole.World.CullShaders do
  @moduledoc false
  # `{:many, model, places}` of `Vole.World`: three compute passes in each frame find the places whose ball reaches into the view, and one draw for each part of the model plays them.
  # `see` tests blocks of 256 places and writes a bit for each place and their count, `sum` adds the counts up, and `list` writes the numbers of the places. So the list has the order of the places, and each frame draws the same.
  # A place is three rows of 4 floats. The ones from the program can have any numbers, and one with an endless number, or with none, is left out.
  use Vole.Shader
  import Vole.World.Shaders, only: [endless: 1, kept: 2, large: 1, stand: 7, thrown: 6]
  alias Vole.World.Shaders.{Head, Push}

  @block 256

  # `places` is the buffer of the places, `rows` and `words` are the values of `live:`, and `out` is the buffer of the window. The test is against the view with the number `view` in `head`, for an image of `size` pixels. The sun and the lamps have views too.
  # The group is at `at` in `live:`, in steps of 16 bytes: its matrix, the count of its places, then for each part the ball in the model (with a radius under 0 it is always in view), the count of its indices and the first one.
  # In `out`, in words: `commands` has 5 for each part. `blocks` has 9 for each block of each part: 8 with a bit for each place, then the count, and after `sum` the count of all blocks before it. `list` has `room` for each part.
  defgpustruct See, places: address(vec4), rows: address(vec4), words: address(uvec4), head: address(Head), out: address(u32), size: vec2, view: u32, at: u32, room: u32, commands: u32, blocks: u32, list: u32

  defshader :compute, see(p :: push(See)), size: 64 do
    {block, part} = {global_id().x, global_id().y}
    if block < blocks(p) do
      {n, ball, at} = {p.words[p.at + 3].x, p.rows[p.at + 4 + 2 * part], p.blocks + 9 * (part * blocks(p) + block)}
      count = for w <- 0..7, reduce: u32(0) do
        count ->
          bits = for b <- 0..31, reduce: u32(0) do
            bits ->
              i = @block * block + 32 * u32(w) + u32(b)
              # Two steps, because `and` can load a place that is not there.
              if i < n do
                if seen(p, i, ball), do: bits ||| 1 <<< u32(b), else: bits
              else
                bits
              end
          end
          store(p.out[at + u32(w)], bits)
          count + bit_count(bits)
      end
      store(p.out[at + 8], count)
    end
  end

  # One run for each part. A command is the count of indices, the instances, the first index, and two of 0.
  defshader :compute, sum(p :: push(See)), size: 1 do
    part = global_id().x
    all = for b <- 0..(i32(blocks(p)) - 1), reduce: u32(0) do
      all ->
        at = p.blocks + 9 * (part * blocks(p) + u32(b)) + 8
        count = p.out[at]
        store(p.out[at], all)
        all + count
    end
    {to, draw} = {p.commands + 5 * part, p.words[p.at + 5 + 2 * part]}
    store(p.out[to], draw.x)
    store(p.out[to + 1], min(all, p.words[p.at + 3].x))
    store(p.out[to + 2], draw.y)
    store(p.out[to + 3], 0)
    store(p.out[to + 4], 0)
  end

  defshader :compute, list(p :: push(See)), size: 64 do
    {block, part} = {global_id().x, global_id().y}
    if block < blocks(p) do
      at = p.blocks + 9 * (part * blocks(p) + block)
      _ = for w <- 0..7, reduce: p.list + part * p.room + p.out[at + 8] do
        to ->
          bits = p.out[at + u32(w)]
          for b <- 0..31, reduce: to do
            to ->
              if (bits >>> u32(b) &&& 1) == 1 do
                store(p.out[to], @block * block + 32 * u32(w) + u32(b))
                to + 1
              else
                to
              end
          end
      end
    end
  end

  defgpup blocks(p :: See), do: div(p.room + @block - 1, @block)

  defgpup seen(p :: See, i :: u32, ball :: vec4) do
    {a, b, c} = {p.places[3 * i], p.places[3 * i + 1], p.places[3 * i + 2]}
    {a, b, c} = {under(p.rows[p.at], a, b, c), under(p.rows[p.at + 1], a, b, c), under(p.rows[p.at + 2], a, b, c)}
    middle = vec3(dot(a, vec4(ball.xyz, 1)), dot(b, vec4(ball.xyz, 1)), dot(c, vec4(ball.xyz, 1)))
    # A sum of sizes is endless or no number when one of them is. The factor leaves room for the corners of the part.
    if endless(1.0e6 * dot(abs(a) + abs(b) + abs(c), vec4(1))) or endless(1.0e6 * dot(abs(middle), vec3(1))) do
      false
    else
      ball.w < 0 or near(p.head[p.view], p.size, middle, ball.w * stretch(a.xyz, b.xyz, c.xyz))
    end
  end

  # How much longer the matrix makes a line, at most: the largest sum in a row of its transposed form times itself. It is exact for a turn with a scale.
  defgpup stretch(a :: vec3, b :: vec3, c :: vec3) do
    k = max(max(large(a), large(b)), max(large(c), 1.0e-30))
    {x, y, z} = {vec3(a.x, b.x, c.x) / k, vec3(a.y, b.y, c.y) / k, vec3(a.z, b.z, c.z) / k}
    {xy, yz, zx} = {abs(dot(x, y)), abs(dot(y, z)), abs(dot(z, x))}
    k * sqrt(max(dot(x, x) + xy + zx, max(dot(y, y) + xy + yz, dot(z, z) + yz + zx)))
  end

  # The six planes are those that cut a triangle in `Vole.World.Shaders.stand/7`. The ball is a bit larger than it is, for the last digits of the numbers. What no plane leaves out is in view.
  # In a view of the sun (`lens.x` under 0) what is too near or too far throws a shadow too, see `inside` in `Vole.World.Shaders`.
  defgpup near(h :: Head, size :: vec2, middle :: vec3, r :: f32) do
    q = middle - h.eye
    r = r * 1.0001 + 4.0e-6 * (large(middle) + large(h.eye))
    {k, z} = {h.scale * min(size.x, size.y) / size, dot(h.back, q)}
    {depth, w} = {z * h.lens.x + h.lens.y, z * h.lens.z + h.lens.w}
    not (abs(dot(h.right, q)) * k.x - w > r * length(vec2(k.x, h.lens.z)) or abs(dot(h.up, q)) * k.y - w > r * length(vec2(k.y, h.lens.z)) or
      (h.lens.x >= 0 and (depth - w > r * abs(h.lens.x - h.lens.z) or -depth > r * abs(h.lens.x))))
  end

  # A row of a matrix times the matrix with the rows `a`, `b` and `c`.
  defgpup under(m :: vec4, a :: vec4, b :: vec4, c :: vec4), do: m.x * a + m.y * b + m.z * c + vec4(0, 0, 0, m.w)

  # A corner at one of many places. The group moves the place, and the place moves the part.
  defshader :vertex, corner(p :: push(Push)), do: standing(p, vertex_index(), instance_index())
  # The same for a view of the sun or a lamp, as in `Vole.World.Shaders`.
  defshader :vertex, cast(p :: push(Push)) do
    {a, b, c} = placed(p, instance_index())
    {d, e, f} = {p.rows[p.row], p.rows[p.row + 1], p.rows[p.row + 2]}
    thrown(p, vertex_index(), 0, under(a, d, e, f), under(b, d, e, f), under(c, d, e, f))
  end
  defshader :vertex, cast_holes(p :: push(Push)), do: kept(p, standing(p, vertex_index(), instance_index()))

  defgpup placed(p :: Push, i :: u32) do
    m = p.many
    at = 3 * m.places_of[m.first + i]
    {a, b, c} = {m.places[at], m.places[at + 1], m.places[at + 2]}
    {under(m.live[m.group], a, b, c), under(m.live[m.group + 1], a, b, c), under(m.live[m.group + 2], a, b, c)}
  end
  defgpup standing(p :: Push, corner :: u32, i :: u32) do
    {a, b, c} = placed(p, i)
    # Under 0 in a mirror. A flat matrix has nearly 0, and it is none.
    turned = dot(a.xyz / max(large(a.xyz), 1.0e-30), cross(b.xyz / max(large(b.xyz), 1.0e-30), c.xyz / max(large(c.xyz), 1.0e-30)))
    {d, e, f} = {p.rows[p.row], p.rows[p.row + 1], p.rows[p.row + 2]}
    stand(p, corner, 0, under(a, d, e, f), under(b, d, e, f), under(c, d, e, f), if((turned < -1.0e-6) != (p.mirrored == 1), do: 1, else: 0))
  end
end
