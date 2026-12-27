# This file also runs without mix, and a second start changes nothing.
ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)
Code.require_file("support/card.ex", __DIR__)
Code.require_file("support/shader_examples.ex", __DIR__)
Code.require_file("support/shader_groups.ex", __DIR__)
Code.require_file("support/shader_numbers.ex", __DIR__)
Code.require_file("support/shader_programs.ex", __DIR__)

defmodule ShaderCardTest do
  # Shaders of the language on the card. Each program is a compute shader that writes a struct of results, and the numbers here are written by hand.
  use ExUnit.Case
  import Vole.TestCard
  import Vole.ShaderNumbers, only: [differences: 3]
  alias Vole.Vk
  alias Vole.Vk.{Call, Door, Pack}
  # The buffers of `Vole.TestCard` can hold a table of ray shaders, so they need the third one.
  @extensions ~w(VK_EXT_shader_atomic_float VK_KHR_acceleration_structure VK_KHR_ray_tracing_pipeline VK_KHR_ray_query VK_KHR_deferred_host_operations)
  @features [:VkPhysicalDeviceShaderAtomicFloatFeaturesEXT, :VkPhysicalDeviceAccelerationStructureFeaturesKHR, :VkPhysicalDeviceRayTracingPipelineFeaturesKHR, :VkPhysicalDeviceRayQueryFeaturesKHR | for(v <- 11..14, do: :"VkPhysicalDeviceVulkan#{v}Features")]
  @moduletag skip: Vole.TestSetup.skip(@extensions)

  setup_all do
    %{keeper: keeper, instance: instance, card: card} = start()
    device = device(card, @extensions, @features, [0])
    Call.bind(instance, device)
    {nil, [queue]} = Vk.vkGetDeviceQueue(device, 0, 0, :out)
    {nil, [memory]} = Vk.vkGetPhysicalDeviceMemoryProperties(card, :out)
    {nil, [%{pNext: [{_, %{subgroupSize: lanes}}]}]} = Vk.vkGetPhysicalDeviceProperties2(card, {:one, %{pNext: [{:VkPhysicalDeviceVulkan11Properties, %{}}]}})
    %{card: card, device: device, queue: queue, types: memory.memoryTypes, keeper: keeper, lanes: lanes}
  end

  # The layer must be silent after each test, and after the start.
  setup c do
    on_exit(fn -> assert elem(kept(c.keeper), 0) == [] end)
  end

  for {{module, name, _, _, _}, i} <- Enum.with_index(Vole.ShaderNumbers.programs()) do
    # Mesa in software reads also in a branch that does not run, and an address of 0 ends the BEAM. A shader of glslang does the same there.
    if name == :dead, do: @tag skip: Vole.TestSetup.skip(["hardware"])
    test "#{inspect(module)}.#{name} gives its numbers", c do
      {module, name, push, right, constants} = Enum.at(Vole.ShaderNumbers.programs(c.lanes), unquote(i))
      %{out: bytes} = run(c, apply(module, name, []), %{push | out: <<0::size(Vole.Shader.size(right.__struct__) * 8)>>}, constants)
      assert differences(right, Vole.Shader.unpack(right.__struct__, bytes), Vole.ShaderNumbers.limit(module)) == []
    end
  end

  # Elixir runs first, so a wrong program shows there and not on the card.
  test "the programs give the same numbers on the card and in Elixir", c do
    rows = Programs.rows()
    results = for name <- Programs.__shader__(:shaders) do
      right = for r <- rows, do: (with {x, n} <- apply(Programs, :"#{name}_of", [r.a, r.b, r.n]), do: %Programs.Out{x: x, n: n})
      %{out: bytes} = run(c, apply(Programs, name, []), %Programs.Push{rows: Vole.Shader.pack(rows), out: <<0::size(16 * 32 * 8)>>}, [])
      {name, right, for(<<one::binary-size(32) <- bytes>>, do: Vole.Shader.unpack(Programs.Out, one))}
    end
    # Where the two differ most, as a part of the value.
    far = for {name, right, found} <- results, {%{x: a}, %{x: b}} <- Enum.zip(right, found), {a, b} <- Enum.zip(Tuple.to_list(a), Tuple.to_list(b)), a != b, do: {abs(a - b) / max(abs(a), abs(b)), name, a, b}
    IO.inspect(far |> Enum.sort(:desc) |> Enum.uniq_by(&elem(&1, 1)) |> Enum.take(12), label: "the largest differences")
    limits = ProgramWord.limits()
    assert (for {name, right, found} <- results, d <- differences(right, found, Map.get(limits, Programs.limit(name), ProgramWord.near())), do: {name, d}) == []
  end

  test "the particles of the docs move, and turn around at the edge", c do
    particles = [%Particles.Particle{place: {0.25, 0.5}, speed: {1.0, -1.0}}, %Particles.Particle{place: {0.75, 0.0}, speed: {1.0, 0.5}}, %Particles.Particle{place: {0.0, 0.0}, speed: {1.0, 1.0}}]
    %{particles: bytes} = run(c, Particles.move(), %Particles.Push{particles: Vole.Shader.pack(particles), count: 2, step: 0.5}, [])
    # The count stops before the third one.
    assert for(<<one::binary-size(16) <- bytes>>, do: Vole.Shader.unpack(Particles.Particle, one)) ==
      [%Particles.Particle{place: {0.75, 0.0}, speed: {1.0, -1.0}}, %Particles.Particle{place: {1.25, 0.25}, speed: {-1.0, 0.5}}, Enum.at(particles, 2)]
  end

  test "a compute shader asks where rays hit a triangle", c do
    scene = scene(c, [%{shape: triangle(c)}])
    %{answers: bytes} = run(c, Rays.ask(), %Rays.Push{scene: scene, answers: <<0::size(40 * 8)>>}, [])
    # The middle of the triangle at distance 2, and a miss. No hit that is far enough, one with its place in the triangle, and one from the other side.
    # Vulkan sees the axes as left-handed here, so the corners run clockwise for a ray from z 2, and that is the front.
    assert (for <<distance::float-little-32, number::little-32 <- bytes>>, do: {distance, number}) == [{2.0, 10}, {0.0, 7}, {0.0, 10}, {0.25, 11}, {2.0, 2}]
  end

  test "each stage for rays gives its answer", c do
    # The triangle at x 0, and a box at x 5 that the intersection shader fills. The ray at x 10 hits nothing.
    box = buffer(c, for(v <- [-1, -1, -1, 1, 1, 1], into: <<>>, do: <<v::float-little-32>>))
    box = built(c, :VK_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL_KHR, %{geometryType: :VK_GEOMETRY_TYPE_AABBS_KHR, geometry: %{aabbs: %{data: %{deviceAddress: box.address}, stride: 24}}})
    scene = scene(c, [%{shape: triangle(c), instanceCustomIndex: 42}, %{shape: box, x: 5, instanceCustomIndex: 43, instanceShaderBindingTableRecordOffset: 1}])
    none = :VK_SHADER_UNUSED_KHR
    group = fn type, set -> Map.merge(%{type: :"VK_RAY_TRACING_SHADER_GROUP_TYPE_#{type}_KHR", generalShader: none, closestHitShader: none, anyHitShader: none, intersectionShader: none}, set) end
    shaders = [RAYGEN: Rays.look(), MISS: Rays.nothing(), CLOSEST_HIT: Rays.triangle(), ANY_HIT: Rays.holes(), INTERSECTION: Rays.ball(), CALLABLE: Rays.double()]
    {:VK_SUCCESS, [layout]} = Vk.vkCreatePipelineLayout(c.device, %{pPushConstantRanges: [%{stageFlags: :VK_SHADER_STAGE_ALL, size: 16}]}, nil, :out)
    {:VK_SUCCESS, [[pipeline]]} = Vk.vkCreateRayTracingPipelinesKHR(c.device, 0, 0, 1, [%{
      pStages: for({stage, s} <- shaders, do: %{stage: :"VK_SHADER_STAGE_#{stage}_BIT_KHR", pName: "main", pNext: [{:VkShaderModuleCreateInfo, %{pCode: s.code}}]}),
      pGroups: [group.(:GENERAL, %{generalShader: 0}), group.(:GENERAL, %{generalShader: 1}), group.(:TRIANGLES_HIT_GROUP, %{closestHitShader: 2, anyHitShader: 3}),
                group.(:PROCEDURAL_HIT_GROUP, %{closestHitShader: 2, intersectionShader: 4}), group.(:GENERAL, %{generalShader: 5})],
      maxPipelineRayRecursionDepth: 1, layout: layout}], nil, {:out, 1})
    {nil, [%{pNext: [{_, card}]}]} = Vk.vkGetPhysicalDeviceProperties2(c.card, {:one, %{pNext: [{:VkPhysicalDeviceRayTracingPipelinePropertiesKHR, %{}}]}})
    {size, step} = {card.shaderGroupHandleSize, card.shaderGroupBaseAlignment}
    assert size <= step and rem(256, step) == 0
    {:VK_SUCCESS, [handles]} = Vk.vkGetRayTracingShaderGroupHandlesKHR(c.device, pipeline, 0, 5, 5 * size, {:out, 5 * size})
    table = buffer(c, for(<<h::binary-size(^size) <- handles>>, into: <<>>, do: h <> <<0::size((step - size) * 8)>>))
    [start, miss, hit, call] = for {i, n} <- [{0, 1}, {1, 1}, {2, 2}, {4, 1}], do: %{deviceAddress: table.address + i * step, stride: step, size: n * step}
    answers = buffer(c, 3 * 8)
    once(c, fn l ->
      play(c, [{:vkCmdBindPipeline, [l, :VK_PIPELINE_BIND_POINT_RAY_TRACING_KHR, pipeline]},
               {:vkCmdPushConstants, [l, layout, :VK_SHADER_STAGE_ALL, 0, 16, Vole.Shader.pack(%Rays.Push{scene: scene, answers: answers.address})]},
               {:vkCmdTraceRaysKHR, [l, start, miss, hit, call, 3, 1, 1]}])
    end)
    # The number of the hit shader (custom index * 10, the side, the number of the instance) or of the miss shader, two times the distance of the callable shader, and 1.
    assert (for <<distance::float-little-32, number::little-32 <- Door.peek(answers.at, 24)>>, do: {distance, number}) == [{2.0, 421 + 4 + 1}, {0.0, 433 + 0 + 1}, {0.0, 7 + 0 + 1}]
  end

  # --- what the tests with rays share ---

  defp built(c, type, geometry, count \\ 1) do
    {address, order} = structure(c, type, geometry, count)
    once(c, fn l -> play(c, [{:vkCmdBuildAccelerationStructuresKHR, [l, 1, [order], [[%{primitiveCount: count}]]]}]) end)
    address
  end
  defp triangle(c) do
    corners = buffer(c, for(v <- [-1, -1, 0, 1, -1, 0, 0, 1, 0], into: <<>>, do: <<v::float-little-32>>))
    built(c, :VK_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL_KHR, %{geometryType: :VK_GEOMETRY_TYPE_TRIANGLES_KHR, geometry: %{triangles:
      %{vertexFormat: :VK_FORMAT_R32G32B32_SFLOAT, vertexData: %{deviceAddress: corners.address}, vertexStride: 12, maxVertex: 2, indexType: :VK_INDEX_TYPE_NONE_KHR}}})
  end
  # One instance for each map: `shape`, its place `x`, and fields of Vulkan.
  defp scene(c, instances) do
    bytes = for i <- instances, into: <<>> do
      {shape, i} = Map.pop!(i, :shape)
      {x, i} = Map.pop(i, :x, 0)
      {one, _} = Pack.put({:struct, :VkAccelerationStructureInstanceKHR}, Map.merge(%{transform: %{matrix: [[1, 0, 0, x], [0, 1, 0, 0], [0, 0, 1, 0]]}, mask: 255, accelerationStructureReference: shape}, i), 0, %Pack{})
      IO.iodata_to_binary(one)
    end
    built(c, :VK_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL_KHR, %{geometryType: :VK_GEOMETRY_TYPE_INSTANCES_KHR, geometry: %{instances: %{data: %{deviceAddress: buffer(c, bytes).address}}}}, length(instances))
  end

  # Runs one group of a compute shader. A field of `push` that is bytes becomes a buffer with an address, and the result has the bytes of each such field.
  # `constants` are the values of the specialization constants, as `{number, bytes}`.
  defp run(c, shader, push, constants) do
    buffers = for {k, v} when is_binary(v) <- Map.from_struct(push), into: %{}, do: {k, {buffer(c, v), byte_size(v)}}
    push = Vole.Shader.pack(struct!(push, for({k, {b, _}} <- buffers, do: {k, b.address})))
    {:VK_SUCCESS, [layout]} = Vk.vkCreatePipelineLayout(c.device, %{pPushConstantRanges: [%{stageFlags: :VK_SHADER_STAGE_COMPUTE_BIT, size: byte_size(push)}]}, nil, :out)
    entries = Enum.map_reduce(constants, 0, fn {id, v}, at -> {%{constantID: id, offset: at, size: byte_size(v)}, at + byte_size(v)} end) |> elem(0)
    stage = %{stage: :VK_SHADER_STAGE_COMPUTE_BIT, pName: "main", pNext: [{:VkShaderModuleCreateInfo, %{pCode: shader.code}}],
              pSpecializationInfo: if(entries != [], do: %{pMapEntries: entries, pData: for({_, v} <- constants, into: <<>>, do: v)})}
    {:VK_SUCCESS, [[pipeline]]} = Vk.vkCreateComputePipelines(c.device, 0, 1, [%{stage: stage, layout: layout}], nil, {:out, 1})
    once(c, fn l ->
      play(c, [{:vkCmdBindPipeline, [l, :VK_PIPELINE_BIND_POINT_COMPUTE, pipeline]},
               {:vkCmdPushConstants, [l, layout, :VK_SHADER_STAGE_COMPUTE_BIT, 0, byte_size(push), push]},
               {:vkCmdDispatch, [l, 1, 1, 1]}])
    end)
    for {k, {b, size}} <- buffers, into: %{}, do: {k, Door.peek(b.at, size)}
  end
end
