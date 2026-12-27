defmodule Vole.Blends do
  @moduledoc false
  # The blends of a group that must read what is below it. The card mixes `:over`, `:add` and `:screen` by itself, see `Vole.Card`.
  #
  # The items of the group go into an empty image, as those of each layer (`Vole.Layers`). `mix/2` then reads this image and the one below it, and writes the result into a third image, in which nothing is.
  # `Vole.Paint` puts this part back into the image below. So a picture with such a blend stands in an image of Vole, which goes to the screen at the end.
  #
  # All colors have their alpha in them. The formulas are those of the PDF and of the W3C, with the names of Skia.
  use Vole.Shader
  alias Vole.ItemShaders
  alias Vole.ItemShaders.{Laid, LayerPush}

  # The first 11 are a part of the group plus a part of what is below it. The number of each one is its place here, from 1 on.
  @blends ~w(clear src dst dst_over src_in dst_in src_out dst_out src_atop dst_atop xor multiply overlay darken lighten color_dodge color_burn hard_light soft_light difference exclusion hue saturation color luminosity)a
  @numbers @blends |> Enum.with_index(1) |> Map.new()

  @doc "The names of these blends."
  def all, do: @blends
  @doc "Must this blend read what is below the group?"
  def reads?(blend), do: is_map_key(@numbers, blend)
  @doc "Does this blend also change what is below the group where the group has nothing?"
  def beside?(blend), do: blend in [:clear, :src, :src_in, :dst_in, :src_out, :dst_atop]
  @doc "The number of a blend for the shader, and 0 for those of the card."
  def number(blend), do: Map.get(@numbers, blend, 0)

  # One of red, green and blue: `s` of the group with its alpha `a`, and `d` below it with `b`.
  defgpup light(blend :: u32, s :: f32, a :: f32, d :: f32, b :: f32) do
    rest = s * (1 - b) + d * (1 - a)
    cond do
      blend == 12 -> rest + s * d
      blend == 13 -> rest + if(2 * d <= b, do: 2 * s * d, else: a * b - 2 * (b - d) * (a - s))
      blend == 14 -> s + d - max(s * b, d * a)
      blend == 15 -> s + d - min(s * b, d * a)
      blend == 16 -> rest + if(d <= 0, do: 0.0, else: if(s >= a, do: a * b, else: a * min(b, d * a / (a - s))))
      blend == 17 -> rest + if(d >= b, do: a * b, else: if(s <= 0, do: 0.0, else: a * (b - min(b, (b - d) * a / s))))
      blend == 18 -> rest + if(2 * s <= a, do: 2 * s * d, else: a * b - 2 * (b - d) * (a - s))
      blend == 19 -> rest + soft(s, a, d, b)
      blend == 20 -> s + d - 2 * min(s * b, d * a)
      true -> s + d - 2 * s * d
    end
  end
  defgpup soft(s :: f32, a :: f32, d :: f32, b :: f32) do
    m = if b > 0, do: clamp(d / b, 0, 1), else: 0.0
    if 2 * s <= a do
      d * (a + (2 * s - a) * (1 - m))
    else
      d * a + b * (2 * s - a) * if(4 * d <= b, do: (16 * m * m + 4 * m) * (m - 1) + 7 * m, else: sqrt(m) - m)
    end
  end

  # The last four look at red, green and blue together. `s` is the group times `b` here and `d` what is below it times `a`, so all numbers go from 0 to `top`, which is `a * b`.
  defgpup together(blend :: u32, s :: vec3, d :: vec3, top :: f32) do
    case blend do
      22 -> lit(colored(s, spread(d)), light_of(d), top)
      23 -> lit(colored(d, spread(s)), light_of(d), top)
      24 -> lit(s, light_of(d), top)
      _ -> lit(d, light_of(s), top)
    end
  end
  defgpup light_of(c :: vec3), do: dot(c, vec3(0.3, 0.59, 0.11))
  defgpup least(c :: vec3), do: min(c.x, min(c.y, c.z))
  defgpup spread(c :: vec3), do: max(c.x, max(c.y, c.z)) - least(c)
  # The color `c` with this distance between its darkest and its brightest part. A gray has none and becomes black.
  defgpup colored(c :: vec3, far :: f32), do: (c - least(c)) / max(spread(c), 1.0e-9) * far
  # The color `c` with this light. What is under 0 or over `top` then comes nearer to the gray of this light. A half float can bring any numbers.
  defgpup lit(c :: vec3, light :: f32, top :: f32) do
    light = clamp(light, 0, top)
    c = c - light_of(c)
    {low, high} = {least(c), least(c) + spread(c)}
    c = if light + low < 0, do: c * (light / max(-low, 1.0e-9)), else: c
    light + if(light + high > top, do: c * ((top - light) / max(high, 1.0e-9)), else: c)
  end

  @doc "The color `s` of a group over the color `d`, by the number of the blend."
  defgpu mixed(blend :: u32, s :: vec4, d :: vec4) do
    {a, b} = {s.w, d.w}
    if blend < 12 do
      {of_group, of_below} = cond do
        blend == 1 -> {0.0, 0.0}
        blend == 2 -> {1.0, 0.0}
        blend == 3 -> {0.0, 1.0}
        blend == 4 -> {1 - b, 1.0}
        blend == 5 -> {b, 0.0}
        blend == 6 -> {0.0, a}
        blend == 7 -> {1 - b, 0.0}
        blend == 8 -> {0.0, 1 - a}
        blend == 9 -> {b, 1 - a}
        blend == 10 -> {1 - b, a}
        true -> {1 - b, 1 - a}
      end
      s * of_group + d * of_below
    else
      c = if blend < 22 do
        vec3(light(blend, s.x, a, d.x, b), light(blend, s.y, a, d.y, b), light(blend, s.z, a, d.z, b))
      else
        s.xyz * (1 - b) + d.xyz * (1 - a) + together(blend, s.xyz * b, d.xyz * a, a * b)
      end
      vec4(c, a + b - a * b)
    end
  end

  # The quad after that of the group has the image below as its `mask`. A clip says how much of the pixel changes.
  defshader :fragment, mix(at :: Laid, push :: push(LayerPush)) do
    q = push.quads[at.n]
    place = push.all.places[q.place]
    p = ivec2(floor(frag_coord().xy))
    below = push.quads[at.n + 1].mask[p]
    over = ItemShaders.clipped(push.all, place.clip) * if((q.how &&& 4) == 0, do: 1.0, else: q.mask[p].w)
    below + (mixed(q.how >>> 4, ItemShaders.shown(push.all, q, place) * at.alpha, below) - below) * over
  end
end
