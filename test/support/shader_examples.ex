# The shaders of the tests: first the four examples of the docs, then a small one for each group of functions.

defmodule Triangle do
  use Vole.Shader

  @corners [{0.0, -0.5}, {0.5, 0.5}, {-0.5, 0.5}]
  @colors [{1.0, 0.0, 0.0}, {0.0, 1.0, 0.0}, {0.0, 0.0, 1.0}]

  defgpustruct Corner, position: vec4, color: vec3

  defshader :vertex, corner() do
    i = vertex_index()
    %Corner{position: vec4(@corners[i], 0.0, 1.0), color: @colors[i]}
  end

  defshader :fragment, paint(corner :: Corner) do
    vec4(corner.color, 1.0)
  end
end

defmodule Picture do
  use Vole.Shader

  defgpustruct Sprite, place: vec4, tint: vec4, image: texture2d
  defgpustruct Push, sprites: address(Sprite), size: vec2, smooth: sampler
  defgpustruct Corner, position: vec4, uv: vec2, sprite: u32

  defshader :vertex, corner(p :: push(Push)) do
    sprite = p.sprites[instance_index()]
    uv = vec2(vertex_index() &&& 1, vertex_index() >>> 1)
    at = (sprite.place.xy + uv * sprite.place.zw) / p.size * 2 - 1
    %Corner{position: vec4(at, 0, 1), uv: uv, sprite: instance_index()}
  end

  defshader :fragment, paint(corner :: Corner, p :: push(Push)) do
    sprite = p.sprites[corner.sprite]
    sample(sprite.image, p.smooth, corner.uv) * sprite.tint
  end
end

defmodule Particles do
  use Vole.Shader

  defgpustruct Particle, place: vec2, speed: vec2
  defgpustruct Push, particles: address(Particle), count: u32, step: f32

  defshader :compute, move(p :: push(Push)), size: 64 do
    i = global_id().x
    if i < p.count do
      one = p.particles[i]
      place = one.place + one.speed * p.step
      # Each direction turns around at the edge.
      store(p.particles[i], %{one | place: place, speed: select(abs(place) > 1, -one.speed, one.speed)})
    end
  end
end

defmodule Light do
  use Vole.Shader

  @doc "Mixes a color with the fog behind `depth` meters. It takes numbers and vectors of each size."
  defgpu fog(color, ground, depth :: f32), do: mix(ground, color, exp(-depth * 0.1))

  @doc "How far a ray goes until it hits the ball in the middle. It ends behind 100 meters, or after 64 steps."
  defgpu march(from :: vec3, toward :: vec3, radius :: f32) do
    Enum.reduce_while(0..63, 0.0, fn _, far ->
      gap = length(from + toward * far) - radius
      if gap < 0.001 or far > 100, do: {:halt, far}, else: {:cont, far + gap}
    end)
  end
end

defmodule Balls do
  use Vole.Shader
  import Light

  defgpustruct Push, size: vec2

  # Three corners for one triangle that covers the whole picture.
  defshader :vertex, all(), do: vec4(vec2(vertex_index() &&& 1, vertex_index() >>> 1) * 4 - 1, 0, 1)

  # Each pixel sends a ray from the eye at z -5.
  defshader :fragment, near(p :: push(Push)) do
    at = frag_coord().xy / p.size * 2 - 1
    depth = march(vec3(0, 0, -5), normalize(vec3(at, 2)), 1.0)
    vec4(fog(vec3(1.0, 0.5, 0.2), vec3(0.8), depth), 1)
  end

  defshader :compute, far(out :: push(address(f32))), size: 1, do: store(out[0], Light.fog(1.0, 0.0, 30.0))
end
