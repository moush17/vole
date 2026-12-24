defmodule Vole.Vk.PackTest do
  use ExUnit.Case, async: true
  alias Vole.Vk.{Call, Const, Pack}

  # Does what the door does: writes real addresses into the places, with the bytes at address `base`.
  defp fill(bytes, places, base) do
    for <<at::little-32, target::little-32 <- places>>, reduce: bytes do
      b -> <<a::binary-size(^at), _::64, z::binary>> = b; <<a::binary, base + target::little-64, z::binary>>
    end
  end
  defp u32(b, at), do: (<<_::binary-size(^at), v::little-32, _::binary>> = b; v)
  defp u64(b, at), do: (<<_::binary-size(^at), v::little-64, _::binary>> = b; v)
  defp str(b, at), do: b |> binary_part(at, byte_size(b) - at) |> :binary.split(<<0>>) |> hd()

  test "a create call: pointers, strings, chain, lengths and sType" do
    info = %{pApplicationInfo: %{pApplicationName: "hello", apiVersion: :VK_API_VERSION_1_4}, ppEnabledExtensionNames: ["one", "two"],
             pNext: [{:VkValidationFeaturesEXT, %{}}, {:VkDebugUtilsMessengerCreateInfoEXT, %{pUserData: 7}}]}
    {[{:vkCreateInstance, _, args}], bytes, places, _} = Call.pack([{:vkCreateInstance, [info, nil, :out]}])
    b = fill(bytes, places, 0)
    i = u64(b, args)
    assert {u32(b, i), u64(b, args + 8), u32(b, i + 48)} == {1, 0, 2}
    assert b |> str(u64(b, u64(b, i + 56) + 8)) == "two"
    app = u64(b, i + 24)
    assert {str(b, u64(b, app + 16)), u32(b, app + 44)} == {"hello", Const.get(:VK_API_VERSION_1_4)}
    first = u64(b, i + 8)
    second = u64(b, first + 8)
    assert u32(b, first) == Const.get(:VK_STRUCTURE_TYPE_VALIDATION_FEATURES_EXT)
    assert {u32(b, second), u64(b, second + 40)} == {Const.get(:VK_STRUCTURE_TYPE_DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT), 7}
  end

  test "what Vulkan fills comes back: a cut list, and a chain" do
    calls = [{:vkEnumeratePhysicalDevices, [1, :out, {:out, 3}]},
             {:vkGetPhysicalDeviceFeatures2, [1, %{pNext: [{:VkPhysicalDeviceVulkan13Features, %{}}, {:VkPhysicalDeviceVulkan12Features, %{}}]}]}]
    {[{_, _, a}, _], bytes, places, reads} = Call.pack(calls)
    b = fill(bytes, places, 0)
    {count, list} = {u64(b, a + 8), u64(b, a + 16)}
    assert u32(b, count) == 3
    <<x::binary-size(^count), _::32, y::binary>> = b
    b = <<x::binary, 2::little-32, y::binary>>
    <<x::binary-size(^list), _::128, y::binary>> = b
    b = <<x::binary, 11::little-64, 12::little-64, y::binary>>
    [one, two] = Call.unpack(calls, <<Const.get(:VK_INCOMPLETE)::little-64, 0::64>>, b, reads)
    assert one == {:VK_INCOMPLETE, [2, [11, 12]]}
    assert {nil, [%{pNext: [{:VkPhysicalDeviceVulkan13Features, %{synchronization2: false}}, {:VkPhysicalDeviceVulkan12Features, _}]}]} = two
  end

  test "an empty chain is no address" do
    call = &Call.pack([{:vkGetPhysicalDeviceSurfaceCapabilities2KHR, [1, %{surface: 1, pNext: &1}, %{pNext: &1}]}])
    {_, bytes, places, _} = call.(nil)
    assert {_, ^bytes, ^places, reads} = call.([])
    [{_, [%{pNext: []}]}] = Call.unpack([{:vkGetPhysicalDeviceSurfaceCapabilities2KHR, [1, %{}, %{}]}], <<0::64>>, bytes, reads)
  end

  test "a length that is nil counts its list" do
    {[{_, _, at}], bytes, _, _} = Call.pack([{:vkCreateComputePipelines, [1, 0, nil, [%{}, %{}], nil, {:out, 2}]}])
    assert u32(bytes, at + 16) == 2
  end

  test "wrong values are refused" do
    put = &Pack.put({:struct, &1}, &2, 0, %Pack{})
    for {s, v} <- [VkExtent2D: %{widht: 1}, VkClearValue: %{color: %{}, depthStencil: %{}}, VkSubmitInfo: %{commandBufferCount: 2, pCommandBuffers: [1]},
                   VkAccelerationStructureInstanceKHR: %{mask: 256}] do
      assert_raise ArgumentError, fn -> put.(s, v) end
    end
  end
end
