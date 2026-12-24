defmodule Vole.Paint do
  @moduledoc "What the card needs to draw items: the pipeline, the image of the letters and the image of the paper."
  import Vole.Screen, only: [ok: 1, range: 0]
  alias Vole.{Items, ItemShaders, Screen, Vk}

  @general :VK_IMAGE_LAYOUT_GENERAL

  @doc "`paper` holds the pixels of `Vole.Raster.paper/0`, and `letters` all letters that `Vole.Items.build/3` gave since the image was empty."
  def new(s, paper, letters) do
    [edge, tile] = for mode <- [:VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE, :VK_SAMPLER_ADDRESS_MODE_REPEAT] do
      ok(Vk.vkCreateSampler(s.device, %{magFilter: :VK_FILTER_LINEAR, minFilter: :VK_FILTER_LINEAR, addressModeU: mode, addressModeV: mode}, nil, :out))
    end
    p = %{pipe: Items.pipeline(s.device, Screen.format()), samplers: [edge, tile],
          letters: letters(s), old: [], paper: Screen.image(s, {512, 512}, :VK_FORMAT_R8G8B8A8_UNORM)}
    copy(s, [{p.paper.image, [{0, 0, 512, 512, paper}]}, {p.letters.image, letters}], &first(&1, p.letters, [p.paper]))
    p
  end

  @doc "A new image with only these `letters`, because the old one is full. Lists that draw can go on with the old one, until `free_old/2`."
  def again(s, p, letters) do
    p = %{p | letters: letters(s), old: [p.letters | p.old]}
    copy(s, [{p.letters.image, letters}], &first(&1, p.letters, []))
    p
  end

  @doc "Frees the images that `again/3` replaced. No list on the card may use them."
  def free_old(s, p) do
    Vk.Call.play(gone(s.device, p.old))
    %{p | old: []}
  end

  defp letters(s) do
    r = :VK_COMPONENT_SWIZZLE_R
    Screen.image(s, {Items.atlas(), Items.atlas()}, :VK_FORMAT_R8_UNORM, %{r: r, g: r, b: r, a: r})
  end
  # New images, and the one of the letters is empty.
  defp first(l, letters, others) do
    [
      barrier(l, pImageMemoryBarriers: for(i <- [letters | others], do: Map.merge(all(), %{oldLayout: :VK_IMAGE_LAYOUT_UNDEFINED, newLayout: @general, image: i.image, subresourceRange: range()}))),
      {:vkCmdClearColorImage, [l, letters.image, @general, %{float32: [0.0, 0.0, 0.0, 0.0]}, 1, [range()]]},
      barrier(l, pMemoryBarriers: [all()])
    ]
  end

  @doc "Copies new letters to the card. Lists that draw can go on, because no old letter changes."
  def add(_, _, []), do: :ok
  def add(s, p, letters), do: copy(s, [{p.letters.image, letters}], fn _ -> [] end)

  @doc "Command lists that draw `records` into the images of the window, over the `scene` of `Screen.record/4`, and the buffer that they read."
  def lists(s, c, p, records, scene \\ nil) do
    b = Screen.buffer(s, max(byte_size(records), 16))
    Vk.Door.poke(b.host, records)
    images = Enum.zip([p.letters.view, p.paper.view], p.samplers)
    count = div(byte_size(records), ItemShaders.record_size())
    try do
      {Screen.record(s, c, fn l, _, time -> Items.draw(l, p.pipe, c.size, images, {b.device, time}, count) end, scene), b}
    catch
      {:scene, _, _, _} = failed -> Screen.free_buffer(s, b); throw(failed)
    end
  end

  def free(s, p) do
    {pipeline, layout, set} = p.pipe
    d = s.device
    Vk.Call.play([{:vkDestroyPipeline, [d, pipeline, nil]}, {:vkDestroyPipelineLayout, [d, layout, nil]}, {:vkDestroyDescriptorSetLayout, [d, set, nil]}] ++
      for(x <- p.samplers, do: {:vkDestroySampler, [d, x, nil]}) ++ gone(d, [p.letters, p.paper | p.old]))
    :ok
  end
  defp gone(d, images), do: for(i <- images, call <- [{:vkDestroyImageView, [d, i.view, nil]}, {:vkDestroyImage, [d, i.image, nil]}, {:vkFreeMemory, [d, i.memory, nil]}], do: call)

  # Copies `{x, y, w, h, bytes}` into images over the queue for uploads, and waits for it. `first` gives the calls before the copies.
  defp copy(s, copies, first) do
    {copies, {_, bytes}} = Enum.map_reduce(copies, {0, []}, fn {image, parts}, acc ->
      {regions, acc} = Enum.map_reduce(parts, acc, fn {x, y, w, h, b}, {at, bytes} ->
        {%{bufferOffset: at, imageSubresource: %{aspectMask: :VK_IMAGE_ASPECT_COLOR_BIT, layerCount: 1}, imageOffset: %{x: x, y: y}, imageExtent: %{width: w, height: h, depth: 1}},
         {at + byte_size(b), [bytes, b]}}
      end)
      {{image, regions}, acc}
    end)
    bytes = IO.iodata_to_binary(bytes)
    b = Screen.buffer(s, byte_size(bytes))
    Vk.Door.poke(b.host, bytes)
    pool = ok(Vk.vkCreateCommandPool(s.device, %{queueFamilyIndex: 0}, nil, :out))
    [l] = ok(Vk.vkAllocateCommandBuffers(s.device, %{commandPool: pool, commandBufferCount: 1}, {:out, 1}))
    # A fence, because this queue can be the one of the frames too. A wait for the queue would then hold up the frames.
    fence = ok(Vk.vkCreateFence(s.device, %{}, nil, :out))
    Screen.play!([{:vkBeginCommandBuffer, [l, %{}]}] ++ first.(l) ++
      for({i, r} <- copies, r != [], do: {:vkCmdCopyBufferToImage, [l, b.buffer, i, @general, length(r), r]}) ++
      [barrier(l, pMemoryBarriers: [all()]), {:vkEndCommandBuffer, [l]}, {:vkQueueSubmit, [s.uploads, 1, [%{pCommandBuffers: [l]}], fence]}, {:vkWaitForFences, [s.device, 1, [fence], true, 0xFFFFFFFFFFFFFFFF]}])
    Vk.vkDestroyFence(s.device, fence, nil)
    Vk.vkDestroyCommandPool(s.device, pool, nil)
    Screen.free_buffer(s, b)
    :ok
  end

  defp barrier(l, what), do: {:vkCmdPipelineBarrier2, [l, Map.new(what)]}
  defp all, do: %{srcStageMask: :VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, srcAccessMask: :VK_ACCESS_2_MEMORY_WRITE_BIT, dstStageMask: :VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                  dstAccessMask: [:VK_ACCESS_2_MEMORY_READ_BIT, :VK_ACCESS_2_MEMORY_WRITE_BIT]}
end
