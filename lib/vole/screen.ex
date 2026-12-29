defmodule Vole.Screen do
  @moduledoc """
  A window with Vulkan in it: the card, the window, the images of the window (a chain) and the orders for the frame thread.

  `open/1` gives the card, which all windows share, and `window/4` a window. The process that calls `window/4` gets the messages of the window, and the one that calls `show/4`
  those of its frame thread.

  With `window: false` there is only the card. The place of the chain is then a target: one image, that Vole makes or that the program gives.

      s = Vole.Screen.open(window: false)
      t = Vole.Screen.target(s, {640, 360})
      lists = Vole.Screen.record(s, t, fn list, _index, _time -> calls end)
      :ok = Vole.Screen.draw(s, t, lists, 0)
      {640, 360, pixels} = Vole.Screen.read(s, t, lists, 0)
  """
  import Bitwise
  alias Vole.Vk
  alias Vole.Vk.{Call, Door, Pack}

  @format :VK_FORMAT_B8G8R8A8_UNORM
  # The formats of a target and of a window, with the bytes for each pixel.
  @formats %{bgra8: {@format, 4}, rgba16f: {:VK_FORMAT_R16G16B16A16_SFLOAT, 8}, rgb10a2: {:VK_FORMAT_A2B10G10R10_UNORM_PACK32, 4}}
  @plain {:bgra8, :VK_COLOR_SPACE_SRGB_NONLINEAR_KHR}
  # What a window with `color:` takes, the best one first. In `EXTENDED_SRGB_LINEAR`, 1 is the white of a screen without HDR, but only 80 nits on one with it. So the numbers that are nits come before it.
  @colors %{p3: [rgb10a2: :VK_COLOR_SPACE_DISPLAY_P3_NONLINEAR_EXT, rgb10a2: :VK_COLOR_SPACE_HDR10_ST2084_EXT, rgba16f: :VK_COLOR_SPACE_EXTENDED_SRGB_LINEAR_EXT, bgra8: :VK_COLOR_SPACE_DISPLAY_P3_NONLINEAR_EXT],
            hdr: [rgb10a2: :VK_COLOR_SPACE_HDR10_ST2084_EXT, rgba16f: :VK_COLOR_SPACE_EXTENDED_SRGB_LINEAR_EXT]}
  # What Vole needs from the card. `card/4` says what a card lacks. Only a window needs these extensions.
  @extensions ["VK_KHR_swapchain"]
  @features [
    core: %{shaderSampledImageArrayDynamicIndexing: true, shaderStorageImageArrayDynamicIndexing: true, shaderStorageImageExtendedFormats: true},
    VkPhysicalDeviceVulkan12Features: %{bufferDeviceAddress: true, scalarBlockLayout: true, runtimeDescriptorArray: true, shaderSampledImageArrayNonUniformIndexing: true,
      shaderStorageImageArrayNonUniformIndexing: true, descriptorBindingPartiallyBound: true, descriptorBindingSampledImageUpdateAfterBind: true, descriptorBindingStorageImageUpdateAfterBind: true,
      descriptorBindingUpdateUnusedWhilePending: true, hostQueryReset: true},
    VkPhysicalDeviceVulkan14Features: %{maintenance5: true, pushDescriptor: true},
    VkPhysicalDeviceVulkan13Features: %{synchronization2: true, dynamicRendering: true, maintenance4: true, shaderDemoteToHelperInvocation: true}
  ]
  # What a window uses when the card has it: the extension, its features, and the extensions of this list that it needs. Those stand before it.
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
  # `anisotropy` is true when the samplers can have it, and `blocks` when the card reads the BC formats.
  defstruct [:id, :own, :instance, :card, :device, :extras, :anisotropy, :blocks, :queues, :queue, :uploads, :messenger, :memory, :ns_per_tick]

  def format, do: @format
  @doc false
  def format(name), do: elem(@formats[name], 0)

  @doc "The format and the color space for `color:` of `Vole.open/1`, out of the pairs that a screen has, or nil. With `clear`, one with 2 bits of alpha is the last choice."
  def color(color, pairs, clear \\ false) do
    @colors[color] |> Enum.sort_by(&(clear == true and elem(&1, 0) == :rgb10a2)) |> Enum.find(fn {name, space} -> {format(name), space} in pairs end)
  end
  @doc "The pairs of a format and a color space that the screen of a window has."
  def colors(s, window) do
    {:VK_SUCCESS, [n, all]} = Vk.vkGetPhysicalDeviceSurfaceFormatsKHR(s.card, window.surface, :out, {:out, 200})
    for f <- Enum.take(all, n), do: {f.format, f.colorSpace}
  end
  @doc "Raises when the screen of a window has nothing for `color:`."
  def color!(s, window, color) do
    pairs = colors(s, window)
    color(color, pairs) || raise "the screen has no format for color: #{inspect(color)}. It has #{Enum.map_join(pairs, ", ", fn {f, space} -> "#{f} with #{space}" end)}"
  end
  # Only a loader with this extension says more than sRGB.
  defp spaces(color) when color in [nil, :srgb], do: []
  defp spaces(_) do
    {:VK_SUCCESS, [n, all]} = Vk.vkEnumerateInstanceExtensionProperties(nil, :out, {:out, 200})
    for %{extensionName: "VK_EXT_swapchain_colorspace" = e} <- Enum.take(all, n), do: e
  end

  @doc """
  Opens the card for `window/4` and `target/3`. Options: `layer: true` turns the validation layer on (`{:vulkan, ...}` messages, see `Vole.Vk.Door.listen/1`).
  `features:` and `without:` as in `Vole.open/1`. `window: false` opens the card for `target/3` alone, so it asks for nothing that only a window needs.
  `extensions:` are more extensions of the device that the program needs, for example for memory that another part of the system made. One BEAM has one device at a time
  (see `Vole.Vk.Call.bind/2`), so this does not go together with `Vole.open/1`.
  """
  def open(opts \\ []) do
    window = opts[:window] != false
    extensions = if(window, do: @extensions, else: []) ++ (opts[:extensions] || [])
    without = Enum.uniq((opts[:without] || []) ++ if(window, do: [], else: for({e, _, _} <- @optional, e not in extensions, do: e)))
    # Each step makes one thing and puts it into the struct. When a step raises, all things before it are freed.
    Enum.reduce([
      fn s ->
        Call.bind()
        # Only for `Vole`, because a program can open a card in one process and use it in others.
        if opts[:own], do: Vole.Leftover.own()
        {layers, debug} = if opts[:layer], do: {["VK_LAYER_KHRONOS_validation"], ["VK_EXT_debug_utils"]}, else: {[], []}
        %{s | instance: instance(Vk.vkCreateInstance(%{pApplicationInfo: %{apiVersion: :VK_API_VERSION_1_4}, ppEnabledLayerNames: layers,
          # The checks of the barriers are off when nobody asks for them.
          pNext: if(opts[:layer], do: [VkValidationFeaturesEXT: %{pEnabledValidationFeatures: [:VK_VALIDATION_FEATURE_ENABLE_SYNCHRONIZATION_VALIDATION_EXT]}]),
          ppEnabledExtensionNames: if(window, do: ["VK_KHR_surface", if(wayland?(), do: "VK_KHR_wayland_surface", else: "VK_KHR_win32_surface"), "VK_KHR_get_surface_capabilities2"] ++ spaces(opts[:color]), else: []) ++ debug}, nil, :out))}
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
      &device(&1, opts[:features] || [], extensions, without),
      fn s ->
        Call.bind(s.instance, s.device)
        [queue | more] = for i <- 0..(s.queues - 1), do: s.device |> Vk.vkGetDeviceQueue(0, i, :out) |> then(fn {nil, [q]} -> q end)
        # The frame threads of all windows use the first queue. Only Elixir uses the second one.
        :ok = Door.share_queue(if(window or more == [], do: 1, else: 0), List.first(more, 0))
        {nil, [memory]} = Vk.vkGetPhysicalDeviceMemoryProperties(s.card, :out)
        {nil, [properties]} = Vk.vkGetPhysicalDeviceProperties(s.card, :out)
        %{s | queue: queue, uploads: List.first(more, queue), memory: for(t <- memory.memoryTypes, do: Map.put(t, :room, Enum.at(memory.memoryHeaps, t.heapIndex).size)), ns_per_tick: properties.limits.timestampPeriod}
      end
    ], %__MODULE__{id: make_ref(), own: opts[:own] == true}, fn step, s ->
      try do
        step.(s)
      rescue
        e -> drop(s); reraise e, __STACKTRACE__
      end
    end)
  end

  @doc """
  Opens a window at `{x, y, width, height}` (outer size, real pixels) for the card `s`: a map with its handle, its surface, and the stages and the alpha of `capabilities/2`.
  With `focus: false` it takes no focus. With `parent:`, the handle of a window, it stays in front of that one and ends with it, and the size is the one of the inside. After an error, the window is gone and the card is still open.
  With `popup: {handle, rectangle, side}`, it is a popup beside the rectangle in that window, and x and y do not count. It throws `:no_popup` when the system does not open it.
  """
  def window(s, title, {x, y, w, h}, opts \\ []) do
    {hwnd, hinstance} = cond do
      popup = opts[:popup] -> popup(popup, {w, h})
      parent = opts[:parent] -> Door.window_child(self(), parent, :child, <<w::little-32, h::little-32, x::little-signed-32, y::little-signed-32, 0::96, title::binary>>)
      true -> Door.window_open(self(), title, x, y, w, h, if(opts[:focus] == false, do: 4, else: 5))
    end
    hwnd != 0 or opts[:popup] == nil || throw(:no_popup)
    hwnd != 0 || raise(if(wayland?(), do: "no window: #{hinstance}.\nA window needs a desktop with Wayland, with libwayland-client.so.0 and libxkbcommon.so.0. X11 is not enough. " <> no_window(), else: "Windows opened no window. " <> no_window()))
    try do
      surface(s, %{hwnd: hwnd, hinstance: hinstance})
    rescue
      e -> Door.window_post(hwnd, 0x8001, 0, 0); reraise e, __STACKTRACE__
    end
  end

  @sides [:below, :above, :right, :left]
  defp popup({parent, {x, y, aw, ah} = at, side}, {w, h} = size) do
    # The compositor finds the place by itself.
    {x, y} = if wayland?(), do: {x, y}, else: place(at, side, size, inside(parent), work(parent))
    side = Enum.find_index(@sides, &(&1 == side))
    Door.window_child(self(), parent, :popup, <<w::little-32, h::little-32, x::little-signed-32, y::little-signed-32, aw::little-32, ah::little-32, side::little-32>>)
  end

  # The inside of a window on the screen, and the part of its monitor without the taskbar. Windows answers both without the thread of the window.
  defp inside(hwnd) do
    {_, <<_::64, wide::little-signed-32, high::little-signed-32>>} = user32("GetClientRect", [hwnd, :at], <<0::128>>)
    {_, <<left::little-signed-32, top::little-signed-32>>} = user32("ClientToScreen", [hwnd, :at], <<0::64>>)
    {left, top, wide, high}
  end
  defp work(hwnd) do
    # 2: the nearest one, when the window is on none.
    {monitor, _} = user32("MonitorFromWindow", [hwnd, 2])
    {_, <<_::160, l::little-signed-32, t::little-signed-32, r::little-signed-32, b::little-signed-32, _::32>>} = user32("GetMonitorInfoW", [monitor, :at], <<40::little-32, 0::288>>)
    {l, t, r, b}
  end
  # Two arguments. `:at` is the address of `bytes`, which come back.
  defp user32(name, [first, second], bytes \\ "") do
    {<<result::little-64>>, <<_::128, bytes::binary>>} =
      Door.play(<<Door.symbol("user32", name)::little-64, 2::little-32, 0::32>>, <<first::little-64, if(second == :at, do: 0, else: second)::little-64, bytes::binary>>, if(second == :at, do: <<8::little-32, 16::little-32>>, else: ""))
    {result, bytes}
  end

  @doc """
  The place of a popup on the screen, as `xdg_positioner` of Wayland finds it: beside the rectangle `at`, on the other side when only that one has room, and then it slides.
  `inside` is `{left, top, width, height}` of the inside of its parent, and `work` is `{left, top, right, bottom}` of the part of the screen that it can use.
  A popup that is larger than this part shows its start.
  """
  def place({x, y, aw, ah}, side, {w, h}, {left, top, wide, high}, {l, t, r, b}) do
    {x, aw} = within(x, aw, wide)
    {y, ah} = within(y, ah, high)
    {x, y} = {left + x, top + y}
    case side do
      :below -> {slide(x, w, l, r), turn(y + ah, y - h, h, t, b)}
      :above -> {slide(x, w, l, r), turn(y - h, y + ah, h, t, b)}
      :right -> {turn(x + aw, x - w, w, l, r), slide(y, h, t, b)}
      :left -> {turn(x - w, x + aw, w, l, r), slide(y, h, t, b)}
    end
  end
  # The rectangle is inside of the parent and not empty, see `begin_popup` in door/src/wayland.cpp.
  defp within(at, size, all) do
    from = at |> max(0) |> min(max(all, 1) - 1)
    {from, size |> min(max(all, 1) - from) |> max(1)}
  end
  defp turn(first, other, size, low, high), do: if(room?(other, size, low, high) and not room?(first, size, low, high), do: other, else: slide(first, size, low, high))
  defp room?(at, size, low, high), do: at >= low and at + size <= high
  defp slide(at, size, low, high), do: at |> min(high - size) |> max(low)

  @doc "The map of an open window with a surface for the card `s`. After `drop/2`, a window needs a new one."
  def surface(s, w) do
    surface = ok(if wayland?(), do: Vk.vkCreateWaylandSurfaceKHR(s.instance, %{display: w.hinstance, surface: w.hwnd}, nil, :out),
      else: Vk.vkCreateWin32SurfaceKHR(s.instance, %{hinstance: w.hinstance, hwnd: w.hwnd}, nil, :out))
    try do
      {:VK_SUCCESS, [true]} = Vk.vkGetPhysicalDeviceSurfaceSupportKHR(s.card, 0, surface, :out)
      w = Map.put(w, :surface, surface)
      Map.merge(w, Map.take(capabilities(s, w), [:stages, :alpha]))
    rescue
      e -> Vk.vkDestroySurfaceKHR(s.instance, surface, nil); reraise e, __STACKTRACE__
    end
  end

  defp wayland?, do: match?({:unix, _}, :os.type())

  # What a new user can do, for the errors of `open/1`.
  defp instance({:VK_ERROR_INCOMPATIBLE_DRIVER, _}), do: raise("this PC has no driver for Vulkan.\n" <> driver())
  defp instance({:VK_ERROR_EXTENSION_NOT_PRESENT, _}), do: raise("this PC has no driver for Vulkan that draws into a window of #{if(wayland?(), do: "Wayland", else: "Windows")}.\n" <> driver() <> " " <> no_window())
  defp instance(result), do: ok(result)
  defp no_window, do: "With window: false, Vole opens no window and draws into memory, also on a server with no screen."

  @doc false
  # The next step for a PC with no driver, or with an old one. `Vole.Vk.Call` takes it too.
  def driver do
    if wayland?() do
      "Install the newest Vulkan driver of your graphics card. For most cards it is Mesa 25 or newer (the package mesa-vulkan-drivers on Debian, Ubuntu and Fedora), which has a software driver too, " <>
        "so a computer with no card can draw. With the package vulkan-tools, `vulkaninfo --summary` names each driver and its version."
    else
      "Install the newest driver from the maker of your graphics card (NVIDIA, AMD or Intel), because the one of Windows Update can be too old. A remote desktop or a virtual machine often has no card for Vulkan."
    end
  end

  defp device(s, more, extensions, without) do
    # The features that Vole needs stay on, whatever the program says.
    wanted = Keyword.merge(more, @features, fn _, theirs, ours -> Map.merge(theirs, ours) end)
    c = case card(s.instance, wanted, without, extensions) do
      {:ok, c} -> c
      {:error, why} -> raise why <> "\n" <> driver()
    end
    extras = Enum.reduce(@optional, [], fn {e, features, needs}, on -> if e in c.extensions and needs -- on == [] and missing(c, features) == [], do: [e | on], else: on end)
    {core, structs} = Keyword.pop!(wanted ++ for({e, features, _} <- @optional, e in extras, f <- features, do: f), :core)
    # Core features that not each card has.
    soft = c.features[:core].samplerAnisotropy == true and :anisotropy not in without
    blocks = c.features[:core].textureCompressionBC == true and :blocks not in without
    core = Map.merge(core, %{samplerAnisotropy: soft, textureCompressionBC: blocks})
    # Queue 0 belongs to the frame thread. Uploads use queue 1, so neither one waits for the other. A card with one queue has it for both.
    queues = min(c.queues, 2)
    %{s | card: c.card, extras: extras, anisotropy: soft, blocks: blocks, queues: queues, device: ok(Vk.vkCreateDevice(c.card, %{pQueueCreateInfos: [%{queueFamilyIndex: 0, pQueuePriorities: Enum.take([1.0, 0.5], queues)}],
      pEnabledFeatures: core, ppEnabledExtensionNames: Enum.uniq(extensions ++ extras), pNext: structs}, nil, :out))}
  end

  @doc false
  # The card that `open/1` takes, as `{:ok, what it has}` or `{:error, text}`. `wanted` is features as in `Vole.open/1`, `without` its test option, and `extensions` what
  # the card must have.
  def card(instance, wanted \\ @features, without \\ [], extensions \\ @extensions) do
    unknown = without -- [:second_queue, :anisotropy, :blocks | @extensions ++ for({e, _, _} <- @optional, do: e)]
    unknown == [] || raise ArgumentError, "without: does not know #{inspect(unknown)}"
    case Vk.vkEnumeratePhysicalDevices(instance, :out, {:out, 8}) do
      {r, [_, cards]} when r in [:VK_SUCCESS, :VK_INCOMPLETE] -> cards |> Enum.map(&has(&1, wanted, without)) |> choose(wanted, extensions)
      # Some loaders say this when no driver finds a card.
      {:VK_ERROR_INITIALIZATION_FAILED, _} -> choose([], wanted, extensions)
      {r, _} -> {:error, "the Vulkan driver of this computer failed with #{r} when it looked for its cards"}
    end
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
  def choose(cards, wanted, extensions \\ @extensions)
  def choose([], _, _), do: {:error, "this PC has no card for Vulkan"}
  def choose(cards, wanted, extensions) do
    cards = for c <- Enum.sort_by(cards, fn c -> Enum.find_index(@kinds, &(&1 == c.kind)) end), do: {c, lacks(c, wanted, extensions)}
    case List.keyfind(cards, [], 1) do
      {c, _} -> {:ok, c}
      nil -> {:error, "no card of this PC has all that this program needs:" <> for({c, lacks} <- cards, into: "", do: "\n  #{c.name} has no #{Enum.join(lacks, ", ")}")}
    end
  end
  defp lacks(c, wanted, extensions) do
    if c.version < Vk.Const.get(:VK_API_VERSION_1_4) do
      ["Vulkan 1.4 (it has #{c.version >>> 22 &&& 0x7F}.#{c.version >>> 12 &&& 0x3FF})"]
    else
      (extensions -- c.extensions) ++ if(c.queues == 0, do: ["graphics in its first queue family"], else: []) ++ missing(c, wanted)
    end
  end
  defp missing(c, wanted), do: for({set, features} <- wanted, {f, true} <- features, c.features[set][f] != true, do: f)

  @doc """
  The size of the inside of a window (`{0, 0}` when it is minimized), the stages whose time the driver reports (0 without VK_EXT_present_timing), if the frames can have numbers,
  and `alpha`: how the system mixes a window with `clear: true` with what is behind it, or nil when it shows each window without alpha.
  """
  def capabilities(s, window) do
    {:VK_SUCCESS, [c]} = Vk.vkGetPhysicalDeviceSurfaceCapabilities2KHR(s.card, %{surface: window.surface}, %{pNext:
      for({e, struct} <- [{"VK_KHR_present_id2", :VkSurfaceCapabilitiesPresentId2KHR}, {"VK_EXT_present_timing", :VkPresentTimingSurfaceCapabilitiesEXT}], e in s.extras, do: {struct, %{}})})
    ids = match?(%{presentId2Supported: true}, c.pNext[:VkSurfaceCapabilitiesPresentId2KHR])
    timing = c.pNext[:VkPresentTimingSurfaceCapabilitiesEXT]
    %{size: extent(c.surfaceCapabilities, window), ids: ids, stages: if(ids && timing && timing.presentTimingSupported, do: timing.presentStageQueries, else: 0),
      usage: c.surfaceCapabilities.supportedUsageFlags, alpha: alpha(c.surfaceCapabilities.supportedCompositeAlpha),
      # 0 is no limit.
      images: {c.surfaceCapabilities.minImageCount, if(c.surfaceCapabilities.maxImageCount > 0, do: c.surfaceCapabilities.maxImageCount, else: 16)}}
  end

  @doc "Only the size of `capabilities/2`. While the window shows frames, the test layer takes a question about their numbers for a change."
  def size(s, window) do
    {:VK_SUCCESS, [c]} = Vk.vkGetPhysicalDeviceSurfaceCapabilitiesKHR(s.card, window.surface, :out)
    extent(c, window)
  end
  # With Wayland, the images say how large the window is, and Vulkan only gives this number.
  defp extent(%{currentExtent: %{width: 0xFFFFFFFF}, maxImageExtent: most}, window) do
    {w, h} = Door.window_size(window.hwnd)
    {min(w, most.width), min(h, most.height)}
  end
  defp extent(%{currentExtent: size}, _), do: {size.width, size.height}

  # The colors of Vole hold their alpha already. With INHERIT the program tells the system by itself, see `:clear` in `Vole.Window.Windows`.
  # shortcut: a system that offers only POST_MULTIPLIED shows the window without alpha, because it would multiply the colors a second time. No system of Vole is known for that.
  defp alpha(offered) do
    Enum.find([:VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR] ++ if(wayland?(), do: [], else: [:VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR]), &((offered &&& Vk.Const.get(&1)) != 0))
  end

  @doc """
  Makes the images of a window, with their locks and time blocks. Options: `mode:` a present mode, `images:` their number (more than the card
  allows would end the BEAM, so it is limited), `free: true` draws a frame for each free image, and not one for each refresh of the screen,
  `log:` how many frames the frame thread writes down, `input:` the size of the input block that `show/4` gets (`Vole.Vk.Door.mouse_lock/3`), `color:` as in `Vole.open/1`,
  `stage:` the first stage of the lists that uses the image, when it is not the color output,
  `clear: true` shows what is behind the window where the alpha of the image is not 1, when `capabilities/2` has an `alpha`. Returns nil when the window is minimized.
  """
  def chain(s, window, opts \\ []) do
    %{size: {w, h}, ids: ids, stages: stages, usage: usage, images: {least, most}} = capabilities(s, window)
    if w > 0 and h > 0 do
      log = opts[:log] || 0
      stages = if log > 0, do: stages, else: 0
      # shortcut: no STORAGE, so a compute shader draws into an image of its own and copies it.
      copies = if (usage &&& Vk.Const.get(:VK_IMAGE_USAGE_TRANSFER_DST_BIT)) != 0, do: [:VK_IMAGE_USAGE_TRANSFER_DST_BIT], else: []
      flags = if(ids, do: [:VK_SWAPCHAIN_CREATE_PRESENT_ID_2_BIT_KHR], else: []) ++ if(stages != 0, do: [:VK_SWAPCHAIN_CREATE_PRESENT_TIMING_BIT_EXT], else: [])
      # A window can come to a screen with fewer colors. It goes on with sRGB there.
      shown = if(opts[:color] not in [nil, :srgb], do: color(opts[:color], colors(s, window), opts[:clear]) || @plain)
      {format, space} = shown || @plain
      swapchain = ok(Vk.vkCreateSwapchainKHR(s.device, %{flags: flags, surface: window.surface, minImageCount: (opts[:images] || 5) |> max(least) |> min(most), imageFormat: format(format),
        imageColorSpace: space, imageExtent: %{width: w, height: h}, imageArrayLayers: 1,
        imageUsage: [:VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT, :VK_IMAGE_USAGE_TRANSFER_SRC_BIT | copies], preTransform: :VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR,
        compositeAlpha: (opts[:clear] && window.alpha) || :VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR, presentMode: opts[:mode] || mode(s, window), clipped: true}, nil, :out))
      try do
        {:VK_SUCCESS, [n, images]} = Vk.vkGetSwapchainImagesKHR(s.device, swapchain, :out, {:out, 16})
        if stages != 0, do: {:VK_SUCCESS, []} = Vk.vkSetSwapchainPresentTimingQueueSizeEXT(s.device, swapchain, log)
        many = fn count, call -> for _ <- 1..count, do: ok(call.()) end
        Map.merge(images(s, images, {w, h}, [format: format] ++ opts), %{swapchain: swapchain, shown: shown, hwnd: window.hwnd, window: if(opts[:free], do: 0, else: window.hwnd), ids: ids, stages: stages, layout: :VK_IMAGE_LAYOUT_PRESENT_SRC_KHR,
          domain: if(stages != 0, do: domain(s, swapchain)),
          drawn: many.(n, fn -> Vk.vkCreateSemaphore(s.device, %{}, nil, :out) end),
          semaphores: many.(n + 1, fn -> Vk.vkCreateSemaphore(s.device, %{}, nil, :out) end),
          fences: many.(n, fn -> Vk.vkCreateFence(s.device, %{flags: [:VK_FENCE_CREATE_SIGNALED_BIT]}, nil, :out) end),
          log: if(log > 0, do: Door.hold(log * 80)), log_len: log})
      rescue
        # A surface has one chain at a time, so the next size needs this one gone.
        # shortcut: the small parts that came before the error stay on the card until the device goes, as in `target/3`.
        e -> Vk.vkDestroySwapchainKHR(s.device, swapchain, nil); reraise e, __STACKTRACE__
      end
    end
  end

  # What a chain and a target have for their images.
  defp images(s, images, size, opts) do
    n = length(images)
    name = opts[:format] || :bgra8
    {format, bytes} = @formats[name]
    # Whole cache lines for each image: the time, and from place 16 on the input block without its write number.
    room = div(16 + (opts[:input] || 0) + 63, 64) * 64
    time = buffer(s, n * room)
    # The program's part is zero until the first good copy.
    Door.poke(time.host, <<0::size(n * room * 8)>>)
    %{size: size, format: name, bytes: bytes, time: time, room: room, time_at: for(i <- 0..(n - 1), do: time.device + i * room), stage: opts[:stage] || :VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT,
      images: images, views: for(i <- images, do: ok(Vk.vkCreateImageView(s.device, %{image: i, viewType: :VK_IMAGE_VIEW_TYPE_2D, format: format,
        subresourceRange: range()}, nil, :out))),
      lists: ok(Vk.vkCreateCommandPool(s.device, %{queueFamilyIndex: 0}, nil, :out)),
      times: ok(Vk.vkCreateQueryPool(s.device, %{queryType: :VK_QUERY_TYPE_TIMESTAMP, queryCount: n * 2}, nil, :out))}
  end

  @doc """
  One image to draw into, in place of a chain, for `record/3`, `draw/5`, `read/5` and `free/2`. It needs no window and no swapchain. Options:

  - `image:` an image of the program (`VkImage`) of this size, with one layer and one level, the format `format/0` and the usage COLOR_ATTACHMENT. `read/5` also needs TRANSFER_SRC. It stays the
    program's: `free/2` does not destroy it. Each drawing starts with an empty image.
  - `layout:` the layout that the image has after each drawing, TRANSFER_SRC_OPTIMAL when nothing is given. Memory that the processor reads needs GENERAL.
  - `input:` the size of the input block, as in `chain/3`.
  - `format: :rgba16f` in place of `:bgra8`. `bytes/5` then gives red, green, blue and alpha as four half floats, and `read/5` cuts them to 0 to 1.
  - `log:` how many drawings `log/4` can write down.
  - `color:` as in `Vole.open/1`. No screen gives a format here, so it is always `:bgra8`.
  """
  def target(s, size, opts \\ [])
  def target(_, size, _) when not is_tuple(size) or tuple_size(size) != 2, do: raise(ArgumentError, "not a size for a picture: #{inspect(size, limit: 5, printable_limit: 80)}. It is {width, height} in whole pixels")
  def target(s, {w, h} = size, opts) do
    {image, own} = if opts[:image] do
      {opts[:image], nil}
    else
      {nil, [%{limits: l}]} = Vk.vkGetPhysicalDeviceProperties(s.card, :out)
      most = Enum.min([l.maxImageDimension2D, l.maxFramebufferWidth, l.maxFramebufferHeight])
      w in 1..most and h in 1..most || raise ArgumentError, "not a size for a picture: #{inspect(size)}. This card takes 1 to #{most} pixels in each direction"
      own = new_image(s, size, format(opts[:format] || :bgra8), [:VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT, :VK_IMAGE_USAGE_TRANSFER_SRC_BIT, :VK_IMAGE_USAGE_TRANSFER_DST_BIT])
      {own.image, own}
    end
    # shortcut: the small parts that `images` made before its error stay on the card until the device goes.
    parts = try do
      images(s, [image], size, opts)
    rescue
      e ->
        if own, do: Call.play([{:vkDestroyImage, [s.device, own.image, nil]}, {:vkFreeMemory, [s.device, own.memory, nil]}])
        reraise e, __STACKTRACE__
    end
    shown = case opts[:color] do :p3 -> {:bgra8, @colors.p3[:bgra8]}; :hdr -> {:bgra8, @colors.hdr[:rgb10a2]}; _ -> nil end
    log = opts[:log] || 0
    Map.merge(parts, %{swapchain: nil, log: if(log > 0, do: Door.hold(log * 80)), log_len: log, shown: shown, own: own, layout: opts[:layout] || :VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, drawn: [], semaphores: [], fences: []})
  end

  @doc "Draws `lists` into the image of a target at the time `micros`, and waits until the card is done. `input` is the one of `show/4`."
  def draw(s, %{swapchain: nil} = t, lists, micros, input \\ nil) do
    stamp(t, 0, micros, input)
    play!([{:vkQueueSubmit, [queue(s, t), 1, [%{pCommandBuffers: lists}], 0]}, {:vkQueueWaitIdle, [queue(s, t)]}])
  end
  # The frame thread alone uses its queue, and a target does not stop it.
  defp queue(s, c), do: if(c.swapchain, do: s.queue, else: s.uploads)

  # Windows shows the newest frame in this mode. With FIFO it dropped frames in groups, and a frame came 29 ms late.
  defp mode(s, window) do
    {:VK_SUCCESS, [n, modes]} = Vk.vkGetPhysicalDeviceSurfacePresentModesKHR(s.card, window.surface, :out, {:out, 16})
    latest = if "VK_KHR_present_mode_fifo_latest_ready" in s.extras, do: [:VK_PRESENT_MODE_FIFO_LATEST_READY_KHR], else: []
    # Each card has FIFO.
    Enum.find([:VK_PRESENT_MODE_MAILBOX_KHR] ++ latest ++ [:VK_PRESENT_MODE_FIFO_KHR], &(&1 in Enum.take(modes, n)))
  end

  # A clock for the times on the screen: the one of the frame thread when the driver has it, else the one of the window.
  defp domain(s, swapchain) do
    {:VK_SUCCESS, [d, _]} = Vk.vkGetSwapchainTimeDomainPropertiesEXT(s.device, swapchain, %{timeDomainCount: 16, pTimeDomains: {:out, 16}, pTimeDomainIds: {:out, 16}}, :out)
    all = Enum.zip(d.pTimeDomains, d.pTimeDomainIds) |> Enum.take(d.timeDomainCount)
    Enum.find(all, hd(all), fn {d, _} -> d in [:VK_TIME_DOMAIN_QUERY_PERFORMANCE_COUNTER_KHR, :VK_TIME_DOMAIN_CLOCK_MONOTONIC_KHR] end)
  end

  @doc "Writes a row for the log of a target, in the form of `Head` in `door/src/frame.cpp`. `n` counts the drawings from 0, and the last one began at the clock tick `from`."
  def log(s, %{swapchain: nil} = t, n, from) do
    {result, [times]} = Vk.vkGetQueryPoolResults(s.device, t.times, 0, 2, 16, {:out, 16}, 8, [:VK_QUERY_RESULT_64_BIT])
    <<first::little-64, last::little-64>> = if(result == :VK_SUCCESS, do: times, else: <<0::128>>)
    {now, _} = Door.clock()
    Door.poke(elem(t.log, 1) + rem(n, t.log_len) * 80, for(v <- [n + 1, from, from, now, first, last, from, 0, 0, 0], into: "", do: <<v::little-64>>))
  end

  @doc "Frees a chain or a target. First stops the frame thread of its window and waits for the queue."
  def free(s, c) do
    if c.swapchain, do: :ok = stop(c.hwnd)
    idle(Vk.vkQueueWaitIdle(queue(s, c)))
    d = s.device
    Call.play(
      for(v <- c.views, do: {:vkDestroyImageView, [d, v, nil]}) ++ for(x <- c.drawn ++ c.semaphores, do: {:vkDestroySemaphore, [d, x, nil]}) ++
      for(f <- c.fences, do: {:vkDestroyFence, [d, f, nil]}) ++
      List.flatten([{:vkDestroyCommandPool, [d, c.lists, nil]}, {:vkDestroyQueryPool, [d, c.times, nil]},
       case c do
         %{own: nil} -> []
         %{own: own} -> [{:vkDestroyImage, [d, own.image, nil]}, {:vkFreeMemory, [d, own.memory, nil]}]
         _ -> {:vkDestroySwapchainKHR, [d, c.swapchain, nil]}
       end,
       {:vkDestroyBuffer, [d, c.time.buffer, nil]}, {:vkFreeMemory, [d, c.time.memory, nil]}]))
    :ok
  end

  @doc "Closes these windows, which are all of the card, and the device."
  def close(s, windows \\ []) do
    :ok = drop(s, windows)
    for %{hwnd: hwnd} when hwnd != nil <- windows, do: Vole.TitleBar.close(hwnd)
    :ok
  end

  @doc """
  Closes the device and the instance, and keeps these windows, which are all of the card. After a new `open/1`, `surface/2` takes each one of them again.
  The frame threads of all windows stop first, because the wait for the device is also one for their queue.
  """
  def drop(s, windows \\ []) do
    for %{hwnd: hwnd} when hwnd != nil <- windows, do: :ok = stop(hwnd)
    if s.device, do: idle(Vk.vkDeviceWaitIdle(s.device))
    for %{surface: surface} when surface != nil <- windows, do: Vk.vkDestroySurfaceKHR(s.instance, surface, nil)
    if s.own do
      # With all that the program or an error left on it.
      Vole.Leftover.finish(self())
    else
      if s.device, do: Vk.vkDestroyDevice(s.device, nil)
      if s.messenger, do: Vk.vkDestroyDebugUtilsMessengerEXT(s.instance, s.messenger, nil)
      if s.instance, do: Vk.vkDestroyInstance(s.instance, nil)
      :ok
    end
  end

  @doc """
  Stops the frame thread of a window. The thread is busy while the card hangs or Windows holds an image, and both end after some seconds. After 30 s it raises, and ends `Vole`, because the caller
  must not free what the thread still uses. When it never comes back, only a new BEAM helps.
  """
  def stop(hwnd, tries \\ 15) do
    case Door.frame_stop(hwnd) do
      :ok -> :ok
      {:busy, step} when tries > 1 -> if(tries == 15, do: :logger.warning("the frame thread does not stop, it waits in the step #{step}")); stop(hwnd, tries - 1)
      {:busy, step} ->
        # An error can be caught, and then `Vole` goes on with a state that is not true any more. A kill can not, and the next `Vole` ends the card (`Vole.Leftover`).
        if self() == Process.whereis(Vole), do: (:logger.error("the frame thread did not stop in 30 s, it waits in the step #{step}, so Vole starts again"); Process.exit(self(), :kill))
        raise "the frame thread did not stop in 30 s, it waits in the step #{step}"
    end
  end

  # A lost device does no work any more, so it is idle too.
  defp idle({r, []}) when r in [:VK_SUCCESS, :VK_ERROR_DEVICE_LOST], do: :ok

  @doc """
  Draws `lists` (from `record/3`) once more into an image of the window or of the target at the time `micros`, and reads this image back from the
  card: `{width, height, pixels}`, 4 bytes (red, green, blue, alpha) for each pixel. A target can be read again and again. A chain cannot
  go on after it, because this stops the frame thread: call `free/2` and make a new one. `input` is the one of `show/4`.
  """
  def read(s, c, lists, micros, input \\ nil) do
    {w, h} = c.size
    {w, h, s |> bytes(c, lists, micros, input) |> rgba(c.format)}
  end
  @doc "The bytes of an image with this format as red, green, blue, alpha with 8 bits each."
  def rgba(bytes, :bgra8), do: for(<<blue, green, red, alpha <- bytes>>, into: <<>>, do: <<red, green, blue, alpha>>)
  def rgba(bytes, :rgba16f), do: for(<<v::float-little-16 <- bytes>>, into: <<>>, do: <<round(min(max(v, 0), 1) * 255)>>)
  def rgba(bytes, :rgb10a2), do: for(<<v::little-32 <- bytes>>, <<alpha::2, blue::10, green::10, red::10>> = <<v::32>>, into: <<>>, do: <<round(red / 1023 * 255), round(green / 1023 * 255), round(blue / 1023 * 255), alpha * 85>>)

  @doc "As `read/5`, but only the bytes as the card has them, for each pixel: blue, green, red, alpha with 8 bits each, or red, green, blue, alpha as half floats for a target with `format: :rgba16f`."
  def bytes(s, c, lists, micros, input \\ nil) do
    fits(c, input)
    i = if c.swapchain, do: next(s, c), else: 0
    stamp(c, i, micros, input)
    {w, h} = c.size
    size = w * h * c.bytes
    b = buffer(s, size)
    [l] = ok(Vk.vkAllocateCommandBuffers(s.device, %{commandPool: c.lists, commandBufferCount: 1}, {:out, 1}))
    source = :VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL
    play!([
      {:vkBeginCommandBuffer, [l, %{}]},
      {:vkCmdPipelineBarrier2, [l, %{pImageMemoryBarriers: [%{image: Enum.at(c.images, i), subresourceRange: range(), srcQueueFamilyIndex: :VK_QUEUE_FAMILY_IGNORED,
        dstQueueFamilyIndex: :VK_QUEUE_FAMILY_IGNORED, srcStageMask: :VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, srcAccessMask: :VK_ACCESS_2_MEMORY_WRITE_BIT,
        dstStageMask: :VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, dstAccessMask: :VK_ACCESS_2_TRANSFER_READ_BIT, oldLayout: c.layout, newLayout: source}]}]},
      {:vkCmdCopyImageToBuffer, [l, Enum.at(c.images, i), source, b.buffer, 1, [%{imageSubresource: %{aspectMask: :VK_IMAGE_ASPECT_COLOR_BIT, layerCount: 1}, imageExtent: %{width: w, height: h, depth: 1}}]]},
      # The image gets its layout back, because a target goes on.
      {:vkCmdPipelineBarrier2, [l, %{pMemoryBarriers: [%{srcStageMask: :VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, srcAccessMask: :VK_ACCESS_2_TRANSFER_WRITE_BIT,
        dstStageMask: :VK_PIPELINE_STAGE_2_HOST_BIT, dstAccessMask: :VK_ACCESS_2_HOST_READ_BIT}], pImageMemoryBarriers: [Map.merge(%{image: Enum.at(c.images, i),
        subresourceRange: range(), srcQueueFamilyIndex: :VK_QUEUE_FAMILY_IGNORED, dstQueueFamilyIndex: :VK_QUEUE_FAMILY_IGNORED,
        srcStageMask: :VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, oldLayout: source, newLayout: c.layout}, readers())]}]},
      {:vkEndCommandBuffer, [l]},
      {:vkQueueSubmit, [queue(s, c), 1, [%{pCommandBuffers: [Enum.at(lists, i), l]}], 0]},
      {:vkQueueWaitIdle, [queue(s, c)]}])
    bytes = Door.peek(b.host, size)
    free_buffer(s, b)
    # The next reading makes another one.
    Vk.vkFreeCommandBuffers(s.device, c.lists, 1, [l])
    bytes
  end
  # Who can read a target after a drawing: the program's own work on the card, and the processor.
  defp readers, do: %{dstStageMask: [:VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, :VK_PIPELINE_STAGE_2_HOST_BIT], dstAccessMask: [:VK_ACCESS_2_MEMORY_READ_BIT, :VK_ACCESS_2_HOST_READ_BIT]}
  # The next free image of the window, with the frame thread stopped.
  defp next(s, c) do
    :ok = stop(c.hwnd)
    idle(Vk.vkQueueWaitIdle(s.queue))
    fence = ok(Vk.vkCreateFence(s.device, %{}, nil, :out))
    i = ok(Vk.vkAcquireNextImageKHR(s.device, c.swapchain, 2_000_000_000, 0, fence, :out))
    {:VK_SUCCESS, []} = Vk.vkWaitForFences(s.device, 1, [fence], true, 2_000_000_000)
    Vk.vkDestroyFence(s.device, fence, nil)
    i
  end
  # A larger block would go into the next time block, or past the memory.
  defp fits(c, input) do
    input && elem(input, 1) + 8 > c.room && raise ArgumentError, "an input block of #{elem(input, 1)} bytes is too large for this chain"
  end
  # The time and the input block for one image.
  defp stamp(c, i, micros, input) do
    fits(c, input)
    Door.poke(c.time.host + i * c.room, <<micros::little-32>>)
    if input, do: copy(input, c.time.host + i * c.room)
  end

  # The rule of the frame thread. While the program changes its part, the image keeps the last one that it got.
  defp copy({at, size}, to) do
    <<before::little-64, sums::binary-16, rest::binary>> = Door.peek(at, size)
    Door.poke(to + 16, sums)
    if (before &&& 1) == 0 and Door.peek(at, 8) == <<before::little-64>>, do: Door.poke(to + 32, rest)
  end

  @doc """
  Records a command list for each image. `draw` gets the list, the number of the image and the address of its time block, and
  returns the calls inside the rendering, which begins with an empty image.
  """
  def record(s, c, draw) do
    {w, h} = c.size
    area = %{extent: %{width: w, height: h}}
    {lists, _} = lists(s, c, fn f -> [
      {:vkCmdBeginRendering, [f.list, %{renderArea: area, layerCount: 1, pColorAttachments: [%{imageView: f.view, imageLayout: :VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
        loadOp: :VK_ATTACHMENT_LOAD_OP_CLEAR, storeOp: :VK_ATTACHMENT_STORE_OP_STORE}]}]},
      {:vkCmdSetViewport, [f.list, 0, 1, [%{width: w * 1.0, height: h * 1.0, maxDepth: 1.0}]]},
      {:vkCmdSetScissor, [f.list, 0, 1, [area]]}
    ] ++ draw.(f.list, f.index, f.time) ++ [{:vkCmdEndRendering, [f.list]}] end)
    lists
  end

  @doc """
  The same with calls that begin the rendering themselves. `draw` and `scene` get the map of `Vole.scene/2` and return calls, and those of `scene` run first.
  `{:same, function}` in place of a function is called one time for all images: `list`, `index`, `image`, `view` and `time` are `{:each, _}` for `Vole.Vk.Call.play_each/3` then.
  Its calls are packed one time for all images. `draw` is always such a one when `scene` is.
  Returns the lists, and what the next picture of this chain can take as `kept` (`play_each/3`).
  An error of `scene`, of its calls, or of the end of the list is thrown as `{:scene, kind, error, trace}`. The lists of this run then go with the chain.
  """
  def lists(s, c, draw, scene \\ nil, kept \\ []) do
    n = length(c.images)
    lists = ok(Vk.vkAllocateCommandBuffers(s.device, %{commandPool: c.lists, commandBufferCount: n}, {:out, n}))
    frames = for {l, i} <- Enum.with_index(lists), do: %{screen: s, list: l, index: i, image: Enum.at(c.images, i), view: Enum.at(c.views, i), size: c.size, time: Enum.at(c.time_at, i)}
    each = fn key, bits -> {:each, frames |> Enum.map(&<<Map.fetch!(&1, key)::little-size(bits)>>) |> List.to_tuple()} end
    same = %{screen: s, list: {:each, :list}, index: each.(:index, 32), image: each.(:image, 64), view: each.(:view, 64), size: c.size, time: each.(:time, 64)}
    {results, kept} = case {scene, draw} do
      {nil, {:same, draw}} -> Call.play_each(first(c, same) ++ draw.(same) ++ last(c, same), lists, kept)
      {nil, _} -> {for(f <- frames, do: Call.play(first(c, f) ++ draw.(f) ++ last(c, f)) |> List.last() |> elem(0)), []}
      {{:same, scene}, {:same, draw}} -> program(fn -> Call.play_each(first(c, same) ++ scene.(same) ++ [behind(same)] ++ draw.(same) ++ last(c, same), lists, kept) end)
      {_, {:same, draw}} -> for(f <- frames, do: program(c, scene, f)); Call.play_each(draw.(same) ++ last(c, same), lists, kept)
    end
    # The card can say only here that it did not take the calls of the scene.
    for r <- results, r != :VK_SUCCESS, do: refused(scene, "Vulkan says #{r} (vkEndCommandBuffer)")
    {lists, kept}
  end
  defp refused(nil, text), do: raise(text)
  defp refused(_, text), do: throw({:scene, :error, %RuntimeError{message: text}, []})
  @target :VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL
  @output :VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT
  # What stands before the calls of a list, between those of the scene and those of Vole, and after them.
  defp first(c, f), do: [
    {:vkBeginCommandBuffer, [f.list, %{}]},
    {:vkCmdResetQueryPool, [f.list, c.times, Pack.each(f.index, &(&1 * 2)), 2]},
    # The same stage as the wait for the image, so the wait is not in the card's time.
    change(f, %{srcStageMask: c.stage, dstStageMask: @output, dstAccessMask: :VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT, oldLayout: :VK_IMAGE_LAYOUT_UNDEFINED, newLayout: @target}),
    {:vkCmdWriteTimestamp2, [f.list, @output, c.times, Pack.each(f.index, &(&1 * 2))]}
  ]
  # What follows waits for all that the scene did.
  defp behind(f), do: change(f, %{srcStageMask: :VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, srcAccessMask: :VK_ACCESS_2_MEMORY_WRITE_BIT, dstStageMask: @output,
    dstAccessMask: [:VK_ACCESS_2_COLOR_ATTACHMENT_READ_BIT, :VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT], oldLayout: @target, newLayout: @target})
  defp last(c, f), do: [
    change(f, Map.merge(%{srcAccessMask: :VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT, oldLayout: @target, newLayout: c.layout}, if(c.swapchain, do: %{}, else: readers()))),
    {:vkCmdWriteTimestamp2, [f.list, :VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, c.times, Pack.each(f.index, &(&1 * 2 + 1))]},
    {:vkEndCommandBuffer, [f.list]}
  ]
  defp change(f, b), do: {:vkCmdPipelineBarrier2, [f.list, %{pImageMemoryBarriers: [Map.merge(%{image: f.image, subresourceRange: range(), srcQueueFamilyIndex: :VK_QUEUE_FAMILY_IGNORED,
    dstQueueFamilyIndex: :VK_QUEUE_FAMILY_IGNORED, srcStageMask: @output}, b)]}]}
  defp program(c, scene, f) do
    Call.play(first(c, f))
    program(fn -> play!(scene.(f)) end)
    play!([behind(f)])
  end
  # A throw, so nobody takes an error of the program for a lost card.
  defp program(work) do
    work.()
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
    Door.frame_order(c.hwnd, self(), for(v <- List.flatten([head, images, c.semaphores]), into: <<>>, do: <<v::little-64>>))
  end

  @doc """
  A buffer that both sides reach: `host` is its address for `Vole.Vk.Door.poke/2`, `device` the one for shaders. With the card of `Vole`, both are valid only inside the function of
  `Vole.card/2`: after a crash of `Vole` the memory is gone, and a `poke` or `peek` at `host` can end the BEAM.
  """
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

  defp new_image(s, {w, h}, format, usage) do
    i = ok(Vk.vkCreateImage(s.device, %{imageType: :VK_IMAGE_TYPE_2D, format: format, extent: %{width: w, height: h, depth: 1}, mipLevels: 1, arrayLayers: 1,
      samples: :VK_SAMPLE_COUNT_1_BIT, usage: usage}, nil, :out))
    {nil, [need]} = Vk.vkGetImageMemoryRequirements(s.device, i, :out)
    m = try do
      memory(s, need, [:VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT], nil)
    rescue
      e -> Vk.vkDestroyImage(s.device, i, nil); reraise e, __STACKTRACE__
    end
    {:VK_SUCCESS, []} = Vk.vkBindImageMemory(s.device, i, m, 0)
    %{image: i, memory: m}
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
