# A small shader for each group of the language. The test gives them to spirv-val, and test/shader_card_test.exs runs those that give numbers.

defmodule Images do
  use Vole.Shader

  # `shade`, `shades` and `dark` hold depths, and `nearer` is a sampler that compares. Whole numbers cannot be mixed, so they need `near`.
  defgpustruct Push, near: sampler, smooth: sampler, nearer: sampler, color: texture2d, volume: texture3d, sky: texture_cube, sheets: texture2d_array, skies: texture_cube_array, line: texture1d,
    whole: texture2d(u32), signed: texture2d(i32), many: texture2d_ms, shade: texture2d, shades: texture2d_array, dark: texture_cube_array,
    out: image2d(rgba8), counts: image2d(r32ui), room: image3d(rgba16f), any: image2d, pages: image2d_array(r32f), row: image1d(r32i), seen: address(vec4)

  # The pixel 5, 5 of a picture with 16 x 16 writes what it sees.
  defshader :fragment, sampled(p :: push(Push)) do
    uv = frag_coord().xy / 16
    seen = [
      sample(p.color, p.near, uv), sample(p.color, p.smooth, uv, bias: 0.5), sample(p.color, p.smooth, uv, level: 1), sample(p.color, p.smooth, uv, grad: {ddx(uv), ddy(uv)}, offset: ivec2(1, -1)),
      sample(p.volume, p.smooth, vec3(uv, 0.5)), sample(p.sky, p.smooth, vec3(uv, 1)), sample(p.sheets, p.smooth, vec3(uv, 2)), sample(p.line, p.smooth, uv.x), sample(p.skies, p.smooth, vec4(uv, 1, 2)),
      vec4(sample(p.whole, p.near, uv)),
      vec4(sample(p.shade, p.nearer, uv, compare: 0.34), sample(p.shade, p.nearer, uv, compare: 0.25, level: 0), sample(p.shades, p.nearer, vec3(uv, 1), compare: 0.5), sample(p.dark, p.nearer, vec4(uv, 1, 2), compare: 0.25))
    ]
    if uvec2(frag_coord().xy) == uvec2(5) do
      for i <- 0..10, do: store(p.seen[i], seen[i])
    end
    seen[0] / 255
  end

  defshader :fragment, gathered(p :: push(Push)) do
    # The corner between four texels.
    uv = (frag_coord().xy + 0.5) / 16
    seen = [gather(p.color, p.near, uv), gather(p.color, p.near, uv, component: 1, offset: ivec2(1, 1)), gather(p.shade, p.nearer, uv, compare: 0.34), vec4(gather(p.signed, p.near, uv)), gather(p.sky, p.near, vec3(uv, 1))]
    if uvec2(frag_coord().xy) == uvec2(5) do
      for i <- 0..4, do: store(p.seen[i], seen[i])
    end
    seen[1] / 255
  end

  defshader :compute, texels(p :: push(Push)), size: {8, 8} do
    xy = global_id().xy
    a = p.color[xy] + load(p.color, xy, level: 1) + load(p.many, xy, sample: 2) + p.volume[global_id()] + p.sheets[uvec3(xy, 1)] + p.line[xy.x]
    store(p.out[xy], a / 255)
    store(p.counts[xy], p.whole[xy] + p.counts[xy])
    store(p.room[global_id()], p.room[global_id()] * 2)
    store(p.any[xy], load(p.any, xy) + 1)
    store(p.pages[uvec3(xy, 1)], vec4(0.5))
    store(p.row[xy.x], ivec4(p.signed[ivec2(xy)]))
  end

  defshader :compute, sizes(p :: push(Push)), size: 1 do
    store(p.seen[0], vec4(size(p.color), size(p.color, 1)))
    store(p.seen[1], vec4(size(p.volume), levels(p.volume)))
    store(p.seen[2], vec4(size(p.sky), levels(p.color), size(p.line)))
    store(p.seen[3], vec4(size(p.sheets), size(p.row)))
    store(p.seen[4], vec4(size(p.skies), size(p.many).x))
    store(p.seen[5], vec4(size(p.out), size(p.counts)))
    store(p.seen[6], vec4(size(p.room), 0))
    store(p.seen[7], vec4(size(p.pages), 0))
  end
end

defmodule Loops do
  use Vole.Shader

  defgpustruct Out, sum: u32, odd: u32, grid: u32, made: array(f32, 5), over: f32, down: i32, last: u32, empty: u32, each: array(u32, 3), halted: u32, pair: u32, squares: array(i32, 4), known: i32
  defgpustruct Push, out: address(Out), n: u32

  defshader :compute, run(p :: push(Push)), size: 1 do
    n = p.n
    made = for i <- 0..4, do: f32(i) * 1.5 + f32(n)
    {fib, _} = for _ <- 1..10, reduce: {u32(0), 1} do {a, b} -> {b, a + b} end
    left = n - 5
    first = n + 4294967285
    for i <- 0..2, do: store(p.out.each[i], u32(i) * n)
    store(p.out.sum, for i <- 1..n, reduce: 0 do sum -> sum + i end)
    store(p.out.odd, for i <- 0..(n - 1), rem(i, 2) == 1, reduce: 0 do sum -> sum + i end)
    store(p.out.grid, for x <- 0..2, y <- 0..x, reduce: 0 do sum -> sum + u32(x * 10 + y) end)
    store(p.out.made, made)
    store(p.out.over, for x <- made, reduce: 0.0 do sum -> sum + x end)
    store(p.out.down, for i <- 10..1//-3, reduce: 0 do all -> all * 2 + i end)
    store(p.out.last, for _ <- first..4294967295, reduce: u32(0) do count -> count + 1 end)
    store(p.out.empty, for _ <- 0..(left - 1), reduce: u32(7) do a -> a + 1 end)
    store(p.out.halted, Enum.reduce_while(0..100, 0, fn i, _ -> if i * i > 40, do: {:halt, u32(i)}, else: {:cont, 0} end))
    store(p.out.pair, fib)
    squares = for i <- 0..3, do: i * i
    store(p.out.squares, squares)
    store(p.out.known, for {a, b} <- [{1, 2}, {3, 4}], reduce: 0 do sum -> sum + a * b end)
  end
end

defmodule Twice do
  defmacro twice(x), do: quote(do: unquote(x) * 2)
end

defmodule Data do
  use Vole.Shader
  import Twice

  @table [10, 20, 30, 40]

  defgpustruct Pair, a: u32, list: array(f32, 3)
  defgpustruct Node, value: u32, next: address(Node)
  defgpustruct Out, picked: f32, table: u32, changed: array(f32, 4), pairs: array(Pair, 2), several: u32, jump: u32, both: u32, grades: uvec3, macro: u32, vector: vec3, swapped: vec4, part: f32,
    bits: u32, back: f32, chain: u32, behind: u32
  defgpustruct Push, out: address(Out), nodes: address(Node), n: u32

  defgpu grade(0), do: 100
  defgpu grade(x) when x < 5, do: 200
  defgpu grade(x :: u32), do: x + 1

  defshader :compute, run(p :: push(Push)), size: 1 do
    n = p.n
    list = [1.0, 2.0, 4.0, 8.0]
    store(p.out.picked, list[n - 3])
    store(p.out.table, u32(@table[n - 2]))
    store(p.out.changed, put_in(list[n - 2], 9.0))
    pairs = [%Pair{a: n, list: [1.0, 2.0, 3.0]}, %Pair{a: 1}]
    store(p.out.pairs, put_in(pairs[n - 4].list[n - 5], 7))
    store(p.out.several, case n do 1 -> 10; x when x > 4 -> x * 100; _ -> 0 end)
    store(p.out.jump, case rem(n, 4) do 0 -> 7; 1 -> 11; 2 -> 13; _ -> 0 end)
    store(p.out.both, case {n, n > 3} do {5, false} -> 1; {5, true} -> 2; _ -> 3 end)
    store(p.out.grades, uvec3(grade(n - 5), grade(n - 1), grade(n)))
    store(p.out.macro, twice(n))
    v = vec3(1, 2, 3)
    store(p.out.vector, put_in(v[n - 4], 6))
    store(p.out.swapped, vec4(v.zyx, v[n - 5]))
    store(p.out.part, p.out.changed[n - 3])
    store(p.out.bits, bitcast(f32(n), u32))
    store(p.out.back, bitcast(1065353216 + n - 5, f32))
    at = u64(p.nodes)
    store(p.nodes[0].next, address(Node, at + 16))
    store(p.nodes[1].next, address(Node, at + 32))
    store(p.out.chain, p.nodes.next.next.value)
    store(p.out.behind, address(u32, at + 16)[0])
  end

  # The address is 0, and the branch that reads it does not run.
  defgpustruct Last, value: u32
  defgpustruct Reach, out: address(Last), nothing: address(Pair), n: u32
  defshader :compute, dead(p :: push(Reach)), size: 1, do: store(p.out.value, if(p.n == 4, do: p.nothing.a, else: 3))

  # The arguments run before the atomic itself, and an index before the new value.
  defgpustruct Order, count: u32, first: u32, turn: u32, made: array(u32, 4)
  defgpustruct Turns, out: address(Order)
  defshader :compute, order(p :: push(Turns)), size: 1 do
    store(p.out.first, atomic_add(p.out.count, atomic_add(p.out.count, 1) + 5))
    store(p.out.made, put_in([u32(7), 7, 7, 7][atomic_add(p.out.turn, 1)], atomic_add(p.out.turn, 1)))
  end
end

defmodule Numbers do
  use Vole.Shader

  defgpustruct Small, a: u8, b: i8, c: u16, d: i16, e: f16, f: vec(u8, 4), g: vec(f16, 3), wide: i32, back: i8
  defgpustruct Large, a: u64, b: i64, c: f64, d: f64, e: vec(f64, 2), f: u32
  defgpustruct Whole, product: uvec2, sum: uvec2, less: uvec2, rests: ivec4, both: ivec3, part: i32, rest: f32, shift: i32, cut: i32, round: u32
  defgpustruct Matrices, mv: vec2, vm: vec2, mm: mat2, turned: mat2, det: f32, one: vec2, outer: mat3x2, sum: mat2, column: vec2, cell: f32, three: vec3, loaded: vec2, large: mat(f64, 2, 2)
  defgpustruct Out, small: Small, large: Large, whole: Whole, matrices: Matrices
  defgpustruct Push, out: address(Out), n: u32

  defgpu small(n) do
    b = i8(-100) - i8(n * 10)
    %Small{a: u8(n + 2) + 250, b: b, c: u16(n) * 20000, d: -i16(n), e: f16(n) / 2, f: u8(uvec4(1, 2, 3, n)) + 255, g: f16(vec3(0.5, 1.5, -2)) * 2, wide: i32(-i8(n)), back: i8(n + 250)}
  end
  defgpu large(n) do
    %Large{a: u64(n) <<< 40, b: i64(n) * -3_000_000_000, c: (f64(n - 4) + 1.0e-9 - 1) * 1.0e9, d: sqrt(f64(n)), e: vec(n), f: u32(u64(n) * 3_000_000_000 >>> 32)}
  end
  defgpup vec(n), do: f64(vec2(n, 1)) * 0.5
  defgpu whole(n) do
    {low, high} = mul_wide(4_000_000_000, n)
    {sum, carry} = add_carry(4_294_967_295, n)
    {less, borrow} = sub_borrow(3, n)
    k = i32(n)
    %Whole{product: uvec2(low, high), sum: uvec2(sum, carry), less: uvec2(less, borrow), rests: ivec4(rem(-7, k), mod(-7, k), mod(7, -k), mod(-10, k)), both: mod(ivec3(-1, 0, 6), k),
      part: div(-7, k), rest: mod(-7.5, f32(n)), shift: -16 >>> (k - 3), cut: i32(f32(n) * -0.55), round: u32(round(f32(n) * 0.5))}
  end
  defgpu matrices(n) do
    m = mat2(1, 2, 3, 4)
    one = vec2(1, n - 4)
    %Matrices{mv: m * one, vm: vec2(1, 2) * m, mm: m * m, turned: transpose(m), det: determinant(m), one: inverse(m) * vec2(4, 6), outer: outer_product(vec2(1, 2), vec3(3, 4, 5)), sum: (m + m - m) * 2 / 4,
      column: m[n - 4], cell: m[1][n - 5], three: mat4x3(1) * vec4(1, 2, 3, 4), large: outer_product(vec(n), vec(n))}
  end

  defshader :compute, run(p :: push(Push)), size: 1 do
    store(p.out[0], %Out{small: small(p.n), large: large(p.n), whole: whole(p.n), matrices: matrices(p.n)})
    store(p.out.matrices.loaded, p.out.matrices.turned * vec2(1, 1))
  end
end

defmodule Maths do
  use Vole.Shader

  defgpustruct Out, angles: vec4, turns: vec3, large: vec3, more: vec4, atan2: f32, powers: vec4, roots: vec3, whole: vec4, parts: vec4, limits: vec3, steps: vec4,
    lengths: vec3, cross: vec3, normal: vec3, forward: vec3, reflected: vec3, refracted: vec3, tests: uvec4, equal: uvec3, chosen: vec3, bits: uvec4, cut: uvec2, signed: ivec4,
    modf: vec2, frexp: f32, exponent: i32, ldexp: f32, packed: array(u32, 5), four: array(vec4, 2), two: array(vec2, 3)
  defgpustruct Push, out: address(Out), n: u32

  defgpu math(n) do
    x = f32(n)
    h = x / 10
    v = vec3(x - 2, x - 1, 0)
    w = vec3(0, 0, x - 4)
    down = vec3(0, 4 - x, 0)
    {part, all} = modf(x + 0.25)
    {fraction, exponent} = frexp(x)
    packed = [pack_unorm4x8(vec4(h * 2, 0, 1, 0)), pack_snorm4x8(vec4(h * 2, -1, 0, 0)), pack_unorm2x16(vec2(h * 2, 0)), pack_snorm2x16(vec2(h * 2, -1)), pack_half2x16(vec2(h * 2, -2))]
    %Out{
      angles: vec4(radians(x * 36), degrees(pi() * x / 5), sin(h), cos(h)), turns: vec3(tan(h), asin(h), acos(h)), large: vec3(atan(h), sinh(h), cosh(h)), more: vec4(tanh(h), asinh(h), acosh(h * 4), atanh(h)),
      atan2: atan2(h * 2, 2.0), powers: vec4(exp(h), log(x), exp2(h), log2(x)), roots: vec3(sqrt(x), inverse_sqrt(x), pow(x, h)),
      whole: vec4(floor(-x / 2), ceil(-x / 2), trunc(-x / 2), round(-x / 2)), parts: vec4(fract(0.75 - x), saturate(x), abs(-x), sign(-x)),
      limits: vec3(min(x, h), max(x, h), clamp(x, 0, 2)), steps: vec4(step(1, h), smoothstep(0, 1, h), mix(1, 3, h), fma(x, 2, 1)), lengths: vec3(length(v), distance(v, w), dot(v, v)),
      cross: cross(v, w), normal: normalize(v), forward: face_forward(v, w, w), reflected: reflect(vec3(1, 4 - x, 0), -down), refracted: refract(down, -down, h),
      tests: uvec4(any(v > 3.5), all(v >= 0), nan?(x), infinite?(x)), equal: uvec3(equal(v, vec3(3, 0, 0))), chosen: select(v > 3, v, w - 1),
      bits: uvec4(bit_count(n), bit_reverse(n), find_lsb(n * 8), find_msb(n)), cut: uvec2(bit_extract(0xABC8 + n, 4, 8), bit_insert(65530 + n, 0, 4, 8)),
      signed: ivec4(find_msb(-i32(n)), abs(-i32(n)), sign(-i32(n)), bit_extract(i32(n + 0xABC8), 4, 8)),
      modf: vec2(part, all), frexp: fraction, exponent: exponent, ldexp: ldexp(fraction, exponent), packed: packed,
      four: [unpack_unorm4x8(packed[0]), unpack_snorm4x8(packed[1])], two: [unpack_unorm2x16(packed[2]), unpack_snorm2x16(packed[3]), unpack_half2x16(packed[4])]
    }
  end

  defshader :compute, run(p :: push(Push)), size: 1, do: store(p.out[0], math(p.n))
end

defmodule Parallel do
  use Vole.Shader

  defgpustruct Out, total: u32, added: u32, less: u32, low: i32, high: u32, ored: u32, xored: u32, masked: u32, door: u32, first: u32, owner: u32, winners: u32, large: u64, half: f32, place: uvec3, groups: uvec3
  defgpustruct Push, out: address(Out), n: u32

  defshader :compute, atomics(p :: push(Push), list :: shared(array(u32, 64)), mask :: shared(u32)), size: {8, 8} do
    i = local_index()
    bit = u32(1) <<< (i &&& 31)
    store(list[i], i * p.n)
    if i == 0, do: atomic_store(mask, 0xFFFFFFFF)
    barrier()
    if i == 0, do: store(p.out.total, for(x <- list, reduce: 0, do: (sum -> sum + x)))
    if i < 8, do: atomic_and(mask, bnot(bit))
    barrier()
    if i == 0, do: store(p.out.masked, atomic_load(mask))
    atomic_add(p.out.added, 1)
    atomic_sub(p.out.less, 1)
    atomic_min(p.out.low, -i32(i))
    atomic_max(p.out.high, i)
    atomic_or(p.out.ored, bit)
    if i < 32, do: atomic_xor(p.out.xored, bit)
    if atomic_exchange(p.out.door, 1) == 0, do: atomic_add(p.out.first, 1)
    if atomic_compare(p.out.owner, 0, 7) == 0, do: atomic_add(p.out.winners, 1)
    atomic_add(p.out.large, 1 <<< 33)
    atomic_add(p.out.half, 0.5)
    memory_barrier()
    if local_id().x == 7 and local_id().y == 7 do
      store(p.out.place, global_id() + group_id())
      store(p.out.groups, group_count())
    end
  end

  # Each item counts how many of the 64 runs saw what they must see. A subgroup has 8 of them or more.
  defgpustruct Seen, size: u32, count: u32, right: array(u32, 16)
  defgpustruct Look, out: address(Seen)
  defshader :compute, subgroups(p :: push(Look)), size: 64 do
    i = subgroup_index()
    size = subgroup_size()
    one = u32(1)
    # What stands after `or` runs only where it must, and then the others are not in the subgroup. So these come first.
    {least, bits} = {subgroup_exclusive_min(i), subgroup_exclusive_and(i)}
    {up, down} = {subgroup_shuffle_up(i, 1), subgroup_shuffle_down(i, 1)}
    right = [
      subgroup_add(one) == size and subgroup_inclusive_add(one) == i + 1 and subgroup_exclusive_add(one) == i,
      subgroup_max(i) == size - 1 and subgroup_inclusive_max(i) == i and subgroup_exclusive_max(i) == max(i, 1) - 1,
      subgroup_min(i) == 0 and subgroup_inclusive_min(i + 3) == 3 and (i == 0 or least == 0),
      subgroup_mul(select(i < 3, 2.0, 1.0)) == 8.0 and subgroup_inclusive_mul(1) == 1 and subgroup_exclusive_mul(1) == 1,
      subgroup_and(i ||| 32) == 32 and subgroup_inclusive_and(i) == 0 and (i == 0 or bits == 0),
      subgroup_or(i) == size - 1 and subgroup_inclusive_or(1) == 1 and subgroup_exclusive_or(0) == 0,
      subgroup_xor(i) == 0 and subgroup_inclusive_xor(one) == (i + 1 &&& 1) and subgroup_exclusive_xor(one) == (i &&& 1),
      subgroup_and(i < size) and subgroup_or(i == 3) and subgroup_xor(i == 3),
      subgroup_all(i < size) and subgroup_any(i == 3) and subgroup_equal(size) and not subgroup_equal(i),
      subgroup_broadcast(i, 3) == 3 and subgroup_first(i) == 0 and subgroup_elect() == (i == 0),
      subgroup_shuffle(i, size - 1 - i) == size - 1 - i and subgroup_shuffle_xor(i, 1) == bxor(i, 1),
      i == 0 or up == i - 1,
      i == size - 1 or down == i + 1,
      subgroup_ballot_count(subgroup_ballot(i < 5)) == 5,
      quad_broadcast(i, 2) == (i &&& bnot(one * 3)) + 2 and quad_swap_x(i) == bxor(i, 1) and quad_swap_y(i) == bxor(i, 2) and quad_swap_diagonal(i) == bxor(i, 3),
      subgroup_first(vec3(i, 1, 2)) == vec3(0, 1, 2) and subgroup_id() < subgroup_count()
    ]
    subgroup_barrier()
    for k <- 0..15, right[k], do: atomic_add(p.out.right[k], 1)
    if subgroup_elect(), do: atomic_add(p.out.count, 1)
    if global_id().x == 0, do: store(p.out.size, size)
  end

  defgpustruct Sizes, count: u32, half: f32, on: u32, size: u32
  defgpustruct Sized, out: address(Sizes)
  defshader :compute, constants(p :: push(Sized), n :: constant(u32, 0, 8), on :: constant(bool, 1, false), half :: constant(f32, 2, 1.5)), size: {n, 1, 1} do
    atomic_add(p.out.count, 1)
    if local_index() == 0 do
      store(p.out.half, half * 2)
      store(p.out.on, u32(on))
      store(p.out.size, n)
    end
  end
end

defmodule Stages do
  use Vole.Shader

  defgpustruct Corner, position: invariant(vec4), point_size: f32, clip_distance: array(f32, 2), cull_distance: array(f32, 1), layer: u32, viewport_index: u32, color: linear(vec3), place: centroid(vec2),
    number: i32, level: flat(f32), exact: per_sample(vec2), turn: mat2
  defgpustruct Pixel, color: vec4, number: u32, depth: f32, sample_mask: array(u32, 1)

  defshader :vertex, corner(place :: vec3, turn :: mat2, n :: constant(u32, 0, 3)) do
    i = vertex_index() + base_instance() + instance_index() + draw_index() + view_index() + n
    %Corner{position: vec4(place, 1), point_size: 2.0, clip_distance: [1.0, place.x], cull_distance: [1.0], layer: 1, viewport_index: 1, color: place, place: place.xy, number: base_vertex(), level: f32(i), exact: place.yz, turn: turn}
  end

  defshader :fragment, pixel(corner :: Corner), early_tests: false do
    a = frag_coord().xy + sample_position() + corner.turn * corner.place + corner.exact
    b = corner.color + corner.level
    if not front_facing() and a.x < 0, do: discard()
    slopes = ddx(a) + ddy(a) + fwidth(a) + ddx_fine(a) + ddy_fine(a) + fwidth_fine(a) + ddx_coarse(a) + ddy_coarse(a) + fwidth_coarse(a)
    number = sample_index() + view_index() + primitive_index() + corner.layer + corner.viewport_index + subgroup_size()
    %Pixel{color: vec4(b, slopes.x), number: number, depth: corner.position.z, sample_mask: [u32(1)]}
  end

  defshader :fragment, early(corner :: Corner, out :: push(address(u32))), early_tests: true do
    store(out[0], u32(corner.number))
  end

  # Round points of 8 pixels, for the particles of the docs. The color of a pixel is its place in the point.
  defshader :vertex, dot(p :: push(Particles.Push)), do: %Corner{position: vec4(p.particles[vertex_index()].place, 0, 1), point_size: 8.0, clip_distance: [1.0, 1.0], cull_distance: [1.0]}
  defshader :fragment, round_dot() do
    if distance(point_coord(), vec2(0.5)) > 0.5, do: discard()
    vec4(point_coord(), 1, 1)
  end

  # Mesa in software has no barycentrics, so only a real card runs this one.
  defshader :fragment, parts(), do: vec4(barycentrics(), 1)

  # The number of the sample, for a picture with 4 of them in each pixel.
  defshader :fragment, samples(), do: vec4(sample_index())

  defshader :compute, counted(image :: push(image2d(r32ui))), size: 1 do
    _ = atomic_add(image[global_id().xy], 1)
    atomic_max(image[global_id().xy], subgroup_id())
  end
end

defmodule Meshes do
  use Vole.Shader

  defgpustruct Item, first: u32, sizes: array(f32, 4)
  defgpustruct Corner, position: vec4, color: vec3
  defgpustruct Face, number: u32, tint: vec3, layer: u32, cull: bool

  defshader :task, choose(item :: payload(Item)), size: 1 do
    store(item, %Item{first: group_id().x, sizes: [0.5, 1.0, 1.5, 2.0]})
    emit_mesh(2, 1, 1)
  end

  # Two triangles for a square: one half is red, and the other one green.
  defshader :mesh, square(item :: payload(Item), v :: vertices(Corner, 4), f :: triangles(2), q :: primitives(Face, 2)), size: 1 do
    mesh_size(4, 2)
    for i <- 0..3 do
      at = vec2(i &&& 1, i >>> 1) * 2 - 1
      store(v[i], %Corner{position: vec4(at * item.sizes[1], 0, 1), color: vec3(1)})
    end
    store(f[0], uvec3(0, 1, 2))
    store(f[1], uvec3(2, 1, 3))
    for i <- 0..1, do: store(q[i], %Face{number: item.first + u32(i), tint: vec3(1 - i, i, 0), cull: false})
  end

  defshader :mesh, line(v :: vertices(Corner, 2), f :: lines(1)), size: 1 do
    mesh_size(2, 1)
    for i <- 0..1, do: store(v[i], %Corner{position: vec4(i, 0, 0, 1)})
    store(f[0], uvec2(0, 1))
  end
  defshader :mesh, dots(v :: vertices(Corner, 2), f :: points(2)), size: 1 do
    mesh_size(2, 2)
    for i <- 0..1 do
      store(v[i].position, vec4(i, 0, 0, 1))
      store(f[i], u32(i))
    end
  end

  defshader :fragment, paint(corner :: Corner, face :: primitive(Face)), do: vec4(corner.color * face.tint, 1)
end

defmodule Rays do
  use Vole.Shader

  defgpustruct Answer, distance: f32, number: u32
  defgpustruct Push, scene: scene, answers: address(Answer)
  defgpustruct Point, uv: vec2

  defshader :raygen, look(p :: push(Push)) do
    x = f32(launch_id().x) * 5
    answer = trace(p.scene, %Answer{}, from: vec3(x, 0, 2), toward: vec3(0, 0, -1), max: 100.0)
    twice = call(0, answer.distance)
    store(p.answers[launch_id().x], %{answer | number: answer.number + u32(twice) + launch_size().z})
  end
  defshader :miss, nothing(answer :: payload(Answer)), do: %{answer | number: 7}
  defshader :closest_hit, triangle(_answer :: payload(Answer), point :: attributes(vec2)) do
    side = select(hit_kind() == 0xFE, u32(1), 2)
    %Answer{distance: ray_distance() + point.x * 0, number: instance_custom_index() * 10 + side + primitive_index() + geometry_index() + instance_id()}
  end
  defshader :any_hit, holes(point :: attributes(Point)) do
    if point.uv.x > 0.9, do: ignore_hit()
    if point.uv.y > 0.9, do: accept_hit()
  end
  defshader :intersection, ball() do
    from = object_ray_origin() + object_to_world() * vec4(0) + world_ray_origin() + world_to_object() * vec4(0)
    if dot(from, object_ray_direction() + world_ray_direction()) < f32(ray_flags()), do: report_hit(ray_min(), 0, %Point{uv: from.xy})
  end
  defshader :callable, double(x :: payload(f32)), do: x * 2

  # The same scene without a table of shaders.
  defshader :compute, ask(p :: push(Push)), size: 1 do
    for i <- 0..1 do
      hit = ray_query(p.scene, from: vec3(i * 5, 0, 2), toward: vec3(0, 0, -1), max: 100)
      store(p.answers[i], %Answer{distance: hit.distance, number: if(hit.kind == 1, do: 10 + hit.instance + hit.primitive + hit.geometry, else: 7)})
    end
    far = ray_query(p.scene, from: vec3(0, 0, 2), toward: vec3(0, 0, -1), flags: 2, accept: fn hit -> hit.distance > 3 end)
    store(p.answers[2], %Answer{distance: far.distance, number: select(far.kind == 1, 11, 10)})
    near = ray_query(p.scene, from: vec3(0, 0, 2), toward: vec3(0, 0, -1), flags: 2, accept: fn hit -> hit.distance < 3 and hit.barycentrics.x < 0.9 end)
    store(p.answers[3], %Answer{distance: near.barycentrics.x, number: near.kind + select(near.front, u32(1), 2) * 10})
    behind = ray_query(p.scene, from: vec3(0, 0, -2), toward: vec3(0, 0, 1))
    store(p.answers[4], %Answer{distance: behind.distance, number: select(behind.front, 1, 2)})
  end
end
