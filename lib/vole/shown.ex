defmodule Vole.Shown do
  @moduledoc false
  # The last pass of a window with `color:`, see `Vole.open/1`. The window is drawn into an image of half floats with the curve of sRGB, and this pass gives the screen its own numbers.
  # The way of `:srgb` has no such pass.
  use Vole.Shader
  alias Vole.ItemShaders

  # The place is the number for the shader. The first one changes nothing, for a screen that lost its other colors while the window is open.
  @spaces [:VK_COLOR_SPACE_SRGB_NONLINEAR_KHR, :VK_COLOR_SPACE_EXTENDED_SRGB_LINEAR_EXT, :VK_COLOR_SPACE_DISPLAY_P3_NONLINEAR_EXT, :VK_COLOR_SPACE_HDR10_ST2084_EXT]
  @corners [{0.0, 0.0}, {0.0, 1.0}, {1.0, 0.0}, {1.0, 0.0}, {0.0, 1.0}, {1.0, 1.0}]

  defgpustruct Push, image: texture2d, space: u32

  @doc "The values of `Push` for the numbers of this color space."
  def push(image, space), do: [image, Enum.find_index(@spaces, &(&1 == space))]

  defshader :vertex, all(), do: vec4(@corners[vertex_index()] * 2 - 1, 0, 1)

  defgpup light(v :: f32), do: if(abs(v) <= 0.04045, do: v / 12.92, else: sign(v) * ((abs(v) + 0.055) / 1.055) ** 2.4)
  # The curve PQ of BT.2100. 1 is 203 of its 10,000 nits, the white of BT.2408.
  defgpup pq(v :: f32) do
    p = clamp(v * 0.0203, 0, 1) ** 0.1593017578125
    ((0.8359375 + 18.8515625 * p) / (1 + 18.6875 * p)) ** 78.84375
  end

  defshader :fragment, shown(p :: push(Push)) do
    c = p.image[ivec2(floor(frag_coord().xy))]
    if p.space == 0 do
      c
    else
      # The matrices are for light, without the alpha in it.
      # Half floats do not cut the alpha at 1, and a program can write more.
      a = if c.w > 0, do: min(c.w, 1), else: 1.0
      v = vec3(light(c.x / a), light(c.y / a), light(c.z / a))
      v = case p.space do
        1 -> v
        2 ->
          vec3(ItemShaders.curved(dot(v, vec3(0.8224619687, 0.1775380313, 0))), ItemShaders.curved(dot(v, vec3(0.0331941989, 0.9668058011, 0))),
            ItemShaders.curved(dot(v, vec3(0.0170826307, 0.0723974407, 0.9105199286))))
        _ ->
          vec3(pq(dot(v, vec3(0.6274038959, 0.3292830384, 0.0433130657))), pq(dot(v, vec3(0.0690972894, 0.9195403951, 0.0113623156))),
            pq(dot(v, vec3(0.0163914389, 0.0880133079, 0.8955952532))))
      end
      vec4(v * a, min(c.w, 1))
    end
  end
end
