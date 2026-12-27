Code.require_file("support/setup.ex", __DIR__)

defmodule Vole.Vk.DoorTest do
  use ExUnit.Case
  alias Vole.Vk
  alias Vole.Vk.{Call, Commands, Const, Door, Layout}
  # No window opens.
  @moduletag skip: :os.type() not in [{:win32, :nt}, {:unix, :linux}]
  @windows :os.type() == {:win32, :nt}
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

  test "each call that makes something has one that ends it" do
    ends = Call.ends()
    assert Enum.take(ends, 4) == [:vkDestroyInstance, :vkDestroyDevice, :vkDeviceWaitIdle, :vkFreeMemory]
    # The only one with no end is the mode of a display.
    # Each call that gives one new object is known, or the door skips its end.
    for {n, %{params: [{:device, _, _} | _] = params}} <- Commands.calls(), {p, {:out, :u64}, _} <- [List.last(params)], s = to_string(n), not (s =~ ~r/^vk(Create|Allocate|Register|Get|Acquire)/), do: flunk("#{n} gives #{p}")
    for {n, c} <- Commands.calls(), s = to_string(n), s =~ ~r/^vk(Destroy|FreeMemory$)/, n not in ends, do: assert({n, elem(hd(c.params), 0)} in [vkDestroyPipelineBinaryKHR: :device])
    {heads, _, _, _} = Call.pack([{:vkCreateGraphicsPipelines, [1, 0, 2, [%{}, %{}], nil, {:out, 2}]}, {:vkCreateFence, [1, %{}, nil, :out]}, {:vkDestroyFence, [1, 2, nil]}, {:vkCmdDraw, [1, 3, 1, 0, 0]}, {:vkRegisterDeviceEventEXT, [1, %{}, nil, :out]}, {:vkRegisterDisplayEventEXT, [1, 2, %{}, nil, :out]}])
    kind = fn n -> Enum.find_index(ends, &(&1 == n)) end
    for {{_, bits, _}, {makes, over, count, owned, n}} <- Enum.zip(heads, [{1, 0, 2, 1, kind.(:vkDestroyPipeline)}, {1, 0, 0, 1, kind.(:vkDestroyFence)}, {0, 1, 0, 1, kind.(:vkDestroyFence)}, {0, 0, 0, 0, 0}, {1, 0, 0, 1, kind.(:vkDestroyFence)}, {1, 0, 0, 1, kind.(:vkDestroyFence)}]) do
      assert <<^n::8, ^owned::1, ^count::3, 1::1, ^over::1, ^makes::1, _::17>> = <<bits::32>>
    end
  end

  # `work` runs in a process that owns a card and is killed in the middle of what it does after that.
  defp killed(work) do
    me = self()
    {pid, ref} = spawn_monitor(fn ->
      s = Vole.Screen.open(window: false, own: true, features: [VkPhysicalDeviceVulkan12Features: %{timelineSemaphore: true}], layer: System.get_env("VOLE_LAYER") == "1")
      send(me, {:made, work.(s)})
      Process.sleep(:infinity)
    end)
    made = receive do {:made, made} -> made; {:DOWN, ^ref, _, _, why} -> flunk(inspect(why)) end
    Process.exit(pid, :kill)
    receive do {:DOWN, ^ref, _, _, _} -> :ok end
    {pid, made}
  end

  @tag skip: @no_card
  test "the card of a process that was killed ends with all that is on it, and a call for it is an error" do
    {owner, {s, user, fence}} = killed(fn s ->
      me = self()
      # Vulkan can give the same number for equal samplers.
      for _ <- 1..3, do: {:VK_SUCCESS, _} = Vk.vkCreateSampler(s.device, %{}, nil, :out)
      Vole.Screen.target(s, {64, 64})
      {:VK_SUCCESS, [fence]} = Vk.vkCreateFence(s.device, %{}, nil, :out)
      user = spawn(fn -> Door.card_use(me); send(me, :uses); Process.sleep(:infinity) end)
      receive do :uses -> :ok end
      {s, user, fence}
    end)
    assert owner in Door.card_left()
    # A process that helps the owner is alive, so nothing ends.
    assert {:users, [^user]} = Door.card_end(owner)
    assert_raise ArgumentError, fn -> Door.card_use(owner) end
    assert {:VK_NOT_READY, []} = Vk.vkGetFenceStatus(s.device, fence)
    Process.exit(user, :kill)
    assert Vole.Leftover.finish(owner) == :ok
    assert owner not in Door.card_left() and Door.card_end(owner) == :ok
    for call <- [fn -> Vk.vkGetFenceStatus(s.device, fence) end, fn -> Vk.vkDeviceWaitIdle(s.device) end, fn -> Vk.vkQueueWaitIdle(s.queue) end, fn -> Vk.vkDestroyFence(s.device, fence, nil) end,
                 fn -> Vk.vkDestroyDevice(s.device, nil) end, fn -> Vk.vkDestroyInstance(s.instance, nil) end], do: assert_raise(ArgumentError, call)
    refute_received {:vulkan, _, _, _, _}
    # A new card can have the old numbers, and works.
    for _ <- 1..3 do
      s = Vole.Screen.open(window: false)
      assert {:VK_SUCCESS, []} = Vk.vkDeviceWaitIdle(s.device)
      assert :ok = Vole.Screen.close(s)
    end
  end

  @tag skip: @no_card
  test "the end of a card waits for the call of a process that was killed" do
    me = self()
    {owner, {s, fence}} = killed(fn s ->
      {:VK_SUCCESS, [fence]} = Vk.vkCreateFence(s.device, %{}, nil, :out)
      # The user waits for a fence that nobody opens, for one second.
      user = self()
      spawn(fn -> Door.card_use(user); for(pid <- [user, me], do: send(pid, {:waits, self()})); Vk.vkWaitForFences(s.device, 1, [fence], true, 1_000_000_000) end)
      # The owner lives until then, else `card_use/1` raises.
      receive do {:waits, _} -> :ok end
      {s, fence}
    end)
    user = receive do {:waits, pid} -> pid end
    Process.sleep(100)
    from = System.monotonic_time(:millisecond)
    assert {:users, [^user]} = Door.card_end(owner)
    assert Vole.Leftover.finish(owner) == :ok
    assert System.monotonic_time(:millisecond) - from > 500
    assert_raise ArgumentError, fn -> Vk.vkGetFenceStatus(s.device, fence) end
    # Nobody can end the card of a process that lives.
    {:ok, other} = Agent.start_link(fn -> Door.card_own(Door.library()) end)
    assert_raise ArgumentError, fn -> Door.card_end(other) end
    Agent.stop(other)
    assert Vole.Leftover.finish_dead() == [] and Door.card_left() == []
  end

  @tag skip: @no_card
  test "a list that ends its device and then names it again ends each thing one time" do
    s = Vole.Screen.open(window: false, own: true)
    {:VK_SUCCESS, [fence]} = Vk.vkCreateFence(s.device, %{}, nil, :out)
    ends = [{:vkDestroyDevice, [s.device, nil]}, {:vkDestroyFence, [s.device, fence, nil]}, {:vkDestroyDevice, [s.device, nil]}]
    assert length(Vole.Vk.Call.play([{:vkDestroyFence, [s.device, fence, nil]} | ends])) == 4
    assert Vole.Leftover.finish(self()) == :ok and self() not in Door.card_left()
  end

  @tag skip: @no_card
  test "the old card also ends when somebody kills the process that ends it" do
    me = self()
    killed(fn s ->
      {:VK_SUCCESS, [fence]} = Vk.vkCreateFence(s.device, %{}, nil, :out)
      user = self()
      spawn(fn -> Door.card_use(user); for(pid <- [user, me], do: send(pid, :waits)); Vk.vkWaitForFences(s.device, 1, [fence], true, 1_000_000_000) end)
      receive do :waits -> :ok end
    end)
    assert_receive :waits, 5000
    ending = Task.async(fn -> Vole.Leftover.finish_dead() end)
    for _ <- 1..3 do
      Process.sleep(100)
      {:monitors, [process: helper]} = Process.info(ending.pid, :monitors)
      Process.exit(helper, :kill)
    end
    assert Task.await(ending, 10_000) == [] and Door.card_left() == []
  end

  @tag skip: @no_card
  test "a card whose driver does not come back is left, and ends when it comes back" do
    # The card waits for a number that nobody gives, so the wait for the device in the end of the card does not come back.
    {owner, {s, open}} = killed(fn s -> {s, Vole.TestSetup.stuck(s)} end)
    from = System.monotonic_time(:millisecond)
    assert Vole.Leftover.finish_dead(1000) == [owner]
    assert System.monotonic_time(:millisecond) - from in 1000..3000
    assert Vole.Leftover.leave([owner]) and Door.card_left() == [] and Door.card_end(owner) == :left
    assert_raise ArgumentError, fn -> Vk.vkDeviceWaitIdle(s.device) end
    new = Vole.Screen.open(window: false)
    assert {:VK_SUCCESS, []} = Vk.vkQueueWaitIdle(new.queue)
    assert :ok = Vole.Screen.close(new)
    open.()
    assert Enum.find(1..500, fn _ -> Door.card_end(owner) == :ok || Process.sleep(10) != :ok end)
    # An owner that lives keeps its cards.
    {:ok, other} = Agent.start_link(fn -> Door.card_own(Door.library()) end)
    assert_raise ArgumentError, fn -> Door.card_leave(other) end
    Agent.stop(other)
    assert Vole.Leftover.finish_dead() == [] and not Vole.Leftover.leave([other])
  end

  @tag skip: @no_card
  test "the end of nothing is no end of a card that lives" do
    s = Vole.Screen.open(window: false, own: true)
    # Not the real calls, because a layer can crash with nothing as its device.
    Call.play([{:vkDestroyDevice, [nil, nil]}, {:vkDestroyInstance, [nil, nil]}], fn _ -> Door.test_echo(2) end)
    assert {:VK_SUCCESS, []} = Vk.vkDeviceWaitIdle(s.device)
    assert {:VK_SUCCESS, _} = Vk.vkEnumeratePhysicalDevices(s.instance, :out, {:out, 8})
    assert :ok = Vole.Screen.close(s)
  end

  # Does this call reach the driver? A function that does nothing and answers with a number stands in for the one of the driver, so a second end does no harm.
  defp reaches?(name, args) do
    {[{_, bits, at}], bytes, places, _} = Call.pack([{name, args}])
    {<<result::little-64>>, _} = Door.play(<<Door.test_echo(length(args))::little-64, bits::little-32, at::little-32>>, bytes, places)
    result != 0
  end

  # What this ends stays on the device in truth, so the layer is off.
  @tag skip: @no_card
  test "an object ends once on a card that ends with its process, and always reaches the driver on another one" do
    for own <- [true, false] do
      s = Vole.Screen.open(window: false, own: own)
      {:VK_SUCCESS, [memory]} = Vk.vkAllocateMemory(s.device, %{allocationSize: 256}, nil, :out)
      {:VK_SUCCESS, [pool]} = Vk.vkCreateCommandPool(s.device, %{queueFamilyIndex: 0}, nil, :out)
      {:VK_SUCCESS, [_]} = Vk.vkAllocateCommandBuffers(s.device, %{commandPool: pool, commandBufferCount: 2}, {:out, 2})
      # A process of a program makes this one.
      {:VK_SUCCESS, [fence]} = Task.await(Task.async(fn -> Vk.vkCreateFence(s.device, %{}, nil, :out) end))
      for {name, object} <- [vkFreeMemory: memory, vkDestroyCommandPool: pool, vkDestroyFence: fence] do
        assert {own, name, for(_ <- 1..3, do: reaches?(name, [s.device, object, nil]))} == {own, name, [true, not own, not own]}
        # The number of a memory is no number of a fence.
        assert reaches?(:vkDestroySemaphore, [s.device, object, nil]) == not own
      end
      assert :ok = Vole.Screen.close(s)
    end
  end

  @tag skip: @no_card
  test "after an end that failed the same process has users for its next card" do
    s = Vole.Screen.open(window: false, own: true)
    {:VK_SUCCESS, [fence]} = Vk.vkCreateFence(s.device, %{}, nil, :out)
    {me, now} = {self(), System.monotonic_time(:millisecond)}
    waiter = Task.async(fn -> send(me, :waits); Vk.vkWaitForFences(s.device, 1, [fence], true, 4_000_000_000) end)
    receive do :waits -> Process.sleep(100) end
    assert_raise RuntimeError, ~r/did not end/, fn -> Vole.Leftover.finish(me, now) end
    new = Vole.Screen.open(window: false, own: true)
    assert Task.await(Task.async(fn -> Door.card_use(me) end)) == :ok
    assert {:VK_TIMEOUT, []} = Task.await(waiter)
    # Both cards.
    assert :ok = Vole.Screen.close(new)
    assert_raise ArgumentError, fn -> Vk.vkGetFenceStatus(s.device, fence) end
  end

  test "held memory" do
    {keep, at} = Door.hold(16)
    assert Door.peek(at, 16) == <<0::128>>
    :ok = Door.poke(at + 4, "abcd")
    assert Door.peek(at, 12) == <<0::32, "abcd", 0::32>>
    assert Door.held(at) == 16
    # The memory goes with the last use of this term.
    assert is_reference(keep)
    assert_raise ArgumentError, fn -> Door.hold(Bitwise.bsl(1, 60)) end
  end

  test "functions come only from the libraries in the list" do
    {library, name} = if @windows, do: {"user32", "GetDesktopWindow"}, else: {"libc", "getpid"}
    f = Door.symbol(library, name)
    assert f != 0 and Door.symbol(library, "no_such_function") == 0
    assert {<<result::little-64>>, _} = Door.play(<<f::little-64, 1::little-32, 0::32>>, <<0::64>>, "")
    if @windows, do: assert(result != 0), else: assert("#{result}" == System.pid())
    for {l, n} <- [{"kernel32", name}, {library <> ".dll", name}, {library <> "\0", name}, {"", name}, {nil, name}, {library, name <> "\0"}, {library, nil}], do: assert_raise(ArgumentError, fn -> Door.symbol(l, n) end)
  end

  # When the door takes this order, the frame thread calls address 1 and the BEAM ends.
  @tag skip: !@windows
  test "an order with a log that is longer than its memory is refused" do
    {keep, log} = Door.hold(80)
    order = List.duplicate(1, 16) ++ [log, 2, 0, 0, 0, 0, 0, 1] ++ List.duplicate(1, 6)
    assert_raise ArgumentError, fn -> Door.frame_order(1, self(), for(v <- order, into: <<>>, do: <<v::little-64>>)) end
    assert is_reference(keep)
  end

  # The windows are not there, and each wait for a refresh takes some ms.
  defp frames(window, id, log), do: Door.frame_order(window, self(), Vole.TestSetup.order(window, id, log))
  # The number of the last frame.
  defp frame(log), do: :binary.decode_unsigned(Door.peek(log, 8), :little)
  defp until(fun, tries \\ 500), do: fun.() || (tries > 0 && (Process.sleep(10); until(fun, tries - 1))) || flunk("it did not come")
  defp more_frames(log), do: (n = frame(log); until(fn -> frame(log) > n + 2 end))

  test "each window has a frame thread, and one stops while the other goes on" do
    [a, b, c] = for i <- 1..3, do: 0x7000_0000 + i * 4
    [{keep_a, log_a}, {keep_b, log_b}] = for _ <- 1..2, do: Door.hold(80)
    # No thread.
    assert Door.frame_stop(a) == :ok and Door.test_lost(a) == :gone
    for wrong <- [0, -1, nil], do: assert_raise(ArgumentError, fn -> Door.frame_stop(wrong) end)
    assert_raise ArgumentError, fn -> frames(0, 1, log_a) end

    assert frames(a, 1, log_a) == :ok and frames(b, 2, log_b) == :ok
    more_frames(log_a)
    more_frames(log_b)
    # The second order for a window takes the place of the first one.
    assert frames(b, 3, log_b) == :ok
    assert_receive {:frame, :released, 2, 0}, 2000
    assert Door.frame_stop(a) == :ok
    n = frame(log_a)
    more_frames(log_b)
    assert frame(log_a) == n

    # The card is lost for one window. An order that is late gets the same answer until the stop.
    assert frames(a, 4, log_a) == :ok and Door.test_lost(b) == :ok
    assert_receive {:frame, :stopped, 3, -4}, 2000
    assert frames(b, 5, log_b) == :ok
    assert_receive {:frame, :stopped, 5, -4}, 2000
    n = frame(log_b)
    more_frames(log_a)
    assert frame(log_b) == n
    assert Door.frame_stop(b) == :ok and frames(b, 6, log_b) == :ok
    more_frames(log_b)

    # Many orders and stops from many processes at the same time. One stop more ends the order that came last.
    1..40 |> Task.async_stream(fn i -> w = Enum.at([a, b, c], rem(i, 3)); {frames(w, 100 + i, 0), Door.frame_stop(w)} end, max_concurrency: 8) |> Enum.each(&assert(&1 == {:ok, {:ok, :ok}}))
    assert Task.await_many(for w <- [a, a, b, b, c], do: Task.async(fn -> Door.frame_stop(w) end)) == List.duplicate(:ok, 5)
    # The threads end, because these windows are not there.
    until(fn -> Enum.all?([a, b, c], &(Door.test_lost(&1) == :gone)) end)
    refute_received {:frame, :stopped, _, _}
    assert is_reference(keep_a) and is_reference(keep_b)
  end

  @tag skip: !@windows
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
  @tag skip: !@windows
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
