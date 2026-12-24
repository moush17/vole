Code.require_file("support/setup.ex", __DIR__)

defmodule Vole.Vk.DoorTest do
  use ExUnit.Case
  alias Vole.Vk
  alias Vole.Vk.{Call, Commands, Const, Door, Layout}
  # The door is a Windows DLL. No window opens.
  @moduletag skip: :os.type() != {:win32, :nt}
  @no_card Vole.TestSetup.skip()

  test "each argument pattern gives back what Elixir sent" do
    for p <- Commands.patterns() do
      ints = p |> String.graphemes() |> Enum.count(&(&1 == "i"))
      floats = byte_size(p) - ints
      pattern = ints + 256 * floats
      sent = for(i <- 1..ints, do: 0xF000_0000_0000_0000 + i * 0x0101_0101) ++ for(i <- 1..floats//1, do: :binary.decode_unsigned(<<i * 1.5::float-little-32>>, :little))
      bytes = for v <- sent, into: <<>>, do: <<v::little-64>>
      call = <<Door.test_echo(pattern)::little-64, pattern::little-32, 0::32>>
      assert {<<0x1122334455667788::little-64>>, ^bytes} = Door.play(call, bytes, "")
      assert Tuple.to_list(Door.test_echoed()) == sent
    end
  end

  test "a block with a wrong place or pattern is refused before any call" do
    f = Door.test_echo(1)
    for {call, places} <- [{<<f::little-64, 1::little-32, 8::little-32>>, ""}, {<<f::little-64, 12::little-32, 0::32>>, ""}, {<<0::64, 1::little-32, 0::32>>, ""},
                           {"short", ""}, {<<f::little-64, 1::little-32, 0::32>>, <<4::little-32, 0::32>>}, {<<f::little-64, 1::little-32, 0::32>>, <<0::32, 9::little-32>>}] do
      assert_raise ArgumentError, fn -> Door.play(call, <<0::64>>, places) end
    end
  end

  test "the structs of the frame thread have the layouts of the registry" do
    for line <- String.split(Door.test_layouts(), "\n", trim: true) do
      [name, size | fields] = String.split(line)
      {s, _, _, _, members, _} = Layout.get(String.to_atom(name))
      assert {name, String.to_integer(size)} == {name, s}
      assert Enum.chunk_every(fields, 2) == for({m, at, _} <- members, do: [to_string(m), to_string(at)])
    end
  end

  test "held memory" do
    {_keep, at} = Door.hold(16)
    assert Door.peek(at, 16) == <<0::128>>
    :ok = Door.poke(at + 4, "abcd")
    assert Door.peek(at, 12) == <<0::32, "abcd", 0::32>>
    assert_raise ArgumentError, fn -> Door.hold(Bitwise.bsl(1, 60)) end
  end

  # When the door takes this order, the frame thread calls address 1 and the BEAM ends.
  test "an order with a log that is longer than its memory is refused" do
    {_keep, log} = Door.hold(80)
    order = List.duplicate(1, 16) ++ [log, 2, 0, 0, 0, 0, 0, 1] ++ List.duplicate(1, 6)
    assert_raise ArgumentError, fn -> Door.frame_order(self(), for(v <- order, into: <<>>, do: <<v::little-64>>)) end
  end

  test "the counts of the mouse add up and stop at their limits" do
    {keep, at} = Door.hold(56)
    sums = fn -> <<x::little-signed-64, y::little-signed-64>> = Door.peek(at + 8, 16); {x, y} end
    limits = fn list -> :ok = Door.poke(at + 24, for(v <- list, into: <<>>, do: <<v::little-signed-64>>)) end
    # New memory has the limits 0 and 0.
    :ok = Door.test_mouse(keep, 3, -7, 1)
    assert sums.() == {0, 0}
    limits.([-0x8000_0000_0000_0000, 0x7FFF_FFFF_FFFF_FFFF, -100, 100])
    :ok = Door.test_mouse(keep, 3, -7, 5)
    assert sums.() == {15, -35}
    # A push past the limit stops there, and the way back starts at once.
    :ok = Door.test_mouse(keep, 0, -50, 4)
    assert sums.() == {15, -100}
    :ok = Door.test_mouse(keep, 0, 10, 1)
    assert sums.() == {15, -90}
    :ok = Door.test_mouse(keep, 0, 0x7FFF_FFFF, 1)
    assert sums.() == {15, 100}
    # The lowest one above the highest one is no limit.
    limits.([1, -1, 1, -1])
    :ok = Door.test_mouse(keep, -20, 500, 2)
    assert sums.() == {-25, 1100}
  end

  # No lock starts here: it would hold the real pointer.
  test "the mouse needs memory of the door and a window of this program" do
    {keep, _} = Door.hold(56)
    {small, _} = Door.hold(55)
    for wrong <- [small, 1, nil, make_ref()] do
      assert_raise ArgumentError, fn -> Door.test_mouse(wrong, 1, 1, 1) end
      assert_raise ArgumentError, fn -> Door.mouse_lock(2, wrong, self()) end
    end
    for wrong <- [nil, :nobody, 1, make_ref()], block <- [keep, 0], do: assert_raise(ArgumentError, fn -> Door.mouse_lock(2, block, wrong) end)
    assert_raise ArgumentError, fn -> Door.mouse_lock(0, keep, self()) end
    assert_raise ArgumentError, fn -> Door.window_post(2, 0x8002, 0, 0) end
    # No window has the number 2.
    assert Door.mouse_lock(2, keep, self()) == :gone
    assert Door.mouse_lock(2, 0, self()) == :gone
  end

  # An instance and a device with one queue. The layer is on when the run has it.
  defp device do
    Call.bind()
    {:VK_SUCCESS, [_, layers]} = Vk.vkEnumerateInstanceLayerProperties(:out, {:out, 64})
    layer = for %{layerName: "VK_LAYER_KHRONOS_validation" = n} <- layers, do: n
    if System.get_env("VOLE_LAYER") == "1", do: assert(layer != [], "the validation layer is not there")
    {user, messenger, _, _} = Door.listen(self())
    say = %{messageSeverity: [:VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT, :VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT],
            messageType: [:VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT], pfnUserCallback: messenger, pUserData: user}
    {:VK_SUCCESS, [instance]} = Vk.vkCreateInstance(%{pApplicationInfo: %{apiVersion: :VK_API_VERSION_1_4}, ppEnabledLayerNames: layer, ppEnabledExtensionNames: ["VK_EXT_debug_utils"]}, nil, :out)
    Call.bind(instance)
    {:VK_SUCCESS, [_]} = Vk.vkCreateDebugUtilsMessengerEXT(instance, say, nil, :out)
    card = Vole.TestSetup.card(instance)
    {:VK_SUCCESS, [device]} = Vk.vkCreateDevice(card, %{pQueueCreateInfos: [%{queueFamilyIndex: 0, pQueuePriorities: [1.0]}], pNext: [{:VkPhysicalDeviceVulkan13Features, %{synchronization2: true}}]}, nil, :out)
    Call.bind(instance, device)
    {nil, [queue]} = Vk.vkGetDeviceQueue(device, 0, 0, :out)
    {layer != [], instance, card, device, queue}
  end

  @tag skip: @no_card
  test "the lists of extensions are whole" do
    {_, _, card, _, _} = device()
    for {:VK_SUCCESS, [n, found]} <- [Vk.vkEnumerateDeviceExtensionProperties(card, nil, :out, {:out, 1000}), Vk.vkEnumerateInstanceExtensionProperties(nil, :out, {:out, 1000})] do
      names = Enum.uniq(for e <- found, do: e.extensionName)
      assert n > 0 and length(names) == n
      assert Enum.all?(names, &(&1 =~ ~r/^VK_\w+$/))
    end
  end

  @tag skip: @no_card
  test "the card fills and copies a buffer, and the layer is silent until a call is wrong" do
    {layer, _, card, device, queue} = device()
    size = 4096
    {nil, [memory]} = Vk.vkGetPhysicalDeviceMemoryProperties(card, :out)
    [visible, coherent] = for f <- [:VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT, :VK_MEMORY_PROPERTY_HOST_COHERENT_BIT], do: Const.get(f)
    kind = Enum.find_index(memory.memoryTypes, &(Bitwise.band(&1.propertyFlags, visible + coherent) == visible + coherent))
    [a, b] = for _ <- 1..2 do
      {:VK_SUCCESS, [buffer]} = Vk.vkCreateBuffer(device, %{size: size, usage: [:VK_BUFFER_USAGE_TRANSFER_SRC_BIT, :VK_BUFFER_USAGE_TRANSFER_DST_BIT]}, nil, :out)
      {nil, [need]} = Vk.vkGetBufferMemoryRequirements(device, buffer, :out)
      {:VK_SUCCESS, [mem]} = Vk.vkAllocateMemory(device, %{allocationSize: need.size, memoryTypeIndex: kind}, nil, :out)
      {:VK_SUCCESS, []} = Vk.vkBindBufferMemory(device, buffer, mem, 0)
      {buffer, mem}
    end
    {:VK_SUCCESS, [pool]} = Vk.vkCreateCommandPool(device, %{queueFamilyIndex: 0}, nil, :out)
    {:VK_SUCCESS, [[list]]} = Vk.vkAllocateCommandBuffers(device, %{commandPool: pool, commandBufferCount: 1}, {:out, 1})
    barrier = %{pMemoryBarriers: [%{srcStageMask: :VK_PIPELINE_STAGE_2_TRANSFER_BIT, srcAccessMask: :VK_ACCESS_2_TRANSFER_WRITE_BIT,
                                    dstStageMask: :VK_PIPELINE_STAGE_2_TRANSFER_BIT, dstAccessMask: :VK_ACCESS_2_TRANSFER_READ_BIT}]}
    host = %{pMemoryBarriers: [%{srcStageMask: :VK_PIPELINE_STAGE_2_TRANSFER_BIT, srcAccessMask: :VK_ACCESS_2_TRANSFER_WRITE_BIT,
                                 dstStageMask: :VK_PIPELINE_STAGE_2_HOST_BIT, dstAccessMask: :VK_ACCESS_2_HOST_READ_BIT}]}
    results = Call.play([
      {:vkBeginCommandBuffer, [list, %{}]},
      {:vkCmdFillBuffer, [list, elem(a, 0), 0, size, 0xCAFEF00D]},
      {:vkCmdPipelineBarrier2, [list, barrier]},
      {:vkCmdCopyBuffer, [list, elem(a, 0), elem(b, 0), 1, [%{size: size}]]},
      {:vkCmdPipelineBarrier2, [list, host]},
      {:vkEndCommandBuffer, [list]},
      {:vkQueueSubmit, [queue, 1, [%{pCommandBuffers: [list]}], 0]},
      {:vkQueueWaitIdle, [queue]}
    ])
    assert for({r, _} <- results, r != nil, do: r) == List.duplicate(:VK_SUCCESS, 4)
    {:VK_SUCCESS, [at]} = Vk.vkMapMemory(device, elem(b, 1), 0, size, 0, :out)
    assert Door.peek(at, size) == :binary.copy(<<0xCAFEF00D::little-32>>, div(size, 4))
    refute_received {:vulkan, _, _, _, _}
    if layer do
      # 4 bytes past the end of the buffer.
      Call.play([{:vkBeginCommandBuffer, [list, %{}]}, {:vkCmdFillBuffer, [list, elem(a, 0), size, 4, 0]}, {:vkEndCommandBuffer, [list]}])
      # The layer can say more than one thing, so look for the one that must be there.
      {:messages, all} = Process.info(self(), :messages)
      assert Enum.any?(all, &match?({:vulkan, _, _, "VUID-vkCmdFillBuffer-dstOffset" <> _, _}, &1)), inspect(all)
    else
      IO.puts("\nthe validation layer is not in this run")
    end
  end
end
