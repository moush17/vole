# A card with the validation layer, for the tests that use Vulkan without a window. Each of those files loads it by itself.
defmodule Vole.TestCard do
  # Nothing is freed at the end of a test, because the end of the BEAM frees it.
  import ExUnit.Assertions
  alias Vole.Vk
  alias Vole.Vk.{Call, Const, Door}

  @doc "Vulkan with all extensions and the layer, and a process that keeps what the layer says (`kept/1`)."
  def start do
    keeper = spawn(fn -> keep([], []) end)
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
    %{keeper: keeper, instance: instance, card: card, ours: ours, theirs: theirs}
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
  @doc "What the layer said since the last time, and the commands that ran."
  def kept(keeper) do
    send(keeper, {:ask, self()})
    receive do {:kept, said, ran} -> {said, ran} end
  end

  @doc "A device with these extensions and with each feature that the card has in these structs."
  def device(card, extensions, structs, families) do
    {nil, [has]} = Vk.vkGetPhysicalDeviceFeatures2(card, {:one, %{pNext: for(s <- structs, do: {s, %{}})}})
    queues = for f <- families, do: %{queueFamilyIndex: f, pQueuePriorities: [1.0]}
    {:VK_SUCCESS, [device]} = Vk.vkCreateDevice(card, %{pQueueCreateInfos: queues, ppEnabledExtensionNames: extensions, pNext: [{:VkPhysicalDeviceFeatures2, has}]}, nil, :out)
    device
  end

  def play(c, calls) do
    send(c.keeper, {:ran, for({n, _} <- calls, do: n)})
    Call.play(calls)
  end

  # `record` gets a new list of commands. Then the card runs the list once, with an end for the wait. A driver in software builds its code here, which takes seconds on a busy PC.
  def once(c, record) do
    {:VK_SUCCESS, [pool]} = Vk.vkCreateCommandPool(c.device, %{queueFamilyIndex: 0}, nil, :out)
    {:VK_SUCCESS, [[list]]} = Vk.vkAllocateCommandBuffers(c.device, %{commandPool: pool, commandBufferCount: 1}, {:out, 1})
    {:VK_SUCCESS, []} = Vk.vkBeginCommandBuffer(list, %{flags: :VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT})
    record.(list)
    play(c, [{:vkCmdPipelineBarrier2, [list, %{pMemoryBarriers: [%{srcStageMask: :VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, srcAccessMask: :VK_ACCESS_2_MEMORY_WRITE_BIT,
                                                                   dstStageMask: :VK_PIPELINE_STAGE_2_HOST_BIT, dstAccessMask: :VK_ACCESS_2_HOST_READ_BIT}]}]}])
    {:VK_SUCCESS, []} = Vk.vkEndCommandBuffer(list)
    {:VK_SUCCESS, [fence]} = Vk.vkCreateFence(c.device, %{}, nil, :out)
    {:VK_SUCCESS, []} = Vk.vkQueueSubmit2(c.queue, 1, [%{pCommandBufferInfos: [%{commandBuffer: list}]}], fence)
    assert {:VK_SUCCESS, []} = Vk.vkWaitForFences(c.device, 1, [fence], true, 30_000_000_000)
  end

  def memory(c, need, flags, next \\ nil) do
    flags = Enum.sum_by(flags, &Const.get/1)
    kind = Enum.find(0..31, fn i -> Bitwise.band(need.memoryTypeBits, Bitwise.bsl(1, i)) != 0 and Bitwise.band(Enum.at(c.types, i).propertyFlags, flags) == flags end)
    {:VK_SUCCESS, [memory]} = Vk.vkAllocateMemory(c.device, %{allocationSize: need.size, memoryTypeIndex: kind, pNext: next}, nil, :out)
    memory
  end

  # A buffer for each use here, that Elixir and the shaders reach by address. It starts with `data`, or with `data` zero bytes.
  def buffer(c, data) when is_integer(data), do: buffer(c, <<0::size(data * 8)>>)
  def buffer(c, data) do
    {:VK_SUCCESS, [buffer]} = Vk.vkCreateBuffer(c.device, %{size: byte_size(data), usage: [:VK_BUFFER_USAGE_TRANSFER_SRC_BIT, :VK_BUFFER_USAGE_TRANSFER_DST_BIT, :VK_BUFFER_USAGE_VERTEX_BUFFER_BIT, :VK_BUFFER_USAGE_STORAGE_BUFFER_BIT,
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

  # Room for an acceleration structure with one shape of `count` parts: its address, and the order to build it.
  def structure(c, type, geometry, count \\ 1) do
    order = %{type: type, pGeometries: [geometry]}
    {nil, [size]} = Vk.vkGetAccelerationStructureBuildSizesKHR(c.device, :VK_ACCELERATION_STRUCTURE_BUILD_TYPE_DEVICE_KHR, order, [count], :out)
    {:VK_SUCCESS, [structure]} = Vk.vkCreateAccelerationStructureKHR(c.device, %{buffer: buffer(c, size.accelerationStructureSize).buffer, size: size.accelerationStructureSize, type: type}, nil, :out)
    {address, []} = Vk.vkGetAccelerationStructureDeviceAddressKHR(c.device, %{accelerationStructure: structure})
    assert address != 0
    {address, Map.merge(order, %{dstAccelerationStructure: structure, scratchData: %{deviceAddress: buffer(c, size.buildScratchSize).address}})}
  end
end
