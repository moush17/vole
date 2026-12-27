# What the tests of `Vole.Card` share with test/card_speed.exs: their shaders, and example 4. Each file that needs it loads it by itself.
defmodule Vole.CardShaders do
  defmodule Numbers do
    use Vole.Shader

    defgpustruct Push, numbers: address(u32), count: u32
    defgpustruct Look, out: address(vec4), first: texture2d, second: texture2d, smooth: sampler, at: vec2, level: f32
    defgpustruct Fill, image: image2d(rgba8), value: f32

    defshader :compute, double(p :: push(Push)), size: 64 do
      i = global_id().x
      if i < p.count, do: store(p.numbers[i], p.numbers[i] * 2)
    end

    @doc "What two images have at one place."
    defshader :compute, look(p :: push(Look)), size: 1 do
      store(p.out[0], sample(p.first, p.smooth, p.at, level: p.level))
      store(p.out[1], sample(p.second, p.smooth, p.at, level: p.level))
    end

    defshader :compute, fill(p :: push(Fill)), size: {8, 8} do
      store(p.image[global_id().xy], vec4(p.value, 0.0, 1.0, 1.0))
    end
  end

  defmodule Triangle do
    use Vole.Shader

    @corners [{0.0, -0.5}, {0.5, 0.5}, {-0.5, 0.5}]
    @colors [{1.0, 0.0, 0.0}, {0.0, 1.0, 0.0}, {0.0, 0.0, 1.0}]

    defgpustruct Corner, position: vec4, color: vec3

    defshader :vertex, corner() do
      i = vertex_index()
      %Corner{position: vec4(@corners[i], 0.0, 1.0), color: @colors[i]}
    end

    defshader :fragment, paint(corner :: Corner), do: vec4(corner.color, 1.0)
  end

  # A rectangle with one color at a depth, to see which draw wins.
  defmodule Flat do
    use Vole.Shader

    @corners [{0.0, 0.0}, {0.0, 1.0}, {1.0, 0.0}, {1.0, 0.0}, {0.0, 1.0}, {1.0, 1.0}]

    defgpustruct Push, place: vec4, color: vec4, depth: f32
    defgpustruct Two, first: vec4, second: vec4

    # The corners go counter-clockwise on the screen, so this side is the front.
    defshader :vertex, corner(p :: push(Push)), do: vec4(p.place.xy + @corners[vertex_index()] * p.place.zw, p.depth, 1.0)
    defshader :fragment, paint(p :: push(Push)), do: p.color
    defshader :fragment, two(p :: push(Push)), do: %Two{first: p.color, second: p.color.zyxw}
  end

  defmodule Picture do
    use Vole.Shader

    @corners [{0.0, 0.0}, {0.0, 1.0}, {1.0, 0.0}, {1.0, 0.0}, {0.0, 1.0}, {1.0, 1.0}]

    defgpustruct Sprite, place: vec4
    defgpustruct Push, sprites: address(Sprite), size: vec2, image: texture2d, smooth: sampler
    defgpustruct Corner, position: vec4, uv: vec2

    defshader :vertex, corner(p :: push(Push)) do
      sprite = p.sprites[instance_index()]
      uv = @corners[vertex_index()]
      %Corner{position: vec4((sprite.place.xy + uv * sprite.place.zw) / p.size * 2 - 1, 0.0, 1.0), uv: uv}
    end

    defshader :fragment, paint(corner :: Corner, p :: push(Push)), do: sample(p.image, p.smooth, corner.uv)
  end

  defmodule Particles do
    use Vole.Shader

    @corners [{-1.0, -1.0}, {-1.0, 1.0}, {1.0, -1.0}, {1.0, -1.0}, {-1.0, 1.0}, {1.0, 1.0}]

    defgpustruct Particle, place: vec2, speed: vec2
    defgpustruct Live, wind: f32, mouse: vec2
    defgpustruct Push, particles: address(Particle), live: address(Live), count: u32
    defgpustruct Show, particles: address(Particle), size: vec2

    defshader :compute, move(p :: push(Push)), size: 64 do
      i = global_id().x
      if i < p.count do
        one = p.particles[i]
        place = one.place + (one.speed + vec2(p.live.wind, 0.0)) * 0.01
        store(p.particles[i], %{one | place: select(place > 1, place - 2, place)})
      end
    end

    # A square of 4 x 4 pixels for each particle.
    defshader :vertex, corner(p :: push(Show)), do: vec4(p.particles[instance_index()].place + @corners[vertex_index()] * 4 / p.size, 0.0, 1.0)
    defshader :fragment, paint(), do: vec4(0.5, 0.25, 0.0, 1.0)
  end

  defmodule Cubes do
    use Vole.Shader

    # Six sides of two triangles. The corners go counter-clockwise for a person outside.
    @around [{-1.0, -1.0}, {-1.0, 1.0}, {1.0, -1.0}, {1.0, -1.0}, {-1.0, 1.0}, {1.0, 1.0}]
    @colors [{1.0, 0.2, 0.2}, {0.2, 1.0, 0.2}, {0.2, 0.2, 1.0}]

    defgpustruct Cube, place: vec3, size: f32
    defgpustruct Push, time: address(u32), cubes: address(Cube), size: vec2
    defgpustruct Corner, position: vec4, color: vec3

    defshader :vertex, corner(p :: push(Push)) do
      cube = p.cubes[instance_index()]
      side = div(vertex_index(), 6)
      a = @around[rem(vertex_index(), 6)]
      # The opposite side turns the other way around.
      point = if side < 3, do: vec3(a, -1.0), else: vec3(-a.x, a.y, 1.0)
      axis = rem(side, 3)
      point = select(axis == 0, point, select(axis == 1, point.zxy, point.yzx))
      turn = f32(p.time[0]) * 0.0000001
      turned = vec3(point.x * cos(turn) - point.z * sin(turn), point.y, point.x * sin(turn) + point.z * cos(turn))
      at = turned * cube.size + cube.place
      # Near is 0.1 and far is 100.
      %Corner{position: vec4(at.x * p.size.y / p.size.x, at.y, (at.z - 0.1) * 1.001, at.z), color: @colors[axis]}
    end

    defshader :fragment, paint(corner :: Corner), do: vec4(corner.color, 1.0)
  end

  defmodule Whole do
    use Vole.Shader

    defgpustruct Copy, image: texture2d, smooth: sampler
    defgpustruct Mix, image: texture2d, blurred: texture2d, smooth: sampler
    defgpustruct Corner, position: vec4, uv: vec2

    # One triangle that is larger than the target.
    defshader :vertex, corner() do
      uv = vec2(vertex_index() >>> 1, vertex_index() &&& 1) * 2
      %Corner{position: vec4(uv * 2 - 1, 0.0, 1.0), uv: uv}
    end

    defshader :fragment, copy(corner :: Corner, p :: push(Copy)), do: sample(p.image, p.smooth, corner.uv)
    defshader :fragment, mixed(corner :: Corner, p :: push(Mix)), do: vec4(sample(p.image, p.smooth, corner.uv).xyz + sample(p.blurred, p.smooth, corner.uv).xyz * 0.5, 1.0)
  end

  defmodule Blur do
    use Vole.Shader

    defgpustruct Push, from: texture2d, to: image2d(rgba16f), smooth: sampler

    # The middle of 7 x 7 pixels.
    defshader :compute, all(p :: push(Push)), size: {8, 8} do
      xy = global_id().xy
      whole = vec2(size(p.to))
      if xy.x < size(p.to).x and xy.y < size(p.to).y do
        sum = for x <- 0..6, y <- 0..6, reduce: vec4(0.0) do
          sum -> sum + sample(p.from, p.smooth, (vec2(xy) + vec2(x, y) - 2.5) / whole, level: 0)
        end
        store(p.to[xy], sum / 49)
      end
    end
  end

  alias Vole.Card

  @doc "Example 4: 500 cubes with depth and samples, a blur at half of the size, and both on the screen. `{passes, images}`"
  def chain do
    cubes = Card.buffer(for({x, y, z, size} <- [{0.0, 0.0, 5.0, 1.0}, {0.0, 0.0, 9.0, 3.0} | for(i <- 1..498, do: {rem(i * 7, 41) - 20.0, rem(i * 11, 31) - 15.0, 30.0 + rem(i, 9), 0.4})], into: <<>>, do: for(v <- [x, y, z, size], into: <<>>, do: <<v::float-little-32>>)))
    scene = Card.image(:screen, format: :rgba16f, name: "scene")
    half = Card.image({:screen, 0.5}, format: :rgba16f, name: "half")
    blurred = Card.image({:screen, 0.5}, format: :rgba16f, written: true, name: "blurred")
    smooth = Card.sampler(filter: :linear)
    {[
      {:render, [{:draw, Cubes.corner(), Cubes.paint(), count: 36, instances: 500, depth: :less, cull: :back, push: [:time, cubes, :size]}], to: scene, depth: true, samples: 4, clear: {0.02, 0.02, 0.05, 1.0}},
      {:render, [{:draw, Whole.corner(), Whole.copy(), count: 3, push: [scene, smooth]}], to: half},
      {:compute, Blur.all(), groups: {:each, blurred, 8}, push: [half, blurred, smooth], writes: [blurred]},
      {:render, [{:draw, Whole.corner(), Whole.mixed(), count: 3, push: [scene, blurred, smooth]}]}
    ], {scene, half, blurred}}
  end
end
