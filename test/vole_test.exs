# With `mix test` only the parts without a window run. `VOLE_SCREEN` (x, y, width and height with commas) is the place of a screen for the windows,
# and on Linux it only says that a compositor is there. `VOLE_RESIZE` is then a program that gives the window another size, for test 9.
# `VOLE_LAYER=1` turns the validation layer on. It must say nothing, and `Vole` logs what it says as "Vulkan's test layer".
Code.require_file("support/setup.ex", __DIR__)
Code.require_file("support/look.ex", __DIR__)
Code.require_file("support/shaders.ex", __DIR__)
Process.whereis(ExUnit.Server) || ExUnit.start(timeout: 60_000)

defmodule VoleTest do
  use ExUnit.Case
  import VoleTest.Look
  alias Vole.{Event, Shaders, Vk}
  alias Vole.Vk.Door
  # Without a place, all of these tests are skipped.
  @no_window !System.get_env("VOLE_SCREEN") || Vole.TestSetup.skip()
  @windows match?({:win32, _}, :os.type())

  setup do
    # A test that fails leaves its supervisor to the next one.
    Vole.TestSetup.no_demo()
    :ok
  end

  test "messages of Windows become terms" do
    at = fn x, y -> :binary.decode_unsigned(<<y::16, x::16>>) end
    for {{m, w, l}, event} <- [
          {{0x5, 0, at.(820, 381)}, {:size, 820, 381}}, {{0x5, 1, 0}, {:size, 0, 0}}, {{0x7, 0, 0}, {:focus, true}}, {{0x10, 0, 0}, :close}, {{0x2, 0, 0}, nil},
          {{0x100, 0x41, 1}, {:key, :down, "A"}}, {{0x100, 13, 0x40000001}, {:key, :repeat, :enter}}, {{0x101, 0x74, 0xC0000001}, {:key, :up, {:f, 5}}},
          {{0x104, 18, 0x20000001}, {:key, :down, :alt}}, {{0x100, 0x6B, 1}, {:key, :down, {:pad, "+"}}}, {{0x100, 0xBA, 1}, {:key, :down, {:code, 0xBA}}},
          {{0x102, ?é, 1}, {:char, "é"}}, {{0x102, 8, 1}, nil},
          {{0x200, 0, at.(-3, 7)}, {:mouse, :move, -3, 7}}, {{0x201, 1, at.(5, 6)}, {:mouse, :down, :left, 5, 6}}, {{0x20C, 0x20000, at.(5, 6)}, {:mouse, :up, :x2, 5, 6}},
          {{0x20A, 0xFF880000, 0}, {:wheel, :up_down, -1.0}}, {{0x20E, 0x780000, 0}, {:wheel, :left_right, 1.0}}, {{0x215, 0, 0}, {:mouse, :free}}, {{0x2E0, 0x00900090, 0}, {:scale, 1.5}},
          {{0x8002, 1, 0}, {:mouse, :locked}}, {{0x8002, 0, 0}, {:mouse, :unlocked}}] do
      assert Event.decode(m, w, l) == {event, nil}
    end
    # U+1F600 comes in two halves. A half alone gives nothing.
    assert {nil, half} = Event.decode(0x102, 0xD83D, 1)
    assert Event.decode(0x102, 0xDE00, 1, half) == {{:char, "😀"}, nil}
    assert Event.decode(0x102, 0xDE00, 1) == {nil, nil}
  end

  test "the card that fits: a separate one before one inside the processor, and what each card lacks" do
    kinds = [discrete: :VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU, inside: :VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU, software: :VK_PHYSICAL_DEVICE_TYPE_CPU]
    wanted = [core: %{shaderInt64: true}]
    card = fn name, kind, more ->
      Map.merge(%{card: name, name: name, kind: kinds[kind], version: Vk.Const.get(:VK_API_VERSION_1_4), queues: 1, extensions: ["VK_KHR_swapchain"], features: [core: %{shaderInt64: true}]}, Map.new(more))
    end
    chosen = fn cards -> {:ok, c} = Vole.Screen.choose(cards, wanted); c.name end
    {soft, inside, a, b} = {card.("Soft", :software, []), card.("Inside", :inside, []), card.("A", :discrete, []), card.("B", :discrete, [])}
    assert chosen.([soft, inside, a, b]) == "A" and chosen.([b, inside, a]) == "B" and chosen.([soft, inside]) == "Inside" and chosen.([soft]) == "Soft"
    old = card.("Old", :discrete, version: Bitwise.bsl(1, 22) + Bitwise.bsl(3, 12), extensions: [], features: [], queues: 0)
    small = card.("Small", :discrete, extensions: [], features: [core: %{shaderInt64: false}])
    assert chosen.([old, small, inside]) == "Inside"
    assert Vole.Screen.choose([%{inside | queues: 0}, small, old], wanted) == {:error, "no card of this PC has all that this program needs:\n  Small has no VK_KHR_swapchain, shaderInt64\n" <>
      "  Old has no Vulkan 1.4 (it has 1.3)\n  Inside has no graphics in its first queue family"}
    assert Vole.Screen.choose([], wanted) == {:error, "this PC has no card for Vulkan"}
  end

  @tag skip: @no_window
  test "1: two processes ask at the same moment, and one graphics process starts" do
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    ask = fn ->
      tasks = for _ <- 1..2, do: Task.async(fn -> receive do :go -> Vole.open(Demo.options()) end end)
      for t <- tasks, do: send(t.pid, :go)
      Task.await_many(tasks, 20_000)
    end
    assert [{:ok, vole}, {:ok, vole}] = ask.()
    assert [{Vole, ^vole, :worker, _}, {Vole.Helpers, _, :supervisor, _}] = Supervisor.which_children(Demo)
    # Closed, and opened again.
    :ok = Vole.close()
    assert [{:ok, new}, {:ok, new}] = ask.()
    assert new != vole
    # Nothing moves, so no frame writes its time.
    :ok = Vole.show([{:rect, 0, 0, 100, 100, fill: "ffffff"}])
    assert frames_in(300) == 0
    :ok = Vole.show([{:wave, 0, 50, 100, "000000", []}])
    assert frames_in(300) > 0
    Supervisor.stop(Demo)
  end
  defp frames_in(ms) do
    Process.sleep(200)
    c = :sys.get_state(Vole).windows.main.chain
    times = fn -> Door.peek(c.time.host, c.time.size) end
    first = times.()
    Process.sleep(ms)
    if times.() == first, do: 0, else: 1
  end

  @tag skip: @no_window
  test "2, 3, 4: a dead process, a wrong item, a lost device, and a graphics process that is killed" do
    {:ok, _} = Demo.start()
    {:ok, vole} = Vole.open(Demo.options())
    before = full()
    assert %{text: t, wave: w} = ink(before)
    assert t > 500 and w > 500

    # 3: the sender ends with the error, and all others go on.
    pids = for name <- [:paper, :text, :wave], do: Process.whereis(name)
    {bad, ref} = spawn_monitor(fn -> Vole.show([{:rect, 0, 0, 900, 420, fill: "red"}], layer: 9) end)
    assert_receive {:DOWN, ^ref, _, ^bad, {%ArgumentError{message: "not a color: \"red\"" <> _}, _}}
    assert_raise ArgumentError, fn -> Vole.show([{:text, 0, 0, 18, "000000", "a", [size: 1]}]) end
    assert pids == for(name <- [:paper, :text, :wave], do: Process.whereis(name))
    assert GenServer.whereis(Vole) == vole
    assert still(Vole.read()) == still(before)

    # 4: everything on the card is new, and the window and the pictures are the same.
    hwnd = :sys.get_state(Vole).windows.main.hwnd
    Vole.TestSetup.lose()
    wait(fn -> :ets.lookup(Vole, :losses) != [] end)
    # The paper is an image of the demo. It comes from its source a moment after the rest.
    same = still(before)
    again = wait(fn -> with(a <- Vole.read(), do: still(a) == same && a) end)
    assert ink(again).wave > 500
    assert GenServer.whereis(Vole) == vole and :sys.get_state(Vole).windows.main.hwnd == hwnd

    # 2: the text process is gone for good.
    :ok = Supervisor.terminate_child(Demo, :text)
    gone = Vole.read()
    assert %{text: 0, wave: w} = ink(gone)
    assert w > 500
    assert still(gone, :no_text) == still(before, :no_text)

    # The graphics process itself: its supervisor starts it again with the two pictures.
    Process.exit(vole, :kill)
    wait(fn -> GenServer.whereis(Vole) not in [nil, vole] end)
    assert wait(fn -> still(Vole.read()) == still(gone) end)
    Supervisor.stop(Demo)
  end

  @tag skip: @no_window
  test "7: a wrong subscriber, a card that stays away, and the 4th loss" do
    {:ok, _} = Demo.start()
    {:ok, vole} = Vole.open(Demo.options())
    before = full()
    assert_raise FunctionClauseError, fn -> apply(Vole, :subscribe, [nil]) end
    # A card that lacks something stands for the driver that is away: Vole tries again and does not end.
    :sys.replace_state(Vole, fn st -> put_in(st.opts[:without], ["VK_KHR_swapchain"]) end)
    Vole.TestSetup.lose()
    wait(fn -> :ets.lookup(Vole, :losses) != [] end)
    Process.sleep(2500)
    assert GenServer.whereis(Vole) == vole
    Process.exit(vole, :kill)
    wait(fn -> GenServer.whereis(Vole) not in [nil, vole] end)
    assert wait(fn -> still(full()) == still(before) end)

    # Losses 2 and 3 come back. The 4th ends Vole, and the other processes live on.
    vole = GenServer.whereis(Vole)
    for n <- 2..3 do
      Vole.TestSetup.lose()
      wait(fn -> [losses: times] = :ets.lookup(Vole, :losses); length(times) == n end)
      assert wait(fn -> still(full()) == still(before) end)
    end
    assert GenServer.whereis(Vole) == vole
    demo = Process.whereis(Demo)
    # An order that goes out before Vole reads "stopped" gets the same answer.
    :sys.suspend(Vole)
    Vole.TestSetup.lose()
    Process.sleep(200)
    %{screen: s, windows: %{main: %{chain: c, orders: orders, id: id}}} = :sys.get_state(Vole)
    :ok = Vole.Screen.show(s, c, elem(orders[id], 0), id: 999)
    assert_receive {:frame, :stopped, 999, -4}, 1000
    :sys.resume(Vole)
    assert_receive {:vole, :lost}, 5000
    wait(fn -> GenServer.whereis(Vole) == nil end)
    assert_raise RuntimeError, ~r/device_lost_again/, fn -> Vole.open(Demo.options()) end
    assert Process.whereis(Demo) == demo and Process.whereis(:text)
    Supervisor.stop(Demo)
  end

  # The scenes. A thick line lies on top, so the picture shows both at these two places.
  @line {:line, {0, 50}, {100, 50}, 40, "ffffff"}
  defp colors(picture \\ Vole.read()) do
    {w, _, pixels} = picture
    for {x, y} <- [{50, 50}, {300, 300}], do: (<<r, g, b, _>> = binary_part(pixels, (y * w + x) * 4, 4); {r, g, b})
  end
  # Makes nothing on the card. It clears the image as a copy does, so it also needs TRANSFER_DST.
  defp clear({r, g, b}, before \\ fn _ -> :ok end) do
    fn %{list: l, image: i} = frame ->
      before.(frame)
      change = fn from, to -> {:vkCmdPipelineBarrier2, [l, %{pImageMemoryBarriers: [%{image: i, subresourceRange: Vole.Screen.range(), srcQueueFamilyIndex: :VK_QUEUE_FAMILY_IGNORED,
        dstQueueFamilyIndex: :VK_QUEUE_FAMILY_IGNORED, srcStageMask: :VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, srcAccessMask: :VK_ACCESS_2_MEMORY_WRITE_BIT,
        dstStageMask: :VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, dstAccessMask: :VK_ACCESS_2_MEMORY_WRITE_BIT, oldLayout: from, newLayout: to}]}]} end
      color = :VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL
      copy = :VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL
      [change.(color, copy), {:vkCmdClearColorImage, [l, i, copy, %{float32: [r / 255, g / 255, b / 255, 1.0]}, 1, [Vole.Screen.range()]]}, change.(copy, color)]
    end
  end
  defp open do
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, vole} = Vole.open(Demo.options())
    :ok = Vole.show([@line])
    vole
  end
  # The outer size of the window. It does not move, and it does not take the focus.
  defp resize(w, h), do: if(@windows, do: resize_windows(w, h), else: assert({_, 0} = System.cmd(System.fetch_env!("VOLE_RESIZE"), ["#{w}", "#{h}"])))
  defp resize_windows(w, h) do
    code = "$t = Add-Type -PassThru -Name W -Namespace T -MemberDefinition '[DllImport(\"user32.dll\")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int t, uint f);'; " <>
      "$t::SetWindowPos([IntPtr]#{:sys.get_state(Vole).windows.main.hwnd}, [IntPtr]::Zero, 0, 0, #{w}, #{h}, 0x16)"
    file = Vole.TestSetup.out("resize.ps1")
    File.write!(file, code)
    assert {"True" <> _, 0} = System.cmd("powershell", ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", file])
  end
  # A message to the window from another program of the same user.
  defp foreign(message, w, l) do
    code = "$t = Add-Type -PassThru -Name W -Namespace T -MemberDefinition '[DllImport(\"user32.dll\")] public static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);'; " <>
      "$t::PostMessageW([IntPtr]#{:sys.get_state(Vole).windows.main.hwnd}, #{message}, [IntPtr]#{w}, [IntPtr]#{l})"
    file = Vole.TestSetup.out("foreign.ps1")
    File.write!(file, code)
    assert {"True" <> _, 0} = System.cmd("powershell", ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", file])
  end
  defp flush, do: (receive do _ -> flush() after 0 -> :ok end)
  # Waits until a call of `Vole.scene` is in the mailbox of the suspended Vole.
  defp queued do
    wait(fn -> Process.whereis(Vole) |> Process.info(:messages) |> elem(1) |> Enum.any?(&match?({:"$gen_call", _, {_, _, {:scene, _, _, _}}}, &1)) end)
  end

  @tag skip: @no_window
  test "8: a scene with the counts of the mouse, an input block of another size, and nil" do
    open()
    {keep, input} = Door.hold(300)
    Door.poke(input, <<0::64, 200::little-64, 30::little-64, 1::little-64, 0::64, 1::little-64, 0::64, 77::little-32>>)
    {id, {pipe, layout}} = Vole.card(&{&1.id, Vole.Screen.pipeline(&1, Shaders.full().code, Shaders.counts().code, 8)})
    scene = fn %{list: l, size: {w, h}} = frame ->
      area = %{extent: %{width: w, height: h}}
      [{:vkCmdBeginRendering, [l, %{renderArea: area, layerCount: 1, pColorAttachments: [%{imageView: frame.view, imageLayout: :VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
         loadOp: :VK_ATTACHMENT_LOAD_OP_CLEAR, storeOp: :VK_ATTACHMENT_STORE_OP_STORE}]}]},
       {:vkCmdSetViewport, [l, 0, 1, [%{width: w, height: h, maxDepth: 1.0}]]}, {:vkCmdSetScissor, [l, 0, 1, [area]]},
       {:vkCmdBindPipeline, [l, :VK_PIPELINE_BIND_POINT_GRAPHICS, pipe]},
       {:vkCmdPushConstants, [l, layout, [:VK_SHADER_STAGE_VERTEX_BIT, :VK_SHADER_STAGE_FRAGMENT_BIT], 0, 8, <<frame.time::little-64>>]},
       {:vkCmdDraw, [l, 3, 1, 0, 0]}, {:vkCmdEndRendering, [l]}]
    end
    # 56 bytes have no part of the program, so blue is 0.
    assert :ok = Vole.scene(scene, on: id, input: {keep, input, 56})
    assert :sys.get_state(Vole).windows.main.chain.room == 128
    assert colors() == [{255, 255, 255}, {200, 30, 0}]
    # The frames go on, and the frame thread brings new counts into them.
    assert frames_in(300) > 0
    Door.poke(input + 8, <<90::little-64>>)
    Process.sleep(200)
    c = :sys.get_state(Vole).windows.main.chain
    assert 90 in for i <- 0..(length(c.images) - 1), do: :binary.decode_unsigned(Door.peek(c.time.host + i * c.room + 16, 8), :little)
    assert :ok = Vole.scene(scene, on: id, input: {keep, input, 300})
    assert :sys.get_state(Vole).windows.main.chain.room == 320
    assert colors() == [{255, 255, 255}, {90, 30, 77}]
    # The same size again: the same images, and the old lists are free after the call.
    :ok = Vole.scene(scene, on: id, input: {keep, input, 300})
    %{chain: c, orders: orders} = :sys.get_state(Vole).windows.main
    :ok = Vole.scene(scene, on: id, input: {keep, input, 300})
    assert %{chain: ^c, orders: new} = :sys.get_state(Vole).windows.main
    assert map_size(Map.take(new, Map.keys(orders))) == 0
    # Wrong blocks: too small, larger than the memory, no address, and no term of the door. The old scene stays.
    for wrong <- [{keep, input, 55}, {keep, input, 301}, {keep, 0, 300}, {keep, -8, 300}, {keep, nil, 300}, {nil, input, 300}, {input, input, 300}, {input, 300}] do
      assert_raise ArgumentError, fn -> Vole.scene(scene, on: id, input: wrong) end
    end
    assert colors() == [{255, 255, 255}, {90, 30, 77}]
    assert_raise ArgumentError, ~r/too large/, fn -> Vole.Screen.read(:sys.get_state(Vole).screen, :sys.get_state(Vole).windows.main.chain, [], 0, {input, 313}) end

    :ok = Vole.scene(nil)
    Vole.card(fn s -> Vk.vkDestroyPipeline(s.device, pipe, nil); Vk.vkDestroyPipelineLayout(s.device, layout, nil) end, on: id)
    assert colors() == [{255, 255, 255}, {0, 0, 0}]
    assert frames_in(300) == 0
    Supervisor.stop(Demo)
  end

  @tag skip: @no_window || (not @windows and !System.get_env("VOLE_RESIZE") && "there is no VOLE_RESIZE")
  test "9: errors of a scene, its owner, and a new size" do
    vole = open()
    # The first run: an error of the function, a call that does not exist, and an error with the words of a lost card.
    for {fun, error} <- [{fn _ -> raise "first" end, RuntimeError}, {fn _ -> [{:vkCmdNothing, []}] end, nil}, {fn _ -> raise "DEVICE_LOST" end, RuntimeError}] do
      e = try do Vole.scene(fun); nil rescue e -> e end
      assert e && (error == nil or e.__struct__ == error)
    end
    assert catch_throw(Vole.scene(fn _ -> throw(:out) end)) == :out
    assert_raise ArgumentError, fn -> Vole.scene(:no) end
    assert colors() == [{255, 255, 255}, {0, 0, 0}]
    # Vole.card: a result and an error. The mouse: a wrong term, and an end without a lock.
    assert Vole.card(& &1.id) == :sys.get_state(Vole).screen.id
    assert_raise RuntimeError, "DEVICE_LOST", fn -> Vole.card(fn _ -> raise "DEVICE_LOST" end) end
    assert_raise ArgumentError, fn -> Vole.mouse(make_ref()) end
    assert_raise FunctionClauseError, fn -> apply(Vole, :mouse, [0]) end
    :ok = Vole.mouse(nil)
    assert_receive {:vole, {:mouse, :unlocked}}, 2000

    # A later run fails: the owner knows, and the line stays. A first run that fails leaves the old scene.
    bad = :atomics.new(1, [])
    later = clear({10, 20, 30}, fn _ -> if :atomics.get(bad, 1) == 1, do: raise("later") end)
    :ok = Vole.scene(later)
    assert_raise RuntimeError, "first", fn -> Vole.scene(fn _ -> raise "first" end) end
    assert colors() == [{255, 255, 255}, {10, 20, 30}]
    :atomics.put(bad, 1, 1)
    :ok = Vole.show([@line], layer: 1)
    assert_receive {:vole, {:scene, :failed, ^later}}, 2000
    assert colors() == [{255, 255, 255}, {0, 0, 0}]

    # An owner, a second process that is refused, and the end of the owner.
    owner = spawn(fn -> :ok = Vole.scene(clear({1, 2, 3})); Process.sleep(:infinity) end)
    wait(fn -> :sys.get_state(Vole).windows.main.scene end)
    assert_raise ArgumentError, ~r/another process/, fn -> Vole.scene(clear({4, 5, 6})) end
    assert_raise ArgumentError, ~r/another process/, fn -> Vole.scene(nil) end
    assert colors() == [{255, 255, 255}, {1, 2, 3}]
    Process.exit(owner, :kill)
    wait(fn -> :sys.get_state(Vole).windows.main.scene == nil end)
    assert colors() == [{255, 255, 255}, {0, 0, 0}]

    # Each size of the window runs it again.
    me = self()
    :ok = Vole.scene(clear({7, 8, 9}, &send(me, {:run, &1.index, &1.size})))
    flush()
    old = :sys.get_state(Vole).windows.main.chain.size
    # In the pixels of a program that does not know the scale of the screen, so only the change is known here.
    resize(700, 500)
    assert_receive {:vole, {:size, w, h}} when {w, h} != old, 5000
    assert_receive {:run, 0, {^w, ^h}}, 2000
    assert {^w, ^h, _} = picture = Vole.read()
    assert colors(picture) == [{255, 255, 255}, {7, 8, 9}]
    # A window with no inside has no images, as a minimized one. A new scene starts when it is back. A window of Wayland always has a size.
    if @windows do
      resize(700, 1)
      assert Vole.read() == nil
      :ok = Vole.scene(clear({9, 8, 7}, &send(me, {:late, &1.index})))
      refute_received {:late, _}
      resize(700, 500)
      assert_receive {:late, 0}, 2000
      assert colors() == [{255, 255, 255}, {9, 8, 7}]
    end
    assert GenServer.whereis(Vole) == vole
    Supervisor.stop(Demo)
  end

  @tag skip: @no_window
  test "10: a lost card and a crash end the scene, nothing runs for the old device, and a new scene works" do
    vole = open()
    me = self()
    run = fn _ -> send(me, :ran) end
    id = Vole.card(& &1.id)
    assert Vole.card(& &1.id, on: id) == id
    :ok = Vole.scene(clear({1, 2, 3}, run), on: id)
    Vole.TestSetup.lose()
    assert_receive {:vole, :new_card}, 10_000
    flush()
    # A new picture draws again, and the old scene does not run in it.
    :ok = Vole.show([@line], layer: 1)
    assert Vole.card(run, on: id) == {:error, :new_card}
    assert Vole.scene(clear({4, 5, 6}, run), on: id) == {:error, :new_card}
    assert colors() == [{255, 255, 255}, {0, 0, 0}]
    for wrong <- [nil, 5], do: assert_raise(ArgumentError, fn -> Vole.card(run, on: wrong) end)
    refute_received :ran
    new = Vole.card(& &1.id)
    :ok = Vole.scene(clear({4, 5, 6}), on: new)
    assert colors() == [{255, 255, 255}, {4, 5, 6}]

    # The card is lost while a call waits for the end of the old scene.
    :sys.suspend(Vole)
    spawn_link(fn -> queued(); Vole.TestSetup.lose(); Process.sleep(200); :sys.resume(Vole) end)
    assert Vole.scene(clear({5, 6, 7}), on: new) == {:error, :new_card}
    assert :sys.get_state(Vole).windows.main.scene == nil

    # The card is lost while a scene that failed ends. This card has no number, so the next chain finds a name with _LOST in it.
    bad = :atomics.new(1, [])
    later = clear({6, 7, 8}, fn _ -> if :atomics.get(bad, 1) == 1, do: raise("later") end)
    :ok = Vole.scene(later)
    flush()
    :sys.replace_state(Vole, fn st -> put_in(st.screen.card, :A_LOST) end)
    :atomics.put(bad, 1, 1)
    :ok = Vole.show([@line], layer: 2)
    seen = fn -> for {:vole, e} <- elem(Process.info(me, :messages), 1), e == :new_card or match?({:scene, _, _}, e), do: e end
    wait(fn -> :new_card in seen.() and length(seen.()) > 1 end)
    assert seen.() == [{:scene, :failed, later}, :new_card]
    flush()

    assert GenServer.whereis(Vole) == vole
    id = Vole.card(& &1.id)
    Process.exit(vole, :kill)
    assert_receive {:vole, :new_card}, 10_000
    assert Vole.card(run, on: id) == {:error, :new_card}
    refute_received :ran
    :ok = Vole.scene(clear({7, 8, 9}))
    assert colors() == [{255, 255, 255}, {7, 8, 9}]
    Supervisor.stop(Demo)
  end

  @tag skip: @no_window || Vole.TestSetup.skip(~w(shaderFloat64 shaderInt64 shaderInt16 multiDrawIndirect drawIndirectFirstInstance storageBuffer16BitAccess
    drawIndirectCount shaderInt8 storageBuffer8BitAccess shaderBufferInt64Atomics))
  test "12: the features of a program and the log of its frames, also after a lost card, and wrong ones" do
    open()
    assert_raise ArgumentError, "Vole.open had no log:", fn -> Vole.log() end
    Vole.close()
    assert_raise ArgumentError, ~r/log: is a number of frames/, fn -> Vole.open([log: 5] ++ Demo.options()) end
    wrong = [core: %{shaderInt64: true}, VkPhysicalDeviceVulkan12Features: %{hostQueryReset: true, noSuchFeature: true}]
    assert_raise RuntimeError, ~r/ has no noSuchFeature/, fn -> Vole.open([features: wrong] ++ Demo.options()) end
    # Features that a game asks for.
    on = &Map.new(&1, fn f -> {f, true} end)
    {:ok, vole} = Vole.open([log: 200, features: [core: on.([:shaderFloat64, :shaderInt64, :shaderInt16, :multiDrawIndirect, :drawIndirectFirstInstance]),
      VkPhysicalDeviceVulkan11Features: on.([:storageBuffer16BitAccess]), VkPhysicalDeviceVulkan13Features: on.([:maintenance4, :shaderTerminateInvocation]),
      VkPhysicalDeviceVulkan12Features: on.([:drawIndirectCount, :hostQueryReset, :shaderInt8, :storageBuffer8BitAccess, :shaderBufferInt64Atomics])]] ++ Demo.options())
    # The validation layer has a message for this call on a device without hostQueryReset, and it must be silent.
    reset = fn s ->
      {:VK_SUCCESS, [pool]} = Vk.vkCreateQueryPool(s.device, %{queryType: :VK_QUERY_TYPE_TIMESTAMP, queryCount: 1}, nil, :out)
      Vk.vkResetQueryPool(s.device, pool, 0, 1)
      Vk.vkDestroyQueryPool(s.device, pool, nil)
      s.id
    end
    # More frames than the log has room for, on a screen of any speed.
    log = fn ->
      first = wait(fn -> List.first(Vole.log()) end).id
      wait(fn -> List.last(Vole.log()).id > first + 210 end)
      frames = Vole.log()
      now = Vole.now()
      ids = Enum.map(frames, & &1.id)
      assert length(ids) in 150..192 and ids == Enum.to_list(hd(ids)..List.last(ids))
      for f <- frames, do: assert(f.awake <= f.free and f.free <= f.submitted and f.submitted <= f.presented and f.presented <= now and now - f.awake < 10_000_000)
      assert List.last(frames).work in 1..1_000_000
      cards = for %{card: us} when us != nil <- frames, do: us
      assert length(cards) > 140 and Enum.all?(cards, &(&1 > 0 and &1 < 10_000))
      IO.puts("the log: #{length(ids)} frames, #{length(cards)} with a time of the card, the last one #{inspect(List.last(frames))}")
    end
    :ok = Vole.show([{:wave, 0, 50, 100, "000000", []}])
    old = Vole.card(reset)
    log.()
    flush()
    Vole.TestSetup.lose()
    assert_receive {:vole, :new_card}, 10_000
    assert Vole.card(reset) != old
    log.()
    assert GenServer.whereis(Vole) == vole
    Supervisor.stop(Demo)
  end

  @tag skip: @no_window
  test "11: an owner that ends in its call, a late call, a mouse with no window, and a list that the card refuses" do
    vole = open()
    me = self()
    # The call and the scene hold the input block. Without that, one of the new blocks gets its memory.
    :sys.suspend(Vole)
    {owner, ref} = spawn_monitor(fn ->
      {keep, input} = Door.hold(64)
      Door.poke(input + 8, <<5::little-64, 6::little-64>>)
      Vole.scene(clear({1, 2, 3}, fn _ -> send(me, {:counts, Door.peek(input + 8, 16)}) end), input: {keep, input, 64})
    end)
    queued()
    Process.exit(owner, :kill)
    assert_receive {:DOWN, ^ref, _, _, :killed}
    blocks = for _ <- 1..200, do: Door.hold(64)
    :sys.resume(Vole)
    assert_receive {:counts, <<5::little-64, 6::little-64>>}, 2000
    wait(fn -> :sys.get_state(Vole).windows.main.scene == nil end)
    assert colors() == [{255, 255, 255}, {0, 0, 0}]
    assert length(blocks) == 200

    # The caller of this one gave up before Vole read it.
    assert catch_exit(GenServer.call(Vole, {System.monotonic_time(:millisecond), nil, {:card, fn _ -> send(me, :ran) end}}, 300))
    refute_received :ran

    # No window has the number 2, and no lock starts here. The owner stays.
    hwnd = :sys.get_state(Vole).windows.main.hwnd
    :sys.replace_state(Vole, &update_in(&1.windows.main, fn w -> %{w | hwnd: 2, mouse: me} end))
    assert Vole.mouse(nil) == :gone
    assert :sys.get_state(Vole).windows.main.mouse == me
    :sys.replace_state(Vole, &update_in(&1.windows.main, fn w -> %{w | hwnd: hwnd, mouse: nil} end))

    # The end of a list fails: a function of the door that answers no success stands for the one of Vulkan. The old scene runs again and puts it back.
    calls = :persistent_term.get(Vk)
    :ok = Vole.scene(clear({7, 8, 9}, fn _ -> :persistent_term.put(Vk, calls) end))
    wrong = Map.put(calls, :vkEndCommandBuffer, Door.test_echo(1))
    assert_raise RuntimeError, ~r/vkEndCommandBuffer/, fn -> Vole.scene(clear({1, 1, 1}, fn _ -> :persistent_term.put(Vk, wrong) end)) end
    assert colors() == [{255, 255, 255}, {7, 8, 9}]
    assert GenServer.whereis(Vole) == vole
    Supervisor.stop(Demo)
  end

  @tag skip: @no_window
  test "13: 1,200 uploads from 12 processes at the same time as frames, with one queue" do
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    options = Demo.options()
    {:ok, vole} = Vole.open(Keyword.merge(options, log: 100_000, without: Enum.uniq([:second_queue | options[:without]])))
    s = Vole.card(& &1)
    assert s.queue == s.uploads
    :ok = Vole.show([{:wave, 0, 50, 100, "000000", []}])
    # In the first second of a window, Windows keeps the images for up to 0.4 s, also with no uploads. That gap is not the one that this test looks for.
    # Now and then such a gap comes later too, so the limit below is above it.
    Process.sleep(2500)
    start = wait(fn -> List.last(Vole.log()) end)
    tasks = for p <- 1..12 do
      Task.async(fn ->
        for n <- 1..100 do
          # New letters are uploads of Vole itself.
          if rem(n, 25) == 0, do: :ok = Vole.show([{:text, 10, 300, 10 + p + n / 100, "000000", "Vole", []}])
          # Processes 1 to 4 do as the doc says. The others use the queue from outside, at the same moment, and only the lock makes that right.
          if p <= 4, do: Vole.card(&upload(&1, p * 1000 + n, :queue)), else: upload(s, p * 1000 + n, :fence)
        end
      end)
    end
    good = tasks |> Task.await_many(50_000) |> List.flatten()
    assert length(good) == 1200 and Enum.all?(good)
    # The frames went on, with no long gap.
    frames = for f <- Vole.log(), f.id >= start.id, do: f
    gaps = for [a, b] <- Enum.chunk_every(frames, 2, 1, :discard), do: b.presented - a.presented
    time = List.last(frames).presented - start.presented
    IO.puts("13: #{length(good)} uploads and #{length(frames)} frames in #{Float.round(time / 1000, 1)} ms, the middle time between two frames #{Enum.at(Enum.sort(gaps), div(length(gaps), 2))} us, the longest #{Enum.max(gaps)} us")
    assert length(frames) > div(time, 40_000) and Enum.max(gaps) < 500_000
    assert GenServer.whereis(Vole) == vole
    Supervisor.stop(Demo)
  end
  # Copies 64 KB from one buffer to another one, and says if they came.
  defp upload(s, number, wait) do
    bytes = :binary.copy(<<number::little-32>>, 16_384)
    [from, to] = for _ <- 1..2, do: Vole.Screen.buffer(s, byte_size(bytes))
    :ok = Door.poke(from.host, bytes)
    {:VK_SUCCESS, [pool]} = Vk.vkCreateCommandPool(s.device, %{queueFamilyIndex: 0}, nil, :out)
    {:VK_SUCCESS, [[l]]} = Vk.vkAllocateCommandBuffers(s.device, %{commandPool: pool, commandBufferCount: 1}, {:out, 1})
    {:VK_SUCCESS, [fence]} = Vk.vkCreateFence(s.device, %{}, nil, :out)
    Vole.Screen.play!([
      {:vkBeginCommandBuffer, [l, %{}]},
      {:vkCmdCopyBuffer, [l, from.buffer, to.buffer, 1, [%{size: from.size}]]},
      {:vkCmdPipelineBarrier2, [l, %{pMemoryBarriers: [%{srcStageMask: :VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, srcAccessMask: :VK_ACCESS_2_TRANSFER_WRITE_BIT,
        dstStageMask: :VK_PIPELINE_STAGE_2_HOST_BIT, dstAccessMask: :VK_ACCESS_2_HOST_READ_BIT}]}]},
      {:vkEndCommandBuffer, [l]},
      {:vkQueueSubmit, [s.uploads, 1, [%{pCommandBuffers: [l]}], fence]},
      if(wait == :queue, do: {:vkQueueWaitIdle, [s.uploads]}, else: {:vkWaitForFences, [s.device, 1, [fence], true, 0xFFFFFFFFFFFFFFFF]})])
    came = Door.peek(to.host, to.size) == bytes
    Vk.vkDestroyFence(s.device, fence, nil)
    Vk.vkDestroyCommandPool(s.device, pool, nil)
    for b <- [from, to], do: Vole.Screen.free_buffer(s, b)
    came
  end

  @tag skip: @no_window
  test "14: the option without:, and the text when no card fits" do
    open()
    without = Demo.options()[:without]
    s = Vole.card(& &1)
    {nil, [%{deviceName: name}]} = Vk.vkGetPhysicalDeviceProperties(s.card, :out)
    IO.puts("14: #{name} with #{s.queues} queue(s) and #{inspect(s.extras)}")
    assert s.extras -- without == s.extras and s.uploads == s.queue == (s.queues == 1)
    if :second_queue in without, do: assert(s.queues == 1)
    :ok = Vole.close()
    with_no = fn more -> Vole.open(Keyword.put(Demo.options(), :without, more)) end
    e = assert_raise RuntimeError, fn -> with_no.(["VK_KHR_swapchain"]) end
    IO.puts("14: #{e.message}")
    assert e.message =~ "no card of this PC has all that this program needs:" and e.message =~ "#{name} has no VK_KHR_swapchain"
    assert_raise ArgumentError, ~r/without: does not know \["VK_KHR_swapchian"\]/, fn -> with_no.(["VK_KHR_swapchian"]) end
    Supervisor.stop(Demo)
  end

  # With Wayland, no other program can send a message to the window.
  @tag skip: @no_window || (not @windows && "only Windows has messages from other programs")
  test "15: the message of the mouse lock from another program, with a made-up number, does nothing" do
    vole = open()
    flush()
    foreign(0x8002, 5, 16)
    Process.sleep(300)
    refute_received {:vole, {:mouse, _}}
    # The window is not in front, so each of these two asks ends at once, and each one gives its event.
    {keep, _} = Door.hold(56)
    :ok = Vole.mouse(keep)
    :ok = Vole.mouse(nil)
    for _ <- 1..2, do: assert_receive({:vole, {:mouse, :unlocked}}, 2000)
    refute_receive {:vole, {:mouse, _}}, 300
    assert colors() == [{255, 255, 255}, {0, 0, 0}]
    assert GenServer.whereis(Vole) == vole
    Supervisor.stop(Demo)
  end

  @tag skip: @no_window
  test "16: the image of the letters gets full three times, and all pictures stay right" do
    vole = open()
    # A picture that never changes. Its wave keeps frames on the card all the time.
    other = spawn_link(fn ->
      show = fn show ->
        receive do {:show, from} -> send(from, Vole.show([{:rect, 0, 0, 3000, 2000, fill: "ffffff"}, {:text, 20, 60, 40, "000000", "Stays", []}, {:wave, 0, 100, 600, "0a5a61", []}])) end
        show.(show)
      end
      show.(show)
    end)
    stay = fn -> send(other, {:show, self()}); assert_receive :ok, 5000 end
    # On layer 1, because the line of `open` came before the ground of the other process.
    text = fn n -> [{:text, 20, 300, 39 + n / 1000, "000000", to_string(Enum.to_list(?!..?~)), []}] end
    # The rows above the wave, and the ones below it.
    rows = fn {w, h, pixels} -> for {from, to} <- [{0, 80}, {120, h}], do: binary_part(pixels, from * w * 4, (to - from) * w * 4) end
    dark = fn part -> length(for(<<r, _::24 <- part>>, r < 90, do: 1)) end
    stay.()
    :ok = Vole.show(text.(0), layer: 1)
    [above, _] = rows.(Vole.read())
    image = fn -> :sys.get_state(Vole).paint.letters end
    # Until the third new image.
    fill = fn fill, n, left ->
      before = image.()
      :ok = Vole.show(text.(n), layer: 1)
      cond do
        image.() == before -> fill.(fill, n + 1, left)
        true ->
          assert length(:sys.get_state(Vole).letters) < 300
          # The old image goes with the last frame that reads it. The new one and the paper stay.
          wait(fn -> map_size(:sys.get_state(Vole).card.inner) == 2 end)
          assert [^above, _] = rows.(Vole.read())
          if left > 1, do: fill.(fill, n + 1, left - 1), else: n
      end
    end
    n = fill.(fill, 1, 3)
    last = rows.(Vole.read())
    IO.puts("16: 3 new images after #{n} sizes, dark pixels above and below: #{inspect(Enum.map(last, dark))}")
    assert [stays, vole_4321] = Enum.map(last, dark)
    assert stays > 200 and vole_4321 > 2000

    # Too many letters for an empty image too: it raises here, and both pictures stay.
    assert_raise ArgumentError, "the image of the letters is full", fn -> Vole.show(for(n <- 0..99, do: {:text, 0, 300, 30 + n / 10, "000000", to_string(Enum.to_list(?!..?~)), []}), layer: 1) end
    assert rows.(Vole.read()) == last
    assert GenServer.whereis(Vole) == vole

    # A new Vole that never had another letter draws the same.
    :ok = Vole.close()
    {:ok, _} = Vole.open(Demo.options())
    stay.()
    :ok = Vole.show(text.(n), layer: 1)
    assert rows.(Vole.read()) == last
    Supervisor.stop(Demo)
  end
end
