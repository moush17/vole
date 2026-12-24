# This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)

defmodule ItemsTest do
  use ExUnit.Case
  alias Vole.{Items, ItemShaders, Png, Raster, Vk}
  alias Vole.Vk.{Call, Const, Door}
  @windows match?({:win32, _}, :os.type())
  @text "The quick brown fox jumps over the lazy dog."
  @size {900, 420}

  # The width of @text for size 1, from another reader of the same file: WPF on Windows, and a Python script on Linux.
  @font if @windows, do: {Path.join(System.fetch_env!("WINDIR"), "Fonts/segoeui.ttf"), 20.04052734375}, else: {"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", 46822 / 2048}

  # Another Linux can have this font in another place, or not at all.
  @no_font !File.exists?(elem(@font, 0)) && "there is no #{elem(@font, 0)}"
  if @no_font, do: IO.puts("skipped: some tests, because #{@no_font}")

  @tag skip: @no_font
  test "a line of text is as wide as the font file says" do
    {file, wide} = @font
    st = Items.new(%{reg: file})
    assert_in_delta Items.width(st, 18, @text), wide * 18, 0.001
    # The drawn letters too: the last "g" of two lines, one after the other, is one line further.
    last = fn s ->
      {records, new, _} = Items.build([{:text, 0, 20, 18, "000000", s, []}], st, 0)
      <<x::float-little-32, _::binary>> = binary_part(records, byte_size(records) - ItemShaders.record_size(), ItemShaders.record_size())
      {x, new}
    end
    f = String.slice(@text, 0..-2//1)
    {a, new} = last.(f)
    {b, _} = last.(@text <> f)
    assert_in_delta b - a, wide * 18, 1.0
    assert length(new) == length(Enum.uniq_by(new, fn {x, y, _, _, _} -> {x, y} end))
    # The card repeats the edge of the image, so no letter stands there.
    assert Enum.all?(new, fn {x, y, w, _, _} -> x > 0 and y > 0 and x + w < Items.atlas() end)
  end

  test "wrong items raise" do
    st = Items.new(%{})
    for item <- [:sheet, {:sheet, 0, 0, 1, 1, "red", []}, {:sheet, 0, 0, 1, 1, "ffffff", [round: 1]}, {:image, 0, 0, 1, 1, 16, []}, {:line, {0, 0}, {nil, 1}, 1, "000000"},
                 {:text, 0, 0, 18, "000000", "a", []}] do
      assert catch_error(Items.build([item], st, 0))
    end
  end

  @tag skip: @no_font
  test "a huge letter raises, and a motion that ended does not come back" do
    {file, _} = @font
    st = Items.new(%{reg: file})
    assert_raise ArgumentError, ~r/not an item/, fn -> Items.build([{:text, 0, 0, 1001, "000000", "a", []}], st, 0) end
    line = {:line, {0, 0}, {9, 0}, 1, "000000"}
    {still, _, _} = Items.build([line], st, 0)
    # 40 minutes later the difference does not fit into 31 bits.
    for minutes <- [1, 40, 75, 150], do: assert {^still, _, _} = Items.build([{:move, {-60, 0}, 0, 300, [line]}], st, minutes * 60_000_000)
    assert {moves, _, _} = Items.build([{:move, {-60, 0}, 0, 300, [line]}], st, 1000)
    assert moves != still
  end

  @tag skip: !Vole.TestSetup.validator()
  test "each item shader is right" do
    for {name, code} <- [vertex: ItemShaders.vertex(), fragment: ItemShaders.fragment()] do
      file = Path.join(System.tmp_dir!(), "vole-item-#{name}.spv")
      File.write!(file, code)
      result = System.cmd(Vole.TestSetup.validator(), ["--target-env", "vulkan1.4", "--scalar-block-layout", file], stderr_to_stdout: true)
      File.rm(file)
      assert {name, result} == {name, {"", 0}}
    end
  end

  defp scene do
    [
      {:sheet, 0, 0, 900, 420, "e8dbc1", [shadow: false]},
      {:sheet, 40, 40, 560, 210, "f1ece0", [radius: 4]},
      {:text, 64, 80, 18.5, "2b2118", "Hello from Vole", [font: :bold]},
      {:text, 64, 110, 17.5, "2b2118", @text, []},
      {:text, 64, 136, 14, "594e40", "A smaller line under it, 14 pixels", []},
      {:line, {64, 158.5}, {576, 158.5}, 1, "cbbfa8"},
      {:wave, 64, 200, 512, "0a5a61", []},
      {:sheet, 640, 40, 220, 210, "ecc983", []},
      {:text, 660, 100, 40, "2b2118", "Paper", []},
      {:text, 660, 136, 17.5, "0a5a61", "Teal words", [font: :bold]},
      {:sheet, 640, 280, 100, 100, "0f767d", [paper: false]},
      {:text, 656, 336, 17.5, "fffdf8", "On teal", []},
      {:image, 760, 280, 100, 100, 1, []},
      {:move, {-300, 0}, 1_000_000, 200, [{:sheet, 340, 290, 60, 60, "9a2026", [paper: false, shadow: false]}]}
    ]
  end

  @tag skip: Vole.TestSetup.skip(~w(shaderSampledImageArrayDynamicIndexing shaderSampledImageArrayNonUniformIndexing))
  test "the card draws the items" do
    card = card()
    {file, _} = @font
    st = Items.new(%{reg: file, bold: String.replace(file, "segoeui", "segoeuib")})
    paper = Raster.paper()
    {records, letters, _} = Items.build(scene(), st, 1_000_000)
    [start, half, done] = render(card, records, letters, paper, [1_000_000, 1_100_000, 1_300_000])
    [still] = render(card, records, letters, paper, [0])
    Png.write(Vole.TestSetup.out("items.png"), elem(@size, 0), still)

    # The middle of the first sheet: its color under the hair that the tile has there.
    {x, y} = {320, 145}
    <<hr, hg, hb, ha>> = binary_part(paper, ((y - 40) * 512 + x - 40) * 4, 4)
    want = for {c, h} <- [{0xF1, hr}, {0xEC, hg}, {0xE0, hb}], do: c * (255 - ha) / 255 + h
    for {a, b} <- Enum.zip(want, at(still, x, y)), do: assert_in_delta(a, b, 1.01)
    assert at(still, 690, 290) == [0x0F, 0x76, 0x7D]
    # The motion: 300 pixels away at its start, an eighth of that after half its time, then in its place.
    red = [0x9A, 0x20, 0x26]
    assert {at(start, 70, 320), at(start, 370, 320)} |> then(fn {a, b} -> a == red and b != red end)
    assert {at(half, 304, 320), at(half, 300, 320), at(half, 366, 320)} |> then(fn {a, b, c} -> a == red and b != red and c != red end)
    assert {at(done, 341, 320), at(done, 338, 320)} |> then(fn {a, b} -> a == red and b != red end)
    # The wave and the red sheet are all that a new time changes.
    row = fn picture, y -> binary_part(picture, y * 900 * 4, 900 * 4) end
    changed = for y <- 0..419, row.(start, y) != row.(done, y), do: y
    assert Enum.all?(changed, &(&1 in 191..209 or &1 in 289..351)) and Enum.any?(changed, &(&1 < 210))
    assert messages() == []
  end
  defp messages, do: (receive do {:vulkan, _, _, id, text} -> [{id, text} | messages()] after 0 -> [] end)
  defp at(picture, x, y), do: picture |> binary_part((y * elem(@size, 0) + x) * 4, 3) |> :binary.bin_to_list()

  defp ok({:VK_SUCCESS, [v]}), do: v

  defp card do
    Call.bind()
    {:VK_SUCCESS, [_, layers]} = Vk.vkEnumerateInstanceLayerProperties(:out, {:out, 64})
    layer = for %{layerName: "VK_LAYER_KHRONOS_validation" = n} <- layers, do: n
    IO.puts("\nthe validation layer is #{if layer == [], do: "not ", else: ""}in this run")
    {user, messenger, _, _} = Door.listen(self())
    instance = ok(Vk.vkCreateInstance(%{pApplicationInfo: %{apiVersion: :VK_API_VERSION_1_4}, ppEnabledLayerNames: layer, ppEnabledExtensionNames: ["VK_EXT_debug_utils"]}, nil, :out))
    Call.bind(instance)
    ok(Vk.vkCreateDebugUtilsMessengerEXT(instance, %{messageSeverity: [:VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT, :VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT],
      messageType: [:VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT], pfnUserCallback: messenger, pUserData: user}, nil, :out))
    gpu = Vole.TestSetup.card(instance)
    device = ok(Vk.vkCreateDevice(gpu, %{pQueueCreateInfos: [%{queueFamilyIndex: 0, pQueuePriorities: [1.0]}], pEnabledFeatures: %{shaderSampledImageArrayDynamicIndexing: true}, pNext: [
      {:VkPhysicalDeviceVulkan12Features, %{bufferDeviceAddress: true, shaderSampledImageArrayNonUniformIndexing: true}},
      {:VkPhysicalDeviceVulkan13Features, %{synchronization2: true, dynamicRendering: true}},
      {:VkPhysicalDeviceVulkan14Features, %{maintenance5: true, pushDescriptor: true}}]}, nil, :out))
    Call.bind(instance, device)
    {nil, [queue]} = Vk.vkGetDeviceQueue(device, 0, 0, :out)
    {nil, [memory]} = Vk.vkGetPhysicalDeviceMemoryProperties(gpu, :out)
    pool = ok(Vk.vkCreateCommandPool(device, %{flags: :VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT, queueFamilyIndex: 0}, nil, :out))
    {:VK_SUCCESS, [[list]]} = Vk.vkAllocateCommandBuffers(device, %{commandPool: pool, commandBufferCount: 1}, {:out, 1})
    %{device: device, queue: queue, kinds: memory.memoryTypes, list: list}
  end

  defp allocate(c, need, flags, next) do
    want = Enum.sum_by(flags, &Const.get/1)
    kind = c.kinds |> Enum.with_index() |> Enum.find_value(fn {k, i} -> (Bitwise.band(k.propertyFlags, want) == want and Bitwise.band(need.memoryTypeBits, Bitwise.bsl(1, i)) != 0) && i end)
    ok(Vk.vkAllocateMemory(c.device, %{allocationSize: need.size, memoryTypeIndex: kind, pNext: next}, nil, :out))
  end
  # A buffer that Elixir and the card can both reach: {buffer, address here, address on the card}.
  defp buffer(c, size) do
    usage = [:VK_BUFFER_USAGE_STORAGE_BUFFER_BIT, :VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT, :VK_BUFFER_USAGE_TRANSFER_SRC_BIT, :VK_BUFFER_USAGE_TRANSFER_DST_BIT]
    b = ok(Vk.vkCreateBuffer(c.device, %{size: size, usage: usage}, nil, :out))
    {nil, [need]} = Vk.vkGetBufferMemoryRequirements(c.device, b, :out)
    memory = allocate(c, need, [:VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT, :VK_MEMORY_PROPERTY_HOST_COHERENT_BIT], [{:VkMemoryAllocateFlagsInfo, %{flags: :VK_MEMORY_ALLOCATE_DEVICE_ADDRESS_BIT}}])
    {:VK_SUCCESS, []} = Vk.vkBindBufferMemory(c.device, b, memory, 0)
    {address, []} = Vk.vkGetBufferDeviceAddress(c.device, %{buffer: b})
    {b, ok(Vk.vkMapMemory(c.device, memory, 0, size, 0, :out)), address}
  end
  defp image(c, {w, h}, format, usage, swizzle) do
    i = ok(Vk.vkCreateImage(c.device, %{imageType: :VK_IMAGE_TYPE_2D, format: format, extent: %{width: w, height: h, depth: 1}, mipLevels: 1, arrayLayers: 1, samples: :VK_SAMPLE_COUNT_1_BIT, usage: usage}, nil, :out))
    {nil, [need]} = Vk.vkGetImageMemoryRequirements(c.device, i, :out)
    {:VK_SUCCESS, []} = Vk.vkBindImageMemory(c.device, i, allocate(c, need, [:VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT], nil), 0)
    {i, ok(Vk.vkCreateImageView(c.device, %{image: i, viewType: :VK_IMAGE_VIEW_TYPE_2D, format: format, components: swizzle, subresourceRange: range()}, nil, :out))}
  end
  defp range, do: %{aspectMask: :VK_IMAGE_ASPECT_COLOR_BIT, levelCount: 1, layerCount: 1}
  defp layer, do: %{aspectMask: :VK_IMAGE_ASPECT_COLOR_BIT, layerCount: 1}

  # Draws the records at each time, in an image that no window shows, and gives the pixels back.
  defp render(c, records, letters, paper, times) do
    {w, h} = @size
    {blob, regions} = Enum.map_reduce([{0, 0, 512, 512, paper} | letters], 0, fn {x, y, w, h, bytes}, from ->
      # The place of a copy is a multiple of 4.
      size = Bitwise.band(byte_size(bytes) + 3, -4)
      {{[bytes, <<0::size((size - byte_size(bytes)) * 8)>>], %{bufferOffset: from, imageSubresource: layer(), imageOffset: %{x: x, y: y}, imageExtent: %{width: w, height: h, depth: 1}}}, from + size}
    end) |> then(fn {l, _} -> Enum.unzip(l) end)
    blob = IO.iodata_to_binary(blob)
    {source, here, _} = buffer(c, byte_size(blob))
    Door.poke(here, blob)
    {_, here, records_at} = buffer(c, byte_size(records))
    Door.poke(here, records)
    {_, time, time_at} = buffer(c, 16)
    {back, pixels, _} = buffer(c, w * h * 4)
    rgba = :VK_FORMAT_R8G8B8A8_UNORM
    r = :VK_COMPONENT_SWIZZLE_R
    use = [:VK_IMAGE_USAGE_SAMPLED_BIT, :VK_IMAGE_USAGE_TRANSFER_DST_BIT]
    {letters_i, letters_v} = image(c, {Items.atlas(), Items.atlas()}, :VK_FORMAT_R8_UNORM, use, %{r: r, g: r, b: r, a: r})
    {paper_i, paper_v} = image(c, {512, 512}, rgba, use, %{})
    {target_i, target_v} = image(c, @size, rgba, [:VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT, :VK_IMAGE_USAGE_TRANSFER_SRC_BIT], %{})
    [edge, tile] = for mode <- [:VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE, :VK_SAMPLER_ADDRESS_MODE_REPEAT] do
      ok(Vk.vkCreateSampler(c.device, %{magFilter: :VK_FILTER_LINEAR, minFilter: :VK_FILTER_LINEAR, addressModeU: mode, addressModeV: mode}, nil, :out))
    end
    pipe = Items.pipeline(c.device, rgba)
    all = [srcStageMask: :VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, srcAccessMask: :VK_ACCESS_2_MEMORY_WRITE_BIT, dstStageMask: :VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, dstAccessMask: [:VK_ACCESS_2_MEMORY_READ_BIT, :VK_ACCESS_2_MEMORY_WRITE_BIT]]
    wait = {:vkCmdPipelineBarrier2, [c.list, %{pMemoryBarriers: [Map.new(all)]}]}
    general = :VK_IMAGE_LAYOUT_GENERAL
    begin = fn from -> [
      {:vkBeginCommandBuffer, [c.list, %{}]},
      {:vkCmdPipelineBarrier2, [c.list, %{pImageMemoryBarriers: for(i <- from, do: Map.merge(Map.new(all), %{oldLayout: 0, newLayout: general, image: i, subresourceRange: range()}))}]}] end
    run = fn calls ->
      results = Call.play(calls ++ [{:vkEndCommandBuffer, [c.list]}, {:vkQueueSubmit, [c.queue, 1, [%{pCommandBuffers: [c.list]}], 0]}, {:vkQueueWaitIdle, [c.queue]}])
      assert Enum.all?(results, fn {r, _} -> r in [nil, :VK_SUCCESS] end)
    end
    [paper_r | letters_r] = regions
    run.(begin.([letters_i, paper_i]) ++ [
      {:vkCmdClearColorImage, [c.list, letters_i, general, %{float32: [0.0, 0.0, 0.0, 0.0]}, 1, [range()]]},
      wait,
      {:vkCmdCopyBufferToImage, [c.list, source, letters_i, general, length(letters_r), letters_r]},
      {:vkCmdCopyBufferToImage, [c.list, source, paper_i, general, 1, [paper_r]]}])
    for t <- times do
      Door.poke(time, <<t::little-32>>)
      count = div(byte_size(records), ItemShaders.record_size())
      run.(begin.([target_i]) ++ [wait, {:vkCmdBeginRendering, [c.list, %{renderArea: %{extent: %{width: w, height: h}}, layerCount: 1, pColorAttachments: [
        %{imageView: target_v, imageLayout: general, loadOp: :VK_ATTACHMENT_LOAD_OP_CLEAR, storeOp: :VK_ATTACHMENT_STORE_OP_STORE}]}]}] ++
        Items.draw(c.list, pipe, @size, [{letters_v, edge}, {paper_v, tile}], {records_at, time_at}, count) ++
        [{:vkCmdEndRendering, [c.list]}, wait, {:vkCmdCopyImageToBuffer, [c.list, target_i, general, back, 1, [%{imageSubresource: layer(), imageExtent: %{width: w, height: h, depth: 1}}]]}, wait])
      Door.peek(pixels, w * h * 4)
    end
  end
end
