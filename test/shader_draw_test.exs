# This file also runs without mix, and a second start changes nothing.
ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)
Code.require_file("support/card.ex", __DIR__)
Code.require_file("support/shader_examples.ex", __DIR__)
Code.require_file("support/shader_groups.ex", __DIR__)

defmodule ShaderDrawTest do
  # Shaders of the language draw small pictures, and the images are read back. The right colors are written by hand, or the same shader gives them in Elixir.
  # The pictures of the four examples are in `Vole.TestSetup.out`.
  use ExUnit.Case
  import Vole.TestCard
  alias Vole.{Shader, Vk}
  alias Vole.Vk.{Call, Door}
  @moduletag skip: Vole.TestSetup.skip()

  # The formats here, with the bytes of a texel.
  @sizes %{VK_FORMAT_R8G8B8A8_UNORM: 4, VK_FORMAT_R8G8B8A8_UINT: 4, VK_FORMAT_R8G8B8A8_SINT: 4, VK_FORMAT_R32_UINT: 4, VK_FORMAT_R32_SINT: 4, VK_FORMAT_R32_SFLOAT: 4, VK_FORMAT_D32_SFLOAT: 4,
           VK_FORMAT_R16G16B16A16_SFLOAT: 8, VK_FORMAT_R32G32B32A32_SFLOAT: 16}
  @half :VK_FORMAT_R16G16B16A16_SFLOAT
  @color :VK_FORMAT_R8G8B8A8_UNORM

  setup_all do
    %{keeper: keeper, instance: instance, card: card, theirs: theirs} = start()
    # What the card has of these, with the features. The buffers of `Vole.TestCard` can hold parts for rays, so a card with rays needs those, and mesh shaders can need the shading rate.
    has = for {e, s} <- [VK_EXT_mesh_shader: :VkPhysicalDeviceMeshShaderFeaturesEXT, VK_KHR_fragment_shading_rate: :VkPhysicalDeviceFragmentShadingRateFeaturesKHR, VK_KHR_deferred_host_operations: nil,
      VK_KHR_acceleration_structure: :VkPhysicalDeviceAccelerationStructureFeaturesKHR, VK_KHR_ray_tracing_pipeline: :VkPhysicalDeviceRayTracingPipelineFeaturesKHR, VK_KHR_fragment_shader_barycentric: :VkPhysicalDeviceFragmentShaderBarycentricFeaturesKHR], to_string(e) in theirs, do: {to_string(e), s}
    device = device(card, for({e, _} <- has, do: e), for({_, s} when s != nil <- has, do: s) ++ for(v <- 11..14, do: :"VkPhysicalDeviceVulkan#{v}Features"), [0])
    Call.bind(instance, device)
    {nil, [queue]} = Vk.vkGetDeviceQueue(device, 0, 0, :out)
    {nil, [memory]} = Vk.vkGetPhysicalDeviceMemoryProperties(card, :out)
    {nil, [%{pNext: [{_, %{subgroupSize: lanes}}]}]} = Vk.vkGetPhysicalDeviceProperties2(card, {:one, %{pNext: [{:VkPhysicalDeviceVulkan11Properties, %{}}]}})
    %{device: device, queue: queue, types: memory.memoryTypes, keeper: keeper, lanes: lanes}
  end

  # The layer must be silent after each test, and after the start.
  setup c do
    on_exit(fn -> assert elem(kept(c.keeper), 0) == [] end)
  end

  # --- the four examples ---

  test "the triangle has the mix of its three colors", c do
    [pixels] = draw(c, [Triangle.corner(), Triangle.paint()])
    save("triangle.png", pixels)
    corners = for i <- 0..2, do: Shader.run(Triangle, :corner, [], vertex_index: i)
    # Elixir finds the part of each corner in the middle of a pixel, and runs the fragment shader with the mix.
    [{ax, ay}, {bx, by}, {cx, cy}] = for %{position: {x, y, _, _}} <- corners, do: {x, y}
    area = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
    right = fn px, py ->
      {x, y} = {(px + 0.5) / 32 - 1, (py + 0.5) / 32 - 1}
      b = ((x - ax) * (cy - ay) - (y - ay) * (cx - ax)) / area
      g = ((bx - ax) * (y - ay) - (by - ay) * (x - ax)) / area
      parts = [1 - b - g, b, g]
      cond do
        # The rule for a pixel on an edge is not tested.
        Enum.any?(parts, &(abs(&1) < 0.001)) -> nil
        Enum.any?(parts, &(&1 < 0)) -> {0, 0, 0, 0}
        true -> Shader.run(Triangle, :paint, [%Triangle.Corner{color: mixed(parts, for(k <- corners, do: k.color))}])
      end
    end
    assert wrong(pixels, right) == []
    assert Enum.count(for(y <- 0..63, x <- 0..63, do: right.(x, y)), &(&1 not in [nil, {0, 0, 0, 0}])) in 450..550
  end
  defp mixed(parts, colors), do: (for i <- 0..2, do: Enum.sum(for {p, k} <- Enum.zip(parts, colors), do: p * elem(k, i))) |> List.to_tuple()

  test "two sprites show their own pictures, four texels each", c do
    texels = [{1.0, 0.0, 0.0, 1.0}, {0.0, 1.0, 0.0, 1.0}, {0.0, 0.0, 1.0, 1.0}, {1.0, 1.0, 1.0, 1.0}]
    other = [{1.0, 1.0, 0.0, 1.0}, {0.0, 1.0, 1.0, 1.0}, {1.0, 0.0, 1.0, 1.0}, {0.0, 0.0, 0.0, 1.0}]
    images = for list <- [texels, other], do: image(c, "2D", @half, {2, 2}, texel: fn {x, y, _}, _, _ -> half(Enum.at(list, y * 2 + x)) end)
    sprites = [%Picture.Sprite{place: {8, 8, 32, 16}, tint: {1, 1, 1, 1}, image: 1}, %Picture.Sprite{place: {40, 32, 16, 24}, tint: {0.5, 1, 0.5, 1}, image: 0}]
    push = %Picture.Push{sprites: buffer(c, Shader.pack(sprites)).address, size: {64, 64}, smooth: 0}
    [pixels] = draw(c, [Picture.corner(), Picture.paint()], push: push, textures: images, samplers: [sampler(c, :NEAREST)], strip: true, count: [4, 2, 0, 0])
    save("picture.png", pixels)
    right = fn
      x, y when x in 8..39 and y in 8..23 -> Enum.at(other, div(y - 8, 8) * 2 + div(x - 8, 16))
      x, y when x in 40..55 and y in 32..55 -> Enum.at(texels, div(y - 32, 12) * 2 + div(x - 40, 8)) |> then(fn {r, g, b, a} -> {r * 0.5, g, b * 0.5, a} end)
      _, _ -> {0, 0, 0, 0}
    end
    assert wrong(pixels, right) == []
  end

  test "particles that a compute shader moved are round points", c do
    list = [%Particles.Particle{place: {-0.75, 0.5}, speed: {1.0, -1.0}}, %Particles.Particle{place: {0.25, -0.25}, speed: {0.5, 1.5}}, %Particles.Particle{place: {-0.5, -0.5}, speed: {1.0, 1.0}}]
    particles = buffer(c, Shader.pack(list))
    push = %Particles.Push{particles: particles.address, count: 2, step: 0.5}
    compute(c, Particles.move(), push)
    [pixels] = draw(c, [Stages.dot(), Stages.round_dot()], push: push, points: true)
    save("particles.png", pixels)
    # Three round points of 8 pixels. The first two moved, and the count stops before the third.
    places = for {x, y} <- [{-0.25, 0.0}, {0.5, 0.5}, {-0.5, -0.5}], do: {(x + 1) * 32 - 4, (y + 1) * 32 - 4}
    right = fn x, y ->
      Enum.find_value(places, {0, 0, 0, 0}, fn {left, top} ->
        {u, v} = {(x + 0.5 - left) / 8, (y + 0.5 - top) / 8}
        if (u - 0.5) ** 2 + (v - 0.5) ** 2 < 0.25, do: {u, v, 1, 1}
      end)
    end
    assert wrong(pixels, right) == []
  end

  test "a ball in the fog is the same picture as in Elixir", c do
    push = %Balls.Push{size: {64, 64}}
    [pixels] = draw(c, [Balls.all(), Balls.near()], push: push)
    save("balls.png", pixels)
    assert wrong(pixels, fn x, y -> Shader.run(Balls, :near, [push], frag_coord: {x + 0.5, y + 0.5, 0.0, 1.0}) end) == []
    # The ball in the middle is not the color of the fog.
    assert {r, _, b, 255} = pixel(pixels, 32, 32)
    assert r - b > 100 and pixel(pixels, 2, 2) == {204, 204, 204, 255}
  end

  # --- images ---

  # A texel of each image has its place in it, so each answer shows which texel the shader took.
  defp images(c) do
    place = fn {x, y, z}, layer, level -> half({x, y, z + layer + 10 * level, 1}) end
    face = fn _, layer, _ -> half({rem(layer, 6), div(layer, 6), 0, 1}) end
    depth = fn d -> fn at, layer, _ -> <<d.(at, layer)::float-little-32>> end end
    textures = [
      color: image(c, "2D", @half, {16, 16}, texel: place, levels: 2), volume: image(c, "3D", @half, {8, 8, 4}, texel: place), sky: image(c, "CUBE", @half, {4, 4}, texel: face, layers: 6),
      sheets: image(c, "2D_ARRAY", @half, {8, 8}, texel: place, layers: 3), skies: image(c, "CUBE_ARRAY", @half, {4, 4}, texel: face, layers: 18), line: image(c, "1D", @half, {8}, texel: place),
      whole: image(c, "2D", :VK_FORMAT_R8G8B8A8_UINT, {16, 16}, texel: fn {x, y, _}, _, _ -> <<x, y, 3, 4>> end), signed: image(c, "2D", :VK_FORMAT_R8G8B8A8_SINT, {16, 16}, texel: fn {x, _, _}, _, _ -> <<-x, 1, 2, 3>> end),
      many: samples(c), shade: image(c, "2D", :VK_FORMAT_D32_SFLOAT, {16, 16}, texel: depth.(fn {x, _, _}, _ -> x / 16 end)),
      shades: image(c, "2D_ARRAY", :VK_FORMAT_D32_SFLOAT, {4, 4}, texel: depth.(fn _, layer -> layer * 0.4 end), layers: 3),
      dark: image(c, "CUBE_ARRAY", :VK_FORMAT_D32_SFLOAT, {4, 4}, texel: depth.(fn _, layer -> div(layer, 6) * 0.4 end), layers: 18)
    ]
    texel = fn bytes -> fn _, _, _ -> bytes end end
    out = [
      out: image(c, "2D", @color, {8, 8}, texel: texel.(<<0::32>>), write: true), counts: image(c, "2D", :VK_FORMAT_R32_UINT, {8, 8}, texel: texel.(<<100::little-32>>), write: true),
      room: image(c, "3D", @half, {8, 8, 1}, texel: fn {x, y, _}, _, _ -> half({x, y, 0.5, 1}) end, write: true), any: image(c, "2D", :VK_FORMAT_R32G32B32A32_SFLOAT, {8, 8}, texel: texel.(for(v <- [0, 1, 2, 3], into: <<>>, do: <<v::float-little-32>>)), write: true),
      pages: image(c, "2D_ARRAY", :VK_FORMAT_R32_SFLOAT, {8, 8}, texel: texel.(<<0::32>>), layers: 2, write: true), row: image(c, "1D", :VK_FORMAT_R32_SINT, {8}, texel: texel.(<<0::32>>), write: true)
    ]
    samplers = [near: sampler(c, :NEAREST), smooth: sampler(c, :LINEAR), nearer: sampler(c, :NEAREST, %{compareEnable: true, compareOp: :VK_COMPARE_OP_LESS_OR_EQUAL})]
    seen = buffer(c, 11 * 16)
    push = struct!(Images.Push, [{:seen, seen.address} | for(list <- [textures, out, samplers], {{name, _}, i} <- Enum.with_index(list), do: {name, i})])
    %{seen: seen, out: out, options: [push: push, textures: Keyword.values(textures), samplers: Keyword.values(samplers), images: Keyword.values(out)]}
  end
  # A picture with 4 samples in each pixel. Sample 2 has the number 2 in each color.
  defp samples(c) do
    target = target(c, @half, {8, 8}, 4)
    pass(c, [Balls.all(), Stages.samples()], {8, 8}, [target], [])
    target
  end
  defp seen(i, n), do: for(<<a::float-little-32, b::float-little-32, c::float-little-32, d::float-little-32 <- Door.peek(i.seen.at, n * 16)>>, do: {a, b, c, d})

  @tag skip: Vole.TestSetup.skip(["imageCubeArray"])
  test "a sample takes its texel, its level and its layer", c do
    i = images(c)
    [pixels] = draw(c, [Balls.all(), Images.sampled()], [size: {16, 16}] ++ i.options)
    # The pixel 5, 5 looks at the texel 5, 5 of 16. That is 2.25, 2.25 in an image of 8.
    right = [{5, 5, 0, 1}, {3.625, 3.625, 5, 1}, {2.25, 2.25, 10, 1}, {6, 4, 0, 1}, {2.25, 2.25, 1.5, 1}, {4, 0, 0, 1}, {2.25, 2.25, 2, 1}, {2.25, 0, 0, 1}, {4, 2, 0, 1}, {5, 5, 3, 4}, {0, 1, 0, 1}]
    assert Enum.reject(Enum.zip(right, seen(i, 11)), fn {a, b} -> close(a, b, 0.02) end) == []
    assert wrong(pixels, fn x, y -> {x / 255, y / 255, 0, 1 / 255} end, 16) == []
  end

  @tag skip: Vole.TestSetup.skip(["imageCubeArray"])
  test "gather takes one number of four texels", c do
    i = images(c)
    draw(c, [Balls.all(), Images.gathered()], [size: {16, 16}] ++ i.options)
    # The texels are 5 and 6 in each direction. The order starts at the bottom left and goes around over the bottom right.
    assert seen(i, 5) == [{5.0, 6.0, 6.0, 5.0}, {7.0, 7.0, 6.0, 6.0}, {0.0, 1.0, 1.0, 0.0}, {-5.0, -6.0, -6.0, -5.0}, {4.0, 4.0, 4.0, 4.0}]
  end

  @tag skip: Vole.TestSetup.skip(["imageCubeArray", "shaderStorageImageReadWithoutFormat"])
  test "a compute shader reads and writes texels", c do
    i = images(c)
    compute(c, Images.texels(), i.options[:push], i.options)
    all = for y <- 0..7, x <- 0..7, do: {x, y}
    # color, its level 1, sample 2, volume, layer 1 of the sheets, and the line.
    assert wrong(read(c, i.out[:out]), fn x, y -> {(5 * x + 2) / 255, (4 * y + 2) / 255, (10 + 2 + 1) / 255, 7 / 255} end, 8) == []
    assert read(c, i.out[:counts]) == for({x, _} <- all, into: <<>>, do: <<100 + x::little-32>>)
    assert read(c, i.out[:room]) == for({x, y} <- all, into: <<>>, do: half({x * 2, y * 2, 1, 2}))
    assert read(c, i.out[:any]) == for(_ <- all, v <- 1..4, into: <<>>, do: <<v::float-little-32>>)
    assert read(c, i.out[:pages]) == for(v <- [0, 0.5], _ <- all, into: <<>>, do: <<v::float-little-32>>)
    assert read(c, i.out[:row]) == for(x <- 0..7, into: <<>>, do: <<-x::little-32>>)
    # The atomics of the language count in an image too.
    compute(c, Stages.counted(), <<1::little-32>>, i.options)
    assert read(c, i.out[:counts]) == for({x, y} <- all, into: <<>>, do: <<100 + x + if({x, y} == {0, 0}, do: 1, else: 0)::little-32>>)
  end

  @tag skip: Vole.TestSetup.skip(["imageCubeArray"])
  test "an image tells its size", c do
    i = images(c)
    compute(c, Images.sizes(), i.options[:push], i.options)
    assert seen(i, 8) == [{16.0, 16.0, 8.0, 8.0}, {8.0, 8.0, 4.0, 1.0}, {4.0, 4.0, 2.0, 8.0}, {8.0, 8.0, 3.0, 8.0}, {4.0, 4.0, 3.0, 8.0}, {8.0, 8.0, 8.0, 8.0}, {8.0, 8.0, 1.0, 0.0}, {8.0, 8.0, 2.0, 0.0}]
  end

  # --- the parts of a stage ---

  @tag skip: Vole.TestSetup.skip(~w(shaderOutputLayer shaderOutputViewportIndex multiview sampleRateShading geometryShader shaderClipDistance shaderCullDistance))
  test "corners from a buffer, and what a fragment shader sees and gives", c do
    # A place and two columns. The first corner is not in the triangle, because the draw starts at the second one.
    corners = buffer(c, for({x, y} <- [{9, 9}, {-1, -1}, {3, -1}, {-1, 3}], v <- [x, y, 0.5, 2, 0, 0, 2], into: <<>>, do: <<v::float-little-32>>))
    inputs = %{pVertexBindingDescriptions: [%{binding: 0, stride: 28, inputRate: :VK_VERTEX_INPUT_RATE_VERTEX}],
      pVertexAttributeDescriptions: [%{location: 0, format: :VK_FORMAT_R32G32B32_SFLOAT, offset: 0}, %{location: 1, format: :VK_FORMAT_R32G32_SFLOAT, offset: 12}, %{location: 2, format: :VK_FORMAT_R32G32_SFLOAT, offset: 20}]}
    formats = [:VK_FORMAT_R32G32B32A32_SFLOAT, :VK_FORMAT_R32_UINT, :VK_FORMAT_D32_SFLOAT]
    options = [size: {16, 16}, layers: 2, count: [3, 1, 1, 2], corners: {corners.buffer, inputs}, constants: [{0, <<4::little-32>>}]]
    [colors, numbers, depths] = draw(c, [Stages.corner(), Stages.pixel()], [formats: formats] ++ options)
    # The left half is cut off by the clip distance. The first layer stays empty.
    {first, second} = {for(_ <- 1..256, do: {0.0, 0.0, 0.0, 0.0}), for(y <- 0..15, x <- 0..15, do: seen_at(x, y))}
    found = for <<a::float-little-32, b::float-little-32, g::float-little-32, d::float-little-32 <- colors>>, do: {a, b, g, d}
    assert Enum.reject(Enum.zip(first ++ second, found), fn {a, b} -> close(a, b, 0.001) end) == []
    # The layer, the viewport and the size of a subgroup.
    assert numbers == <<0::size(256 * 32)>> <> for(_ <- 0..15, x <- 0..15, into: <<>>, do: <<if(x < 8, do: 0, else: 2 + c.lanes)::little-32>>)
    assert depths == for(l <- 0..1, _ <- 0..15, x <- 0..15, into: <<>>, do: <<if(l == 1 and x > 7, do: 0.5, else: 1.0)::float-little-32>>)
    # A shader with the tests before it gives no color, and writes the number of the first corner.
    out = buffer(c, 4)
    draw(c, [Stages.corner(), Stages.early()], [formats: [:VK_FORMAT_D32_SFLOAT], push: <<out.address::little-64>>] ++ options)
    assert Door.peek(out.at, 4) == <<1::little-32>>
  end
  defp seen_at(x, _) when x < 8, do: {0.0, 0.0, 0.0, 0.0}
  defp seen_at(x, y) do
    {x, y} = {(x + 0.5) / 8 - 1, (y + 0.5) / 8 - 1}
    # The number of the first corner is 1, the first instance counts two times with 2, and the constant is 4. The slopes to the right, down and both are 1.25, 0.125 and 1.375, each three times.
    {x + 9, y + 9, 9.5, 8.25}
  end

  @tag skip: Vole.TestSetup.skip(["VK_EXT_mesh_shader"])
  test "a mesh shader draws the square that a task shader ordered", c do
    [pixels] = draw(c, [Meshes.choose(), Meshes.square(), Meshes.paint()], count: [1, 1, 1])
    # The two triangles meet in the pixels with 63.
    assert wrong(pixels, fn x, y -> cond do x + y < 63 -> {1, 0, 0, 1}; x + y > 63 -> {0, 1, 0, 1}; true -> nil end end) == []
  end

  @tag skip: Vole.TestSetup.skip(["VK_KHR_fragment_shader_barycentric"])
  test "the parts of the corners are the colors of the triangle", c do
    [pixels] = draw(c, [Triangle.corner(), Stages.parts()])
    [right] = draw(c, [Triangle.corner(), Triangle.paint()])
    assert wrong(pixels, fn x, y -> right |> pixel(x, y) |> Tuple.to_list() |> Enum.map(&(&1 / 255)) |> List.to_tuple() end) == []
  end

  @tag skip: Vole.TestSetup.skip(["VK_EXT_mesh_shader", "VK_KHR_fragment_shader_barycentric"])
  test "mesh shaders draw a line and points", c do
    # Both start in the middle of the picture, between two rows of pixels, so each of the two rows is right.
    seen = fn shader ->
      [pixels] = draw(c, [shader, Stages.parts()], count: [1, 1, 1])
      for y <- 0..63, x <- 0..63, p = pixel(pixels, x, y), p != {0, 0, 0, 0}, do: {x, y, p}
    end
    line = seen.(Meshes.line())
    assert Enum.all?(line, fn {_, y, _} -> y in [31, 32] end)
    assert for(x <- 33..62, do: Enum.count(line, &(elem(&1, 0) == x))) == List.duplicate(1, 30)
    # The part of the second corner grows with x.
    assert for({x, _, p} <- line, x in 33..62, u = (x + 0.5 - 32) / 32, not close({255 * (1 - u), 255 * u, 0, 255}, p, 1.01), do: {x, p}) == []
    dots = seen.(Meshes.dots())
    assert Enum.any?(dots, fn {x, _, _} -> x in [31, 32] end)
    assert for({x, y, p} <- dots, y not in [31, 32] or x not in [31, 32, 63] or p != {255, 0, 0, 255}, do: {x, y, p}) == []
  end

  # --- the small things that the tests share ---

  defp close(a, b, far), do: Enum.all?(Enum.zip(Tuple.to_list(a), Tuple.to_list(b)), fn {a, b} -> abs(a - b) <= far end)
  defp half(t), do: for(v <- Tuple.to_list(t), into: <<>>, do: <<v::float-little-16>>)
  defp pixel(pixels, x, y, w \\ 64), do: (with <<r, g, b, a>> <- binary_part(pixels, (y * w + x) * 4, 4), do: {r, g, b, a})
  # The first pixels that differ from `right` by more than one step of 255. `right` gives nil for a pixel that can be both.
  defp wrong(pixels, right, w \\ 64) do
    bad = for y <- 0..(div(byte_size(pixels), w * 4) - 1), x <- 0..(w - 1), want = right.(x, y), found = pixel(pixels, x, y, w),
      not close(want |> Tuple.to_list() |> Enum.map(&(&1 * 255)) |> List.to_tuple(), found, 1.01), do: {{x, y}, want, found}
    Enum.take(bad, 5)
  end
  defp save(name, pixels), do: Vole.Png.write(Vole.TestSetup.out(name), 64, pixels)

  defp sampler(c, filter, more \\ %{}) do
    mode = :VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE
    {:VK_SUCCESS, [sampler]} = Vk.vkCreateSampler(c.device, Map.merge(%{magFilter: :"VK_FILTER_#{filter}", minFilter: :"VK_FILTER_#{filter}", mipmapMode: :"VK_SAMPLER_MIPMAP_MODE_#{filter}",
      addressModeU: mode, addressModeV: mode, addressModeW: mode, maxLod: 8.0}, more), nil, :out)
    sampler
  end

  # An image with a view of all of it. It stays in the layout GENERAL.
  defp make(c, shape, format, size, usage, levels, layers, samples) do
    extent = Enum.zip([:width, :height, :depth], Tuple.to_list(size)) |> Enum.into(%{height: 1, depth: 1})
    {:VK_SUCCESS, [image]} = Vk.vkCreateImage(c.device, %{imageType: :"VK_IMAGE_TYPE_#{String.replace(String.slice(shape, 0, 2), "CU", "2D")}", format: format, extent: extent, mipLevels: levels, arrayLayers: layers,
      samples: :"VK_SAMPLE_COUNT_#{samples}_BIT", usage: usage, flags: if(shape =~ "CUBE", do: :VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT, else: 0)}, nil, :out)
    {nil, [need]} = Vk.vkGetImageMemoryRequirements(c.device, image, :out)
    {:VK_SUCCESS, []} = Vk.vkBindImageMemory(c.device, image, memory(c, need, [:VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT]), 0)
    aspect = if format == :VK_FORMAT_D32_SFLOAT, do: :VK_IMAGE_ASPECT_DEPTH_BIT, else: :VK_IMAGE_ASPECT_COLOR_BIT
    range = %{aspectMask: aspect, levelCount: levels, layerCount: layers}
    {:VK_SUCCESS, [view]} = Vk.vkCreateImageView(c.device, %{image: image, viewType: :"VK_IMAGE_VIEW_TYPE_#{shape}", format: format, subresourceRange: range}, nil, :out)
    once(c, fn l -> play(c, [{:vkCmdPipelineBarrier2, [l, %{pImageMemoryBarriers: [%{newLayout: :VK_IMAGE_LAYOUT_GENERAL, image: image, subresourceRange: range}]}]}]) end)
    %{image: image, view: view, format: format, extent: extent, layers: layers, aspect: aspect, samples: samples}
  end

  # An image for shaders. `texel.({x, y, z}, layer, level)` gives the bytes of a texel. With `write: true` a shader writes it, and without it a shader samples it.
  defp image(c, shape, format, size, options) do
    {levels, layers} = {options[:levels] || 1, options[:layers] || 1}
    usage = if options[:write], do: [:VK_IMAGE_USAGE_STORAGE_BIT, :VK_IMAGE_USAGE_TRANSFER_SRC_BIT], else: [:VK_IMAGE_USAGE_SAMPLED_BIT]
    i = make(c, shape, format, size, [:VK_IMAGE_USAGE_TRANSFER_DST_BIT | usage], levels, layers, 1)
    for level <- 0..(levels - 1) do
      extent = Map.new(i.extent, fn {k, v} -> {k, max(div(v, 2 ** level), 1)} end)
      b = buffer(c, for(layer <- 0..(layers - 1), z <- 0..(extent.depth - 1), y <- 0..(extent.height - 1), x <- 0..(extent.width - 1), into: <<>>, do: options[:texel].({x, y, z}, layer, level)))
      once(c, fn l -> play(c, [{:vkCmdCopyBufferToImage, [l, b.buffer, i.image, :VK_IMAGE_LAYOUT_GENERAL, 1, [%{imageSubresource: %{aspectMask: i.aspect, mipLevel: level, layerCount: layers}, imageExtent: extent}]]}]) end)
    end
    i
  end

  # An image to draw into. One with more samples can only be sampled, and the others can only be read.
  defp target(c, format, size, samples, layers \\ 1) do
    draw = if format == :VK_FORMAT_D32_SFLOAT, do: :VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT, else: :VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT
    make(c, if(layers > 1, do: "2D_ARRAY", else: "2D"), format, size, [draw, if(samples > 1, do: :VK_IMAGE_USAGE_SAMPLED_BIT, else: :VK_IMAGE_USAGE_TRANSFER_SRC_BIT)], 1, layers, samples)
  end

  # The bytes of level 0 with all layers.
  defp read(c, i) do
    size = i.extent.width * i.extent.height * i.extent.depth * i.layers * @sizes[i.format]
    b = buffer(c, size)
    once(c, fn l -> play(c, [{:vkCmdCopyImageToBuffer, [l, i.image, :VK_IMAGE_LAYOUT_GENERAL, b.buffer, 1, [%{imageSubresource: %{aspectMask: i.aspect, layerCount: i.layers}, imageExtent: i.extent}]]}]) end)
    Door.peek(b.at, size)
  end

  # Draws with a vertex and a fragment shader, or with task, mesh and fragment, and gives the bytes of each target. Options: `formats`, `size`, `layers` and those of `pass`.
  defp draw(c, shaders, options \\ []) do
    size = options[:size] || {64, 64}
    targets = for f <- options[:formats] || [@color], do: target(c, f, size, 1, options[:layers] || 1)
    pass(c, shaders, size, targets, options)
    for t <- targets, do: read(c, t)
  end

  @stages %{vertex: :VK_SHADER_STAGE_VERTEX_BIT, fragment: :VK_SHADER_STAGE_FRAGMENT_BIT, compute: :VK_SHADER_STAGE_COMPUTE_BIT, task: :VK_SHADER_STAGE_TASK_BIT_EXT, mesh: :VK_SHADER_STAGE_MESH_BIT_EXT}
  # Options: `push`, `textures`, `samplers`, `images`, `count` (the numbers of the draw call), `points`, `strip`, `corners` and `constants` of the first shader.
  defp pass(c, [first | _] = shaders, {w, h}, targets, options) do
    {depth, colors} = Enum.split_with(targets, &(&1.format == :VK_FORMAT_D32_SFLOAT))
    [%{layers: layers, samples: samples} | _] = targets
    {layout, set} = layout(c, options)
    area = %{extent: %{width: w, height: h}}
    {topology, count} = cond do options[:points] -> {:POINT_LIST, 3}; options[:strip] -> {:TRIANGLE_STRIP, 4}; true -> {:TRIANGLE_LIST, 3} end
    {:VK_SUCCESS, [[pipeline]]} = Vk.vkCreateGraphicsPipelines(c.device, 0, 1, [%{
      pNext: [{:VkPipelineRenderingCreateInfo, %{pColorAttachmentFormats: Enum.map(colors, & &1.format), depthAttachmentFormat: if(depth != [], do: :VK_FORMAT_D32_SFLOAT, else: 0)}}],
      pStages: for(s <- shaders, do: stage(s, if(s == first, do: options[:constants] || [], else: []))),
      pVertexInputState: (with {_, inputs} <- options[:corners], do: inputs, else: (_ -> %{})),
      pInputAssemblyState: %{topology: :"VK_PRIMITIVE_TOPOLOGY_#{topology}"},
      # A shader can choose one of two viewports.
      pViewportState: %{pViewports: for(_ <- 1..layers, do: %{width: w, height: h, maxDepth: 1}), pScissors: for(_ <- 1..layers, do: area)},
      pRasterizationState: %{lineWidth: 1},
      pMultisampleState: %{rasterizationSamples: :"VK_SAMPLE_COUNT_#{samples}_BIT"},
      pDepthStencilState: %{depthTestEnable: depth != [], depthWriteEnable: depth != [], depthCompareOp: :VK_COMPARE_OP_LESS},
      pColorBlendState: %{pAttachments: for(_ <- colors, do: %{colorWriteMask: 15})},
      layout: layout}], nil, {:out, 1})
    attachment = fn t, clear -> %{imageView: t.view, imageLayout: :VK_IMAGE_LAYOUT_GENERAL, loadOp: :VK_ATTACHMENT_LOAD_OP_CLEAR, storeOp: :VK_ATTACHMENT_STORE_OP_STORE, clearValue: clear} end
    rendering = %{renderArea: area, layerCount: layers, pColorAttachments: for(t <- colors, do: attachment.(t, %{color: %{float32: [0, 0, 0, 0]}}))}
    rendering = case depth do [t] -> Map.put(rendering, :pDepthAttachment, attachment.(t, %{depthStencil: %{depth: 1.0}})); [] -> rendering end
    once(c, fn l ->
      play(c, [{:vkCmdBeginRendering, [l, rendering]}] ++ bind(l, :VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline, layout, set, options) ++
        (with {buffer, _} <- options[:corners], do: [{:vkCmdBindVertexBuffers, [l, 0, 1, [buffer], [0]]}], else: (_ -> [])) ++
        [{if(first.stage == :vertex, do: :vkCmdDraw, else: :vkCmdDrawMeshTasksEXT), [l | options[:count] || [count, 1, 0, 0]]}, {:vkCmdEndRendering, [l]}])
    end)
  end

  # Runs one group of a compute shader.
  defp compute(c, shader, push, options \\ []) do
    options = Keyword.put(options, :push, push)
    {layout, set} = layout(c, options)
    {:VK_SUCCESS, [[pipeline]]} = Vk.vkCreateComputePipelines(c.device, 0, 1, [%{stage: stage(shader, []), layout: layout}], nil, {:out, 1})
    once(c, fn l -> play(c, bind(l, :VK_PIPELINE_BIND_POINT_COMPUTE, pipeline, layout, set, options) ++ [{:vkCmdDispatch, [l, 1, 1, 1]}]) end)
  end

  defp stage(shader, constants) do
    entries = for {id, v} <- constants, do: %{constantID: id, size: byte_size(v)}
    %{stage: @stages[shader.stage], pName: "main", pNext: [{:VkShaderModuleCreateInfo, %{pCode: shader.code}}], pSpecializationInfo: if(entries != [], do: %{pMapEntries: entries, pData: Enum.map_join(constants, &elem(&1, 1))})}
  end

  # The set that the language wants: binding 0 has the images to sample, 1 the samplers, and 2 the images to write.
  defp layout(c, options) do
    set = for {type, i, list} <- [{:SAMPLED_IMAGE, 0, options[:textures]}, {:SAMPLER, 1, options[:samplers]}, {:STORAGE_IMAGE, 2, options[:images]}], list not in [nil, []], do: {:"VK_DESCRIPTOR_TYPE_#{type}", i, list}
    {:VK_SUCCESS, [table]} = Vk.vkCreateDescriptorSetLayout(c.device, %{flags: :VK_DESCRIPTOR_SET_LAYOUT_CREATE_PUSH_DESCRIPTOR_BIT,
      pBindings: for({type, i, list} <- set, do: %{binding: i, descriptorType: type, descriptorCount: length(list), stageFlags: :VK_SHADER_STAGE_ALL})}, nil, :out)
    push = push(options)
    {:VK_SUCCESS, [layout]} = Vk.vkCreatePipelineLayout(c.device, %{pSetLayouts: [table], pPushConstantRanges: if(push == "", do: [], else: [%{stageFlags: :VK_SHADER_STAGE_ALL, size: byte_size(push)}])}, nil, :out)
    {layout, for({type, i, list} <- set, do: %{dstBinding: i, descriptorType: type, pImageInfo: for(one <- list, do: if(i == 1, do: %{sampler: one}, else: %{imageView: one.view, imageLayout: :VK_IMAGE_LAYOUT_GENERAL}))})}
  end
  defp push(options), do: (case options[:push] do nil -> ""; b when is_binary(b) -> b; s -> Shader.pack(s) end)
  defp bind(l, point, pipeline, layout, set, options) do
    push = push(options)
    [{:vkCmdBindPipeline, [l, point, pipeline]}] ++ if(set != [], do: [{:vkCmdPushDescriptorSet, [l, point, layout, 0, length(set), set]}], else: []) ++
      if(push != "", do: [{:vkCmdPushConstants, [l, layout, :VK_SHADER_STAGE_ALL, 0, byte_size(push), push]}], else: [])
  end
end
