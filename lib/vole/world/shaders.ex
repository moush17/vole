defmodule Vole.World.Shaders do
  @moduledoc false
  # The light of `Vole.World`: the metal and roughness model of glTF 2.0 with its five textures, one sun, lamps, and a sky with two colors for all that these do not reach.
  # A normal in a file can be 0 or no number, and a matrix can be flat. So each direction goes through `way/2`, which has another one ready.
  use Vole.Shader

  @none 0xFFFFFFFF
  # `right`, `up` and `back` are the axes of the camera. `lens` makes the depth and the divisor from the distance: `z * x + y` and `z * z + w`. `toward` goes to the sun.
  # `now` is `Vole.now/0` with 64 bits, the low ones first, for `Vole.World.MoveShaders`.
  # `bits` has 1 for the soft curve of bright light, the count of the lamps in 7 bits, the first row of these in `live:` in 16, the count of the lamps with six images for their shadows in 3, and in the last 5 that of the lamps with one. The lamps stand in the order six, one and none.
  # The shadows end at the distance `shadow.x` and get weaker before it by `shadow.y` for each meter. Both are 0 without shadows.
  # With shadows, four views of the sun stand after the one of the camera, from near to far. They are flat, `back` goes to the sun, and `image` with `sampler` has the depth of what they see: 0 is near the sun.
  # There `shadow.x` is the size of a pixel in meters, and `shadow.y` a small step to the sun.
  # The views of the lamps come last. They have perspective, their depth is 1 near the lamp, `shadow.x` is the size of a pixel one meter away, and `shadow.y` a small step to the lamp for places with large numbers.
  defgpustruct Head, right: vec3, scale: f32, up: vec3, bits: u32, back: vec3, eye: vec3, lens: vec4, toward: vec3, sun: vec3, high: vec3, low: vec3, now: uvec2, shadow: vec2, image: texture2d, sampler: sampler
  # `set` is 0 or 1 for `uv0` or `uv1`, and `@none` when the material has no such texture.
  defgpustruct Texture, image: texture2d, sampler: sampler, set: u32
  # `floats` and `words` are the buffer of the model, `head` the values of `live:`. `rows` has the matrix of the part from `row` on, in `live:` or in a pose.
  # `places` to `moves` are first words, see `Vole.Model`. Those of the places, normals and tangents count in `corners`: the buffer of the model, or the one with the moved corners. `bend` is the scale of the normal texture.
  # A draw has one part of many things: the matrix of the next one is `next_row` steps of 16 bytes after `row`, and its places, normals and tangents are `next_corners` floats after those of this one, or 0 when all have the same.
  # `sides` is 0 for a part that shows its front, 1 for one that shows both sides, and 2 for the draw of the back sides alone. What has less alpha than `cutoff` goes away, and nothing has less than 0.
  # `many` is for one model at many places, see `Vole.World.CullShaders`: from `first` on, `places_of` has the number of the place of each instance, and `live` has the matrix of the group from `group` on.
  # `view` is the number of the view in `head`: 0 is the camera.
  defgpustruct Many, places: address(vec4), places_of: address(u32), live: address(vec4), first: u32, group: u32
  defgpustruct Push, floats: address(f32), words: address(u32), head: address(Head), rows: address(vec4), corners: address(f32), size: vec2, row: u32, places: u32, normals: u32, colors: u32,
    mirrored: u32, sides: u32, color: vec4, emissive: vec3, metallic: f32, roughness: f32, unlit: u32, cutoff: f32, next_row: u32, next_corners: u32,
    uv0: u32, uv1: u32, tangents: u32, moves: u32, bend: f32, shade: f32, color_map: Texture, metal_map: Texture, normal_map: Texture, shade_map: Texture, glow_map: Texture, many: Many, view: u32
  # `q` is the place from the eye. `uvs` has both places in the textures, and `tangent` the side of the third direction in `w`. `mirrored` is that of `Push`, or of one of many places.
  # `height` is the one of the plane that touches the surface at the corner, along `normal`.
  defgpustruct Corner, position: vec4, q: vec3, normal: vec3, color: vec4, uvs: vec4, tangent: vec4, mirrored: u32, height: f32

  defshader :vertex, corner(p :: push(Push)) do
    row = p.row + p.next_row * instance_index()
    stand(p, vertex_index(), p.next_corners * instance_index(), p.rows[row], p.rows[row + 1], p.rows[row + 2], p.mirrored)
  end

  @doc "The corner `i` with the three rows of its matrix. Its place, normal and tangent are `skip` floats further on."
  defgpu stand(p :: Push, i :: u32, skip :: u32, a :: vec4, b :: vec4, c :: vec4, mirrored :: u32) do
    q = placed(p, i, skip, a, b, c)
    normal = normal(p, p.normals + skip + 3 * i, a.xyz, b.xyz, c.xyz, mirrored)
    %Corner{position: spot(p, q), q: q, normal: normal, color: color(p, i),
      uvs: vec4(uv(p, p.uv0 + 2 * i, p.uv0), uv(p, p.uv1 + 2 * i, p.uv1)), tangent: tangent(p, p.tangents + skip + 4 * i, a.xyz, b.xyz, c.xyz, mirrored), mirrored: mirrored, height: dot(normal, q)}
  end
  # The place of a corner from the eye, and where the view shows that place.
  defgpup placed(p :: Push, i :: u32, skip :: u32, a :: vec4, b :: vec4, c :: vec4) do
    from = p.places + skip + 3 * i
    at = vec4(p.corners[from], p.corners[from + 1], p.corners[from + 2], 1)
    vec3(dot(a, at), dot(b, at), dot(c, at)) - p.head[p.view].eye
  end
  defgpup spot(p :: Push, q :: vec3) do
    h = p.head[p.view]
    {x, y, z} = {dot(h.right, q), dot(h.up, q), dot(h.back, q)}
    flat = vec2(x, -y) * h.scale * min(p.size.x, p.size.y) / p.size
    vec4(flat, z * h.lens.x + h.lens.y, z * h.lens.z + h.lens.w)
  end

  # What throws a shadow, in a view of the sun or a lamp. A part with holes also needs its colors and `holes`.
  defshader :vertex, cast(p :: push(Push)) do
    row = p.row + p.next_row * instance_index()
    thrown(p, vertex_index(), p.next_corners * instance_index(), p.rows[row], p.rows[row + 1], p.rows[row + 2])
  end
  defshader :vertex, cast_holes(p :: push(Push)) do
    row = p.row + p.next_row * instance_index()
    kept(p, stand(p, vertex_index(), p.next_corners * instance_index(), p.rows[row], p.rows[row + 1], p.rows[row + 2], p.mirrored))
  end
  defshader :fragment, holes(at :: Corner, p :: push(Push)) do
    if base(at, p).w < p.cutoff, do: discard()
  end
  # What is out of the depth of a view of the sun, for example because a clip moved it out of the box of the world, stays at its nearest or farthest end and still throws its shadow.
  defgpu thrown(p :: Push, i :: u32, skip :: u32, a :: vec4, b :: vec4, c :: vec4), do: inside(p, spot(p, placed(p, i, skip, a, b, c)))
  defgpu kept(p :: Push, at :: Corner), do: %{at | position: inside(p, at.position)}
  # With the perspective of a lamp this would bend a large triangle, and there the light ends where the depth does.
  defgpup inside(p :: Push, at :: vec4), do: if(p.head[p.view].lens.x < 0, do: vec4(at.xy, saturate(at.z), at.w), else: at)
  defgpup uv(p :: Push, at :: u32, first :: u32), do: if(first == @none, do: vec2(0), else: vec2(p.floats[at], p.floats[at + 1]))

  # A tangent lies in the surface, so the matrix turns it as a place. In a mirror the third direction goes to the other side.
  defgpup tangent(p :: Push, at :: u32, a :: vec3, b :: vec3, c :: vec3, mirrored :: u32) do
    if p.tangents == @none do
      vec4(0)
    else
      t = way(vec3(p.corners[at], p.corners[at + 1], p.corners[at + 2]), vec3(0))
      k = max(max(large(a), large(b)), max(large(c), 1.0e-30))
      vec4(way(vec3(dot(a / k, t), dot(b / k, t), dot(c / k, t)), vec3(0)), if((p.corners[at + 3] < 0) != (mirrored == 1), do: -1.0, else: 1.0))
    end
  end

  # The cofactors turn a normal as the inverse of the matrix does, and they divide by nothing. 0 is no normal.
  defgpup normal(p :: Push, at :: u32, a :: vec3, b :: vec3, c :: vec3, mirrored :: u32) do
    if p.normals == @none do
      vec3(0)
    else
      n = way(vec3(p.corners[at], p.corners[at + 1], p.corners[at + 2]), vec3(0))
      k = max(max(large(a), large(b)), max(large(c), 1.0e-30))
      turned = way(vec3(dot(cross(b / k, c / k), n), dot(cross(c / k, a / k), n), dot(cross(a / k, b / k), n)), vec3(0))
      if mirrored == 1, do: -turned, else: turned
    end
  end
  defgpup color(p :: Push, i :: u32) do
    if p.colors == @none, do: vec4(1), else: vec4(unpack_unorm2x16(p.words[p.colors + 2 * i]), unpack_unorm2x16(p.words[p.colors + 2 * i + 1]))
  end

  defshader :fragment, paint(at :: Corner, p :: push(Push)), do: vec4(seen(at, p, slope(at.q), 1.0, base(at, p).xyz), 1)

  # For a draw with `cull: :none`, and for one with a cutoff. The front of a mirrored part goes clockwise.
  defshader :fragment, paint_sides(at :: Corner, p :: push(Push)) do
    slope = slope(at.q)
    front = front_facing() != (at.mirrored == 1)
    base = base(at, p)
    if (not front and p.sides == 0) or base.w < p.cutoff, do: discard()
    vec4(seen(at, p, slope, if(front, do: 1.0, else: -1.0), base.xyz), 1)
  end

  # For a clear part, with `blend: :alpha`.
  defshader :fragment, paint_clear(at :: Corner, p :: push(Push)) do
    slope = slope(at.q)
    front = front_facing() != (at.mirrored == 1)
    base = base(at, p)
    if (not front and p.sides == 0) or (front and p.sides == 2), do: discard()
    vec4(seen(at, p, slope, if(front, do: 1.0, else: -1.0), base.xyz) * base.w, base.w)
  end

  # The color of the surface with its alpha beside it.
  defgpup base(at :: Corner, p :: Push), do: p.color * at.color * texel(p, 0, p.color_map, at.uvs)

  # The normal of the triangle, on the side of the viewer.
  defgpup slope(q :: vec3), do: way(cross(way(ddy(q), vec3(0)), way(ddx(q), vec3(0))), way(-q, vec3(0, 1, 0)))

  defgpup seen(at :: Corner, p :: Push, slope :: vec3, side :: f32, base :: vec3), do: if(p.unlit == 1, do: curve(base), else: shone(at, p, slope, side, base))
  defgpup shone(at :: Corner, p :: Push, slope :: vec3, side :: f32, base :: vec3) do
    h = p.head[0]
    n = if p.normal_map.set == @none, do: way(at.normal * side, slope), else: bent(at, p, way(at.normal, slope * side), side) * side
    v = if h.lens.z == 0, do: h.back, else: way(-at.q, h.back)
    metal = texel(p, 1, p.metal_map, at.uvs)
    shade = 1 + p.shade * (texel(p, 3, p.shade_map, at.uvs).x - 1)
    from_sun = if h.shadow.y > 0 and dot(n, h.toward) > 0, do: reached(at, p, slope, side), else: 1.0
    light = lit(n, v, base, p.metallic * metal.z, p.roughness * metal.y, shade, from_sun, at, p, slope, side) + p.emissive * texel(p, 4, p.glow_map, at.uvs).xyz
    curve(if((h.bits &&& 1) == 1, do: neutral(light), else: light))
  end

  # The part of the sun that reaches a place, from 0 to 1. The first view that has the place counts, and near its edge it goes softly over to the next one.
  defgpup reached(at :: Corner, p :: Push, slope :: vec3, side :: f32) do
    h = p.head[0]
    round = raised(at, slope, side, h.toward)
    sum = for i <- 1..4, reduce: vec2(0) do
      sum ->
        s = p.head[i]
        # The shader looks at up to two pixels on each side. So far over a flat surface, none of them has a depth of this surface that is nearer to the sun.
        up = 2 * s.shadow.x * (abs(dot(s.right, slope)) + abs(dot(s.up, slope)))
        q = at.q + (h.eye - s.eye) + round + slope * up + h.toward * s.shadow.y
        {x, y, pixel} = {dot(s.right, q) * s.scale, dot(s.up, q) * s.scale, s.shadow.x * s.scale}
        weight = (1 - sum.y) * saturate(8 * (1 - 2 * pixel - max(abs(x), abs(y))))
        if weight > 0, do: sum + weight * vec2(nine(s, vec2(x, -y) * 0.5 + 0.5, pixel * 0.5, saturate(dot(s.back, q) * s.lens.x + s.lens.y)), 1), else: sum
    end
    far = if h.lens.z == 0, do: -dot(h.back, at.q), else: length(at.q)
    if sum.y > 0, do: mix(1.0, sum.x / sum.y, saturate((h.shadow.x - far) * h.shadow.y)), else: 1.0
  end
  # A ball of flat triangles hides its own edge from the light where `normal` still faces it. So the place goes up there, as high as the planes that touch the ball at the corners.
  defgpup raised(at :: Corner, slope :: vec3, side :: f32, toward :: vec3), do: way(at.normal, vec3(0)) * side * max(side * (at.height - dot(at.normal, at.q)), 0) * saturate(1 - 5 * dot(slope, toward))
  # The part of the light of the lamp `i` that reaches a place, from 0 to 1. `to` goes to the lamp, and `l` is the same with the length 1.
  defgpup passed(at :: Corner, p :: Push, slope :: vec3, side :: f32, i :: u32, to :: vec3, l :: vec3) do
    h = p.head[0]
    {cubes, first, q} = {h.bits >>> 24 &&& 7, if(h.shadow.y > 0, do: u32(5), else: u32(1)), raised(at, slope, side, l) - to}
    s = p.head[first + if(i < cubes, do: 6 * i + facing(q), else: 5 * cubes + i)]
    # As for the sun, but a pixel grows with the distance along the view.
    pixel = -dot(s.back, q) * s.shadow.x
    q = q + slope * (2 * pixel * (abs(dot(s.right, slope)) + abs(dot(s.up, slope)))) + l * (0.25 * pixel + 1.0e-6 * length(q) + s.shadow.y)
    far = -dot(s.back, q)
    # Behind the lamp is a place that nearly touches it.
    # An edge between two faces that goes past the lamp can leave holes of one pixel in the image, because the card cuts each face at the near plane on its own. So one open place of the nine is no light: 9 / 8 of the shadow.
    if far > 0, do: saturate(1 - 1.125 * nine(s, vec2(dot(s.right, q), -dot(s.up, q)) * (0.5 * s.scale / far) + 0.5, s.shadow.x * s.scale * 0.5, saturate(s.lens.y / far - s.lens.x))), else: 1.0
  end
  # The side of a cube around the lamp in which `q` is: right, left, up, down, front and back.
  defgpup facing(q :: vec3) do
    a = abs(q)
    if a.x >= a.y and a.x >= a.z do
      if q.x > 0, do: u32(0), else: u32(1)
    else
      if a.y >= a.z, do: if(q.y > 0, do: u32(2), else: u32(3)), else: if(q.z > 0, do: u32(4), else: u32(5))
    end
  end
  # The mean of nine places, one pixel from each other. The sampler compares the four pixels around each one.
  defgpup nine(s :: Head, uv :: vec2, pixel :: f32, depth :: f32) do
    all = for i <- 0..8, reduce: 0.0 do
      all -> all + sample(s.image, s.sampler, uv + pixel * vec2(f32(rem(i, 3)) - 1, f32(div(i, 3)) - 1), level: 0, compare: depth)
    end
    all / 9
  end

  # `i` is the number of the texture in the order of `moves`.
  defgpup texel(p :: Push, i :: u32, t :: Texture, uvs :: vec4), do: if(t.set == @none, do: vec4(1), else: sample(t.image, t.sampler, moved(p, i, t, uvs)))
  defgpup moved(p :: Push, i :: u32, t :: Texture, uvs :: vec4) do
    uv = if t.set == 1, do: uvs.zw, else: uvs.xy
    at = p.moves + 6 * i
    if p.moves == @none, do: uv, else: vec2(p.floats[at], p.floats[at + 3]) * uv.x + vec2(p.floats[at + 1], p.floats[at + 4]) * uv.y + vec2(p.floats[at + 2], p.floats[at + 5])
  end

  # The normal of the texture on the front of the surface, whose own normal is `n`. The green of the texture goes up in the image, against `v`.
  defgpup bent(at :: Corner, p :: Push, n :: vec3, side :: f32) do
    t = if p.tangents == @none, do: found(at.q, moved(p, 2, p.normal_map, at.uvs), n, side), else: at.tangent
    m = texel(p, 2, p.normal_map, at.uvs).xyz * 2 - 1
    way((t.xyz * m.x + cross(n, t.xyz) * t.w * m.y) * p.bend + n * m.z, n)
  end
  # The tangent where the file has none: the way in the surface along which `u` grows, from the change of `q` and `uv` to the next pixels. `turned` is negative when the texture is mirrored on the screen.
  # With the same place for all corners there is no such way, and 0 leaves the normal alone.
  defgpup found(q :: vec3, uv :: vec2, n :: vec3, side :: f32) do
    {a, b} = {ddx(uv), ddy(uv)}
    turned = if a.x * b.y < a.y * b.x, do: -1.0, else: 1.0
    t = (ddx(q) * b.y - ddy(q) * a.y) * turned
    vec4(way(t - n * dot(n, t), vec3(0)), turned * side)
  end

  @doc "The light from a place with the normal `n` to `v`. `shade` is the part of the sky that reaches it, and `from_sun` that of the sun. `slope` and `side` are for the shadows of the lamps."
  defgpu lit(n :: vec3, v :: vec3, base :: vec3, metallic :: f32, roughness :: f32, shade :: f32, from_sun :: f32, at :: Corner, p :: Push, slope :: vec3, side :: f32) do
    {h, live} = {p.head[0], p.many.live}
    # With 0 the sun is a point that no pixel meets, and the formula divides by 0.
    a = max(roughness ** 2, 0.002)
    away = way(mix(reflect(-v, n), n, a), n)
    y = saturate(dot(n, v))
    e = thrown(a, y)
    b = edge(a, y) * e
    # A surface that is no metal has a clear layer on it. What the layer throws back does not reach the color under it.
    clear = again(vec3(0.04), e, b)
    from_sky = shade * mix(base * sky(h, n) * (1 - clear) + clear * sky(h, away), again(base, e, b) * sky(h, away), metallic)
    light = if dot(n, h.toward) > 0 do
      from_sky + sun(n, v, h.toward, base, metallic, a * a, 1 / e - 1) * dot(n, h.toward) * h.sun * from_sun
    else
      from_sky
    end
    # A lamp has three rows: its place with 1 / reach^2, its light with the edge of the cone, and the direction of the cone with how soft the edge is.
    for i <- 0..(i32(h.bits >>> 1 &&& 127) - 1), reduce: light do
      light ->
        row = (h.bits >>> 8 &&& 0xFFFF) + 3 * u32(i)
        to = live[row].xyz - h.eye - at.q
        far = dot(to, to) * live[row].w
        if far < 1 and dot(n, to) > 0 do
          {l, color, cone} = {way(to, vec3(0)), live[row + 1], live[row + 2]}
          nl = dot(n, l)
          part = saturate((color.w - dot(l + cone.xyz, l + cone.xyz)) * cone.w)
          # KHR_lights_punctual. The formula of the sun divides by numbers near 0 where `nl` is, and a lamp can touch the surface.
          if part > 0 and nl > 1.0e-6 do
            open = if u32(i) < (h.bits >>> 24 &&& 7) + (h.bits >>> 27), do: passed(at, p, slope, side, u32(i), to, l), else: 1.0
            light + sun(n, v, l, base, metallic, a * a, 1 / e - 1) * nl * color.xyz * (part ** 2 * (1 - far ** 2) / max(dot(to, to), 1.0e-8) * open)
          else
            light
          end
        else
          light
        end
    end
  end
  defgpup sky(h :: Head, way :: vec3), do: mix(h.low, h.high, way.y * 0.5 + 0.5)

  # The part of an even light that facets which reflect all of it throw to the viewer at the first hit, from 0.31 to 1, and in `edge` the part of that which comes from (1 - VH)^5.
  # Both are fits to the sum over all directions, with an error of at most 0.03 for `y` = NV from 0.05 to 1. `a` is the roughness to the power of 2, from 0.002 on, so no divisor comes near 0.
  defgpup thrown(a :: f32, y :: f32) do
    t = y / a
    s = t - y
    1 - t / (0.32 + 4.05 * (1 - a) ** 2 + 1.13 * t + 1.27 * s + 1.9 * s ** 3)
  end
  defgpup edge(a :: f32, y :: f32), do: (1 - y) ** (5 / (1 + 6.9 * a)) / (1 + 8.4 * a + 42 * a * a)
  # The part of an even light that comes back from facets with the color `f0`, after one hit and after more. The mean of F over all directions is f0 + (1 - f0) / 21, and each further hit takes it again.
  defgpup again(f0 :: vec3, e :: f32, b :: f32), do: (f0 * (e - b) + b) / (1 - (1 - e) * (f0 * 20 + 1) / 21)

  # Appendix B of glTF 2.0, and `more` is the light of further hits for each one of the first. `a2` is the roughness to the power of 4. `dot(s, s)` is 1 - NH^2, and it stays exact near 0.
  defgpup sun(n :: vec3, v :: vec3, l :: vec3, base :: vec3, metallic :: f32, a2 :: f32, more :: f32) do
    h = way(l + v, n)
    s = cross(n, h)
    {nl, nv, nh} = {dot(n, l), max(dot(n, v), 0), dot(n, h)}
    d = a2 / (pi() * (dot(s, s) + a2 * nh ** 2) ** 2)
    g = 0.5 / (nv * sqrt(a2 + (1 - a2) * nl ** 2) + nl * sqrt(a2 + (1 - a2) * nv ** 2))
    f = (1 - saturate(dot(v, h))) ** 5
    mix(mix(base / pi(), vec3(d * g * (1 + 0.04 * more)), 0.04 + 0.96 * f), d * g * mix(base, vec3(1), f) * (1 + base * more), metallic)
  end

  # Khronos PBR Neutral: colors under 0.76 stay nearly as they are, and brighter ones go softly to white.
  defgpup neutral(light :: vec3) do
    x = min(light.x, min(light.y, light.z))
    c = light - if(x < 0.08, do: x - 6.25 * x ** 2, else: 0.04)
    top = max(c.x, max(c.y, c.z))
    if top < 0.76 do
      c
    else
      new = 1 - 0.0576 / (top - 0.52)
      mix(vec3(new), c * (new / top), 1 / (0.15 * (top - new) + 1))
    end
  end
  # From light to the bytes of the screen (sRGB).
  defgpup curve(light :: vec3) do
    c = saturate(light)
    select(c <= 0.0031308, c * 12.92, 1.055 * pow(max(c, 0.0031308), vec3(1 / 2.4)) - 0.055)
  end

  @doc "The direction of `v` with the length 1, or `other` when it has none. The bits say it, because a driver can take a comparison with NaN out."
  defgpu way(v :: vec3, other :: vec3) do
    k = large(v)
    if endless(v.x) or endless(v.y) or endless(v.z) or k < 1.0e-30 or k > 1.0e37, do: other, else: normalize(v / k)
  end
  @doc "Is it endless, or no number?"
  defgpu endless(x :: f32), do: (bitcast(x, u32) &&& 0x7F800000) == 0x7F800000
  @doc "The largest number of a vector, with no sign."
  defgpu large(v :: vec3), do: max(abs(v.x), max(abs(v.y), abs(v.z)))
end
