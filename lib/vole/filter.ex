defmodule Vole.Filter do
  @moduledoc """
  A fragment shader of the program as a filter of a group: `{:shader, Mod.name(), values}` in `filter:`, see `Vole.Items`.

      defmodule Wave do
        use Vole.Shader
        alias Vole.Filter

        # Each row of the group goes to the side by a wave. The two values are how far and how long.
        defshader :fragment, wave(at :: Filter.At, values :: push(Filter.Values)) do
          to = Filter.value(values, 0) * sin(at.p.y / Filter.value(values, 1) * 2 * pi())
          Filter.color(at, values, at.p + vec2(to, 0))
        end
      end

  - The shader has these two parameters, or one of them, and no others. It gives one color.
  - `at.p` is the point of the pixel in the numbers of the group, so it turns and grows with the group.
  - `color/3` is the color of the group at a point, as the filters before this one made it. `value/2` is one of the values.
  - A color has its alpha in it: half of a red is `vec4(0.5, 0, 0, 0.5)`. The result must be such a color too.
  """
  use Vole.Shader
  alias Vole.ItemShaders
  alias Vole.ItemShaders.Push

  # `rect` is the left, top, width and height of what the shader draws, and `from` the left, top, right and bottom of what stands in the image.
  # A point of `rect` plus `shift` is the same point in the image. The place of the group stands `away` from the image. `back` is how far its items are from this place, in the numbers of the group.
  defgpustruct Own, rect: vec4, from: vec4, shift: vec2, away: vec2, back: vec2, image: texture2d, place: u32, values: array(f32, 64)

  defgpustruct Values, all: Push, filters: address(Own, align: 16)
  # A point `p` of the group is the pixel `m` times `p`, plus `to`, of the image.
  defgpustruct At, position: vec4, p: vec2, m: flat(vec4), to: flat(vec2)

  @corners [{0.0, 0.0}, {0.0, 1.0}, {1.0, 0.0}, {1.0, 0.0}, {0.0, 1.0}, {1.0, 1.0}]

  @doc "The color of the group at the point `p`, mixed of the four pixels around it. Outside of the image of the group it is clear."
  defgpu color(at :: At, values :: Values, p :: vec2) do
    f = values.filters[0]
    {low, high} = {f.from.xy, f.from.zw}
    q = ItemShaders.turned(at.m, p) + at.to
    near = clamp(q - low + 0.5, 0, 1) * clamp(high + 0.5 - q, 0, 1)
    sample(f.image, values.all.edge, clamp(q, low + 0.5, high - 0.5) / vec2(size(f.image)), level: 0) * (near.x * near.y)
  end

  @doc "The value with this number, from 0 to 63. One that the filter does not have is 0."
  defgpu value(values :: Values, i :: i32), do: values.filters[0].values[clamp(i, 0, 63)]

  @doc false
  # The vertex shader of such a filter.
  defshader :vertex, cover(push :: push(Values)) do
    f = push.filters[0]
    {m, at} = ItemShaders.stands(push.all, push.all.places[f.place])
    det = m.x * m.w - m.y * m.z
    # A group that is flat has no point for a pixel, so it shows nothing.
    q = f.rect.xy + if(abs(det) < 1.0e-9, do: vec2(0.0), else: f.rect.zw * @corners[vertex_index()])
    to = at + f.away
    v = q + f.shift - to
    p = vec2(m.w * v.x - m.z * v.y, m.x * v.y - m.y * v.x) / if(abs(det) < 1.0e-9, do: 1.0, else: det)
    %At{position: vec4(q / push.all.size * 2 - 1, 0, 1), p: p - f.back, m: m, to: to + ItemShaders.turned(m, f.back)}
  end

  @doc false
  # The parameters that a shader of the program can have.
  defshader :fragment, model(_at :: At, _values :: push(Values)), do: vec4(0.0)
end
