# This file also runs without mix, and a second start changes nothing.
ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)

defmodule Vole.Vk.AllTest do
  # All of Vulkan that this card has. One device holds almost all extensions, and each test uses it.
  # Nothing is freed at the end of a test, because the end of the BEAM frees it.
  use ExUnit.Case
  alias Vole.Vk
  alias Vole.Vk.{Call, Commands, Const, Door, Layout, Pack}
  @moduletag skip: Vole.TestSetup.skip()

  # These two cannot stand beside the newer extensions that do the same (VUID-VkDeviceCreateInfo-ppEnabledExtensionNames-03328
  # and -pNext-04748, VUID-VkDeviceCreateInfo-shadingRateImage-04478 to 04480), so a second device takes them.
  @left_out ["VK_EXT_buffer_device_address", "VK_NV_shading_rate_image"]

  setup_all do
    keeper = spawn(fn -> keep([], []) end)
    # Counts the calls of each function of Vk, for the list of calls that ran.
    Code.ensure_loaded!(Vk)
    :erlang.trace_pattern({Vk, :_, :_}, true, [:call_count])
    Call.bind()
    {:VK_SUCCESS, [_, layers]} = Vk.vkEnumerateInstanceLayerProperties(:out, {:out, 64})
    layer = for %{layerName: "VK_LAYER_KHRONOS_validation" = n} <- layers, do: n
    IO.puts("\nthe validation layer is #{if layer == [], do: "NOT "}in this run")
    {user, messenger, _, _} = Door.listen(keeper)
    say = %{messageSeverity: [:VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT, :VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT],
            messageType: [:VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT], pfnUserCallback: messenger, pUserData: user}
    {:VK_SUCCESS, [_, found]} = Vk.vkEnumerateInstanceExtensionProperties(nil, :out, {:out, 1000})
    ours = for e <- found, do: e.extensionName
    {:VK_SUCCESS, [instance]} = Vk.vkCreateInstance(%{pApplicationInfo: %{apiVersion: :VK_API_VERSION_1_4}, ppEnabledLayerNames: layer,
      ppEnabledExtensionNames: ours, pNext: [{:VkDebugUtilsMessengerCreateInfoEXT, say}]}, nil, :out)
    Call.bind(instance)
    {:VK_SUCCESS, [_]} = Vk.vkCreateDebugUtilsMessengerEXT(instance, say, nil, :out)
    card = Vole.TestSetup.card(instance)
    {:VK_SUCCESS, [_, found]} = Vk.vkEnumerateDeviceExtensionProperties(card, nil, :out, {:out, 1000})
    theirs = for e <- found, do: e.extensionName
    {nil, [_, families]} = Vk.vkGetPhysicalDeviceQueueFamilyProperties(card, :out, {:out, 16})
    decode = Enum.find_index(families, &(Bitwise.band(&1.queueFlags, Const.get(:VK_QUEUE_VIDEO_DECODE_BIT_KHR)) != 0))

    # The small device comes first, so that the addresses of the big one stay.
    registry = registry()
    small = device(card, registry, for(e <- @left_out, e in theirs, do: e), [], [0])
    Call.bind(instance, small)
    second = addresses()
    {nil, []} = Vk.vkDestroyDevice(small, nil)
    device = device(card, registry, theirs -- @left_out, for(v <- 11..14, do: :"VkPhysicalDeviceVulkan#{v}Features"), [0 | List.wrap(decode)])
    Call.bind(instance, device)
    # The loader has an address for some calls that the card does not have, so an address alone says nothing.
    found = addresses() ++ second
    calls = Map.new(Commands.calls(), fn {n, c} -> {n, with(true <- here(n, c.from, registry, ours ++ theirs), do: n in found || :missing)} end)

    on_exit(fn -> coverage(calls, keeper) end)
    {nil, [queue]} = Vk.vkGetDeviceQueue(device, 0, 0, :out)
    {nil, [memory]} = Vk.vkGetPhysicalDeviceMemoryProperties(card, :out)
    %{card: card, device: device, queue: queue, types: memory.memoryTypes, decode: decode, calls: calls, keeper: keeper}
  end

  # The layer must be silent after each test, and after the start.
  setup c do
    on_exit(fn -> assert elem(kept(c.keeper), 0) == [] end)
  end

  defp keep(said, ran) do
    receive do
      {:ran, names} -> keep(said, Enum.uniq(names) ++ ran)
      {:ask, who} -> send(who, {:kept, Enum.reverse(said), ran}); keep([], ran)
      # Two extensions of NVIDIA are private, and the layer does not know their names.
      {:vulkan, _, _, "WARNING-CreateDevice-extension-not-found", text} = message ->
        if text =~ "VK_NV_disk_cache_utils" or text =~ "VK_NV_internal_nvpresent", do: keep(said, ran), else: keep([message | said], ran)
      message -> keep([message | said], ran)
    end
  end
  defp kept(keeper) do
    send(keeper, {:ask, self()})
    receive do {:kept, said, ran} -> {said, ran} end
  end

  # What only the registry's own file says: the system of each extension, its structs of features, and all of its text.
  defp registry do
    for [_, name, head, body] <- Regex.scan(~r/<extension name="(\w+)"([^>]*)>(.*?)<\/extension>/s, File.read!("registry/registry/vk.xml")), into: %{} do
      system = with [_, p] <- Regex.run(~r/platform="(\w+)"/, head), do: p
      features = for [_, s] <- Regex.scan(~r/<type name="(VkPhysicalDevice\w*Features\w*)"/, body), do: String.to_atom(s)
      {name, {system, features, body}}
    end
  end

  # A device with these extensions and with each feature that the card has for them.
  defp device(card, registry, extensions, core, families) do
    structs = for e <- extensions, {_, fs, _} <- [registry[e]], f <- fs, do: Map.get(Layout.aliases(), f, f)
    # A name without a maker at its end became a part of VkPhysicalDeviceVulkan1xFeatures, and both together are wrong.
    structs = core ++ (structs |> Enum.uniq() |> Enum.filter(&(to_string(&1) =~ ~r/Features[A-Z]+$/)))
    {nil, [has]} = Vk.vkGetPhysicalDeviceFeatures2(card, {:one, %{pNext: for(s <- structs, do: {s, %{}})}})
    queues = for f <- families, do: %{queueFamilyIndex: f, pQueuePriorities: [1.0]}
    {:VK_SUCCESS, [device]} = Vk.vkCreateDevice(card, %{pQueueCreateInfos: queues, ppEnabledExtensionNames: extensions, pNext: [{:VkPhysicalDeviceFeatures2, has}]}, nil, :out)
    device
  end
  defp addresses, do: for({n, _} <- Commands.calls(), Call.address(n), do: n)

  # True when a version or an extension of the card has the call, else the reason why not.
  defp here(_, [], _, _), do: "only for a system that the registry turns off"
  defp here(name, from, registry, on) do
    from = Enum.map(from, &to_string/1)
    # `from` leaves out that an extension can have a call only beside another extension.
    beside = for f <- from, {_, _, body} <- [registry[f]], [_, other, part] <- Regex.scan(~r/<require depends="(VK_[A-Z]+_\w+)">(.*?)<\/require>/s, body),
      other not in on and part =~ ~s("#{name}"), into: %{}, do: {f, other}
    systems = for f <- from, {s, _, _} when s != nil <- [registry[f]], do: s
    cond do
      Enum.any?(from, &(&1 =~ "_VERSION_" or (&1 in on and beside[&1] == nil))) -> true
      length(systems) == length(from) -> "only for #{Enum.join(systems, ", ")} (#{Enum.join(from, ", ")})"
      true -> "not on this card: " <> Enum.map_join(from, ", ", &if(beside[&1], do: "#{&1} beside #{beside[&1]}", else: &1))
    end
  end

  defp coverage(calls, keeper) do
    counted = for {n, a} <- Vk.__info__(:functions), {:call_count, k} when k > 0 <- [:erlang.trace_info({Vk, n, a}, :call_count)], do: n
    # Call.bind makes these two.
    ran = MapSet.new([:vkGetInstanceProcAddr, :vkGetDeviceProcAddr] ++ counted ++ elem(kept(keeper), 1))
    lines = for {n, a} <- Enum.sort(calls), do: {n, if(n in ran, do: "ran", else: if(a == true, do: "has an address", else: a))}
    count = Enum.frequencies_by(lines, fn {_, s} -> if s in ["ran", "has an address"], do: s, else: "not here" end)
    assert Enum.sum(Map.values(count)) == 764
    File.write!(Vole.TestSetup.out("coverage.txt"), [
      "Made by test/all_test.exs. Each call of Vulkan on this card.\n",
      "ran: #{count["ran"]}, has an address: #{count["has an address"]}, not here: #{count["not here"]}, all: 764\n\n",
      for({n, s} <- lines, do: "#{String.pad_trailing(to_string(n), 64)} #{s}\n")])
  end

  test "each call of the card's versions and extensions has an address", c do
    assert map_size(c.calls) == 764
    assert for({n, :missing} <- c.calls, do: n) == []
  end

  test "a compute shader adds the numbers of a buffer", c do
    {pipeline, layout} = sum(c)
    b = buffer(c, for(i <- 1..1001, into: <<>>, do: <<rem(i, 1001)::little-32>>))
    once(c, fn l ->
      play(c, [{:vkCmdBindPipeline, [l, :VK_PIPELINE_BIND_POINT_COMPUTE, pipeline]},
               {:vkCmdPushConstants, [l, layout, :VK_SHADER_STAGE_ALL, 0, 16, <<b.address::little-64, 1000::little-32, 1000::little-32>>]},
               {:vkCmdDispatch, [l, 1, 1, 1]}])
    end)
    assert Door.peek(b.at + 4000, 4) == <<500_500::little-32>>
  end

  @tag skip: Vole.TestSetup.skip(~w(VK_EXT_mesh_shader))
  test "a mesh shader draws a triangle", c do
    format = :VK_FORMAT_R8G8B8A8_UNORM
    extent = %{width: 64, height: 64}
    {:VK_SUCCESS, [image]} = Vk.vkCreateImage(c.device, %{imageType: :VK_IMAGE_TYPE_2D, format: format, extent: Map.put(extent, :depth, 1), mipLevels: 1, arrayLayers: 1,
      samples: :VK_SAMPLE_COUNT_1_BIT, usage: [:VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT, :VK_IMAGE_USAGE_TRANSFER_SRC_BIT]}, nil, :out)
    {nil, [need]} = Vk.vkGetImageMemoryRequirements(c.device, image, :out)
    {:VK_SUCCESS, []} = Vk.vkBindImageMemory(c.device, image, memory(c, need, [:VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT]), 0)
    part = %{aspectMask: :VK_IMAGE_ASPECT_COLOR_BIT, layerCount: 1}
    {:VK_SUCCESS, [view]} = Vk.vkCreateImageView(c.device, %{image: image, viewType: :VK_IMAGE_VIEW_TYPE_2D, format: format, subresourceRange: Map.put(part, :levelCount, 1)}, nil, :out)
    {:VK_SUCCESS, [[pipeline]]} = Vk.vkCreateGraphicsPipelines(c.device, 0, 1, [%{
      pNext: [{:VkPipelineRenderingCreateInfo, %{pColorAttachmentFormats: [format]}}],
      pStages: [stage(:VK_SHADER_STAGE_MESH_BIT_EXT, "corner.mesh"), stage(:VK_SHADER_STAGE_FRAGMENT_BIT, "corner.frag")],
      pViewportState: %{pViewports: [Map.put(extent, :maxDepth, 1)], pScissors: [%{extent: extent}]},
      pRasterizationState: %{lineWidth: 1},
      pMultisampleState: %{rasterizationSamples: :VK_SAMPLE_COUNT_1_BIT},
      pColorBlendState: %{pAttachments: [%{colorWriteMask: 15}]},
      layout: layout(c)}], nil, {:out, 1})
    b = buffer(c, 64 * 64 * 4)
    draw = %{stageMask: :VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT, accessMask: :VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT}
    once(c, fn l ->
      play(c, [
        {:vkCmdPipelineBarrier2, [l, %{pImageMemoryBarriers: [%{dstStageMask: draw.stageMask, dstAccessMask: draw.accessMask, newLayout: :VK_IMAGE_LAYOUT_GENERAL,
          image: image, subresourceRange: Map.put(part, :levelCount, 1)}]}]},
        {:vkCmdBeginRendering, [l, %{renderArea: %{extent: extent}, layerCount: 1, pColorAttachments: [%{imageView: view, imageLayout: :VK_IMAGE_LAYOUT_GENERAL,
          loadOp: :VK_ATTACHMENT_LOAD_OP_CLEAR, storeOp: :VK_ATTACHMENT_STORE_OP_STORE, clearValue: %{color: %{float32: [0, 0, 1, 1]}}}]}]},
        {:vkCmdBindPipeline, [l, :VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline]},
        {:vkCmdDrawMeshTasksEXT, [l, 1, 1, 1]},
        {:vkCmdEndRendering, [l]},
        {:vkCmdPipelineBarrier2, [l, %{pMemoryBarriers: [%{srcStageMask: draw.stageMask, srcAccessMask: draw.accessMask,
          dstStageMask: :VK_PIPELINE_STAGE_2_COPY_BIT, dstAccessMask: :VK_ACCESS_2_TRANSFER_READ_BIT}]}]},
        {:vkCmdCopyImageToBuffer, [l, image, :VK_IMAGE_LAYOUT_GENERAL, b.buffer, 1, [%{imageSubresource: part, imageExtent: Map.put(extent, :depth, 1)}]]}
      ])
    end)
    # Two places in the triangle, and one on the blue ground.
    assert for({x, y} <- [{8, 8}, {40, 10}, {60, 60}], do: Door.peek(b.at + (y * 64 + x) * 4, 4)) == [<<255, 51, 0, 255>>, <<255, 51, 0, 255>>, <<0, 0, 255, 255>>]
  end

  @tag skip: Vole.TestSetup.skip(~w(VK_KHR_ray_tracing_pipeline VK_KHR_acceleration_structure shaderInt64))
  test "one ray hits a triangle and one misses", c do
    corners = buffer(c, for(v <- [-1, -1, 0, 1, -1, 0, 0, 1, 0], into: <<>>, do: <<v::float-little-32>>))
    {shape, first} = structure(c, :VK_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL_KHR, %{geometryType: :VK_GEOMETRY_TYPE_TRIANGLES_KHR, geometry: %{triangles:
      %{vertexFormat: :VK_FORMAT_R32G32B32_SFLOAT, vertexData: %{deviceAddress: corners.address}, vertexStride: 12, maxVertex: 2, indexType: :VK_INDEX_TYPE_NONE_KHR}}})
    {instance, _} = Pack.put({:struct, :VkAccelerationStructureInstanceKHR},
      %{transform: %{matrix: [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0]]}, instanceCustomIndex: 42, mask: 255, accelerationStructureReference: shape}, 0, %Pack{})
    instances = buffer(c, IO.iodata_to_binary(instance))
    {scene, second} = structure(c, :VK_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL_KHR, %{geometryType: :VK_GEOMETRY_TYPE_INSTANCES_KHR,
      geometry: %{instances: %{data: %{deviceAddress: instances.address}}}})

    none = :VK_SHADER_UNUSED_KHR
    group = fn type, general, hit -> %{type: type, generalShader: general, closestHitShader: hit, anyHitShader: none, intersectionShader: none} end
    general = :VK_RAY_TRACING_SHADER_GROUP_TYPE_GENERAL_KHR
    layout = layout(c)
    {:VK_SUCCESS, [[pipeline]]} = Vk.vkCreateRayTracingPipelinesKHR(c.device, 0, 0, 1, [%{
      pStages: [stage(:VK_SHADER_STAGE_RAYGEN_BIT_KHR, "ray.rgen"), stage(:VK_SHADER_STAGE_MISS_BIT_KHR, "ray.rmiss"), stage(:VK_SHADER_STAGE_CLOSEST_HIT_BIT_KHR, "ray.rchit")],
      pGroups: [group.(general, 0, none), group.(general, 1, none), group.(:VK_RAY_TRACING_SHADER_GROUP_TYPE_TRIANGLES_HIT_GROUP_KHR, none, 2)],
      maxPipelineRayRecursionDepth: 1, layout: layout}], nil, {:out, 1})
    {nil, [%{pNext: [{_, card}]}]} = Vk.vkGetPhysicalDeviceProperties2(c.card, {:one, %{pNext: [{:VkPhysicalDeviceRayTracingPipelinePropertiesKHR, %{}}]}})
    {size, step} = {card.shaderGroupHandleSize, card.shaderGroupBaseAlignment}
    assert size <= step and rem(256, step) == 0
    {:VK_SUCCESS, [handles]} = Vk.vkGetRayTracingShaderGroupHandlesKHR(c.device, pipeline, 0, 3, 3 * size, {:out, 3 * size})
    table = buffer(c, for(<<h::binary-size(^size) <- handles>>, into: <<>>, do: h <> <<0::size((step - size) * 8)>>))
    [start, miss, hit] = for i <- 0..2, do: %{deviceAddress: table.address + i * step, stride: step, size: step}

    answers = buffer(c, 8)
    built = {:VK_PIPELINE_STAGE_2_ACCELERATION_STRUCTURE_BUILD_BIT_KHR, :VK_ACCESS_2_ACCELERATION_STRUCTURE_WRITE_BIT_KHR}
    wait = fn {from, wrote}, to -> %{pMemoryBarriers: [%{srcStageMask: from, srcAccessMask: wrote, dstStageMask: to, dstAccessMask: :VK_ACCESS_2_ACCELERATION_STRUCTURE_READ_BIT_KHR}]} end
    once(c, fn l ->
      play(c, [
        {:vkCmdBuildAccelerationStructuresKHR, [l, 1, [first], [[%{primitiveCount: 1}]]]},
        {:vkCmdPipelineBarrier2, [l, wait.(built, :VK_PIPELINE_STAGE_2_ACCELERATION_STRUCTURE_BUILD_BIT_KHR)]},
        {:vkCmdBuildAccelerationStructuresKHR, [l, 1, [second], [[%{primitiveCount: 1}]]]},
        {:vkCmdPipelineBarrier2, [l, wait.(built, :VK_PIPELINE_STAGE_2_RAY_TRACING_SHADER_BIT_KHR)]},
        {:vkCmdBindPipeline, [l, :VK_PIPELINE_BIND_POINT_RAY_TRACING_KHR, pipeline]},
        {:vkCmdPushConstants, [l, layout, :VK_SHADER_STAGE_ALL, 0, 16, <<scene::little-64, answers.address::little-64>>]},
        {:vkCmdTraceRaysKHR, [l, start, miss, hit, %{}, 2, 1, 1]}
      ])
    end)
    # Instance 42 at distance 2, and the answer of the miss shader.
    assert Door.peek(answers.at, 8) == <<422::little-32, 7::little-32>>
  end

  @tag skip: Vole.TestSetup.skip(~w(VK_KHR_video_decode_h264))
  test "a session for H.264 opens and closes", c do
    profile = %{videoCodecOperation: :VK_VIDEO_CODEC_OPERATION_DECODE_H264_BIT_KHR, chromaSubsampling: :VK_VIDEO_CHROMA_SUBSAMPLING_420_BIT_KHR,
                lumaBitDepth: :VK_VIDEO_COMPONENT_BIT_DEPTH_8_BIT_KHR, chromaBitDepth: :VK_VIDEO_COMPONENT_BIT_DEPTH_8_BIT_KHR,
                pNext: [{:VkVideoDecodeH264ProfileInfoKHR, %{stdProfileIdc: :STD_VIDEO_H264_PROFILE_IDC_HIGH}}]}
    {:VK_SUCCESS, [can]} = Vk.vkGetPhysicalDeviceVideoCapabilitiesKHR(c.card, profile, {:one, %{pNext: [{:VkVideoDecodeCapabilitiesKHR, %{}}, {:VkVideoDecodeH264CapabilitiesKHR, %{}}]}})
    usage = [:VK_IMAGE_USAGE_VIDEO_DECODE_DST_BIT_KHR, :VK_IMAGE_USAGE_VIDEO_DECODE_DPB_BIT_KHR]
    {:VK_SUCCESS, [_, [picture | _]]} = Vk.vkGetPhysicalDeviceVideoFormatPropertiesKHR(c.card, %{imageUsage: usage, pNext: [{:VkVideoProfileListInfoKHR, %{pProfiles: [profile]}}]}, :out, {:out, 8})
    assert can.maxCodedExtent.width >= 1920 and can.maxCodedExtent.height >= 1088
    {:VK_SUCCESS, [session]} = Vk.vkCreateVideoSessionKHR(c.device, %{queueFamilyIndex: c.decode, pVideoProfile: profile, pictureFormat: picture.format, referencePictureFormat: picture.format,
      maxCodedExtent: %{width: 1920, height: 1088}, maxDpbSlots: can.maxDpbSlots, maxActiveReferencePictures: can.maxActiveReferencePictures, pStdHeaderVersion: can.stdHeaderVersion}, nil, :out)
    {:VK_SUCCESS, [_, needs]} = Vk.vkGetVideoSessionMemoryRequirementsKHR(c.device, session, :out, {:out, 16})
    rooms = for %{memoryBindIndex: i, memoryRequirements: need} <- needs, do: %{memoryBindIndex: i, memory: memory(c, need, []), memorySize: need.size}
    {:VK_SUCCESS, []} = Vk.vkBindVideoSessionMemoryKHR(c.device, session, length(rooms), rooms)
    {:VK_SUCCESS, [parameters]} = Vk.vkCreateVideoSessionParametersKHR(c.device, %{videoSession: session,
      pNext: [{:VkVideoDecodeH264SessionParametersCreateInfoKHR, %{maxStdSPSCount: 1, maxStdPPSCount: 1}}]}, nil, :out)
    assert session != 0 and parameters != 0
    {nil, []} = Vk.vkDestroyVideoSessionParametersKHR(c.device, parameters, nil)
    {nil, []} = Vk.vkDestroyVideoSessionKHR(c.device, session, nil)
    for r <- rooms, do: {nil, []} = Vk.vkFreeMemory(c.device, r.memory, nil)
  end

  test "a block of 10,000 commands", c do
    {pipeline, layout} = sum(c)
    b = buffer(c, :binary.copy(<<1::little-32>>, 10_001))
    once(c, fn l ->
      # Each command gives another count to the shader, so the sum shows that the last one arrived.
      calls = for i <- 1..10_000, do: {:vkCmdPushConstants, [l, layout, :VK_SHADER_STAGE_ALL, 12, 4, <<i::little-32>>]}
      play(c, [{:vkCmdBindPipeline, [l, :VK_PIPELINE_BIND_POINT_COMPUTE, pipeline]},
               {:vkCmdPushConstants, [l, layout, :VK_SHADER_STAGE_ALL, 0, 16, <<b.address::little-64, 10_000::little-32, 0::32>>]}])
      times = for _ <- 1..20 do
        # The two halves of Vk.Call.play/1, then all of it.
        {make, {heads, bytes, places}} = :timer.tc(fn ->
          {heads, bytes, places, _} = Call.pack(calls)
          {for({n, pattern, at} <- heads, into: <<>>, do: <<Call.address(n)::little-64, pattern::little-32, at::little-32>>), bytes, places}
        end)
        {door, {_, _}} = :timer.tc(fn -> Door.play(heads, bytes, places) end)
        {all, _} = :timer.tc(fn -> Call.play(calls) end)
        {make, door, all}
      end
      # The first 10 rounds warm up.
      [make, door, all] = for k <- 0..2, do: times |> Enum.drop(10) |> Enum.map(&elem(&1, k)) |> Enum.sort() |> Enum.at(5)
      IO.puts("\n10,000 commands, median of 10 rounds: make the bytes #{make} us, play them #{door} us, Vk.Call.play as a whole #{all} us")
      play(c, [{:vkCmdDispatch, [l, 1, 1, 1]}])
    end)
    assert Door.peek(b.at + 40_000, 4) == <<10_000::little-32>>
  end

  # --- the small things that the tests share ---
  defp play(c, calls) do
    send(c.keeper, {:ran, for({n, _} <- calls, do: n)})
    Call.play(calls)
  end

  # `record` gets a new list of commands. Then the card runs the list once, with an end for the wait.
  defp once(c, record) do
    {:VK_SUCCESS, [pool]} = Vk.vkCreateCommandPool(c.device, %{queueFamilyIndex: 0}, nil, :out)
    {:VK_SUCCESS, [[list]]} = Vk.vkAllocateCommandBuffers(c.device, %{commandPool: pool, commandBufferCount: 1}, {:out, 1})
    {:VK_SUCCESS, []} = Vk.vkBeginCommandBuffer(list, %{flags: :VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT})
    record.(list)
    play(c, [{:vkCmdPipelineBarrier2, [list, %{pMemoryBarriers: [%{srcStageMask: :VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, srcAccessMask: :VK_ACCESS_2_MEMORY_WRITE_BIT,
                                                                   dstStageMask: :VK_PIPELINE_STAGE_2_HOST_BIT, dstAccessMask: :VK_ACCESS_2_HOST_READ_BIT}]}]}])
    {:VK_SUCCESS, []} = Vk.vkEndCommandBuffer(list)
    {:VK_SUCCESS, [fence]} = Vk.vkCreateFence(c.device, %{}, nil, :out)
    {:VK_SUCCESS, []} = Vk.vkQueueSubmit2(c.queue, 1, [%{pCommandBufferInfos: [%{commandBuffer: list}]}], fence)
    assert {:VK_SUCCESS, []} = Vk.vkWaitForFences(c.device, 1, [fence], true, 5_000_000_000)
  end

  defp memory(c, need, flags, next \\ nil) do
    flags = Enum.sum_by(flags, &Const.get/1)
    kind = Enum.find(0..31, fn i -> Bitwise.band(need.memoryTypeBits, Bitwise.bsl(1, i)) != 0 and Bitwise.band(Enum.at(c.types, i).propertyFlags, flags) == flags end)
    {:VK_SUCCESS, [memory]} = Vk.vkAllocateMemory(c.device, %{allocationSize: need.size, memoryTypeIndex: kind, pNext: next}, nil, :out)
    memory
  end

  # A buffer for each use here, that Elixir and the shaders reach by address. It starts with `data`, or with `data` zero bytes.
  defp buffer(c, data) when is_integer(data), do: buffer(c, <<0::size(data * 8)>>)
  defp buffer(c, data) do
    {:VK_SUCCESS, [buffer]} = Vk.vkCreateBuffer(c.device, %{size: byte_size(data), usage: [:VK_BUFFER_USAGE_TRANSFER_DST_BIT, :VK_BUFFER_USAGE_STORAGE_BUFFER_BIT,
      :VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT, :VK_BUFFER_USAGE_ACCELERATION_STRUCTURE_BUILD_INPUT_READ_ONLY_BIT_KHR,
      :VK_BUFFER_USAGE_ACCELERATION_STRUCTURE_STORAGE_BIT_KHR, :VK_BUFFER_USAGE_SHADER_BINDING_TABLE_BIT_KHR]}, nil, :out)
    {nil, [need]} = Vk.vkGetBufferMemoryRequirements(c.device, buffer, :out)
    memory = memory(c, need, [:VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT, :VK_MEMORY_PROPERTY_HOST_COHERENT_BIT],
      [{:VkMemoryAllocateFlagsInfo, %{flags: :VK_MEMORY_ALLOCATE_DEVICE_ADDRESS_BIT}}])
    {:VK_SUCCESS, []} = Vk.vkBindBufferMemory(c.device, buffer, memory, 0)
    {:VK_SUCCESS, [at]} = Vk.vkMapMemory(c.device, memory, 0, :VK_WHOLE_SIZE, 0, :out)
    :ok = Door.poke(at, data)
    {address, []} = Vk.vkGetBufferDeviceAddress(c.device, %{buffer: buffer})
    # 256 is the largest step that a use here needs. A wrong address can reset the card.
    assert address != 0 and rem(address, 256) == 0
    %{buffer: buffer, at: at, address: address}
  end

  defp stage(kind, file), do: %{stage: kind, pName: "main", pNext: [{:VkShaderModuleCreateInfo, %{pCode: File.read!("test/shaders/#{file}.spv")}}]}
  defp layout(c) do
    {:VK_SUCCESS, [layout]} = Vk.vkCreatePipelineLayout(c.device, %{pPushConstantRanges: [%{stageFlags: :VK_SHADER_STAGE_ALL, size: 16}]}, nil, :out)
    layout
  end
  defp sum(c) do
    layout = layout(c)
    {:VK_SUCCESS, [[pipeline]]} = Vk.vkCreateComputePipelines(c.device, 0, 1, [%{stage: stage(:VK_SHADER_STAGE_COMPUTE_BIT, "sum.comp"), layout: layout}], nil, {:out, 1})
    {pipeline, layout}
  end

  # Room for an acceleration structure with one shape: its address, and the order to build it.
  defp structure(c, type, geometry) do
    order = %{type: type, pGeometries: [geometry]}
    {nil, [size]} = Vk.vkGetAccelerationStructureBuildSizesKHR(c.device, :VK_ACCELERATION_STRUCTURE_BUILD_TYPE_DEVICE_KHR, order, [1], :out)
    {:VK_SUCCESS, [structure]} = Vk.vkCreateAccelerationStructureKHR(c.device, %{buffer: buffer(c, size.accelerationStructureSize).buffer, size: size.accelerationStructureSize, type: type}, nil, :out)
    {address, []} = Vk.vkGetAccelerationStructureDeviceAddressKHR(c.device, %{accelerationStructure: structure})
    assert address != 0
    {address, Map.merge(order, %{dstAccelerationStructure: structure, scratchData: %{deviceAddress: buffer(c, size.buildScratchSize).address}})}
  end
end
