defmodule Vole.World.Shaders do
  @moduledoc false
  # The light of `Vole.World`: the metal and roughness model of glTF 2.0 with its five textures, one sun, and a sky with two colors for all that the sun does not reach.
  # A normal in a file can be 0 or no number, and a matrix can be flat. So each direction goes through `way/2`, which has another one ready.
  use Vole.Shader

  @none 0xFFFFFFFF
  # The size of `Head` in `vec4`. The rows of the parts come after it.
  @head 8

  # `right`, `up` and `back` are the axes of the camera. `lens` makes the depth and the divisor from the distance: `z * x + y` and `z * z + w`. `toward` goes to the sun.
  defgpustruct Head, right: vec3, scale: f32, up: vec3, neutral: u32, back: vec3, eye: vec3, lens: vec4, toward: vec3, sun: vec3, high: vec3, low: vec3, spare: vec2
  # `set` is 0 or 1 for `uv0` or `uv1`, and `@none` when the material has no such texture.
  defgpustruct Texture, image: texture2d, sampler: sampler, set: u32
  # `floats` and `words` are the buffer of the model, `head` and `rows` the values of `live:`. `places` to `moves` are first words, see `Vole.Model`. `bend` is the scale of the normal texture.
  # `sides` is 0 for a part that shows its front, 1 for one that shows both sides, and 2 for the draw of the back sides alone. What has less alpha than `cutoff` goes away, and nothing has less than 0.
  defgpustruct Push, floats: address(f32), words: address(u32), head: address(Head), rows: address(vec4), size: vec2, part: u32, places: u32, normals: u32, colors: u32,
    mirrored: u32, sides: u32, color: vec4, emissive: vec3, metallic: f32, roughness: f32, unlit: u32, cutoff: f32,
    uv0: u32, uv1: u32, tangents: u32, moves: u32, bend: f32, shade: f32, color_map: Texture, metal_map: Texture, normal_map: Texture, shade_map: Texture, glow_map: Texture
  # `q` is the place from the eye. `uvs` has both places in the textures, and `tangent` the side of the third direction in `w`.
  defgpustruct Corner, position: vec4, q: vec3, normal: vec3, color: vec4, uvs: vec4, tangent: vec4

  defshader :vertex, corner(p :: push(Push)) do
    i = vertex_index()
    h = p.head[0]
    first = @head + 3 * p.part
    {a, b, c} = {p.rows[first], p.rows[first + 1], p.rows[first + 2]}
    at = vec4(p.floats[p.places + 3 * i], p.floats[p.places + 3 * i + 1], p.floats[p.places + 3 * i + 2], 1)
    q = vec3(dot(a, at), dot(b, at), dot(c, at)) - h.eye
    {x, y, z} = {dot(h.right, q), dot(h.up, q), dot(h.back, q)}
    flat = vec2(x, -y) * h.scale * min(p.size.x, p.size.y) / p.size
    %Corner{position: vec4(flat, z * h.lens.x + h.lens.y, z * h.lens.z + h.lens.w), q: q, normal: normal(p, i, a.xyz, b.xyz, c.xyz), color: color(p, i),
      uvs: vec4(uv(p, p.uv0 + 2 * i, p.uv0), uv(p, p.uv1 + 2 * i, p.uv1)), tangent: tangent(p, p.tangents + 4 * i, a.xyz, b.xyz, c.xyz)}
  end
  defgpup uv(p :: Push, at :: u32, first :: u32), do: if(first == @none, do: vec2(0), else: vec2(p.floats[at], p.floats[at + 1]))

  # A tangent lies in the surface, so the matrix turns it as a place. In a mirror the third direction goes to the other side.
  defgpup tangent(p :: Push, at :: u32, a :: vec3, b :: vec3, c :: vec3) do
    if p.tangents == @none do
      vec4(0)
    else
      t = way(vec3(p.floats[at], p.floats[at + 1], p.floats[at + 2]), vec3(0))
      k = max(max(large(a), large(b)), max(large(c), 1.0e-30))
      vec4(way(vec3(dot(a / k, t), dot(b / k, t), dot(c / k, t)), vec3(0)), if((p.floats[at + 3] < 0) != (p.mirrored == 1), do: -1.0, else: 1.0))
    end
  end

  # The cofactors turn a normal as the inverse of the matrix does, and they divide by nothing. 0 is no normal.
  defgpup normal(p :: Push, i :: u32, a :: vec3, b :: vec3, c :: vec3) do
    if p.normals == @none do
      vec3(0)
    else
      n = way(vec3(p.floats[p.normals + 3 * i], p.floats[p.normals + 3 * i + 1], p.floats[p.normals + 3 * i + 2]), vec3(0))
      k = max(max(large(a), large(b)), max(large(c), 1.0e-30))
      turned = way(vec3(dot(cross(b / k, c / k), n), dot(cross(c / k, a / k), n), dot(cross(a / k, b / k), n)), vec3(0))
      if p.mirrored == 1, do: -turned, else: turned
    end
  end
  defgpup color(p :: Push, i :: u32) do
    if p.colors == @none, do: vec4(1), else: vec4(unpack_unorm2x16(p.words[p.colors + 2 * i]), unpack_unorm2x16(p.words[p.colors + 2 * i + 1]))
  end

  defshader :fragment, paint(at :: Corner, p :: push(Push)), do: vec4(seen(at, p, slope(at.q), 1.0, base(at, p).xyz), 1)

  # For a draw with `cull: :none`, and for one with a cutoff. The front of a mirrored part goes clockwise.
  defshader :fragment, paint_sides(at :: Corner, p :: push(Push)) do
    slope = slope(at.q)
    front = front_facing() != (p.mirrored == 1)
    base = base(at, p)
    if (not front and p.sides == 0) or base.w < p.cutoff, do: discard()
    vec4(seen(at, p, slope, if(front, do: 1.0, else: -1.0), base.xyz), 1)
  end

  # For a clear part, with `blend: :alpha`.
  defshader :fragment, paint_clear(at :: Corner, p :: push(Push)) do
    slope = slope(at.q)
    front = front_facing() != (p.mirrored == 1)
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
    light = lit(n, v, base, p.metallic * metal.z, p.roughness * metal.y, shade, h) + p.emissive * texel(p, 4, p.glow_map, at.uvs).xyz
    curve(if(h.neutral == 1, do: neutral(light), else: light))
  end

  # `i` is the number of the texture in the order of `moves`.
  defgpup texel(p :: Push, i :: u32, t :: Texture, uvs :: vec4), do: if(t.set == @none, do: vec4(1), else: sample(t.image, t.sampler, spot(p, i, t, uvs)))
  defgpup spot(p :: Push, i :: u32, t :: Texture, uvs :: vec4) do
    uv = if t.set == 1, do: uvs.zw, else: uvs.xy
    at = p.moves + 6 * i
    if p.moves == @none, do: uv, else: vec2(p.floats[at], p.floats[at + 3]) * uv.x + vec2(p.floats[at + 1], p.floats[at + 4]) * uv.y + vec2(p.floats[at + 2], p.floats[at + 5])
  end

  # The normal of the texture on the front of the surface, whose own normal is `n`. The green of the texture goes up in the image, against `v`.
  defgpup bent(at :: Corner, p :: Push, n :: vec3, side :: f32) do
    t = if p.tangents == @none, do: found(at.q, spot(p, 2, p.normal_map, at.uvs), n, side), else: at.tangent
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

  @doc "The light from a place with the normal `n` to `v`. `shade` is the part of the sky that reaches it."
  defgpu lit(n :: vec3, v :: vec3, base :: vec3, metallic :: f32, roughness :: f32, shade :: f32, h :: Head) do
    # With 0 the sun is a point that no pixel meets, and the formula divides by 0.
    a = max(roughness ** 2, 0.002)
    away = way(mix(reflect(-v, n), n, a), n)
    from_sky = shade * base * mix(sky(h, n), sky(h, away), metallic)
    if dot(n, h.toward) > 0 do
      from_sky + sun(n, v, h.toward, base, metallic, a * a) * dot(n, h.toward) * h.sun
    else
      from_sky
    end
  end
  defgpup sky(h :: Head, way :: vec3), do: mix(h.low, h.high, way.y * 0.5 + 0.5)

  # Appendix B of glTF 2.0. `a2` is the roughness to the power of 4. `dot(s, s)` is 1 - NH^2, and it stays exact near 0.
  defgpup sun(n :: vec3, v :: vec3, l :: vec3, base :: vec3, metallic :: f32, a2 :: f32) do
    h = way(l + v, n)
    s = cross(n, h)
    {nl, nv, nh} = {dot(n, l), max(dot(n, v), 0), dot(n, h)}
    d = a2 / (pi() * (dot(s, s) + a2 * nh ** 2) ** 2)
    g = 0.5 / (nv * sqrt(a2 + (1 - a2) * nl ** 2) + nl * sqrt(a2 + (1 - a2) * nv ** 2))
    f = (1 - saturate(dot(v, h))) ** 5
    mix(mix(base / pi(), vec3(d * g), 0.04 + 0.96 * f), d * g * mix(base, vec3(1), f), metallic)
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
  defgpup endless(x :: f32), do: (bitcast(x, u32) &&& 0x7F800000) == 0x7F800000
  defgpup large(v :: vec3), do: max(abs(v.x), max(abs(v.y), abs(v.z)))
end
