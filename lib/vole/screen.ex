defmodule Vole.Screen do
  @moduledoc """
  A window with Vulkan in it: the window, the card, the images of the window (a chain) and the orders for the frame thread.
  The process that calls `open/3` gets the messages of the window and of the frame thread.
  """
  import Bitwise
  alias Vole.Vk
  alias Vole.Vk.{Call, Door}

  @format :VK_FORMAT_B8G8R8A8_UNORM
  # What Vole needs from the card. `card/3` says what a card lacks.
  @extensions ["VK_KHR_swapchain"]
  @features [
    core: %{shaderSampledImageArrayDynamicIndexing: true},
    VkPhysicalDeviceVulkan12Features: %{bufferDeviceAddress: true, scalarBlockLayout: true, runtimeDescriptorArray: true, shaderSampledImageArrayNonUniformIndexing: true},
    VkPhysicalDeviceVulkan14Features: %{maintenance5: true, pushDescriptor: true},
    VkPhysicalDeviceVulkan13Features: %{synchronization2: true, dynamicRendering: true}
  ]
  # What Vole uses when the card has it: the extension, its features, and the extensions of this list that it needs. Those stand before it.
  @optional [
    {"VK_KHR_present_id2", [VkPhysicalDevicePresentId2FeaturesKHR: %{presentId2: true}], []},
    {"VK_KHR_calibrated_timestamps", [], []},
    {"VK_EXT_present_timing", [VkPhysicalDevicePresentTimingFeaturesEXT: %{presentTiming: true}], ["VK_KHR_present_id2", "VK_KHR_calibrated_timestamps"]},
    {"VK_KHR_present_mode_fifo_latest_ready", [VkPhysicalDevicePresentModeFifoLatestReadyFeaturesKHR: %{presentModeFifoLatestReady: true}], []}
  ]
  # A separate card, then one inside the processor. Software that draws without a card is last.
  @kinds [:VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU, :VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU, :VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU, :VK_PHYSICAL_DEVICE_TYPE_OTHER,
          :VK_PHYSICAL_DEVICE_TYPE_CPU]

  # `id` names the device. A new device has another one, and the numbers of Vulkan can come again.
  # `extras` are the optional extensions that are on, and `queues` is 1 or 2. With 1, `uploads` is the same queue as `queue`.
  defstruct [:id, :instance, :card, :device, :extras, :queues, :queue, :uploads, :hwnd, :hinstance, :surface, :messenger, :memory, :stages, :ns_per_tick]

  def format, do: @format

  @doc """
  Opens a window at `{x, y, width, height}` (outer size, real pixels). Options: `focus: false` takes no focus,
  `layer: true` turns the validation layer on (`{:vulkan, ...}` messages, see `Vole.Vk.Door.listen/1`).
  `window: {hwnd, hinstance}` uses a window that is open already, after `drop/1`. `features:` and `without:` as in `Vole.open/1`.
  """
  def open(title, {x, y, w, h}, opts \\ []) do
    # Each step makes one thing and puts it into the struct. When a step raises, all things before it are freed.
    Enum.reduce([
      fn s ->
        Call.bind()
        {layers, debug} = if opts[:layer], do: {["VK_LAYER_KHRONOS_validation"], ["VK_EXT_debug_utils"]}, else: {[], []}
        %{s | instance: ok(Vk.vkCreateInstance(%{pApplicationInfo: %{apiVersion: :VK_API_VERSION_1_4}, ppEnabledLayerNames: layers,
          ppEnabledExtensionNames: ["VK_KHR_surface", "VK_KHR_win32_surface", "VK_KHR_get_surface_capabilities2" | debug]}, nil, :out))}
      end,
      fn s ->
        Call.bind(s.instance)
        if opts[:layer] do
          {user, messenger, _, _} = Door.listen(self())
          %{s | messenger: ok(Vk.vkCreateDebugUtilsMessengerEXT(s.instance, %{pfnUserCallback: messenger, pUserData: user,
            messageSeverity: [:VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT, :VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT],
            messageType: [:VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT]}, nil, :out))}
        else
          s
        end
      end,
      &device(&1, opts[:features] || [], opts[:without] || []),
      fn s ->
        Call.bind(s.instance, s.device)
        [queue | more] = for i <- 0..(s.queues - 1), do: s.device |> Vk.vkGetDeviceQueue(0, i, :out) |> then(fn {nil, [q]} -> q end)
        :ok = Door.share_queue(if(more == [], do: 1, else: 0))
        {hwnd, hinstance} = opts[:window] || Door.window_open(self(), title, x, y, w, h, if(opts[:focus] == false, do: 4, else: 5))
        hwnd != 0 || raise "Windows opened no window"
        %{s | queue: queue, uploads: List.first(more, queue), hwnd: hwnd, hinstance: hinstance}
      end,
      fn s -> %{s | surface: ok(Vk.vkCreateWin32SurfaceKHR(s.instance, %{hinstance: s.hinstance, hwnd: s.hwnd}, nil, :out))} end,
      fn s ->
        {:VK_SUCCESS, [true]} = Vk.vkGetPhysicalDeviceSurfaceSupportKHR(s.card, 0, s.surface, :out)
        {nil, [memory]} = Vk.vkGetPhysicalDeviceMemoryProperties(s.card, :out)
        {nil, [properties]} = Vk.vkGetPhysicalDeviceProperties(s.card, :out)
        %{s | memory: memory.memoryTypes, ns_per_tick: properties.limits.timestampPeriod, stages: capabilities(s).stages}
      end
    ], %__MODULE__{id: make_ref()}, fn step, s ->
      try do
        step.(s)
      rescue
        e ->
          drop(s)
          if s.hwnd && !opts[:window], do: Door.window_post(s.hwnd, 0x8001, 0, 0)
          reraise e, __STACKTRACE__
      end
    end)
  end

  defp device(s, more, without) do
    # The features that Vole needs stay on, whatever the program says.
    wanted = Keyword.merge(more, @features, fn _, theirs, ours -> Map.merge(theirs, ours) end)
    c = case card(s.instance, wanted, without) do
      {:ok, c} -> c
      {:error, why} -> raise why
    end
    extras = Enum.reduce(@optional, [], fn {e, features, needs}, on -> if e in c.extensions and needs -- on == [] and missing(c, features) == [], do: [e | on], else: on end)
    {core, structs} = Keyword.pop!(wanted ++ for({e, features, _} <- @optional, e in extras, f <- features, do: f), :core)
    # Queue 0 belongs to the frame thread. Uploads use queue 1, so neither one waits for the other. A card with one queue has it for both.
    queues = min(c.queues, 2)
    %{s | card: c.card, extras: extras, queues: queues, device: ok(Vk.vkCreateDevice(c.card, %{pQueueCreateInfos: [%{queueFamilyIndex: 0, pQueuePriorities: Enum.take([1.0, 0.5], queues)}],
      pEnabledFeatures: core, ppEnabledExtensionNames: @extensions ++ extras, pNext: structs}, nil, :out))}
  end

  @doc false
  # The card that `open/3` takes, as `{:ok, what it has}` or `{:error, text}`. `wanted` is features as in `Vole.open/1`, and `without` its test option.
  def card(instance, wanted \\ @features, without \\ []) do
    unknown = without -- [:second_queue | @extensions ++ for({e, _, _} <- @optional, do: e)]
    unknown == [] || raise ArgumentError, "without: does not know #{inspect(unknown)}"
    {:VK_SUCCESS, [_, cards]} = Vk.vkEnumeratePhysicalDevices(instance, :out, {:out, 8})
    cards |> Enum.map(&has(&1, wanted, without)) |> choose(wanted)
  end

  defp has(card, wanted, without) do
    {nil, [p]} = Vk.vkGetPhysicalDeviceProperties(card, :out)
    c = %{card: card, name: p.deviceName, kind: p.deviceType, version: p.apiVersion, queues: 0, extensions: [], features: []}
    # An older card does not know the structs below.
    if c.version < Vk.Const.get(:VK_API_VERSION_1_4) do
      c
    else
      {:VK_SUCCESS, [_, found]} = Vk.vkEnumerateDeviceExtensionProperties(card, nil, :out, {:out, 1000})
      extensions = for(e <- found, do: e.extensionName) -- without
      {nil, [_, [family | _]]} = Vk.vkGetPhysicalDeviceQueueFamilyProperties(card, :out, {:out, 8})
      queues = if (family.queueFlags &&& Vk.Const.get(:VK_QUEUE_GRAPHICS_BIT)) != 0, do: family.queueCount, else: 0
      asked = for {name, _} <- wanted ++ for({e, features, _} <- @optional, e in extensions, f <- features, do: f), name != :core, do: {name, %{}}
      {nil, [all]} = Vk.vkGetPhysicalDeviceFeatures2(card, %{pNext: asked})
      %{c | queues: if(:second_queue in without, do: min(queues, 1), else: queues), extensions: extensions, features: [{:core, all.features} | all.pNext]}
    end
  end

  @doc false
  # The first card that has all, by its kind. Cards of one kind stay in the order of the driver.
  def choose([], _), do: {:error, "this PC has no card for Vulkan"}
  def choose(cards, wanted) do
    cards = for c <- Enum.sort_by(cards, fn c -> Enum.find_index(@kinds, &(&1 == c.kind)) end), do: {c, lacks(c, wanted)}
    case List.keyfind(cards, [], 1) do
      {c, _} -> {:ok, c}
      nil -> {:error, "no card of this PC has all that this program needs:" <> for({c, lacks} <- cards, into: "", do: "\n  #{c.name} has no #{Enum.join(lacks, ", ")}")}
    end
  end
  defp lacks(c, wanted) do
    if c.version < Vk.Const.get(:VK_API_VERSION_1_4) do
      ["Vulkan 1.4 (it has #{c.version >>> 22 &&& 0x7F}.#{c.version >>> 12 &&& 0x3FF})"]
    else
      (@extensions -- c.extensions) ++ if(c.queues == 0, do: ["graphics in its first queue family"], else: []) ++ missing(c, wanted)
    end
  end
  defp missing(c, wanted), do: for({set, features} <- wanted, {f, true} <- features, c.features[set][f] != true, do: f)

  @doc "The size of the window's inside (`{0, 0}` when it is minimized), the stages whose time the driver reports (0 without VK_EXT_present_timing), and if the frames can have numbers."
  def capabilities(s) do
    {:VK_SUCCESS, [c]} = Vk.vkGetPhysicalDeviceSurfaceCapabilities2KHR(s.card, %{surface: s.surface}, %{pNext:
      for({e, struct} <- [{"VK_KHR_present_id2", :VkSurfaceCapabilitiesPresentId2KHR}, {"VK_EXT_present_timing", :VkPresentTimingSurfaceCapabilitiesEXT}], e in s.extras, do: {struct, %{}})})
    ids = match?(%{presentId2Supported: true}, c.pNext[:VkSurfaceCapabilitiesPresentId2KHR])
    timing = c.pNext[:VkPresentTimingSurfaceCapabilitiesEXT]
    size = c.surfaceCapabilities.currentExtent
    %{size: {size.width, size.height}, ids: ids, stages: if(ids && timing && timing.presentTimingSupported, do: timing.presentStageQueries, else: 0),
      usage: c.surfaceCapabilities.supportedUsageFlags,
      # 0 is no limit.
      images: {c.surfaceCapabilities.minImageCount, if(c.surfaceCapabilities.maxImageCount > 0, do: c.surfaceCapabilities.maxImageCount, else: 16)}}
  end

  @doc """
  Makes the images of the window, with their locks and time blocks. Options: `mode:` a present mode, `images:` their number (more than the card
  allows would end the BEAM, so it is limited), `free: true` draws a frame for each free image, and not one for each refresh of the screen,
  `log:` how many frames the frame thread writes down, `input:` the size of the input block that `show/4` gets (`Vole.Vk.Door.mouse_lock/3`),
  `stage:` the first stage of the lists that uses the image, when it is not the color output. Returns nil when the window is minimized.
  """
  def chain(s, opts \\ []) do
    %{size: {w, h}, ids: ids, stages: stages, usage: usage, images: {least, most}} = capabilities(s)
    if w > 0 and h > 0 do
      log = opts[:log] || 0
      stages = if log > 0, do: stages, else: 0
      # shortcut: no STORAGE, so a compute shader draws into an image of its own and copies it.
      copies = if (usage &&& Vk.Const.get(:VK_IMAGE_USAGE_TRANSFER_DST_BIT)) != 0, do: [:VK_IMAGE_USAGE_TRANSFER_DST_BIT], else: []
      flags = if(ids, do: [:VK_SWAPCHAIN_CREATE_PRESENT_ID_2_BIT_KHR], else: []) ++ if(stages != 0, do: [:VK_SWAPCHAIN_CREATE_PRESENT_TIMING_BIT_EXT], else: [])
      swapchain = ok(Vk.vkCreateSwapchainKHR(s.device, %{flags: flags, surface: s.surface, minImageCount: (opts[:images] || 5) |> max(least) |> min(most), imageFormat: @format,
        imageColorSpace: :VK_COLOR_SPACE_SRGB_NONLINEAR_KHR, imageExtent: %{width: w, height: h}, imageArrayLayers: 1,
        imageUsage: [:VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT, :VK_IMAGE_USAGE_TRANSFER_SRC_BIT | copies], preTransform: :VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR,
        compositeAlpha: :VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR, presentMode: opts[:mode] || mode(s), clipped: true}, nil, :out))
      {:VK_SUCCESS, [n, images]} = Vk.vkGetSwapchainImagesKHR(s.device, swapchain, :out, {:out, 16})
      if stages != 0, do: {:VK_SUCCESS, []} = Vk.vkSetSwapchainPresentTimingQueueSizeEXT(s.device, swapchain, log)
      # Whole cache lines for each image: the time, and from place 16 on the input block without its write number.
      room = div(16 + (opts[:input] || 0) + 63, 64) * 64
      time = buffer(s, n * room)
      # The program's part is zero until the first good copy.
      Door.poke(time.host, <<0::size(n * room * 8)>>)
      many = fn count, call -> for _ <- 1..count, do: ok(call.()) end
      %{swapchain: swapchain, window: if(opts[:free], do: 0, else: s.hwnd), size: {w, h}, ids: ids, stages: stages, time: time, room: room, time_at: for(i <- 0..(n - 1), do: time.device + i * room), stage: opts[:stage] || :VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT,
        domain: if(stages != 0, do: domain(s, swapchain)),
        images: images, views: for(i <- images, do: ok(Vk.vkCreateImageView(s.device, %{image: i, viewType: :VK_IMAGE_VIEW_TYPE_2D, format: @format,
          subresourceRange: range()}, nil, :out))),
        drawn: many.(n, fn -> Vk.vkCreateSemaphore(s.device, %{}, nil, :out) end),
        semaphores: many.(n + 1, fn -> Vk.vkCreateSemaphore(s.device, %{}, nil, :out) end),
        fences: many.(n, fn -> Vk.vkCreateFence(s.device, %{flags: [:VK_FENCE_CREATE_SIGNALED_BIT]}, nil, :out) end),
        lists: ok(Vk.vkCreateCommandPool(s.device, %{queueFamilyIndex: 0}, nil, :out)),
        times: ok(Vk.vkCreateQueryPool(s.device, %{queryType: :VK_QUERY_TYPE_TIMESTAMP, queryCount: n * 2}, nil, :out)),
        log: if(log > 0, do: Door.hold(log * 80)), log_len: log}
    end
  end

  # Windows shows the newest frame in this mode. With FIFO it dropped frames in groups, and a frame came 29 ms late.
  defp mode(s) do
    {:VK_SUCCESS, [n, modes]} = Vk.vkGetPhysicalDeviceSurfacePresentModesKHR(s.card, s.surface, :out, {:out, 16})
    latest = if "VK_KHR_present_mode_fifo_latest_ready" in s.extras, do: [:VK_PRESENT_MODE_FIFO_LATEST_READY_KHR], else: []
    # Each card has FIFO.
    Enum.find([:VK_PRESENT_MODE_MAILBOX_KHR] ++ latest ++ [:VK_PRESENT_MODE_FIFO_KHR], &(&1 in Enum.take(modes, n)))
  end

  # A clock for the times on the screen: the one of the frame thread when the driver has it, else the one of the window.
  defp domain(s, swapchain) do
    {:VK_SUCCESS, [d, _]} = Vk.vkGetSwapchainTimeDomainPropertiesEXT(s.device, swapchain, %{timeDomainCount: 16, pTimeDomains: {:out, 16}, pTimeDomainIds: {:out, 16}}, :out)
    all = Enum.zip(d.pTimeDomains, d.pTimeDomainIds) |> Enum.take(d.timeDomainCount)
    List.keyfind(all, :VK_TIME_DOMAIN_QUERY_PERFORMANCE_COUNTER_KHR, 0) || hd(all)
  end

  @doc "Frees a chain. First stops the frame thread and waits for its queue."
  def free(s, c) do
    :ok = stop()
    idle(Vk.vkQueueWaitIdle(s.queue))
    d = s.device
    Call.play(
      for(v <- c.views, do: {:vkDestroyImageView, [d, v, nil]}) ++ for(x <- c.drawn ++ c.semaphores, do: {:vkDestroySemaphore, [d, x, nil]}) ++
      for(f <- c.fences, do: {:vkDestroyFence, [d, f, nil]}) ++
      [{:vkDestroyCommandPool, [d, c.lists, nil]}, {:vkDestroyQueryPool, [d, c.times, nil]}, {:vkDestroySwapchainKHR, [d, c.swapchain, nil]},
       {:vkDestroyBuffer, [d, c.time.buffer, nil]}, {:vkFreeMemory, [d, c.time.memory, nil]}])
    :ok
  end

  @doc "Closes the window and the device."
  def close(s) do
    :ok = drop(s)
    Door.window_post(s.hwnd, 0x8001, 0, 0)
    :ok
  end

  @doc "Closes the device and the instance, and keeps the window. `open/3` with `window:` makes them again."
  def drop(s) do
    :ok = stop()
    if s.device, do: idle(Vk.vkDeviceWaitIdle(s.device))
    if s.surface, do: Vk.vkDestroySurfaceKHR(s.instance, s.surface, nil)
    if s.device, do: Vk.vkDestroyDevice(s.device, nil)
    if s.messenger, do: Vk.vkDestroyDebugUtilsMessengerEXT(s.instance, s.messenger, nil)
    if s.instance, do: Vk.vkDestroyInstance(s.instance, nil)
    :ok
  end

  @doc """
  Stops the frame thread. The thread is busy while the card hangs or Windows holds an image, and both end after some seconds. It raises after 30 s, because the caller
  must not free what the thread still uses. The thread belongs to the BEAM: when it never comes back, only a new BEAM helps.
  """
  def stop(tries \\ 15) do
    case Door.frame_stop() do
      :ok -> :ok
      {:busy, step} when tries > 1 -> if(tries == 15, do: :logger.warning("the frame thread does not stop, it waits in the step #{step}")); stop(tries - 1)
      {:busy, step} -> raise "the frame thread did not stop in 30 s, it waits in the step #{step}"
    end
  end

  # A lost device does no work any more, so it is idle too.
  defp idle({r, []}) when r in [:VK_SUCCESS, :VK_ERROR_DEVICE_LOST], do: :ok

  @doc """
  Draws `lists` (from `record/3`) once more into an image of the window at the time `micros`, and reads this image back from the
  card: `{width, height, pixels}`, 4 bytes (red, green, blue, alpha) for each pixel. It stops the frame thread. The chain cannot
  go on after it: call `free/2` and make a new one. `input` is the one of `show/4`.
  """
  def read(s, c, lists, micros, input \\ nil) do
    # A larger block would go into the next time block, or past the memory.
    input && elem(input, 1) + 8 > c.room && raise ArgumentError, "an input block of #{elem(input, 1)} bytes is too large for this chain"
    :ok = stop()
    idle(Vk.vkQueueWaitIdle(s.queue))
    fence = ok(Vk.vkCreateFence(s.device, %{}, nil, :out))
    i = ok(Vk.vkAcquireNextImageKHR(s.device, c.swapchain, 2_000_000_000, 0, fence, :out))
    {:VK_SUCCESS, []} = Vk.vkWaitForFences(s.device, 1, [fence], true, 2_000_000_000)
    Door.poke(c.time.host + i * c.room, <<micros::little-32>>)
    if input, do: copy(input, c.time.host + i * c.room)
    {w, h} = c.size
    b = buffer(s, w * h * 4)
    [l] = ok(Vk.vkAllocateCommandBuffers(s.device, %{commandPool: c.lists, commandBufferCount: 1}, {:out, 1}))
    source = :VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL
    play!([
      {:vkBeginCommandBuffer, [l, %{}]},
      {:vkCmdPipelineBarrier2, [l, %{pImageMemoryBarriers: [%{image: Enum.at(c.images, i), subresourceRange: range(), srcQueueFamilyIndex: :VK_QUEUE_FAMILY_IGNORED,
        dstQueueFamilyIndex: :VK_QUEUE_FAMILY_IGNORED, srcStageMask: :VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, srcAccessMask: :VK_ACCESS_2_MEMORY_WRITE_BIT,
        dstStageMask: :VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, dstAccessMask: :VK_ACCESS_2_TRANSFER_READ_BIT, oldLayout: :VK_IMAGE_LAYOUT_PRESENT_SRC_KHR, newLayout: source}]}]},
      {:vkCmdCopyImageToBuffer, [l, Enum.at(c.images, i), source, b.buffer, 1, [%{imageSubresource: %{aspectMask: :VK_IMAGE_ASPECT_COLOR_BIT, layerCount: 1}, imageExtent: %{width: w, height: h, depth: 1}}]]},
      {:vkCmdPipelineBarrier2, [l, %{pMemoryBarriers: [%{srcStageMask: :VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, srcAccessMask: :VK_ACCESS_2_TRANSFER_WRITE_BIT,
        dstStageMask: :VK_PIPELINE_STAGE_2_HOST_BIT, dstAccessMask: :VK_ACCESS_2_HOST_READ_BIT}]}]},
      {:vkEndCommandBuffer, [l]},
      {:vkQueueSubmit, [s.queue, 1, [%{pCommandBuffers: [Enum.at(lists, i), l]}], 0]},
      {:vkQueueWaitIdle, [s.queue]}])
    pixels = for <<blue, green, red, alpha <- Door.peek(b.host, w * h * 4)>>, into: <<>>, do: <<red, green, blue, alpha>>
    free_buffer(s, b)
    Vk.vkDestroyFence(s.device, fence, nil)
    {w, h, pixels}
  end

  # The rule of the frame thread. While the program changes its part, the image keeps the last one that it got.
  defp copy({at, size}, to) do
    <<before::little-64, sums::binary-16, rest::binary>> = Door.peek(at, size)
    Door.poke(to + 16, sums)
    if (before &&& 1) == 0 and Door.peek(at, 8) == <<before::little-64>>, do: Door.poke(to + 32, rest)
  end

  @doc """
  Records a command list for each image. `draw` gets the list, the number of the image and the address of its time block, and
  returns the calls inside the rendering. `scene` is the function of `Vole.scene/2`, and its calls run before the rendering. An error of it, of its
  calls, or of the end of the list is thrown as `{:scene, kind, error, trace}`. The lists of this run then go with the chain.
  """
  def record(s, c, draw, scene \\ nil) do
    n = length(c.images)
    lists = ok(Vk.vkAllocateCommandBuffers(s.device, %{commandPool: c.lists, commandBufferCount: n}, {:out, n}))
    {w, h} = c.size
    area = %{extent: %{width: w, height: h}}
    for {l, i} <- Enum.with_index(lists) do
      image = Enum.at(c.images, i)
      stage = :VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT
      change = fn b -> {:vkCmdPipelineBarrier2, [l, %{pImageMemoryBarriers: [Map.merge(%{image: image, subresourceRange: range(), srcQueueFamilyIndex: :VK_QUEUE_FAMILY_IGNORED,
        dstQueueFamilyIndex: :VK_QUEUE_FAMILY_IGNORED, srcStageMask: stage}, b)]}]} end
      target = :VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL
      Call.play([
        {:vkBeginCommandBuffer, [l, %{}]},
        {:vkCmdResetQueryPool, [l, c.times, i * 2, 2]},
        # The same stage as the wait for the image, so the wait is not in the card's time.
        change.(%{srcStageMask: c.stage, dstStageMask: stage, dstAccessMask: :VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT, oldLayout: :VK_IMAGE_LAYOUT_UNDEFINED, newLayout: target}),
        {:vkCmdWriteTimestamp2, [l, stage, c.times, i * 2]}
      ])
      if scene do
        program(scene, %{screen: s, list: l, index: i, image: image, view: Enum.at(c.views, i), size: c.size, time: Enum.at(c.time_at, i)})
        # The pictures wait for all that the scene did.
        play!([change.(%{srcStageMask: :VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, srcAccessMask: :VK_ACCESS_2_MEMORY_WRITE_BIT, dstStageMask: stage,
          dstAccessMask: [:VK_ACCESS_2_COLOR_ATTACHMENT_READ_BIT, :VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT], oldLayout: target, newLayout: target})])
      end
      results = Call.play([
        {:vkCmdBeginRendering, [l, %{renderArea: area, layerCount: 1, pColorAttachments: [%{imageView: Enum.at(c.views, i), imageLayout: target,
          loadOp: if(scene, do: :VK_ATTACHMENT_LOAD_OP_LOAD, else: :VK_ATTACHMENT_LOAD_OP_CLEAR), storeOp: :VK_ATTACHMENT_STORE_OP_STORE}]}]},
        {:vkCmdSetViewport, [l, 0, 1, [%{width: w * 1.0, height: h * 1.0, maxDepth: 1.0}]]},
        {:vkCmdSetScissor, [l, 0, 1, [area]]}
      ] ++ draw.(l, i, Enum.at(c.time_at, i)) ++ [
        {:vkCmdEndRendering, [l]},
        change.(%{srcAccessMask: :VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT, oldLayout: target, newLayout: :VK_IMAGE_LAYOUT_PRESENT_SRC_KHR}),
        {:vkCmdWriteTimestamp2, [l, :VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, c.times, i * 2 + 1]},
        {:vkEndCommandBuffer, [l]}
      ])
      {r, []} = List.last(results)
      # The card can say only here that it did not take the calls of the scene.
      r == :VK_SUCCESS || if(scene, do: throw({:scene, :error, %RuntimeError{message: "Vulkan says #{r} (vkEndCommandBuffer)"}, []}), else: raise("Vulkan says #{r} (vkEndCommandBuffer)"))
    end
    lists
  end
  # A throw, so nobody takes an error of the program for a lost card.
  defp program(scene, frame) do
    play!(scene.(frame))
  catch
    kind, e -> throw({:scene, kind, e, __STACKTRACE__})
  end

  @doc """
  Hands recorded lists to the frame thread. Options: `zero:` the clock tick that is time 0; `end:` the clock tick after which nothing moves; `id:` comes back in the messages;
  `input: {address, size}` the input block (`Vole.Vk.Door.mouse_lock/3`) that each frame gets, for a chain with the same `input:` size.
  """
  def show(s, c, lists, opts \\ []) do
    {log, log_len} = if c.log, do: {elem(c.log, 1), c.log_len}, else: {0, 0}
    {input, input_len} = opts[:input] || {0, 0}
    head = [opts[:id] || 0, s.device, s.queue, c.swapchain] ++
      for(f <- ~w(vkAcquireNextImage2KHR vkQueueSubmit2 vkQueuePresentKHR vkWaitForFences vkResetFences vkGetQueryPoolResults)a, do: Call.address(f)) ++
      [c.window, opts[:end] || 0, opts[:zero] || 0, c.times, c.stages, if(c.domain, do: elem(c.domain, 1), else: 0), log, log_len, input, input_len, c.room, Vk.Const.get(c.stage), if(c.ids, do: 1, else: 0), length(lists)]
    images = Enum.zip_with([lists, Enum.to_list(0..(length(lists) - 1)), c.drawn, c.fences], fn [l, i, drawn, fence] -> [l, c.time.host + i * c.room, drawn, fence] end)
    Door.frame_order(self(), for(v <- List.flatten([head, images, c.semaphores]), into: <<>>, do: <<v::little-64>>))
  end

  @doc "A buffer that both sides reach: `host` is its address for `Vole.Vk.Door.poke/2`, `device` the one for shaders."
  def buffer(s, size) do
    b = ok(Vk.vkCreateBuffer(s.device, %{size: size, usage: [:VK_BUFFER_USAGE_STORAGE_BUFFER_BIT, :VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT,
      :VK_BUFFER_USAGE_TRANSFER_SRC_BIT, :VK_BUFFER_USAGE_TRANSFER_DST_BIT]}, nil, :out))
    {nil, [need]} = Vk.vkGetBufferMemoryRequirements(s.device, b, :out)
    m = memory(s, need, [:VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT, :VK_MEMORY_PROPERTY_HOST_COHERENT_BIT], VkMemoryAllocateFlagsInfo: %{flags: [:VK_MEMORY_ALLOCATE_DEVICE_ADDRESS_BIT]})
    {:VK_SUCCESS, []} = Vk.vkBindBufferMemory(s.device, b, m, 0)
    host = ok(Vk.vkMapMemory(s.device, m, 0, :VK_WHOLE_SIZE, 0, :out))
    {device, []} = Vk.vkGetBufferDeviceAddress(s.device, %{buffer: b})
    %{buffer: b, memory: m, host: host, device: device, size: size}
  end
  def free_buffer(s, b), do: Call.play([{:vkDestroyBuffer, [s.device, b.buffer, nil]}, {:vkFreeMemory, [s.device, b.memory, nil]}])

  @doc "An image on the card that shaders read and copies fill. `parts` is the order of its colors (VkComponentMapping)."
  def image(s, {w, h}, format, parts \\ %{}) do
    i = ok(Vk.vkCreateImage(s.device, %{imageType: :VK_IMAGE_TYPE_2D, format: format, extent: %{width: w, height: h, depth: 1}, mipLevels: 1, arrayLayers: 1,
      samples: :VK_SAMPLE_COUNT_1_BIT, usage: [:VK_IMAGE_USAGE_SAMPLED_BIT, :VK_IMAGE_USAGE_TRANSFER_DST_BIT]}, nil, :out))
    {nil, [need]} = Vk.vkGetImageMemoryRequirements(s.device, i, :out)
    m = memory(s, need, [:VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT], nil)
    {:VK_SUCCESS, []} = Vk.vkBindImageMemory(s.device, i, m, 0)
    view = ok(Vk.vkCreateImageView(s.device, %{image: i, viewType: :VK_IMAGE_VIEW_TYPE_2D, format: format, components: parts, subresourceRange: range()}, nil, :out))
    %{image: i, memory: m, view: view}
  end

  defp memory(s, need, flags, next) do
    wanted = Enum.sum_by(flags, &Vk.Const.get/1)
    kind = s.memory |> Enum.with_index() |> Enum.find_value(fn {m, i} -> (need.memoryTypeBits >>> i &&& 1) == 1 and (m.propertyFlags &&& wanted) == wanted && i end)
    ok(Vk.vkAllocateMemory(s.device, %{allocationSize: need.size, memoryTypeIndex: kind, pNext: next}, nil, :out))
  end

  @doc "`Vole.Vk.Call.play/1` for calls that must all pass."
  def play!(calls) do
    for {{r, _}, {name, _}} <- Enum.zip(Call.play(calls), calls), r not in [nil, :VK_SUCCESS], do: raise("Vulkan says #{r} (#{name})")
    :ok
  end

  @doc "A pipeline that draws triangles into the window with two shaders. `push` is the size of its push constants."
  def pipeline(s, vertex, fragment, push) do
    layout = ok(Vk.vkCreatePipelineLayout(s.device, %{pPushConstantRanges: [%{stageFlags: [:VK_SHADER_STAGE_VERTEX_BIT, :VK_SHADER_STAGE_FRAGMENT_BIT], size: push}]}, nil, :out))
    # The code goes straight into the stage, so no shader module is needed (Vulkan 1.4).
    stage = fn kind, code -> %{stage: kind, pName: "main", pNext: [VkShaderModuleCreateInfo: %{pCode: code}]} end
    mix = %{colorWriteMask: 0xF}
    [p] = ok(Vk.vkCreateGraphicsPipelines(s.device, 0, 1, [%{
      pNext: [VkPipelineRenderingCreateInfo: %{pColorAttachmentFormats: [@format]}], layout: layout,
      pStages: [stage.(:VK_SHADER_STAGE_VERTEX_BIT, vertex), stage.(:VK_SHADER_STAGE_FRAGMENT_BIT, fragment)],
      pVertexInputState: %{}, pInputAssemblyState: %{topology: :VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST}, pViewportState: %{viewportCount: 1, scissorCount: 1},
      pRasterizationState: %{cullMode: :VK_CULL_MODE_NONE, lineWidth: 1.0}, pMultisampleState: %{rasterizationSamples: :VK_SAMPLE_COUNT_1_BIT},
      pColorBlendState: %{pAttachments: [mix]}, pDynamicState: %{pDynamicStates: [:VK_DYNAMIC_STATE_VIEWPORT, :VK_DYNAMIC_STATE_SCISSOR]}}], nil, {:out, 1}))
    {p, layout}
  end

  @doc "The whole of an image with one layer."
  def range, do: %{aspectMask: :VK_IMAGE_ASPECT_COLOR_BIT, levelCount: 1, layerCount: 1}
  @doc false
  def ok({:VK_SUCCESS, [v]}), do: v
  def ok({r, _}) when is_atom(r), do: raise("Vulkan says #{r}")
end
