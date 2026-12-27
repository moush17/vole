defmodule Vole.Shader do
  @moduledoc """
  Shaders in Elixir. A shader is a small program that runs on the graphics card. The code is checked and turned into SPIR-V, the format that Vulkan takes, when the module compiles.
  So a mistake is a `CompileError` with its line, and nothing compiles while your program runs.

  ## The idea

  A card runs the same function thousands of times side by side, each time with another number. There are three usual kinds of shader, called stages:

  - A `:vertex` shader runs one time for each corner of a triangle and says where the corner is.
  - A `:fragment` shader runs one time for each pixel that the triangle covers and gives the color of this pixel.
  - A `:compute` shader draws nothing. It reads and writes memory, as many times side by side as you ask.

  One run cannot see what another one does, and it cannot ask for the pixel beside it. It only knows its number, and what your program gives to all of them.

  ## A triangle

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

  - `use Vole.Shader` gives the words `defshader`, `defgpu`, `defgpup` and `defgpustruct`.
  - `vertex_index()` is the number of the corner, a `u32`: 0, 1 or 2 here. A value that the card gives is a function with no arguments.
  - `position` is the place in the picture. `{-1, -1}` is the top left, `{1, 1}` is the bottom right, and `{0, 0}` is the middle. The third number is the depth from 0 to 1, and the fourth one is 1.0 for flat pictures.
  - The vertex shader gives a `Corner`, and the fragment shader takes one. Between the corners the card mixes each field, so `corner.color` is different in each pixel.
  - A color is a `vec4` with red, green, blue and alpha, each from 0.0 to 1.0. Vole puts these numbers into the window as they are, so they are the colors of a web page (sRGB): `"ff8000"` is about `vec4(1, 0.5, 0, 1)`.

  In Elixir, `Triangle.corner()` gives a `%Vole.Shader{}`. Its field `code` is the SPIR-V, a constant of the module.

  ## A picture for each pixel, and functions that shaders share

  Most effects need no corners of their own. One large triangle covers the whole picture, and the fragment shader finds the color of each pixel from its place:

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

  - `defgpu` makes a function for shaders. A shader of another module calls it by `import` or by `Light.fog(...)`. `defgpup` is only for its own module.
    A parameter with no type takes each type that works, so `fog` mixes numbers, and also colors.
  - `Light.fog(1.0, 0.0, 10.0)` also runs in Elixir, with the 32-bit floats of the card.
    `run/4` does the same for a whole shader. It takes the parameters, and the values that the card gives:
    `Vole.Shader.run(Balls, :near, [%Balls.Push{size: {64, 64}}], frag_coord: {32.5, 32.5, 0.0, 1.0})`. So a test needs no card.
  - `Push` holds the push constants: a few numbers that are the same for all runs of one draw, with room for 256 bytes. Here it is the size of the picture in pixels, because a shader does not know it.
  - `frag_coord().xy` is the middle of the pixel, counted from the top left: `{0.5, 0.5}` is the first one. `at` goes from -1 to 1 over the picture.
    When the picture is not square, a circle in `at` is an ellipse. Divide by the shorter side in place of both: `(frag_coord().xy * 2 - p.size) / min(p.size.x, p.size.y)`.
  - Three corners at `{-1, -1}`, `{3, -1}` and `{-1, 3}` make the large triangle. `Balls` is not a part of Vole, so copy the line of `all` into your own module.
    A shader can have the name of a function of the list below, as `all` here. A `defgpu` with such a name and as many arguments takes its place.

  To draw it, give the shaders to a pass of `Vole.Card`. Its docs are the guide for that:

      Vole.scene([{:render, [{:draw, Balls.all(), Balls.near(), count: 3, push: %Balls.Push{size: :size}}]}])

  With your own Vulkan calls, `Vole.Screen.pipeline/4` makes a pipeline of the two shaders, and a scene draws with it. The last number is the size of the push constants in bytes.
  A pipeline without any still needs a size there, so give 4 and leave out `vkCmdPushConstants`:

      push = Vole.Shader.size(Balls.Push)
      {id, {pipe, layout}} = Vole.card(&{&1.id, Vole.Screen.pipeline(&1, Balls.all().code, Balls.near().code, push)})
      Vole.scene(fn %{list: l, size: {w, h}} = frame ->
        area = %{extent: %{width: w, height: h}}
        [
          {:vkCmdBeginRendering, [l, %{renderArea: area, layerCount: 1, pColorAttachments: [%{imageView: frame.view,
            imageLayout: :VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, loadOp: :VK_ATTACHMENT_LOAD_OP_CLEAR, storeOp: :VK_ATTACHMENT_STORE_OP_STORE}]}]},
          {:vkCmdSetViewport, [l, 0, 1, [%{width: w, height: h, maxDepth: 1.0}]]},
          {:vkCmdSetScissor, [l, 0, 1, [area]]},
          {:vkCmdBindPipeline, [l, :VK_PIPELINE_BIND_POINT_GRAPHICS, pipe]},
          {:vkCmdPushConstants, [l, layout, [:VK_SHADER_STAGE_VERTEX_BIT, :VK_SHADER_STAGE_FRAGMENT_BIT], 0, push, Vole.Shader.pack(%Balls.Push{size: {w, h}})]},
          {:vkCmdDraw, [l, 3, 1, 0, 0]},
          {:vkCmdEndRendering, [l]}
        ]
      end, on: id)

  The docs of `Vole` tell more about `Vole.card/2` and `Vole.scene/2`, and how to free the pipeline at the end. This pipeline puts the color as it is in place of the old one: alpha does not blend.
  So a shader that needs a soft edge mixes with the color of its background by itself: `mix(background, color, amount)`.

  ## Memory and pictures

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

  - `address(Sprite)` is the address of a buffer with sprites. `p.sprites[i]` reads one, and `p.sprites.tint` is short for `p.sprites[0].tint`. The card does not check the number, so a place behind the end can end the program.
  - `address(Sprite, align: 16)` says that the address is a multiple of 16. Some cards then read a struct much faster. See "Aligned addresses" below.
  - This shader draws with 4 corners and `VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP`, once for each sprite (`instance_index()`).
  - A `texture2d` is the number of an image in a table, and `sampler` is the number of one that says how to read it. `sample(texture, sampler, uv)` reads with `uv` from 0 to 1.
  - The table is the descriptor set 0: binding 0 has the images to read, binding 1 the samplers, and binding 2 the images to write (`image2d(rgba8)`), each with no fixed length.
    `Vole.Card` makes this table. `Vole.Screen.pipeline/4` has none, so with your own Vulkan calls a shader with images needs a pipeline of its own. `test/shader_draw_test.exs` has one.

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

  - `size: 64` is the number of runs in one group. The program asks for groups (`vkCmdDispatch`), so 1000 particles need 16 groups, and the last runs have no particle. That is what the `if` is for.
  - `store(place, value)` writes. A place starts at an address: `p.particles[i]`, `p.particles[i].speed.x`. For an address of one thing, write `store(p.count[0], x)`.
  - A compute shader has a pipeline of its own (`vkCreateComputePipelines`). `test/support/card.ex` makes one.
  - `Vole.Shader.pack(%Particles.Push{...})` gives the bytes of a struct for the card, `unpack/2` reads them back, and `size/1` tells how many there are.
    A field stands at a multiple of its largest number, as in the "scalar" layout of Vulkan. In Elixir a vector is a tuple, an array a list, and an address or an image a whole number.

  ## Aligned addresses

  The shader cannot see an address when it compiles. Without a mark it tells the card only that the address is a multiple of the largest number in the type, and some cards then read in small parts.
  With `address(Sprite, align: 16)` your program promises that each address there is a multiple of 16. `align:` is a power of two, from 4 or the largest number in the type up to 256.

  - The promise is for the address, and the compiler works out each place behind it. A field at byte 16 is a multiple of 16, and a field at byte 24 only of 8.
    `p.sprites[i]` is a multiple of 16 for each `i` only when the size of the struct is one too. `Vole.Shader.size(Sprite)` tells the size, and one more field can fill it up.
  - Nothing checks the address when the shader runs. With one that is not a multiple, the card can read or write wrong bytes, or the program can end. It can also work on one card and fail on another.
  - `Vole.Card` puts each buffer at a multiple of 256 in a block of memory, and the driver picks where the block starts. Vulkan does not promise a multiple of 16 for that, but each card in the tests of Vole gives one.
    `rem(Vole.Card.address(buffer), 16)` is 0 when it is right. For an address that you add to, such as `Vole.Card.address(buffer) + 24`, leave the mark out.
  - An address with a mark is a type of its own. `address(Sprite, x, align: 16)` makes one from a `u64`, and `address(Sprite, u64(p.sprites))` makes one without the mark.

  ## Types

  | Type | What it is |
  |---|---|
  | `f32 u32 i32 bool` | a float, a whole number from 0, a whole number with a sign, true or false |
  | `f16 f64 u8 i8 u16 i16 u64 i64` | small and large numbers. The card must have them |
  | `vec2 vec3 vec4`, `ivec2`, `uvec2`, `bvec2` and so on | 2 to 4 numbers of `f32`, `i32`, `u32` or `bool`. `vec(f16, 3)` for the others |
  | `mat2 mat3 mat4`, `mat4x3` | a matrix of `f32`, with 4 columns of 3 |
  | `array(type, 8)`, a struct of `defgpustruct`, `{type, type}` | several values. A tuple is only for results of functions |
  | `address(type)`, `address(type, align: 16)` | a buffer |
  | `texture2d texture3d texture_cube texture2d_array texture_cube_array texture1d texture2d_ms`, `sampler` | an image to read, `texture2d(u32)` for whole numbers |
  | `image1d image2d image3d image2d_array`, for example `image2d(rgba8)` | an image to write |
  | `scene` | what a ray can hit |

  - The type of a name is the type of its value, and you never write it. `x :: f32` is for parameters.
  - A number in the code takes the type that it needs: in `p.step * 2`, the 2 is an `f32`. An attribute with one number is the same: `@radius 0.5`. A name or a result keeps its type: a `u32` and an `f32` do not add, so write `f32(i) * 0.5`.
  - `vec3(1, 2, 3)` makes a vector and changes each number to an `f32`, also a `u32`. `vec4(at, 0, 1)` puts smaller ones together, and `vec3(0.5)` has three equal parts. `v.x`, `v.xyz`, `v.zyx` and `v.rgb` take parts, and `v[i]` takes the part with a number.
  - `+ - * / **` and all functions for floats work on each part of a vector. A number beside a vector counts for each part. A matrix times a vector is `m * v`.
  - `/` is for floats. For whole numbers write `div(a, b)` and `rem(a, b)`.
  - `{x, y}` in the code is a tuple and not a vector. Only in an attribute, a tuple of numbers is a vector, as in `@red {1.0, 0.0, 0.0}` and `mix(@red, color, 0.5)`, and a list is an array.

  ## The code

  It is Elixir: each expression has a value, the last one is the result, and a name that is bound does not change. These work: `if`, `unless`, `cond`, `case` with patterns and `when`, `and or not && || !`, `in`, `|>`,
  `%{one | place: at}`, `put_in(list[i], x)` for a new value, `@attributes`, `alias`, `import`, your own macros, and several clauses of one `defgpu`.

  - A name that is bound again inside of an `if` does not change the outer one. Take the value of the `if`: `x = if c, do: 1.0, else: x`.
  - A `=` stands on a line of its own, or as the whole value of an `if`, a `case` or another `=`. `f(x = 1.0)` is an error, because the other parts of the line do not know `x`.
  - A name that stands two times in one pattern compares: `case {a, b} do {x, x} -> 1.0; _ -> 0.0 end` gives 1.0 when both are the same.
  - `x ** 2` and each other whole power that you write is a product, so it is also right for an `x` under 0. All other powers and `pow(a, b)` have no value there.
  - `for i <- 0..3, do: f32(i)` makes an array. Its length must be known when the code compiles.
  - `for i <- 0..(n - 1), reduce: 0.0 do sum -> sum + p.list[i] end` goes over a range that can change. It runs `n` times, also when `n` is 0.
    A range goes down only with its step: `3..0//-1`.
  - `Enum.reduce_while(0..63, start, fn i, state -> ... end)` can end early with `{:halt, state}`. `Enum.reduce` works too. There is no other loop and no recursion.
  - The last clause of a `case`, a `cond` or a `defgpu` takes all, because a card cannot raise.
  - `v == w` is one bool. `v < w` gives a `bvec`, for `any(v < 1)`, `all(v < 1)` and `select(v < 1, a, b)`.
  - `select(c, a, b)` is `a` where `c` is true, for each part. Both `a` and `b` run.
  - The card has no strings, maps, atoms, processes or functions in a variable, and no other module of Elixir.

  ## Parameters of a shader

  | Parameter | Stage | What it is |
  |---|---|---|
  | `corner :: Corner` | vertex, fragment | the input: for a fragment shader, what the vertex shader gave |
  | `p :: push(Push)` | all | the push constants |
  | `n :: constant(u32, 0, 8)` | all | the specialization constant 0, which is 8 when the pipeline sets nothing. `size: {n, 1, 1}` can use it |
  | `t :: shared(array(u32, 64))` | compute, task, mesh | memory of one group |
  | `r :: payload(T)` | task, mesh, rays | what one stage gives to the next |
  | `a :: attributes(T)` | hits | what the intersection shader said |
  | `v :: vertices(T, 4)`, `f :: triangles(2)` or `lines(n)` or `points(n)`, `q :: primitives(T, 2)` | mesh | the outputs, for `store(v[i], value)` one by one after `mesh_size(vertices, primitives)` |
  | `q :: primitive(T)` | fragment | the fields of `primitives` |

  - A vertex shader gives a struct with `position`, or only the position as a `vec4`. More fields that the card knows: `point_size clip_distance cull_distance layer viewport_index`.
    The struct of `primitives` can have `cull layer viewport_index`. A fragment shader can have the same struct, but it cannot read `point_size` and `cull`.
  - A fragment shader gives a color, or a struct with one field for each target. `depth` and `sample_mask` are fields that the card knows.
  - `flat(vec3)` as the type of a field stops the mixing between the corners. There are also `linear`, `centroid`, `per_sample` and `invariant`. Whole numbers are always flat.
  - A fragment shader can have the option `early_tests: true`. A shader has no `when`. Compute, task and mesh shaders need `size:`, for example `size: {8, 8}`.
  - The stages are `:vertex`, `:fragment`, `:compute`, `:task`, `:mesh`, `:raygen`, `:closest_hit`, `:any_hit`, `:miss`, `:intersection` and `:callable`.

  ## All functions

  Each one takes numbers and vectors, when nothing else stands here. Angles are in radians.

  - The card gives, in a vertex shader: `vertex_index()`, `instance_index()`, `base_vertex()`, `base_instance()`, `draw_index()`, `view_index()`
  - In a fragment shader: `frag_coord()`, `front_facing()`, `point_coord()`, `sample_index()`, `sample_position()`, `barycentrics()`, `primitive_index()`
  - In a compute, task or mesh shader: `global_id()` the number of the run (a `uvec3`), `local_id()` and `local_index()` its number in the group, `group_id()`, `group_count()`
  - In all: `subgroup_size()`, `subgroup_index()`, and with groups `subgroup_id()`, `subgroup_count()`
  - For rays: `launch_id()`, `launch_size()`, `world_ray_origin()`, `world_ray_direction()`, `object_ray_origin()`, `object_ray_direction()`, `ray_min()`, `ray_distance()`, `ray_flags()`, `instance_custom_index()`, `instance_id()`,
    `geometry_index()`, `hit_kind()`, `object_to_world()`, `world_to_object()`
  - Numbers: `abs(x)`, `sign(x)`, `min(a, b)`, `max(a, b)`, `clamp(x, low, high)`, `saturate(x)` between 0 and 1, `floor(x)`, `ceil(x)`, `trunc(x)`, `round(x)` (these four give a float), `fract(x)`, `mod(a, b)` with the sign of `b`,
    `div(a, b)`, `rem(a, b)`, `modf(x)` as `{part, whole}`, `fma(a, b, c)` for `a * b + c`
  - Curves: `mix(a, b, t)` is `a` at 0 and `b` at 1, `step(edge, x)` is 0.0 below the edge and else 1.0, `smoothstep(low, high, x)` goes softly from 0.0 at `low` to 1.0 at `high`, with `low` less than `high`
  - Powers: `sqrt(x)`, `inverse_sqrt(x)`, `pow(a, b)`, `exp(x)`, `exp2(x)`, `log(x)`, `log2(x)`, `frexp(x)`, `ldexp(x, n)`
  - Angles: `pi()`, `sin(x)`, `cos(x)`, `tan(x)`, `asin(x)`, `acos(x)`, `atan(x)`, `atan2(y, x)`, `sinh(x)`, `cosh(x)`, `tanh(x)`, `asinh(x)`, `acosh(x)`, `atanh(x)`, `radians(x)`, `degrees(x)`
  - Vectors: `length(v)` (also of an array), `distance(a, b)`, `normalize(v)`, `dot(a, b)`, `cross(a, b)`, `reflect(v, normal)`, `refract(v, normal, ratio)`, `face_forward(normal, v, other)`
  - Matrices: `transpose(m)`, `inverse(m)`, `determinant(m)`, `outer_product(a, b)`
  - Questions: `any(v)`, `all(v)`, `equal(a, b)` for each part, `select(c, a, b)`, `nan?(x)`, `infinite?(x)`
  - Bits: `a &&& b`, `a ||| b`, `bxor(a, b)`, `bnot(a)`, `a <<< n`, `a >>> n` (in `1 <<< n` the 1 is a `u32` when `n` is one), `bit_count(x)` (a `u32` when `x` is one), `bit_reverse(x)`, `find_lsb(x)` and `find_msb(x)` (an `i32`, -1 when there is none), `bit_extract(x, at, count)`, `bit_insert(x, new, at, count)`, `bitcast(x, u32)` with the same bits,
    `mul_wide(a, b)`, `add_carry(a, b)` and `sub_borrow(a, b)` as `{low, high}`.
    A `u32` below 0 wraps to a huge number, so write `i32(...)` around a count before you subtract. With `x = 0`, `for i <- 0..(bit_count(x) - 2)` runs about 4 billion times and can hang the card.
    `for i <- 0..(i32(bit_count(x)) - 2)` runs zero times.
  - Small numbers in a `u32`: `pack_unorm4x8(v)`, `pack_snorm4x8(v)`, `pack_unorm2x16(v)`, `pack_snorm2x16(v)`, `pack_half2x16(v)`, and back `unpack_unorm4x8(x)`, `unpack_snorm4x8(x)`, `unpack_unorm2x16(x)`, `unpack_snorm2x16(x)`, `unpack_half2x16(x)`
  - How much a value changes to the next pixel, in a fragment shader: `ddx(x)`, `ddy(x)`, `fwidth(x)` for both, and with `_fine` or `_coarse`: `ddx_fine(x)`, `ddx_coarse(x)`, `ddy_fine(x)`, `ddy_coarse(x)`, `fwidth_fine(x)`, `fwidth_coarse(x)`
  - Images: `sample(texture, sampler, uv)` with `level:`, `bias:`, `grad: {dx, dy}`, `offset:` or `compare:`, `gather(texture, sampler, uv)` with `component:`, `offset:` or `compare:`, `texture[xy]` for one texel, `load(texture, xy, level: 1)`, and `load(texture, xy, sample: 0)` for a `texture2d_ms`,
    `size(texture)`, `levels(texture)`, `store(image[xy], color)`
  - Memory: `store(place, value)`, `put_in(value[i], x)`, `address(type, x)` and `address(type, x, align: 16)` from a `u64`
  - Memory that many runs change: `atomic_add(place, x)`, `atomic_sub(place, x)`, `atomic_min(place, x)`, `atomic_max(place, x)`, `atomic_and(place, x)`, `atomic_or(place, x)`, `atomic_xor(place, x)`, `atomic_exchange(place, x)`,
    `atomic_compare(place, old, new)`, `atomic_load(place)`, `atomic_store(place, x)`. All but the last give the value from before.
    The place is at an address, in shared memory, or in an image with the format `r32ui`, `r32i` or `r32f`
  - Order: `barrier()` waits for the group and its shared memory, `memory_barrier()`, `subgroup_barrier()`. `discard()` leaves the pixel as it was. The code after it goes on, and its writes count for nothing
  - Subgroups, the runs that the card really does together: `subgroup_add(x)`, `subgroup_mul(x)`, `subgroup_min(x)`, `subgroup_max(x)`, `subgroup_and(x)`, `subgroup_or(x)`, `subgroup_xor(x)`, and for the runs before this one with it
    `subgroup_inclusive_add(x)`, `subgroup_inclusive_mul(x)`, `subgroup_inclusive_min(x)`, `subgroup_inclusive_max(x)`, `subgroup_inclusive_and(x)`, `subgroup_inclusive_or(x)`, `subgroup_inclusive_xor(x)`, or without it
    `subgroup_exclusive_add(x)`, `subgroup_exclusive_mul(x)`, `subgroup_exclusive_min(x)`, `subgroup_exclusive_max(x)`, `subgroup_exclusive_and(x)`, `subgroup_exclusive_or(x)`, `subgroup_exclusive_xor(x)`.
    Then `subgroup_all(c)`, `subgroup_any(c)`, `subgroup_equal(x)`, `subgroup_elect()`, `subgroup_first(x)`, `subgroup_broadcast(x, 0)`, `subgroup_shuffle(x, i)`, `subgroup_shuffle_xor(x, i)`, `subgroup_shuffle_up(x, 1)`, `subgroup_shuffle_down(x, 1)`,
    `subgroup_ballot(c)`, `subgroup_ballot_count(b)`, `quad_broadcast(x, 0)`, `quad_swap_x(x)`, `quad_swap_y(x)`, `quad_swap_diagonal(x)`.
    Inside of an `if`, and after `and` or `or`, only the runs that came there count. Bind the value before it when all must count
  - Rays: `trace(scene, payload, from: a, toward: b, min: 0.0, max: 100.0)` gives the new payload, and it also takes `flags:`, `mask:`, `hit:`, `stride:` and `miss:`. `call(i, payload)` runs a callable shader,
    `ray_query(scene, from: a, toward: b, max: 100.0)` gives a `Vole.Shader.Hit` in each stage, with `accept: fn hit -> hit.distance > 1 end` for triangles that are not opaque. `report_hit(distance, kind, attributes)`, `ignore_hit()`, `accept_hit()`
  - Mesh shaders: `mesh_size(vertices, primitives)`, `emit_mesh(x, y, z)` as the last thing of a task shader

  ## From GLSL or WGSL

  | GLSL | WGSL | Here |
  |---|---|---|
  | `gl_VertexIndex` | `@builtin(vertex_index)` | `vertex_index()` |
  | `gl_FragCoord` | `@builtin(position)` in a fragment shader | `frag_coord()` |
  | `gl_GlobalInvocationID` | `@builtin(global_invocation_id)` | `global_id()` |
  | `local_size_x = 64` | `@workgroup_size(64)` | `size: 64` |
  | `texture(sampler2D(t, s), uv)` | `textureSample(t, s, uv)` | `sample(t, s, uv)` |
  | `textureLod(sampler2D(t, s), uv, 0)` | `textureSampleLevel(t, s, uv, 0)` | `sample(t, s, uv, level: 0)` |
  | `texelFetch(t, xy, 0)` | `textureLoad(t, xy, 0)` | `t[xy]` |
  | `imageStore(i, xy, v)` | `textureStore(i, xy, v)` | `store(i[xy], v)` |
  | `buffer` | `var<storage>` | `address(T)` |
  | `shared` | `var<workgroup>` | `shared(T)` |
  | `layout(constant_id = 0) const uint n = 8` | `@id(0) override n: u32 = 8` | `n :: constant(u32, 0, 8)` |
  | `c ? a : b` | `select(b, a, c)` | `select(c, a, b)`, or `if` when only one side runs |
  | `floatBitsToUint(x)` | `bitcast<u32>(x)` | `bitcast(x, u32)` |
  | `dFdx(x)`, `dFdy(x)` | `dpdx(x)`, `dpdy(x)` | `ddx(x)`, `ddy(x)` |
  | `atan(y, x)` | `atan2(y, x)` | `atan2(y, x)` |
  | `inversesqrt(x)` | `inverseSqrt(x)` | `inverse_sqrt(x)` |
  | `a % b` | `a % b` | `rem(a, b)` |
  | `a ^ b`, `~a` | `a ^ b`, `~a` | `bxor(a, b)`, `bnot(a)` |
  | `lessThan(a, b)`, `equal(a, b)` | `a < b`, `a == b` | `a < b`, `equal(a, b)` |
  | `x += 1` in a loop | `x += 1` in a loop | `reduce:` or `Enum.reduce_while` |
  | `for (;;)` | `loop` | `Enum.reduce_while(0..99, ...)`, so each loop has an end |

  ## Good to know

  - A module of shaders has only shaders, because `reload/1` compiles it again while the program runs.
  - A shader that divides by 0, reads behind the end of an array or shifts by too many bits gets some number and no error. In Elixir, `run/4` raises at these places, so test there first.
  - `capabilities` of a `%Vole.Shader{}` says what the card must have. `Vole.open/1` turns features on with `features:` and `core:`.
  """
  alias Vole.Shader.{Check, Emit, Host, Read, Reload, Type}

  @enforce_keys [:code, :stage, :capabilities, :entries, :push, :bindings, :buffers, :constants]
  defstruct [:from | @enforce_keys]

  defmacro __using__(_) do
    quote do
      import Vole.Shader, only: [defshader: 2, defshader: 3, defshader: 4, defgpu: 2, defgpup: 2, defgpustruct: 2]
      Module.register_attribute(__MODULE__, :vole_shader, accumulate: true)
      @before_compile Vole.Shader
    end
  end

  @doc "A program for the card: `defshader :vertex, name(parameters), options do ... end`."
  defmacro defshader(stage, head, options \\ [], body \\ []), do: definition(stage, head, options ++ body, false)
  @doc "A function that shaders of each module can call."
  defmacro defgpu(head, body), do: definition(nil, head, body, false)
  @doc "A function that only shaders of its own module can call."
  defmacro defgpup(head, body), do: definition(nil, head, body, true)
  defp definition(stage, head, options, private) do
    {body, options} = Keyword.pop(options, :do)
    quote do
      Vole.Shader.define(unquote(stage), unquote(Macro.escape({head, options, body}, unquote: true)), unquote(private), __ENV__)
    end
  end

  @doc "A struct with one layout for Elixir and for the card: `defgpustruct Name, field: type`."
  defmacro defgpustruct(name, fields) do
    quote do
      # The attributes belong to the outer module, and the aliases to the new one.
      fields = Vole.Shader.attributes(unquote(Macro.escape(fields, unquote: true)), __MODULE__)
      # A module without docs has structs without docs.
      doc = if(match?({_, false}, Module.get_attribute(__MODULE__, :moduledoc)), do: false, else: "A struct for the card.")
      defmodule unquote(name) do
        @moduledoc doc
        Vole.Shader.struct(fields, __ENV__)
      end
    end
  end

  @doc false
  def attributes(ast, module), do: Macro.prewalk(ast, fn {:@, _, [{name, _, c}]} when is_atom(c) -> Module.get_attribute(module, name); a -> a end)
  @doc false
  def struct(ast, env) do
    fields = Type.parse_fields(ast, env)
    value = Macro.var(:value, __MODULE__)
    used = for {:struct, m} <- structs(for({_, t, _} <- fields, do: t)), m != env.module, do: m
    Code.eval_quoted(quote do
      unquote_splicing(calls(used))
      defstruct unquote(Macro.escape(for {name, t, _} <- fields, do: {name, Type.zero(t)}))
      @doc false
      def __shader__(:kind), do: :struct
      def __shader__(:fields), do: unquote(Macro.escape(fields))
      def __shader__(:slots), do: unquote(Macro.escape(Type.slots(fields)))
      def __shader__(:source), do: unquote(Macro.escape(Reload.source(env.file, used)))
      @doc false
      def __shader__(:pack, unquote(value)), do: unquote(Type.pack_code(fields, value))
    end, [], env)
  end
  # The structs that stand in a type. One behind an address has no part in the layout, but shaders need it too.
  defp structs(ts) when is_list(ts), do: ts |> Enum.flat_map(&structs/1) |> Enum.uniq()
  defp structs({:struct, _} = t), do: [t]
  defp structs({:address, t, _}), do: structs(t)
  defp structs({:array, t, _}), do: structs(t)
  defp structs(_), do: []
  # Mix sees that a module needs another one to compile only when the body of the module calls it.
  defp calls(modules), do: for(m <- modules, do: quote(do: unquote(m).__shader__(:kind)))

  @doc false
  def define(stage, {head, options, body}, private, env) do
    {head, guard} = case head do {:when, _, [h, g]} -> {h, g}; h -> {h, nil} end
    {name, m, params} = head
    params = if is_list(params), do: params, else: []
    ready = &Check.prepare(&1, env)
    first = not Enum.any?(Module.get_attribute(env.module, :vole_shader), &(&1.name == name and arity(&1) == length(params)))
    clause = {Enum.map(params, ready), guard && ready.(guard), ready.(body)}
    Module.put_attribute(env.module, :vole_shader, %{module: env.module, name: name, file: env.file, line: m[:line] || env.line, private: private, stage: stage, options: ready.(options), clauses: [clause]})
    cond do
      not first or private -> :ok
      stage -> Code.eval_quoted(quote(do: def(unquote(name)(), do: __shader__({:shader, unquote(name)}))), [], env)
      true ->
        args = for {p, i} <- Enum.with_index(params), do: argument(p, i)
        Code.eval_quoted(quote(do: def(unquote(name)(unquote_splicing(args)), do: Vole.Shader.Host.call(__MODULE__, unquote(name), unquote(args)))), [], env)
    end
  end
  defp arity(%{clauses: [{params, _, _} | _]}), do: length(params)
  # The names in the docs are those of the code.
  defp argument({:"::", _, [p, _]}, i), do: argument(p, i)
  defp argument({name, _, c}, _) when is_atom(name) and is_atom(c) and name != :_, do: Macro.var(name, nil)
  defp argument(_, i), do: Macro.var(:"argument#{i + 1}", nil)

  defmacro __before_compile__(env) do
    {functions, shaders} = Module.get_attribute(env.module, :vole_shader) |> Enum.reverse() |> Enum.split_with(&(&1.stage == nil))
    own = functions |> Enum.chunk_by(&{&1.name, arity(&1)}) |> Enum.map(fn [d | _] = all -> {{d.name, arity(d)}, %{d | clauses: Enum.flat_map(all, & &1.clauses)}} end)
    for {{key, _}, i} <- Enum.with_index(own), List.keymember?(Enum.take(own, i), key, 0), do: wrong(own, key, "the clauses of #{elem(key, 0)}/#{elem(key, 1)} do not stand together")
    own = Map.new(own)
    for {_, d} <- own, types = Check.named_types(d), do: Check.function(d, own, types)
    built = for d <- shaders do
      is_map_key(own, {d.name, 0}) or Enum.count(shaders, &(&1.name == d.name)) > 1 and raise(CompileError, file: d.file, line: d.line, description: "there are two definitions of #{d.name}")
      {program, shader} = try do
        program = Check.shader(d, own)
        {program, %{new(Emit.build(program)) | from: {env.module, d.name}}}
      rescue
        # A type with no layout shows only when the shader needs its bytes.
        e in ArgumentError -> reraise(CompileError, [file: d.file, line: d.line, description: e.message], __STACKTRACE__)
      end
      {d.name, shader, program}
    end
    # A module that is only imported counts too: a function that it does not have now can be there after a change.
    imported = for {m, _} <- env.functions, Check.shader?(m), do: m
    used = Enum.uniq(imported ++ Check.uses(for d <- functions ++ shaders, do: [d.options | Enum.map(d.clauses, &Tuple.to_list/1)])) -- [env.module]
    quote do
      unquote_splicing(calls(used))
      @doc false
      def __shader__(:kind), do: :module
      def __shader__(:shaders), do: unquote(for {name, _, _} <- built, do: name)
      def __shader__(:functions), do: unquote(Macro.escape(own))
      def __shader__(:source), do: unquote(Macro.escape(Reload.source(env.file, used)))
      unquote_splicing(for {name, shader, _} <- built, do: quote(do: def(__shader__({:shader, unquote(name)}), do: unquote(Macro.escape(shader)))))
      unquote_splicing(for {name, _, program} <- built, do: quote(do: def(__shader__({:program, unquote(name)}), do: unquote(Macro.escape(program)))))
    end
  end
  defp wrong(own, key, text), do: with({_, d} <- List.keyfind(own, key, 0), do: raise(CompileError, file: d.file, line: d.line, description: text))

  @doc """
  The shader of finished SPIR-V, for example of glslang: `Vole.Shader.new(File.read!("sum.comp.spv"))`. A `defshader` gives the same struct.

  - `code`: the SPIR-V
  - `from`: `{module, name}` of a `defshader`, and nil for other SPIR-V
  - `stage`: the stage of the first entry point, for example `:compute`
  - `entries`: `[%{name: "main", stage: :compute, size: {8, 8, 1}}]`. `size` is the size of the group, and nil for other stages
  - `push`: nil, or `%{size: 16, type: type}` with the size of the push constants in bytes
  - `bindings`: `[%{set: 0, binding: 1, name: "color", kind: :VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, count: 1, type: type}]`. `count` is nil for a list with no fixed length
  - `buffers`: `%{"Name" => type}`, what the addresses point to
  - `constants`: `[%{id: 0, name: "n", type: :u32, default: 8}]`, the specialization constants
  - `capabilities`: `[:Shader, :Int64]`, what the card must have

  A type is an atom like `:f32`, or `{:vec, :f32, 3}`, `{:array, type, length, step}`, `{:mat, :f32, columns, rows, step}`, `{:struct, name, [{field, offset, type}]}`, `{:address, name}` with a name of `buffers`,
  `{:texture, :"2d", :f32}`, `{:image, :"2d", :rgba8}`, `:sampler` or `:scene`. Offsets and steps are in bytes, and the length is nil for an array with no end.
  An image without a format has the number that a shader sees. A name is an empty string when the compiler left it out, and a key of `buffers` then is `"#12"`. The numbers of the inputs and outputs are not here.
  """
  def new(code) when is_binary(code), do: struct!(__MODULE__, Map.put(Read.read(code), :code, code))

  @doc """
  Runs one invocation of a vertex, fragment or compute shader in Elixir, and gives its result. It is for tests.

  `args` has one value for each parameter: a struct for `push(...)` and for the input of a stage, a number for `constant(...)` (`nil` for its default), and `nil` for `shared(...)`.
  `values` are the values that the card gives: `[vertex_index: 2]`, or `[global_id: {5, 0, 0}]`. A shader that ends with `discard()` gives `:discard`.

      list = Vole.Shader.memory(<<1.0::float-little-32, 2.0::float-little-32>>)
      Vole.Shader.run(Double, :all, [%Double.Push{list: list}], global_id: {1, 0, 0})
      Vole.Shader.memory(list, 8)
  """
  def run(module, name, args, values \\ []), do: Host.run(module.__shader__({:program, name}), args, values)
  @doc """
  Looks at the files of a module of shaders, or of a list of them, and compiles again what changed. The files of the modules that they use count too.

  - `:unchanged`: no file is new
  - `{:ok, [{module, name}]}`: the shaders that have new code now, from each module that was compiled. The list is empty when only a comment changed
  - `{:error, text}`: a mistake with its file and line. The shaders from before stay, and the next call tries again

  A scene of `Vole.Card` that shows takes the new shaders at once, without a stop, and this function returns when it has them. Its shaders must come from a `defshader`: `Triangle.paint()`, and not `Triangle.paint().code`.
  When the new shader has other types in `push(...)`, or in a buffer that it reads, the values of the scene do not fit any more. Then `{:error, text}` says so, the scene goes on as it was, and `Vole.scene/2` with new values takes the new shaders.

  It sees modules of this language only, not a module with your own macros. The compiled files on the disk stay as they are, and Mix makes them again at the next start.
  A module that is compiled two times ends each process that still runs its first code, so let a module of shaders have only shaders.
  """
  def reload(modules) do
    case Reload.reload(List.wrap(modules)) do
      {:error, _} = error -> error
      # After an error of the scene the files are not new any more, so the scene looks each time.
      answer -> with(:ok <- Vole.renew(), do: answer)
    end
  end

  @doc "Puts bytes in the memory of this process, and gives the address for `run/4` and for functions of `defgpu`."
  defdelegate memory(bytes), to: Host
  @doc "The bytes at an address of `memory/1`."
  defdelegate memory(address, size), to: Host

  @doc "The bytes of a struct of `defgpustruct`, or of a list of them, as the card reads them."
  def pack(%m{} = value), do: m.__shader__(:pack, value)
  def pack(list) when is_list(list), do: for(v <- list, into: <<>>, do: pack(v))
  @doc "The value of bytes that the card wrote, for a struct of `defgpustruct`."
  def unpack(module, bytes), do: Type.unpack({:struct, module}, bytes)
  @doc "The size of a struct of `defgpustruct` in bytes, also in an array."
  def size(module), do: Type.size({:struct, module})
end

defmodule Vole.Shader.Hit do
  @moduledoc """
  What a ray of `ray_query` hit. `kind` is 0 for nothing and 1 for a triangle, and without a hit all else is 0.
  `instance` is the place of the instance in the scene, and `front` says that the triangle shows its front.
  """
  # `front` is a bool, which has no place in memory, so `defgpustruct` cannot make this struct.
  @fields [kind: :u32, distance: :f32, instance: :u32, primitive: :u32, geometry: :u32, barycentrics: {:vec, :f32, 2}, front: :bool]
  defstruct for {name, t} <- @fields, do: {name, Vole.Shader.Type.zero(t)}
  @doc false
  def __shader__(:kind), do: :struct
  def __shader__(:source), do: %{md5: nil, uses: [], version: ""}
  def __shader__(:fields), do: unquote(Macro.escape(for {name, t} <- @fields, do: {name, t, []}))
  def __shader__(:slots), do: nil
end
