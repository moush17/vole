defmodule Vole.ItemShaders do
  @moduledoc false
  # The shaders that draw all items (`Vole.Items`). Each `Item` is one rectangle on the screen, and there are these ways to fill it:
  #
  # - `:plain`, `vertex/1` and `fragment/2`: a formula. `kind` says which one.
  # - `:part`, `piece/1` and `part/2`: a part of an image that has smaller copies. All that is the same in the whole image comes from its corners.
  # - `:area`, `shape/1` and `area/2`: the area that a path covers in each pixel. It is right when no part of the path lies over another one.
  # - `:full`, `whole/1` and `full/2`: both of these in one shader, with clips and paints. In a path whose parts can lie over each other it counts 512 points in the pixel.
  # - `:sum`: `edge/1` and `add/1` add the area of each curve into an image, and `summed/1` and `sum/2` read it, with clips. See `Vole.Sums`.
  # - `:line`, `joint/1` and `add/1`: the same for a long line, whose curves the card makes from its points.
  # - `:dyed`, `dyed/1` and `dye/2`: the same as `:sum`, with a paint.
  # - `:layer`, `laid/1` and `layer/2`: the image of a group, see `Vole.Layers`. This is a `Quad` and no `Item`.
  #
  # A draw of `:many` has the same items again for each of its places. The vertex shaders find the place, see `stand`.
  #
  # The structs are the only place where the layout stands. `Vole.Drawing`, `Vole.Path` and `Vole.Paint` make their bytes for them.
  use Vole.Shader

  # One turn of the wave in 2^23 us (8.4 s). That fits in the 2^32 us of the clock, so the wave never jumps.
  @turn 2 * :math.pi() / 0x800000

  @corners [{0.0, 0.0}, {0.0, 1.0}, {1.0, 0.0}, {1.0, 0.0}, {0.0, 1.0}, {1.0, 1.0}]
  @all 0xFFFFFFFF
  @round 2 * :math.pi()

  # `rect` of a path has only the place of its point 0. `what` is the number of a shape, for an image that of the `Paint` with its nine parts, and 0 for all others. `paint` is the number of a `Paint`, and 0 is none. `sampler` is for triangles, and for an image it is 0, or 1 with `filter: :cubic`, or 2 when its pixels are floats too. `kind` 7 is a path, 8 is an image, which `read` reads, and 9 is the shadow of a box with four radii.
  defgpustruct Item, rect: vec4, a: vec4, color: vec4, kind: u32, place: u32, paint: u32, what: u32, sampler: u32, b: f32, image: texture2d, read: sampler
  # Where an item stands: x' = m.x * x + m.z * y + at.x and y' = m.y * x + m.w * y + at.y. It starts `from` away and turned by `turn` around `at`, and goes there in `length` microseconds. `clip` is the number of a `Clip`, and 0 is none.
  defgpustruct Place, m: vec4, color: vec4, at: vec2, from: vec2, start: u32, length: u32, clip: u32, turn: f32
  # What cuts: a rectangle, or with 1 as its `kind` the clean path with the number `what` of a shape. `place` has its motion, `at` and `inv` bring a pixel to the units of `rect` and `radius` or of the path, and `next` is the clip around this one.
  defgpustruct Clip, inv: vec4, at: vec2, kind: u32, what: u32, rect: vec4, radius: f32, next: u32, place: u32, spare: u32
  # A gradient or an image. inv * (p - at) brings a point of the place to its numbers, and for an image to its pixels. `kind` is 1 for a line, 2 for a circle, 3 for a sweep, 4 for an image, 5 for two circles and 6 for the nine parts of an image, see `nined`. An image has 0 as its `count` when it is gone, 1 when it mixes its pixels and 2 for `:nearest`. `extend` is 0 for `:pad`, 1 for `:repeat` and 2 for `:mirror`, and 4 more when it mixes light. `a` has the `circles` of `Vole.Paints`.
  defgpustruct Paint, inv: vec4, at: vec2, kind: u32, extend: u32, first: u32, count: u32, image: texture2d, read: sampler, a: vec4
  # A color of a triangle, at each of its points, or of a gradient at the place `at`. That of a gradient has its alpha beside it.
  defgpustruct Stop, color: vec4, at: f32, spare: vec3
  # The head of the block of a path. `flags`: 1 is `:even_odd`, 2 is "count the points". The curves, the rows and the entries follow, see `Vole.Path`.
  # A block starts at a multiple of 96 bytes. With this number n, the shape is number n * 2, its first curve n * 4 + 2, and its first row n * 12 + 6 + curves * 3.
  defgpustruct Shape, box: vec4, curves: u32, rows: u32, levels: u32, flags: u32, spare: uvec4
  defgpustruct Curve, a: vec2, b: vec2, c: vec2
  # The card reads an item much faster with `align: 16`. Its size stays a multiple of 16 for that. `table` has the n of each shape of the picture.
  # The next four are the same address, that of `Vole.Arena`. `moves` is 0 when all motions of the picture are over.
  # A draw of `:many` has `pieces` items for each place in `many`: x, y, turn and scale. The number of a `Place` for all of them is `group`, `shift` comes to each place, and no scale is over `limit`. `pieces` is 0 for all other draws.
  # `each` is how many vec4 a place has: 1, or 3 when the pixels of its part of the image (x, y, width, height) and its color follow. A part with the width 0 is that of the item. The alpha stands beside the color.
  defgpustruct Push, items: address(Item, align: 16), places: address(Place, align: 16), stops: address(Stop, align: 16), table: address(u32), shapes: address(Shape), curves: address(Curve), rows: address(uvec2), entries: address(u32),
    time: address(u32), size: vec2, letters: texture2d, edge: sampler, first: u32, moves: u32,
    clips: address(Clip, align: 16), many: address(vec4), shift: vec2, group: u32, pieces: u32, limit: f32, each: u32, paints: address(Paint, align: 16)
  defgpustruct Corner, position: vec4, p: vec3, item: u32, color: vec4
  # A part of an image. `v` is the place in the image from 0 to 1. `sides` is how many pixels of the screen this one is inside of each side, and `across` has the direction across the left and right one, then the one across the others.
  # `near` and `far` hold `v` inside of the part in the two copies that the pixel reads, and `level` has the numbers of the copies and how much of the second one shows.
  defgpustruct Part, position: vec4, v: linear(vec2), sides: linear(vec4), color: flat(vec4), across: flat(vec4), near: flat(vec4), far: flat(vec4), level: flat(vec3), item: u32
  # The frame of a pixel in the path: `box` has half of its width and height, the slope of the side of the pixel, and how much one step down covers.
  defgpustruct Frame, box: vec4, m: vec4, inv: vec4
  defgpustruct Spot, position: vec4, box: flat(vec4), m: flat(vec4), inv: flat(vec4), at: flat(vec2), color: flat(vec4), top: flat(vec2), first: u32, last: u32, curves: u32, entries: u32, even: u32
  # Both in one, for `:full`. `curves` is 0 when it is no path, and `hard` is 1 when the card must count the points.
  defgpustruct Whole, position: vec4, p: vec3, item: u32, color: vec4, box: flat(vec4), m: flat(vec4), inv: flat(vec4), at: flat(vec2), top: flat(vec2), first: u32, last: u32, curves: u32, entries: u32, even: u32, hard: u32, clip: u32, paint: u32

  # The way `:sum`. `right` is the right side of the closed part that has this curve, and `sum` is the number of its `Sum`.
  defgpustruct Edge, a: vec2, b: vec2, c: vec2, right: f32, sum: u32
  # An item in the image of the sums: the left, top, width and height of its pixels in the picture, where they start in the image, and the number of the item.
  defgpustruct Sum, rect: vec4, to: vec2, item: u32, spare: u32
  # The image has `grid` times `grid` sums for each pixel.
  defgpustruct SumPush, all: Push, edges: address(Edge, align: 16), sums: address(Sum, align: 16), image: texture2d, grid: u32
  # A long line: its points, and the number of its `Sum`. `last` is the number of its last point, `r` is half of its width, and `miter` is under 0 for a round join and 0 for a bevel. A circle has so many `cuts`. A cap is 0 for `:butt`, 1 for `:round` and 2 for `:square`.
  defgpustruct LinePush, all: Push, points: address(vec2), sums: address(Sum, align: 16), sum: u32, last: u32, r: f32, miter: f32, cuts: u32, start_cap: u32, end_cap: u32, grid: u32
  defgpustruct Side, position: vec4, box: flat(vec4), m: flat(vec4), inv: flat(vec4), at: flat(vec2), ab: flat(vec4), c: flat(vec3), rect: flat(vec4)
  defgpustruct Summed, position: vec4, color: flat(vec4), to: flat(vec2), clip: u32, even: u32
  # `p` is the point in the place of the item.
  defgpustruct Dyed, position: vec4, color: flat(vec4), to: flat(vec2), clip: u32, even: u32, paint: u32, p: vec2

  # The image of a group. `rect` is the box on the screen. The first three numbers of x, y and z are the rows of the matrix that brings a pixel to the flat world of a depth, x.w and y.w are the size of this world, and z.w is the opacity.
  # `how` has 1 for a mask, 2 for a depth, 4 for a mask that is a clip, and 16 times the number of a blend, see `Vole.Blends`.
  defgpustruct Quad, rect: vec4, x: vec4, y: vec4, z: vec4, image: texture2d, mask: texture2d, place: u32, how: u32
  defgpustruct LayerPush, all: Push, quads: address(Quad, align: 16)
  defgpustruct Laid, position: vec4, n: u32, alpha: f32

  # What is left of a motion, from 1 to 0.
  # shortcut: the time wraps, so a motion that ended 35 minutes ago starts again. `Vole.Drawing` lets no motion end later than 15 minutes after the call, and `moves` ends them all.
  defgpup left(push :: Push, place :: Place) do
    if push.moves == 0, do: 0.0, else: 1 - clamp(max(f32(i32(push.time[0] - place.start)), 0) / max(f32(place.length), 1), 0, 1)
  end
  @doc "The matrix `m` times `v`."
  defgpu turned(m :: vec4, v :: vec2), do: vec2(m.x * v.x + m.z * v.y, m.y * v.x + m.w * v.y)
  @doc "The matrix and the point of a place at this time."
  defgpu stands(push :: Push, place :: Place) do
    rest = left(push, place) ** 3
    turn = place.turn * rest
    {c, s} = {cos(turn), sin(turn)}
    {if(turn == 0, do: place.m, else: vec4(turned(vec4(c, s, -s, c), place.m.xy), turned(vec4(c, s, -s, c), place.m.zw))), place.at + place.from * rest}
  end

  defgpup times(a :: vec4, b :: vec4), do: vec4(turned(a, b.xy), turned(a, b.zw))
  # The number of the item of this instance.
  defgpup number(push :: Push), do: push.first + if(push.pieces == 0, do: instance_index(), else: rem(instance_index(), max(push.pieces, 1)))
  # The matrix, the point and the color of an item. In `:many` its own place comes first, then the one of the instance, then the one of the group.
  # The bytes of a place can hold any numbers. One that is not a number or too large goes far out of the picture.
  defgpup stand(push :: Push, r :: Item) do
    # Most items stand at place 0, which moves nothing, so the card does not read it for each corner.
    if push.pieces == 0 and r.place == 0 do
      {vec4(1, 0, 0, 1), vec2(0.0), vec4(1.0)}
    else
      place = push.places[r.place]
      {m, at} = stands(push, place)
      if push.pieces == 0 do
        {m, at, place.color}
      else
        n = div(instance_index(), max(push.pieces, 1)) * push.each
        q = push.many[n]
        good = abs(q.x) < 1.0e7 and abs(q.y) < 1.0e7 and abs(q.z) < 1.0e7 and abs(q.w) < 1.0e7 and abs(q.w) > 1.0e-5
        {good, dye} = if push.each == 3, do: look(r, push.many[n + 1], push.many[n + 2], good), else: {good, vec4(1.0)}
        q = if good, do: q, else: vec4(0, 0, 0, 1)
        {c, s} = {cos(q.z), sin(q.z)}
        own = vec4(c, s, -s, c) * clamp(q.w, -push.limit, push.limit)
        group = push.places[push.group]
        {n, to} = stands(push, group)
        {times(n, times(own, m)), if(good, do: turned(n, turned(own, at) + q.xy + push.shift) + to, else: vec2(-1.0e9)), place.color * group.color * dye}
      end
    end
  end
  # The color of a place with a part and a color of its own, and if its numbers are good: the part lies in the image, and no color is over the 100 of `Vole.Paints.color/1`.
  defgpup look(r :: Item, part :: vec4, dye :: vec4, good :: bool) do
    good = good and abs(dye.x) <= 100 and abs(dye.y) <= 100 and abs(dye.z) <= 100 and dye.w >= 0 and dye.w <= 1
    good = if good and r.kind == 8 and part.z != 0 do
      all = vec2(size(r.image))
      part.x >= 0 and part.y >= 0 and part.z > 0 and part.w > 0 and part.x + part.z <= all.x and part.y + part.w <= all.y
    else
      good
    end
    {good, if(good, do: vec4(dye.xyz * dye.w, dye.w), else: vec4(0.0))}
  end
  # An image with the part of its place, whose number is `p.z` of the corners.
  defgpup seen(push :: Push, r :: Item, place :: f32) do
    if push.each == 3 do
      part = push.many[u32(place + 0.5) * 3 + 1]
      all = vec2(size(r.image))
      if part.z != 0, do: %{r | a: vec4(part.xy / all, (part.xy + part.zw) / all)}, else: r
    else
      r
    end
  end

  # A corner of a triangle (`kind` 5) or of the outer half of its edge `sampler` (6): its place, how far it is inside of each outer edge, and its stop.
  # Edge number i is the one across from point i. An edge that is no outer one says 1.
  defgpup triangle(m :: vec4, r :: Item, vertex :: u32, corner :: vec2) do
    i = if r.kind == 5, do: min(vertex, 2), else: r.sampler
    {a, b, c} = {turned(m, r.rect.xy), turned(m, r.rect.zw), turned(m, r.a.xy)}
    {a, b, c} = if i == 0, do: {a, b, c}, else: if(i == 1, do: {b, c, a}, else: {c, a, b})
    # From the edge between b and c to a, straight.
    side = vec2(b.y - c.y, c.x - b.x) / max(length(c - b), 1.0e-6)
    high = dot(a - b, side)
    if r.kind == 5 do
      far = vec3(if(i == 0, do: abs(high), else: 0.0), if(i == 1, do: abs(high), else: 0.0), if(i == 2, do: abs(high), else: 0.0))
      outer = vec3(f32(r.sampler &&& 1), f32(r.sampler >>> 1 &&& 1), f32(r.sampler >>> 2))
      {a, mix(vec3(1.0), far, outer), i}
    else
      {mix(b, c, corner.x) - side * corner.y * if(high < 0, do: -1.0, else: 1.0), vec3(-corner.y, 1, 1), if(corner.x == 0, do: rem(i + 1, 3), else: rem(i + 2, 3))}
    end
  end

  defshader :vertex, vertex(push :: push(Push)), do: corner(push)
  defgpup corner(push :: Push) do
    n = number(push)
    {m, at, tint} = stand(push, push.items[n])
    corner(push, n, m, at, tint)
  end
  defgpup corner(push :: Push, n :: u32, m :: vec4, at :: vec2, tint :: vec4) do
    r = push.items[n]
    # The corners of two triangles: one bit for each of the 6 vertices.
    corner = vec2(0b110010 >>> vertex_index() &&& 1, 0b101100 >>> vertex_index() &&& 1)
    # The room around the rectangle: a box has it in b. A letter needs it only when it is turned, for soft edges.
    pad = case r.kind do
      0 -> vec2(r.b)
      9 -> vec2(r.b)
      1 -> vec2(if(m.y != 0, do: 1.0, else: 0.0))
      4 -> vec2(1.0)
      2 -> vec2(r.b + 1)
      # An image can have a scale, so this is a bit more than half of the width and height of a pixel in its numbers.
      8 -> vec2(abs(m.w) + abs(m.z), abs(m.y) + abs(m.x)) * 0.55 / max(abs(m.x * m.w - m.y * m.z), 1.0e-9)
      _ -> vec2(r.a.x + r.b + 1)
    end
    p = corner * (r.rect.zw + pad * 2) - pad
    {v, p, color} = if r.kind < 5 or r.kind >= 8 do
      {turned(m, r.rect.xy + p), vec3(p, if(push.each == 3, do: f32(div(instance_index(), max(push.pieces, 1))), else: 0.0)), r.color}
    else
      {v, p, stop} = triangle(m, r, vertex_index(), corner)
      {v, p, push.stops[r.what + stop].color}
    end
    %Corner{position: vec4((v + at) / push.size * 2 - 1, 0, 1), p: p, item: n, color: color * tint}
  end

  # Which size of an image to read, when the next pixels are so many pixels of the image away. 0 is the image itself.
  # It is the mean of both ways, and one that gets larger counts as none. So an image that only gets lower flickers little and stays sharp in its width.
  defgpup less(x :: vec2, y :: vec2), do: 0.25 * log2(max(dot(x, x), 1) * max(dot(y, y), 1))

  # The size of copy `n` of an image, and where its whole pixels in the part begin and end. The image itself is copy 0, and there the part can begin inside of a pixel.
  defgpup pixels(r :: Item, n :: u32) do
    all = vec2(max(size(r.image) >>> n, 1))
    # The places are not exact, so a side that is less than 1/256 beside a whole pixel stands on it.
    if n == 0, do: {all, r.a.xy * all, r.a.zw * all}, else: {all, ceil(r.a.xy * all - 1 / 256), floor(r.a.zw * all + 1 / 256)}
  end
  # Where the middle of a read can stand in copy `n`, so that no pixel beside the part comes in: the corners of this room, from 0 to 1.
  defgpup room(r :: Item, n :: u32) do
    {all, from, to} = pixels(r, n)
    half = min(vec2(0.5), (to - from) * 0.5)
    vec4((from + half) / all, (to - half) / all)
  end
  defgpup held(r :: Item, v :: vec2, n :: u32) do
    hold = room(r, n)
    sample(r.image, r.read, clamp(v, hold.xy, hold.zw), level: f32(n))
  end
  # The smallest copy of an image for this level that has a whole pixel in the part.
  defgpup fits(r :: Item, level :: f32) do
    Enum.reduce_while(0..15, u32(ceil(level)), fn _, n ->
      {_, from, to} = pixels(r, n)
      if n == 0 or min(to.x - from.x, to.y - from.y) >= 1, do: {:halt, n}, else: {:cont, n - 1}
    end)
  end
  # The part of an image at `v`. Each of the two copies has its own pixels, so one place for both is not enough. A copy without a whole pixel in the part gives way to a larger one.
  defgpup inside(r :: Item, v :: vec2, level :: f32) do
    far = fits(r, level)
    near = min(u32(level), far)
    if near == far, do: held(r, v, far), else: mix(held(r, v, near), held(r, v, far), fract(level))
  end

  # The same as `cut_out/2` without the cubic filter. The matrix says how far the next pixels are, so the corners know the copies and the sides.
  defshader :vertex, piece(push :: push(Push)) do
    n = number(push)
    {m, at, tint} = stand(push, push.items[n])
    c = corner(push, n, m, at, tint)
    r = seen(push, push.items[n], c.p.z)
    p = c.p.xy
    det = m.x * m.w - m.y * m.z
    {x, y} = {vec2(m.w, -m.y) / det, vec2(-m.z, m.x) / det}
    all = vec2(size(r.image))
    by = (r.a.zw - r.a.xy) * all / r.rect.zw
    level = min(less(x * by, y * by) * r.b, f32(levels(r.image) - 1))
    # So near to one copy the other one does not show, and one read is enough.
    level = if abs(level - round(level)) < 1 / 1024, do: round(level), else: level
    far = fits(r, level)
    near = min(u32(level), far)
    {k, l} = {max(length(vec2(x.x, y.x)), 1.0e-9), max(length(vec2(x.y, y.y)), 1.0e-9)}
    %Part{position: c.position, v: r.a.xy + p * by / all, sides: vec4(p.x / k, (r.rect.z - p.x) / k, p.y / l, (r.rect.w - p.y) / l), color: c.color, across: vec4(x.x / k, y.x / k, x.y / l, y.y / l),
      near: room(r, near), far: room(r, far), level: vec3(f32(near), f32(far), if(near == far, do: 0.0, else: fract(level))), item: n}
  end
  defshader :fragment, part(at :: Part, push :: push(Push)) do
    {image, read} = {push.items[at.item].image, push.items[at.item].read}
    color = sample(image, read, clamp(at.v, at.near.xy, at.near.zw), level: at.level.x)
    color = if at.level.z == 0, do: color, else: mix(color, sample(image, read, clamp(at.v, at.far.xy, at.far.zw), level: at.level.y), at.level.z)
    # Most pixels are further inside than half of the diagonal of a pixel, and there no side takes a part of them.
    over = if min(min(at.sides.x, at.sides.y), min(at.sides.z, at.sides.w)) > 0.7072, do: 1.0, else: sided(at.sides, at.across)
    at.color * color * over
  end

  defshader :fragment, fragment(corner :: Corner, push :: push(Push)) do
    if push.items[corner.item].kind == 8 do
      r = seen(push, push.items[corner.item], corner.p.z)
      p = corner.p.xy
      {all, by, x, y} = scaled(r, p)
      v = r.a.xy * all + p * by
      # With a part, this image has no smaller copies, else it takes the way `:part`. No pixel beside the part mixes into it.
      half = min(vec2(0.5), (r.a.zw - r.a.xy) * all * 0.5)
      v = if whole?(r), do: v, else: clamp(v, r.a.xy * all + half, r.a.zw * all - half)
      corner.color * sample(r.image, r.read, v / all, level: less(x * by, y * by) * r.b) * left(r, p, x, y)
    else
      formula(corner, push)
    end
  end
  defgpup whole?(r :: Item), do: r.a.x == 0 and r.a.y == 0 and r.a.z == 1 and r.a.w == 1
  # The size of an image, its pixels in one unit of the item, and the steps to the next pixel.
  defgpup scaled(r :: Item, p :: vec2), do: (all = vec2(size(r.image)); {all, (r.a.zw - r.a.xy) * all / r.rect.zw, ddx(p), ddy(p)})
  # An image with a part and smaller copies: a = the corners of the part, from 0 to 1. b = 1 when it mixes its pixels.
  defgpup pieced(push :: Push, r :: Item, p :: vec2), do: if(r.what == 0, do: cut_out(r, p), else: nined(r, push.paints[r.what], p))
  defgpup cut_out(r :: Item, p :: vec2) do
    {all, by, x, y} = scaled(r, p)
    level = less(x * by, y * by) * r.b
    v = r.a.xy + p * by / all
    read = cond do
      # A turn at its own size can give a level a bit over 0.
      r.sampler != 0 and level < 1 / 256 -> cubic(r, v * all)
      whole?(r) -> sample(r.image, r.read, v, level: level)
      true -> inside(r, v, min(level, f32(levels(r.image) - 1)))
    end
    read * left(r, p, x, y)
  end
  # The 16 pixels around `v` with the weights of Catmull-Rom, which goes through each pixel. It goes over the pixels at an edge too, so a color is cut to 0 up to its alpha.
  # Floats can have light over white and colors outside of sRGB, so there only the alpha is cut.
  defgpup cubic(r :: Item, v :: vec2) do
    from = floor(v - 0.5)
    {x, y} = {weights(v.x - 0.5 - from.x), weights(v.y - 0.5 - from.y)}
    all = vec2(size(r.image))
    color = for i <- 0..15, reduce: vec4(0.0) do
      sum -> sum + held(r, (from + vec2(i &&& 3, i >>> 2) - 0.5) / all, 0) * (x[i &&& 3] * y[i >>> 2])
    end
    alpha = clamp(color.w, 0, 1)
    vec4(if(r.sampler == 1, do: clamp(color.xyz, vec3(0.0), vec3(alpha)), else: color.xyz), alpha)
  end
  # The weights of the pixel before, the two around the place, and the one after, at `t` from 0 to 1 between those two.
  defgpup weights(t :: f32), do: vec4(((2 - t) * t - 1) * t, (3 * t - 5) * t * t + 2, ((4 - 3 * t) * t + 1) * t, (t - 1) * t * t) * 0.5
  # An image in nine parts. The middle goes from `inv.xy` to `inv.zw` in the item, and from `a.xy` to `a.zw` in the pixels of the image.
  # It is one rectangle, so no line of the ground shows between the parts. Each part keeps to its own pixels. Where two of them meet, the place goes from the last pixel of one
  # to the first pixel of the other inside of one pixel of the screen, so an edge there is soft when the item turns.
  defgpup nined(r :: Item, nine :: Paint, p :: vec2) do
    all = vec2(size(r.image))
    {x, y} = {ddx(p), ddy(p)}
    {from, to, start, stop} = {nine.inv.xy, nine.inv.zw, r.a.xy * all, r.a.zw * all}
    {wide, high} = {max(length(vec2(x.x, y.x)), 1.0e-9), max(length(vec2(x.y, y.y)), 1.0e-9)}
    # A middle under one pixel of the screen does not show, else a pixel would mix the places of three parts, or have only the color of the middle. Then one hard step goes from the first part to the last one.
    room = step(vec2(wide, high) * 0.99, to - from)
    {soft, half} = {vec2(wide, high) * room, (from + to) * 0.5}
    {one, two} = {mix(half, from, room), mix(half, to, room)}
    first = vec2(beyond(p.x, from.x, one.x, soft.x, r.rect.z), beyond(p.y, from.y, one.y, soft.y, r.rect.w))
    last = vec2(beyond(p.x, to.x, two.x, soft.x, r.rect.z), beyond(p.y, to.y, two.y, soft.y, r.rect.w))
    # The pixels of the image in one unit of the item, in each part, and the place in each part.
    {a, b, c} = {(nine.a.xy - start) / max(from, 1.0e-6), (nine.a.zw - nine.a.xy) / max(to - from, 1.0e-6), (stop - nine.a.zw) / max(r.rect.zw - to, 1.0e-6)}
    by = mix(mix(a, b, first), c, last)
    {a, c} = {vec4(start + p * a, first), vec4(nine.a.zw + (p - to) * c, last)}
    b = nine.a.xy + (p - from) * b
    level = min(less(x * by, y * by) * r.b, f32(levels(r.image) - 1))
    # The part of this pixel says which copies have room for it.
    {in_first, in_last} = {step(0.5, first), step(0.5, last)}
    own = vec4(mix(mix(start, nine.a.xy, in_first), nine.a.zw, in_last), mix(mix(nine.a.xy, nine.a.zw, in_first), stop, in_last)) / vec4(all, all)
    far = fits(%{r | a: own}, level)
    near = min(u32(level), far)
    color = if near == far, do: joined(r, nine, all, a, b, c, far), else: mix(joined(r, nine, all, a, b, c, near), joined(r, nine, all, a, b, c, far), fract(level))
    color * left(r, p, x, y)
  end
  # The color in copy `n`. `a`, `b` and `c` are the place in each of the three parts of both ways, with how much of the second and of the third one the pixel has.
  defgpup joined(r :: Item, nine :: Paint, all :: vec2, a :: vec4, b :: vec2, c :: vec4, n :: u32) do
    v = mix(kept(a.xy, r.a.xy * all, nine.a.xy, all, n), kept(b, nine.a.xy, nine.a.zw, all, n), a.zw)
    sample(r.image, r.read, mix(v, kept(c.xy, nine.a.zw, r.a.zw * all, all, n), c.zw), level: f32(n))
  end
  # How much of a pixel is after the step `by` at the edge `at`. An edge at the start or at the end of the item has no part before or after it.
  defgpup beyond(p :: f32, at :: f32, by :: f32, soft :: f32, far :: f32) do
    cond do
      at <= 0 -> 1.0
      at >= far -> 0.0
      soft == 0 -> step(by, p)
      true -> clamp((p - by) / soft + 0.5, 0, 1)
    end
  end
  # A place in the pixels of the image, from 0 to 1, held in the whole pixels of its part in copy `n`. A part with none of them has its middle.
  defgpup kept(v :: vec2, from :: vec2, to :: vec2, all :: vec2, n :: u32) do
    down = vec2(max(uvec2(all) >>> n, 1)) / all
    {from, to} = if n == 0, do: {from, to}, else: {ceil(from * down - 1 / 256), floor(to * down + 1 / 256)}
    half = min(vec2(0.5), (to - from) * 0.5)
    max(min(v * down, to - half), from + half) / (down * all)
  end
  # How much of the pixel each pair of sides leaves.
  defgpup left(r :: Item, p :: vec2, x :: vec2, y :: vec2) do
    {x, y} = {vec2(x.x, y.x), vec2(x.y, y.y)}
    {k, l} = {max(length(x), 1.0e-9), max(length(y), 1.0e-9)}
    sided(vec4(p.x / k, (r.rect.z - p.x) / k, p.y / l, (r.rect.w - p.y) / l), vec4(x / k, y / l))
  end
  defgpup sided(d :: vec4, across :: vec4), do: clamp((behind(d.x, across.xy) + behind(d.y, across.xy) - 1) * (behind(d.z, across.zw) + behind(d.w, across.zw) - 1), 0, 1)
  defgpup formula(corner :: Corner, push :: Push) do
    r = push.items[corner.item]
    color = corner.color
    p = corner.p.xy
    {a, b} = {r.a, r.b}
    case r.kind do
      # A box: a = radius, width of the soft edge.
      0 -> color * box(p, r.rect.zw, a.x, a.y)
      # The shadow of a box with four radii: a = those of the top left, top right, bottom right and bottom left corner, b = 1.5 times the width of the soft edge.
      # Each quarter is that of a box with one radius. None is over half of a side, so on the lines between them the radius does not count, and they meet.
      9 ->
        half = r.rect.zw * 0.5
        round = if p.y < half.y, do: if(p.x < half.x, do: a.x, else: a.y), else: if(p.x < half.x, do: a.w, else: a.z)
        color * box(p, r.rect.zw, round, b / 1.5)
      # A letter: a = its corners in the image of the letters, from 0 to 1. b = its weight. The one channel stands for all four.
      1 -> color * pow(sample(push.letters, push.edge, mix(a.xy, a.zw, p / r.rect.zw), level: 0).xxxx, b)
      # A line with round ends: a = both ends, b = half its width. One that is thinner than a pixel covers at most its width.
      2 ->
        to = a.zw - a.xy
        c = p - a.xy
        color * clamp(b + 0.5 - length(c - to * clamp(dot(c, to) / max(dot(to, to), 0.001), 0, 1)), 0, min(b * 2, 1))
      # A straight rectangle with sharp corners: how much of the pixel it covers in x, times how much in y.
      4 ->
        over = clamp(min(p + 0.5, r.rect.zw) - max(p - 0.5, 0), 0, 1)
        color * (over.x * over.y)
      # A triangle, or the outer half of an edge.
      k when k >= 5 ->
        over = clamp(corner.p + 0.5, 0, 1)
        color * (over.x * over.y * over.z)
      # A wave: a = height, 2 pi / length of one wave, b = half its width.
      _ ->
        turn = f32(push.time[0] &&& 0x7FFFFF) * @turn
        x = p.x * a.y
        tall = a.x * (0.55 + 0.45 * sin(x * 0.25 + turn))
        y = tall * sin(x + turn * 6)
        slope = a.y * (a.x * 0.1125 * cos(x * 0.25 + turn) * sin(x + turn * 6) + tall * cos(x + turn * 6))
        color * (clamp(b + 0.5 - abs(p.y - y) / sqrt(1 + slope * slope), 0, 1) * clamp(min(p.x, r.rect.z - p.x) + 0.5, 0, 1))
    end
  end

  # How much of a box with round corners a pixel shows. The distance is negative inside.
  defgpup box(p :: vec2, size :: vec2, radius :: f32, soft :: f32) do
    half = size * 0.5
    q = abs(p - half) - half + radius
    d = length(max(q, 0)) + min(max(q.x, q.y), 0) - radius
    t = clamp(0.5 - d / soft, 0, 1)
    if(soft > 1, do: t * t * (3 - 2 * t), else: t)
  end

  # ---- Paths. One curve is a quadratic one that goes one way in x and in y.

  defgpup frame(m :: vec4) do
    det = m.x * m.w - m.y * m.z
    inv = vec4(m.w, -m.y, -m.z, m.x) / det
    # The steps of x of the path must go more to the right than up or down: change x' with y', then turn x' around.
    n = if abs(m.y) > abs(m.x), do: m.yxwz, else: m
    n = if n.x < 0, do: vec4(-n.x, n.y, -n.z, n.w), else: n
    %Frame{box: vec4((abs(inv.x) + abs(inv.z)) / 2, (abs(inv.y) + abs(inv.w)) / 2, n.y / n.x, (n.x * n.w - n.y * n.z) / n.x), m: n, inv: inv}
  end

  # How many rows the path has in the level whose rows are not lower than a pixel. So a pixel touches at most two rows.
  defgpup lines(shape :: Shape, f :: Frame), do: u32(1) <<< min(shape.levels - 1, u32(max(floor(log2((shape.box.w - shape.box.y) / (2 * f.box.y))), 0)))

  defshader :vertex, shape(push :: push(Push)), do: spot(push)
  defgpup spot(push :: Push) do
    r = push.items[number(push)]
    n = push.table[r.what]
    shape = push.shapes[n * 2]
    {m, at, tint} = stand(push, r)
    at = at + turned(m, r.rect.xy)
    f = frame(m)
    {high, count} = {shape.box.w - shape.box.y, lines(shape, f)}
    rows = n * 12 + 6 + shape.curves * 3
    v = mix(shape.box.xy - 2 * f.box.xy, shape.box.zw + 2 * f.box.xy, @corners[vertex_index()])
    %Spot{position: vec4((turned(m, v) + at) / push.size * 2 - 1, 0, 1), box: f.box, m: f.m, inv: f.inv, at: at, top: vec2(shape.box.y, f32(count) / high),
      first: rows + count - 1, last: count - 1, curves: n * 4 + 2, entries: (rows + shape.rows) * 2, even: shape.flags &&& 1, color: r.color * tint}
  end

  # In the pixel shader all places are in the path, less the middle of the pixel.

  defgpup solve(p0 :: f32, p1 :: f32, p2 :: f32, v :: f32) do
    b = p0 - p1
    c = p0 - v
    r = sqrt(max(b * b - (b - (p1 - p2)) * c, 0))
    under = if p0 > p2, do: b + r, else: b - r
    if under == 0, do: 0.0, else: saturate(c / under)
  end

  defgpup across(slope :: f32, x :: f32, y :: f32), do: saturate(y - slope * x)

  # The area of the pixel that a straight line covers. A point left of the pixel lands on its left side at the height `across`.
  defgpup line(slope :: f32, a :: vec2, b :: vec2) do
    if a.x >= 1 and b.x >= 1 do
      0.0
    else
      if a.x < 0 and b.x < 0 do
        across(slope, b.x, b.y) - across(slope, a.x, a.y)
      else
        d = b - a
        y = a.y + d.y * (-a.x / d.x)
        {sum, a, b} = cond do
          a.x < 0 -> {saturate(y) - across(slope, a.x, a.y), vec2(0, y), b}
          b.x < 0 -> {across(slope, b.x, b.y) - saturate(y), a, vec2(0, y)}
          true -> {0.0, a, b}
        end
        a = if a.x > 1, do: vec2(1, a.y + d.y * ((1 - a.x) / d.x)), else: a
        b = if b.x > 1, do: vec2(1, b.y + d.y * ((1 - b.x) / d.x)), else: b
        {from, to} = {saturate(a.y), saturate(b.y)}
        if from == to do
          sum
        else
          x0 = saturate(a.x + (from - a.y) / (b.y - a.y) * (b.x - a.x))
          x1 = saturate(a.x + (to - a.y) / (b.y - a.y) * (b.x - a.x))
          sum + (to - from) * (1 - (x0 + x1) / 2)
        end
      end
    end
  end

  defgpup on(a :: vec2, b :: vec2, c :: vec2, t :: f32), do: mix(mix(a, b, t), mix(b, c, t), t)
  defgpup side(f :: vec4, y :: f32), do: saturate(f.w * y + (1 - f.z) / 2)
  defgpup in_pixel(m :: vec4, v :: vec2), do: turned(m, v) + 0.5

  # `l` is the t where the curve comes into the box of the pixel from the left or goes out there. It is in the box between `from` and `to`, when `from` is less.
  defgpup cut(f :: vec4, a :: vec2, b :: vec2, c :: vec2) do
    {ex, ey} = {f.x, f.y}
    {low, high} = {min(a, c), max(a, c)}
    {down, right} = {c.y > a.y, c.x >= a.x}
    l = if low.x < -ex, do: solve(a.x, b.x, c.x, -ex), else: if(right, do: 0.0, else: 1.0)
    r = if high.x > ex, do: solve(a.x, b.x, c.x, ex), else: if(right, do: 1.0, else: 0.0)
    top = if low.y < -ey, do: solve(a.y, b.y, c.y, -ey), else: if(down, do: 0.0, else: 1.0)
    bottom = if high.y > ey, do: solve(a.y, b.y, c.y, ey), else: if(down, do: 1.0, else: 0.0)
    {l, max(if(right, do: l, else: r), if(down, do: top, else: bottom)), min(if(right, do: r, else: l), if(down, do: bottom, else: top))}
  end

  # What one curve adds, 1 when its winding number is not the same in the whole pixel, and 1 when it goes through the box of the pixel. `f` is ex, ey, slope and k.
  defgpup one(f :: vec4, m :: vec4, a :: vec2, b :: vec2, c :: vec2) do
    {ex, ey} = {f.x, f.y}
    {low, high} = {min(a, c), max(a, c)}
    cond do
      low.y >= ey or high.y <= -ey or low.x >= ex -> {0.0, u32(0), u32(0)}
      high.x <= -ex -> {side(f, c.y) - side(f, a.y), if(low.y > -ey or high.y < ey, do: u32(1), else: u32(0)), u32(0)}
      true ->
        {l, from, to} = cut(f, a, b, c)
        outside = cond do
          low.x >= -ex -> 0.0
          c.x >= a.x -> side(f, on(a, b, c, l).y) - side(f, a.y)
          true -> side(f, c.y) - side(f, on(a, b, c, l).y)
        end
        if from < to do
          p0 = in_pixel(m, on(a, b, c, from))
          p1 = in_pixel(m, on(a, b, c, (from + to) / 2))
          p2 = in_pixel(m, on(a, b, c, to))
          {outside + line(f.z, p0, p1) + line(f.z, p1, p2), u32(1), u32(1)}
        else
          {outside, u32(1), u32(0)}
        end
    end
  end

  defgpup row(at :: Spot, y :: f32), do: u32(clamp(floor((y - at.top.x) * at.top.y), 0, f32(at.last)))

  # The sum of `one` over all curves in the rows of the pixel, the number of those whose winding number is not the same in the whole pixel, and the number of those that go through its box.
  defgpup areas(at :: Spot, p :: Push, v :: vec2) do
    first = row(at, v.y - at.box.y)
    for r <- first..row(at, v.y + at.box.y), reduce: {0.0, u32(0), u32(0)} do
      sum ->
        list = p.rows[at.first + r]
        Enum.reduce_while(0..(list.y - 1), sum, fn i, {s, parts, boxes} ->
          entry = p.entries[at.entries + list.x + i]
          q = p.curves[at.curves + (entry >>> 1)]
          if min(q.a.x, q.c.x) - v.x >= at.box.x do
            {:halt, {s, parts, boxes}}
          else
            if r > first and (entry &&& 1) == 0 do
              {:cont, {s, parts, boxes}}
            else
              {area, part, box} = one(at.box, at.m, q.a - v, q.b - v, q.c - v)
              {:cont, {s + area, parts + part, boxes + box}}
            end
          end
        end)
    end
  end

  # The points right of `x`, of 32 on a line through the box of the pixel.
  defgpup from(ex :: f32, x :: f32) do
    n = clamp(ceil((x + ex) / (2 * ex) * 32 - 0.5), 0, 32)
    if n >= 32, do: u32(0), else: @all <<< u32(n)
  end

  # Where the line at the height `y` goes into the pixel and out of it. The first is not less when it does not touch the pixel.
  defgpup inside(m :: vec4, y :: f32) do
    {lo, hi} = {(-0.5 - m.z * y) / m.x, (0.5 - m.z * y) / m.x}
    if m.y == 0 do
      if abs(m.w * y) > 0.5, do: {1.0, 0.0}, else: {lo, hi}
    else
      {g, h} = {(-0.5 - m.w * y) / m.y, (0.5 - m.w * y) / m.y}
      {max(lo, min(g, h)), min(hi, max(g, h))}
    end
  end

  # 16 lines with 32 points each, with the winding numbers of a line in 6 words. The coverage, or `sum` when the areas are right.
  defgpup points(at :: Spot, p :: Push, v :: vec2, sum :: f32) do
    {ex, ey} = {at.box.x, at.box.y}
    m = at.m
    {first, last} = {row(at, v.y - ey), row(at, v.y + ey)}
    {all, inside, plus, minus, more} = for j <- 0..15, reduce: {u32(0), u32(0), u32(0), u32(0), u32(0)} do
      {all, inside, plus, minus, more} ->
        y = ((f32(j) + 0.5) / 8 - 1) * ey
        {lo, hi} = inside(m, y)
        if lo >= hi do
          {all, inside, plus, minus, more}
        else
          mask = from(ex, lo) &&& bnot(from(ex, hi))
          {w0, w1, w2, w3, w4, w5} = for r <- first..last, reduce: {u32(0), u32(0), u32(0), u32(0), u32(0), u32(0)} do
            w ->
              list = p.rows[at.first + r]
              Enum.reduce_while(0..(list.y - 1), w, fn i, {w0, w1, w2, w3, w4, w5} ->
                entry = p.entries[at.entries + list.x + i]
                q = p.curves[at.curves + (entry >>> 1)]
                {a, b, c} = {q.a - v, q.b - v, q.c - v}
                cond do
                  min(a.x, c.x) >= ex -> {:halt, {w0, w1, w2, w3, w4, w5}}
                  (r > first and (entry &&& 1) == 0) or min(a.y, c.y) > y or y >= max(a.y, c.y) -> {:cont, {w0, w1, w2, w3, w4, w5}}
                  true ->
                    c0 = if max(a.x, c.x) <= -ex, do: @all, else: from(ex, on(a, b, c, solve(a.y, b.y, c.y, y)).x)
                    # A curve that goes down adds 1 to these points, and one that goes up takes 1 away.
                    up = if c.y < a.y, do: @all, else: u32(0)
                    c1 = c0 &&& bxor(w0, up)
                    c2 = c1 &&& bxor(w1, up)
                    c3 = c2 &&& bxor(w2, up)
                    c4 = c3 &&& bxor(w3, up)
                    c5 = c4 &&& bxor(w4, up)
                    {:cont, {bxor(w0, c0), bxor(w1, c1), bxor(w2, c2), bxor(w3, c3), bxor(w4, c4), bxor(w5, c5)}}
                end
              end)
          end
          high = w1 ||| w2 ||| w3 ||| w4 ||| w5
          any = w0 ||| high
          one = w0 &&& bnot(high)
          none = w0 &&& w1 &&& w2 &&& w3 &&& w4 &&& w5
          {all + u32(bit_count(mask)), inside + u32(bit_count(mask &&& if(at.even == 1, do: w0, else: any))), plus ||| (mask &&& one), minus ||| (mask &&& none), more ||| (mask &&& any &&& bnot(one) &&& bnot(none))}
        end
    end
    if all == 0 or (more == 0 and (plus == 0 or minus == 0)), do: sum, else: f32(inside) / f32(all)
  end

  # The heights from `y` on, of the 16 of `points`, and those between two places.
  defgpup under(ey :: f32, y :: f32), do: (u32(0xFFFF) <<< u32(clamp(ceil((y + ey) / (2 * ey) * 16 - 0.5), 0, 16))) &&& u32(0xFFFF)
  defgpup heights(ey :: f32, a :: f32, b :: f32), do: under(ey, min(a, b)) &&& bnot(under(ey, max(a, b)))
  # 32 numbers from -8 to 7, one in each bit of the four words. Adds 1 at the places in `bits`, or takes 1 away when `up` has all bits.
  defgpup add4(w :: uvec4, bits :: u32, up :: u32) do
    c1 = bits &&& bxor(w.x, up)
    c2 = c1 &&& bxor(w.y, up)
    c3 = c2 &&& bxor(w.z, up)
    uvec4(bxor(w.x, bits), bxor(w.y, c1), bxor(w.z, c2), bxor(w.w, c3))
  end
  # The largest of the numbers at the places in `bits`. The least one is -1 less the largest of the numbers with all bits turned around.
  defgpup most(w :: uvec4, bits :: u32) do
    a = bits &&& bnot(w.w)
    {bits, n} = if a != 0, do: {a, 0}, else: {bits, -8}
    b = bits &&& w.z
    {bits, n} = if b != 0, do: {b, n + 4}, else: {bits, n}
    c = bits &&& w.y
    {bits, n} = if c != 0, do: {c, n + 2}, else: {bits, n}
    if (bits &&& w.x) != 0, do: n + 1, else: n
  end
  defgpup least(w :: uvec4, bits :: u32), do: -1 - most(uvec4(bnot(w.x), bnot(w.y), bnot(w.z), bnot(w.w)), bits)

  # Can the area be wrong? Yes, when the winding numbers in the pixel are on both sides of a border of the rule, or more than 1 away from it.
  defgpup unsure(at :: Spot, p :: Push, v :: vec2, s :: f32) do
    {ex, ey} = {at.box.x, at.box.y}
    first = row(at, v.y - ey)
    # `ends` has the winding numbers left of the box in its low half and those right of it in the high half. `both` has the largest between them, and the least.
    # `whole` counts the curves that are left of the box at all heights, and `few` the others. `down` and `up` are the places in the box of the curves that go down or up.
    none = vec2(1.0e30, -1.0e30)
    {ends, both, whole, few, down, up} = for r <- first..row(at, v.y + ey), reduce: {uvec4(0, 0, 0, 0), uvec4(0, 0, 0, 0), 0, u32(0), none, none} do
      all ->
        list = p.rows[at.first + r]
        Enum.reduce_while(0..(list.y - 1), all, fn i, {ends, both, whole, few, down, up} ->
          entry = p.entries[at.entries + list.x + i]
          q = p.curves[at.curves + (entry >>> 1)]
          {a, b, c} = {q.a - v, q.b - v, q.c - v}
          cond do
            min(a.x, c.x) >= ex -> {:halt, {ends, both, whole, few, down, up}}
            (r > first and (entry &&& 1) == 0) or min(a.y, c.y) >= ey or max(a.y, c.y) <= -ey or a.y == c.y -> {:cont, {ends, both, whole, few, down, up}}
            max(a.x, c.x) <= -ex and min(a.y, c.y) <= -ey and max(a.y, c.y) >= ey -> {:cont, {ends, both, if(c.y > a.y, do: whole + 1, else: whole - 1), few, down, up}}
            true ->
              {l, from, to} = cut(at.box, a, b, c)
              {left, box, x} = cond do
                max(a.x, c.x) <= -ex -> {heights(ey, a.y, c.y), u32(0), none}
                true ->
                  left = if min(a.x, c.x) < -ex, do: heights(ey, on(a, b, c, l).y, if(c.x >= a.x, do: a.y, else: c.y)), else: u32(0)
                  if from < to do
                    {p0, p1} = {on(a, b, c, from), on(a, b, c, to)}
                    {left, heights(ey, p0.y, p1.y), vec2(min(p0.x, p1.x), max(p0.x, p1.x))}
                  else
                    {left, u32(0), none}
                  end
              end
              goes_up = c.y < a.y
              sign = if goes_up, do: @all, else: u32(0)
              place = vec2(min(x.x, if(goes_up, do: up.x, else: down.x)), max(x.y, if(goes_up, do: up.y, else: down.y)))
              {:cont, {add4(ends, left ||| (left ||| box) <<< 16, sign), add4(both, left ||| left <<< 16 ||| if(goes_up, do: box <<< 16, else: box), sign), whole, few + 1,
                if(goes_up, do: down, else: place), if(goes_up, do: place, else: up)}}
          end
        end)
    end
    # When all curves that go down are left of all that go up, the number first grows and then shrinks. So its least is at one end, and the other way around.
    low = whole + if(down.y <= up.x, do: least(ends, @all), else: least(both, 0xFFFF0000))
    high = whole + if(up.y <= down.x, do: most(ends, @all), else: most(both, 0xFFFF))
    # 8 curves or more can go over the numbers.
    few > 7 or if(at.even == 1, do: high - low > 1 or s < f32(low) - 0.004 or s > f32(high) + 0.004, else: low < 1 and high > -1 and (low < -1 or high > 1 or (low < 0 and high > 0)))
  end


  defgpup rule(s :: f32, even :: u32), do: if(even == 1, do: abs(s - 2 * round(s / 2)), else: min(abs(s), 1))
  # The middle of the pixel in the path.
  defgpup middle(inv :: vec4, at :: vec2), do: turned(inv, frag_coord().xy - at)

  defshader :fragment, area(at :: Spot, p :: push(Push)) do
    {s, _, _} = areas(at, p, middle(at.inv, at.at))
    at.color * rule(s, at.even)
  end

  # ---- Paints

  # From light to sRGB, also under 0 and over 1.
  defgpu curved(v :: f32), do: if(abs(v) <= 0.0031308, do: v * 12.92, else: sign(v) * (1.055 * abs(v) ** (1 / 2.4) - 0.055))
  # The color of a paint at a point of the place, times `tint`. `x` and `y` are the steps to the next pixel. Behind the loops of a path `ddx` is not right on each driver, so the callers give them.
  defgpup painted(push :: Push, n :: u32, p :: vec2, x :: vec2, y :: vec2, tint :: vec4) do
    if push.paints[n].kind == 4, do: pictured(push.paints[n], p, x, y) * tint, else: graded(push, n, p, x, y, tint)
  end
  # The place of a point between two circles, and how much of its pixel has a color. The larger place counts, of those whose circle has a radius that is not under 0.
  # With `a` = {d, r, e, in} it is a root of in * t * t - 2 * b * t + c = 0. The number under the root is u * u - in * y * y, and u = root(in) * |y| is the border of the colors when no circle is inside of the other.
  defgpup between(a :: vec4, v :: vec2, x :: vec2, y :: vec2) do
    {u, b, c} = terms(a, v)
    if a.w < 0 do
      root = sqrt(u * u - a.w * v.y * v.y) * if(a.z > 0, do: -1.0, else: 1.0)
      {rooted(a.w, b, c, root), 1.0}
    else
      s = sqrt(a.w)
      # The way across the border has the length 1, and `pixel` is how far it goes in one pixel, times d.
      n = vec2(a.z, if(v.y < 0, do: s, else: -s)) / a.x
      pixel = max(a.x * length(vec2(dot(n, x), dot(n, y))), 1.0e-30)
      far = u - s * abs(v.y)
      # At the tip both borders are in one pixel. Those of a tube face each other there, and those of circles that touch are the same line. The last number is the cosine between them.
      {one, two} = {clamp(far / pixel + 0.5, 0, 1), clamp((u + s * abs(v.y)) / pixel + 0.5, 0, 1)}
      over = mix(max(one + two - 1, 0), min(one, two), clamp(a.z * a.z - a.w, 0, 1))
      # The place changes fast there. So a pixel on the border has the color from the middle of its covered part, and the point moves to it.
      inner = max(far, pixel * over * 0.5)
      v = v + n * (inner - far) / a.x
      {u, b, c} = terms(a, v)
      {if(a.w == 0, do: c / (2 * sign(a.z) * max(inner, 1.0e-9)), else: rooted(a.w, b, c, sqrt(max(inner * (u + s * abs(v.y)), 0)))), over}
    end
  end
  defgpup terms(a :: vec4, v :: vec2), do: {a.x * a.y + a.z * v.x, v.x * a.x + a.y * a.z, (length(v) - a.y) * (length(v) + a.y)}
  # (b + root) / in, or the same with no difference of two near numbers.
  defgpup rooted(inside :: f32, b :: f32, c :: f32, root :: f32), do: if(b * root >= 0, do: (b + root) / inside, else: c / (b - root))
  defgpup pictured(paint :: Paint, p :: vec2, x :: vec2, y :: vec2) do
    # The image can be gone, and then the shader must not even ask for its size.
    if paint.count == 0 do
      vec4(0.0)
    else
      v = turned(paint.inv, p - paint.at)
      level = if paint.count == 1, do: less(turned(paint.inv, x), turned(paint.inv, y)), else: 0.0
      # A huge number is no place in an image.
      v = if abs(v.x) < 1.0e9 and abs(v.y) < 1.0e9, do: v / vec2(size(paint.image)), else: vec2(0.0)
      sample(paint.image, paint.read, v, level: level)
    end
  end
  # The color of a gradient at a point of the place, times `tint`.
  defgpup graded(push :: Push, n :: u32, p :: vec2, x :: vec2, y :: vec2, tint :: vec4) do
    paint = push.paints[n]
    v = turned(paint.inv, p - paint.at)
    {t, over} = case paint.kind do
      1 -> {v.x, 1.0}
      2 -> {length(v), 1.0}
      5 -> between(paint.a, v, turned(paint.inv, x), turned(paint.inv, y))
      _ -> {fract(atan2(v.y, v.x) / (2 * pi())), 1.0}
    end
    # Huge numbers can give one that is no number, and so can the middle of a sweep. -2 is before the start, and for `:repeat` and `:mirror` it is the same as 0.
    t = if abs(t) < 1.0e9, do: t, else: if(t < 0, do: -2.0, else: 1.0)
    t = case paint.extend &&& 3 do
      # Not cut here: with two stops at 0, only a t under 0 shows the first one.
      0 -> t
      1 -> fract(t)
      _ -> 1 - abs(mod(t, 2) - 1)
    end
    # The last stop that is not after t. A gradient has at most 256, so 8 steps find it.
    {i, _} = for _ <- 0..7, reduce: {u32(0), paint.count} do
      {low, high} ->
        middle = (low + high) >>> 1
        if high - low > 1 and push.stops[paint.first + middle].at > t, do: {low, middle}, else: {if(high - low > 1, do: middle, else: low), high}
    end
    {a, b} = {push.stops[paint.first + i], push.stops[paint.first + min(i + 1, paint.count - 1)]}
    w = clamp((t - a.at) / max(b.at - a.at, 1.0e-9), 0, 1)
    # Where a sweep ends and begins again, the pixel has a part of both colors. `behind` is how far its middle is behind that line. The line begins in the middle of the sweep.
    pixel = max(length(vec2(ddx(v.y), ddy(v.y))), 1.0e-30)
    behind = v.y / pixel + 0.5
    {a, b, w} = if paint.kind == 3 and v.x > pixel and behind > 0 and behind < 1, do: {push.stops[paint.first + paint.count - 1], push.stops[paint.first], behind}, else: {a, b, w}
    c = mix(a.color, b.color, w)
    rgb = if (paint.extend &&& 4) != 0, do: vec3(curved(c.x), curved(c.y), curved(c.z)), else: c.rgb
    wide = (paint.extend &&& 8) != 0
    c = vec4(clamp(rgb, if(wide, do: -100.0, else: 0.0), if(wide, do: 100.0, else: 1.0)) * c.a, c.a) * tint * over
    # Under half a step of 8 bits, in a pattern of 8 x 8 pixels, so a slow gradient shows no bands. A clear pixel stays clear.
    at = uvec2(frag_coord().xy)
    {x, y} = {at.x, bxor(at.x, at.y)}
    place = (y &&& 1) <<< 5 ||| (x &&& 1) <<< 4 ||| (y &&& 2) <<< 2 ||| (x &&& 2) <<< 1 ||| (y &&& 4) >>> 1 ||| (x &&& 4) >>> 2
    # shortcut: half floats need no pattern, but the pass of `Vole.Shown` can write 8 or 10 bits after it, and a slow gradient can show bands then. When somebody sees them, the pattern goes into that pass too.
    if wide, do: c, else: vec4(clamp(c.rgb + (f32(place) / 64 - 63 / 128) / 255, min(c.rgb, 0), max(c.rgb, c.a)), c.a)
  end

  # ---- Both, with clips and paints

  defshader :vertex, whole(push :: push(Push)) do
    r = push.items[number(push)]
    clip = push.places[if(push.pieces == 0, do: r.place, else: push.group)].clip
    if r.kind == 7 do
      s = spot(push)
      %Whole{position: s.position, p: vec3(0.0), item: number(push), color: s.color, box: s.box, m: s.m, inv: s.inv, at: s.at, top: s.top, first: s.first, last: s.last, curves: s.curves, entries: s.entries, even: s.even,
        hard: push.shapes[push.table[r.what] * 2].flags >>> 1, clip: clip, paint: r.paint}
    else
      c = corner(push)
      %Whole{position: c.position, p: c.p, item: c.item, color: c.color, box: vec4(0.0), m: vec4(0.0), inv: vec4(0.0), at: vec2(0.0), top: vec2(0.0), first: 0, last: 0, curves: 0, entries: 0, even: 0, hard: 0, clip: clip, paint: r.paint}
    end
  end

  # How much of a pixel is behind a straight edge that is `d` pixels before its middle. `n` goes across the edge and has the length 1.
  defgpup behind(d :: f32, n :: vec2) do
    {a, b} = {max(abs(n.x), abs(n.y)), min(abs(n.x), abs(n.y))}
    {near, far} = {abs(d), (a + b) / 2}
    part = if near <= (a - b) / 2, do: 0.5 - near / a, else: max(far - near, 0) ** 2 / max(2 * a * b, 1.0e-9)
    if d > 0, do: 1 - part, else: part
  end
  # How much of the pixel a clip leaves.
  defgpup within(push :: Push, c :: Clip) do
    {m, at} = stands(push, push.places[c.place])
    v = frag_coord().xy - at
    # `m` is only a turn, so this is its way back. An edge turns with it, and the pixel does not.
    p = turned(c.inv, vec2(dot(m.xy, v), dot(m.zw, v)) - c.at)
    if c.kind == 0, do: boxed(c, m, p - c.rect.xy), else: outlined(push, c, m, p)
  end
  # The area of a clean path in the pixel, whose middle is `p` in the path. The numbers are those of `spot`.
  defgpup outlined(push :: Push, c :: Clip, m :: vec4, p :: vec2) do
    n = push.table[c.what]
    shape = push.shapes[n * 2]
    f = frame(times(m, vec4(c.inv.w, -c.inv.y, -c.inv.z, c.inv.x) / (c.inv.x * c.inv.w - c.inv.y * c.inv.z)))
    count = lines(shape, f)
    rows = n * 12 + 6 + shape.curves * 3
    {s, _, _} = areas(%Spot{position: vec4(0.0), box: f.box, m: f.m, inv: f.inv, at: vec2(0.0), top: vec2(shape.box.y, f32(count) / (shape.box.w - shape.box.y)),
      first: rows + count - 1, last: count - 1, curves: n * 4 + 2, entries: (rows + shape.rows) * 2, even: 0, color: vec4(0.0)}, push, p)
    rule(s, shape.flags &&& 1)
  end
  # The rectangle in the pixel, whose middle is `p` from its corner.
  defgpup boxed(c :: Clip, m :: vec4, p :: vec2) do
    half = c.rect.zw * 0.5
    q = abs(p - half) - half + c.radius
    if c.radius > 0 and q.x > 0 and q.y > 0 do
      # The distance to the round corner, by how much it changes in one pixel.
      n = q * sign(p - half) / length(q)
      n = turned(m, vec2(dot(n, c.inv.xy), dot(n, c.inv.zw)))
      behind((c.radius - length(q)) / length(n), n / length(n))
    else
      {x, y} = {length(c.inv.xz), length(c.inv.yw)}
      {o, n} = {turned(m, c.inv.xz / x), turned(m, c.inv.yw / y)}
      (behind(p.x / x, o) + behind((c.rect.z - p.x) / x, o) - 1) * (behind(p.y / y, n) + behind((c.rect.w - p.y) / y, n) - 1)
    end
  end

  defshader :fragment, full(at :: Whole, push :: push(Push)) do
    # With a paint, this is only how much of the pixel the item covers.
    own = if at.paint == 0, do: at.color, else: vec4(1.0)
    {x, y} = {ddx(at.p.xy), ddy(at.p.xy)}
    {x, y} = if at.curves == 0, do: {x, y}, else: {at.inv.xy, at.inv.zw}
    {color, p} = if at.curves == 0 do
      {if(push.items[at.item].kind == 8, do: own * pieced(push, seen(push, push.items[at.item], at.p.z), at.p.xy), else: formula(%Corner{position: at.position, p: at.p, item: at.item, color: own}, push)), at.p.xy}
    else
      s = %Spot{position: at.position, box: at.box, m: at.m, inv: at.inv, at: at.at, color: own, top: at.top, first: at.first, last: at.last, curves: at.curves, entries: at.entries, even: at.even}
      v = middle(s.inv, s.at)
      {sum, _, boxes} = areas(s, push, v)
      c = rule(sum, s.even)
      {s.color * if(at.hard == 1 and boxes >= 2 and unsure(s, push, v, sum), do: points(s, push, v, c), else: c), v}
    end
    color = if at.paint == 0, do: color, else: color * painted(push, at.paint, p + push.items[at.item].rect.xy, x, y, at.color)
    {over, _} = for _ <- 0..3, reduce: {1.0, at.clip} do
      {over, n} -> if n == 0, do: {over, n}, else: {over * within(push, push.clips[n]), push.clips[n].next}
    end
    color * over
  end

  # ---- The sums. One rectangle for each curve, from its left side to the right side of its closed part.

  defshader :vertex, edge(push :: push(SumPush)) do
    e = push.edges[push.all.first + instance_index()]
    beside(push.all, push.sums[e.sum], f32(push.grid), e, @corners[vertex_index()])
  end
  # The rectangle of one curve in the image. A curve with no height adds nothing.
  defgpup beside(push :: Push, s :: Sum, grid :: f32, e :: Edge, corner :: vec2) do
    r = push.items[s.item]
    {m, at, _} = stand(push, r)
    at = (at + turned(m, r.rect.xy) - s.rect.xy + s.to) * grid
    m = m * grid
    f = frame(m)
    v = mix(min(e.a, e.c) - 2 * f.box.xy, vec2(e.right, max(e.a.y, e.c.y)) + 2 * f.box.xy, corner)
    # An item outside of the picture has no width.
    position = if s.rect.z == 0 or (e.a.x == e.c.x and e.a.y == e.c.y), do: vec4(0, 0, 0, 1), else: vec4((turned(m, v) + at) / push.size * 2 - 1, 0, 1)
    %Side{position: position, box: f.box, m: f.m, inv: f.inv, at: at, ab: vec4(e.a, e.b), c: vec3(e.c, e.right), rect: vec4(s.to, s.to + s.rect.zw) * grid}
  end

  # A long line is the sum of one closed piece for each point `b`: from the middle `a` of the line before it to the middle `c` of the line after it.
  # On the outer side of the turn it goes around the point with `cuts / 2 + 1` curves, and 8 straight edges are the rest. The edges between two pieces cancel.
  defshader :vertex, joint(push :: push(LinePush)) do
    turns = div(push.cuts, 2) + 1
    {i, n} = {div(instance_index(), turns + 8), rem(instance_index(), turns + 8)}
    {b, r} = {push.points[i], push.r}
    # An end is a turn back to the only point beside it.
    {p, q} = {push.points[if(i == 0, do: 1, else: i - 1)], push.points[if(i == push.last, do: i - 1, else: i + 1)]}
    {d, e, a, c} = {along(p, b), along(b, q), (p + b) / 2, (b + q) / 2}
    is_end = i == 0 or i == push.last
    cap = if i == 0, do: push.start_cap, else: push.end_cap
    b = if is_end and cap == 2, do: b + d * r, else: b
    {turn, flat} = {d.x * e.y - d.y * e.x, 1 + dot(d, e)}
    # The outer side is on the left in a turn to the right.
    s = if turn < 0, do: -1.0, else: 1.0
    {o, w} = {vec2(d.y, -d.x) * s, vec2(e.y, -e.x) * s}
    # Where the two outer sides meet, seen from the point. The inner sides meet across from it.
    meet = (o + w) * r / max(flat, 1.0e-6)
    sharp = not is_end and push.miter > 0 and push.miter * push.miter * flat >= 2
    near = flat > 1.0e-6 and abs(turn) * r <= min(length(b - p), length(q - b)) / 2 * flat
    round = if is_end, do: cap == 1, else: push.miter < 0
    {p0, p1, p2, p8} = {a + o * r, b + if(sharp, do: meet, else: o * r), b + if(sharp, do: meet, else: w * r), a - o * r}
    {p3, p4} = if is_end, do: {p2, p2}, else: {c + w * r, c - w * r}
    {p5, p6, p7} = cond do
      is_end -> {p2, p2, p2}
      near -> {b - meet, b - meet, b - meet}
      true -> {b - w * r, b, b - o * r}
    end
    {x, y, z} = if n < turns do
      if round do
        {u, v} = {spoke(n, turns, push.cuts, s, o, w, d - e), spoke(n + 1, turns, push.cuts, s, o, w, d - e)}
        {x, z} = {b + u * r, b + v * r}
        {x, clamp(b + (u + v) * r / (1 + dot(u, v)), min(x, z), max(x, z)), z}
      else
        x = if n == 0, do: p1, else: p2
        {x, (x + p2) / 2, p2}
      end
    else
      {x, z} = cond do
        n == turns -> {p0, p1}
        n == turns + 1 -> {p2, p3}
        n == turns + 2 -> {p3, p4}
        n == turns + 3 -> {p4, p5}
        n == turns + 4 -> {p5, p6}
        n == turns + 5 -> {p6, p7}
        n == turns + 6 -> {p7, p8}
        true -> {p8, p0}
      end
      {x, (x + z) / 2, z}
    end
    right = max(max(max(p0.x, p1.x), max(p2.x, p3.x)), max(max(p4.x, p5.x), max(p6.x, max(p7.x, p8.x))))
    right = if round, do: max(right, b.x + r), else: right
    # All pieces go around in one direction.
    edge = if s > 0, do: %Edge{a: x, b: y, c: z, right: right, sum: push.sum}, else: %Edge{a: z, b: y, c: x, right: right, sum: push.sum}
    beside(push.all, push.sums[push.sum], f32(push.grid), edge, @corners[vertex_index()])
  end
  # The direction from one point to the next one. Two equal points have one too, so no number becomes NaN.
  defgpup along(p :: vec2, q :: vec2) do
    l = length(q - p)
    if l > 0, do: (q - p) / l, else: vec2(1, 0)
  end
  # Where cut number n of a round part stands, seen from the point. All circles are cut in the same directions, and those outside of the turn from `o` to `w` come to its nearer end.
  # A cut is inside when it is further along the middle of the turn than the ends. This holds up to a half turn.
  defgpup spoke(n :: u32, turns :: u32, cuts :: u32, s :: f32, o :: vec2, w :: vec2, back :: vec2) do
    step = @round / f32(cuts)
    angle = s * (floor(s * atan2(o.y, o.x) / step) + f32(n)) * step
    v = normalize(vec2(cos(angle), sin(angle)))
    cond do
      n == 0 -> o
      n == turns -> w
      dot(v - o, o + w + back) > 0 -> v
      dot(v, o) > dot(v, w) -> o
      true -> w
    end
  end

  defshader :fragment, add(at :: Side) do
    v = middle(at.inv, at.at)
    p = frag_coord().xy
    # Right of the closed part all of its curves must stop at the same places, or the sum there is not 0. And no item adds to the place of another one.
    if v.x > at.c.z + at.box.x or p.x < at.rect.x or p.y < at.rect.y or p.x > at.rect.z or p.y > at.rect.w do
      vec4(0.0)
    else
      {area, _, _} = one(at.box, at.m, at.ab.xy - v, at.ab.zw - v, at.c.xy - v)
      vec4(area)
    end
  end

  defshader :vertex, summed(push :: push(SumPush)) do
    r = push.all.items[push.all.first + instance_index()]
    s = push.sums[r.what]
    {_, _, tint} = stand(push.all, r)
    %Summed{position: vec4((s.rect.xy + s.rect.zw * @corners[vertex_index()]) / push.all.size * 2 - 1, 0, 1), color: r.color * tint, to: s.to - s.rect.xy, clip: push.all.places[r.place].clip, even: u32(r.b)}
  end

  defshader :fragment, sum(at :: Summed, push :: push(SumPush)), do: at.color * read(push, at.to, at.even, at.clip)
  # What the sums and the clips leave of the pixel.
  defgpup read(push :: SumPush, to :: vec2, even :: u32, clip :: u32) do
    corner = ivec2(floor(frag_coord().xy) + to) * i32(push.grid)
    all = for y <- 0..(push.grid - 1), reduce: 0.0 do
      all -> for x <- 0..(push.grid - 1), reduce: all do
        all -> all + rule(push.image[corner + ivec2(i32(x), i32(y))].x, even)
      end
    end
    p = push.all
    {over, _} = for _ <- 0..3, reduce: {1.0, clip} do
      {over, n} -> if n == 0, do: {over, n}, else: {over * within(p, p.clips[n]), p.clips[n].next}
    end
    all / f32(push.grid * push.grid) * over
  end

  defshader :vertex, dyed(push :: push(SumPush)) do
    r = push.all.items[push.all.first + instance_index()]
    s = push.sums[r.what]
    {m, at, tint} = stand(push.all, r)
    p = s.rect.xy + s.rect.zw * @corners[vertex_index()]
    f = frame(m)
    %Dyed{position: vec4(p / push.all.size * 2 - 1, 0, 1), color: tint, to: s.to - s.rect.xy, clip: push.all.places[r.place].clip, even: u32(r.b), paint: r.paint, p: turned(f.inv, p - at)}
  end

  defshader :fragment, dye(at :: Dyed, push :: push(SumPush)), do: painted(push.all, at.paint, at.p, ddx(at.p), ddy(at.p), at.color) * read(push, at.to, at.even, at.clip)

  # ---- The image of a group

  defshader :vertex, laid(push :: push(LayerPush)) do
    n = push.all.first + instance_index()
    q = push.quads[n]
    %Laid{position: vec4((q.rect.xy + q.rect.zw * @corners[vertex_index()]) / push.all.size * 2 - 1, 0, 1), n: n, alpha: q.z.w * push.all.places[q.place].color.w}
  end

  # The point of the flat world for a pixel of the screen, and a number that is over 0 before the eye.
  defgpup through(q :: Quad, m :: vec4, p :: vec2) do
    v = vec3(dot(m.xy, p), dot(m.zw, p), 1)
    w = dot(q.z.xyz, v)
    {vec2(dot(q.x.xyz, v), dot(q.y.xyz, v)) / if(w > 0, do: w, else: 1.0), w}
  end
  # The image at a point in its pixels. The card mixes four pixels, which makes an edge softer. Less of the bend between them takes this out again.
  defgpup sharp(image :: texture2d, edge :: sampler, p :: vec2, all :: vec2) do
    size = vec2(size(image))
    c = sample(image, edge, clamp(p, 0.5, all - 0.5) / size, level: 0)
    t = fract(p - 0.5)
    bend = t * (1 - t) * 0.5
    x = sample(image, edge, clamp(p + vec2(1, 0), 0.5, all - 0.5) / size, level: 0) + sample(image, edge, clamp(p - vec2(1, 0), 0.5, all - 0.5) / size, level: 0) - 2 * c
    y = sample(image, edge, clamp(p + vec2(0, 1), 0.5, all - 0.5) / size, level: 0) + sample(image, edge, clamp(p - vec2(0, 1), 0.5, all - 0.5) / size, level: 0) - 2 * c
    # A picture with half floats can have colors outside of 0 to 1.
    clamp(c - x * bend.x - y * bend.y, min(c, 0), max(c, 1))
  end
  # How many points to read in one direction and how far apart, when the next pixel of the screen is `s` pixels away in the world.
  # An item in the world has soft edges of one of its pixels already. So each point stands for one of them, and all together are as wide as the pixel of the screen.
  # shortcut: at most 4 points, so a plane that is over 4 times as small as its world can flicker in a motion.
  defgpup spread(s :: f32) do
    n = clamp(ceil(s - 0.1), 1, 4)
    {n, if(n > 1, do: (s - 1) / (n - 1) / s, else: 0.0)}
  end
  # A pixel of an image with a depth. `v` and `w` are `through` for its middle.
  defgpup tilted(edge :: sampler, q :: Quad, m :: vec4, p :: vec2, v :: vec2, w :: f32) do
    {x, y} = {m.xz, m.yw}
    {nx, dx} = spread(length((vec2(dot(q.x.xy, x), dot(q.y.xy, x)) - v * dot(q.z.xy, x)) / w))
    {ny, dy} = spread(length((vec2(dot(q.x.xy, y), dot(q.y.xy, y)) - v * dot(q.z.xy, y)) / w))
    all = vec2(q.x.w, q.y.w)
    sum = for i <- 0..(u32(ny) - 1), reduce: vec4(0.0) do
      sum -> for j <- 0..(u32(nx) - 1), reduce: sum do
        sum ->
          {v, w} = through(q, m, p + vec2((f32(j) - (nx - 1) / 2) * dx, (f32(i) - (ny - 1) / 2) * dy))
          if w > 0 and v.x > 0 and v.y > 0 and v.x < all.x and v.y < all.y,
            do: sum + sharp(q.image, edge, v, all) * if((q.how &&& 1) == 0, do: 1.0, else: sharp(q.mask, edge, v, all).w), else: sum
      end
    end
    sum / (nx * ny)
  end

  @doc "The color of a group in this pixel, with its mask."
  defgpu shown(push :: Push, q :: Quad, place :: Place) do
    if (q.how &&& 2) == 0 do
      p = ivec2(floor(frag_coord().xy))
      q.image[p] * if((q.how &&& 1) == 0, do: 1.0, else: q.mask[p].w)
    else
      {m, to} = stands(push, place)
      p = frag_coord().xy - to
      {v, w} = through(q, m, p)
      if w > 0, do: tilted(push.edge, q, m, p, v, w), else: vec4(0.0)
    end
  end
  @doc "How much of this pixel the clip `clip` and those around it leave."
  defgpu clipped(push :: Push, clip :: u32) do
    {over, _} = for _ <- 0..3, reduce: {1.0, clip} do
      {over, n} -> if n == 0, do: {over, n}, else: {over * within(push, push.clips[n]), push.clips[n].next}
    end
    over
  end

  defshader :fragment, layer(at :: Laid, push :: push(LayerPush)) do
    q = push.quads[at.n]
    place = push.all.places[q.place]
    shown(push.all, q, place) * (at.alpha * clipped(push.all, place.clip))
  end
end
