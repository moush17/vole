# Pictures with no window. They run where a card is, on Windows and on Linux. `VOLE_LAYER=1` turns the validation layer on, and it must say nothing:
# here as a message, and in the log of `Vole` as "Vulkan's test layer".
Code.require_file("support/setup.ex", __DIR__)
Code.require_file("support/look.ex", __DIR__)
Code.require_file("support/shaders.ex", __DIR__)
Process.whereis(ExUnit.Server) || ExUnit.start()

defmodule Vole.PictureTest do
  use ExUnit.Case
  import VoleTest.Look
  alias Vole.{Screen, Shaders, Vk}
  alias Vole.Vk.Door
  @moduletag skip: Vole.TestSetup.skip()
  @layer System.get_env("VOLE_LAYER") == "1"
  @font Path.join(__DIR__, "fonts/DejaVuSans.ttf")
  @size {400, 320}
  @line {:line, {0, 50}, {100, 50}, 40, "ffffff"}

  setup do
    Vole.TestSetup.no_demo()
    :ok
  end

  defp open(opts \\ []) do
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, vole} = Vole.open([supervisor: Demo, window: false, size: @size, layer: @layer] ++ opts)
    vole
  end
  defp at({w, _, pixels}, {x, y}), do: (<<r, g, b, _>> = binary_part(pixels, (y * w + x) * 4, 4); {r, g, b})
  defp colors(picture \\ Vole.read()), do: for(place <- [{50, 50}, {300, 300}], do: at(picture, place))
  defp fill(frame, {pipe, layout}) do
    %{list: l, size: {w, h}} = frame
    area = %{extent: %{width: w, height: h}}
    [{:vkCmdBeginRendering, [l, %{renderArea: area, layerCount: 1, pColorAttachments: [%{imageView: frame.view, imageLayout: :VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
       loadOp: :VK_ATTACHMENT_LOAD_OP_CLEAR, storeOp: :VK_ATTACHMENT_STORE_OP_STORE}]}]},
     {:vkCmdSetViewport, [l, 0, 1, [%{width: w, height: h, maxDepth: 1.0}]]}, {:vkCmdSetScissor, [l, 0, 1, [area]]},
     {:vkCmdBindPipeline, [l, :VK_PIPELINE_BIND_POINT_GRAPHICS, pipe]},
     {:vkCmdPushConstants, [l, layout, [:VK_SHADER_STAGE_VERTEX_BIT, :VK_SHADER_STAGE_FRAGMENT_BIT], 0, 8, <<frame.time::little-64>>]},
     {:vkCmdDraw, [l, 3, 1, 0, 0]}, {:vkCmdEndRendering, [l]}]
  end

  test "the chart of demo/report.exs in its three forms" do
    old = System.argv()
    dir = Vole.TestSetup.out("report")
    File.mkdir_p!(dir)
    System.argv([dir, @font])
    try do Code.eval_file(Path.join(__DIR__, "../demo/report.exs")) after System.argv(old) end
    {1280, 720, _} = picture = Vole.Png.read(Path.join(dir, "report.png"))
    # The paper and the first bar.
    assert at(picture, {10, 10}) == {255, 255, 255}
    {r, _, b} = at(picture, {170, 590})
    assert r > 240 and b < 130
    assert "%PDF-1." <> _ = File.read!(Path.join(dir, "report.pdf"))
    assert File.read!(Path.join(dir, "report.svg")) =~ ">Cups and guests in 2026</text>"
  end

  test "pictures of two processes, a scene with an input block, and what needs a window" do
    vole = open()
    assert_receive {:vole, {:size, 400, 320}}
    assert colors() == [{0, 0, 0}, {0, 0, 0}]
    :ok = Vole.show([@line])
    other = Task.async(fn -> Vole.show([{:rect, 200, 200, 200, 120, fill: "0a141e"}]); receive do :end -> :ok end end)
    wait(fn -> map_size(:sys.get_state(Vole).windows.main.pics) == 2 end)
    assert colors() == [{255, 255, 255}, {10, 20, 30}]
    send(other.pid, :end)
    Task.await(other)
    wait(fn -> map_size(:sys.get_state(Vole).windows.main.pics) == 1 end)
    assert colors() == [{255, 255, 255}, {0, 0, 0}]

    {keep, input} = Door.hold(300)
    Door.poke(input, <<0::64, 200::little-64, 30::little-64, 1::little-64, 0::64, 1::little-64, 0::64, 77::little-32>>)
    {id, {pipe, layout} = p} = Vole.card(&{&1.id, Screen.pipeline(&1, Shaders.full().code, Shaders.counts().code, 8)})
    assert_raise ArgumentError, ~r/larger than its memory/, fn -> Vole.scene(&fill(&1, p), on: id, input: {keep, input, 301}) end
    :ok = Vole.scene(&fill(&1, p), on: id, input: {keep, input, 300})
    assert colors() == [{255, 255, 255}, {200, 30, 77}]
    # Each reading takes the numbers of its moment.
    Door.poke(input + 8, <<90::little-64>>)
    assert colors() == [{255, 255, 255}, {90, 30, 77}]
    assert_raise RuntimeError, "first", fn -> Vole.scene(fn _ -> raise "first" end) end
    assert colors() == [{255, 255, 255}, {90, 30, 77}]
    :ok = Vole.scene(nil)
    Vole.card(fn s -> Vk.vkDestroyPipeline(s.device, pipe, nil); Vk.vkDestroyPipelineLayout(s.device, layout, nil) end, on: id)
    # Only the lists of the last drawing stay.
    wait(fn -> map_size(:sys.get_state(Vole).windows.main.orders) == 1 end)

    assert_raise ArgumentError, ~r/no window/, fn -> Vole.mouse(keep) end
    assert Vole.typing(:main, caret: {1, 2, 3, 4}) == {:error, :no_ime}
    assert_raise ArgumentError, fn -> Vole.typing(:main, kind: :none) end
    assert_raise ArgumentError, fn -> Vole.log() end
    assert GenServer.whereis(Vole) == vole
    :ok = Vole.close()
    assert Process.whereis(Vole.Helpers) == nil
    for wrong <- [[log: 3], [window: 1], [size: {0, 10}], [size: {1_000_000, 10}]], do: assert_raise(ArgumentError, fn -> Vole.open([supervisor: Demo, window: false, layer: @layer] ++ wrong) end)
    Supervisor.stop(Demo)
  end

  test "a lost card and a crash with no window give the same picture again" do
    vole = open()
    :ok = Vole.show([@line])
    before = Vole.read()
    helpers = Process.whereis(Vole.Helpers)
    # This card has no number, so the next image finds a name with _LOST in it.
    :sys.replace_state(Vole, fn st -> put_in(st.screen.card, :A_LOST) end)
    {keep, input} = Door.hold(300)
    assert Vole.scene(fn _ -> [] end, input: {keep, input, 300}) == {:error, :new_card}
    assert_receive {:vole, :new_card}
    assert Vole.read() == before and GenServer.whereis(Vole) == vole
    Process.exit(vole, :kill)
    assert_receive {:vole, :new_card}, 10_000
    assert Vole.read() == before
    assert is_pid(helpers) and Process.whereis(Vole.Helpers) == helpers
    Supervisor.stop(Demo)
  end

  test "a pipeline of a picture that cannot be made is an error of this call, and a card lost there comes back" do
    vole = open()
    # A picture without a window makes its pipelines late. The call of the driver finds something else in place of the pass.
    broken = fn wrong -> :sys.replace_state(Vole, fn st -> put_in(st.paint.all, for({way, _} <- st.paint.all, do: {way, wrong})) end) end
    all = :sys.get_state(Vole).paint.all
    broken.(7)
    assert_raise BadMapError, fn -> Vole.picture([@line], @size) end
    :sys.replace_state(Vole, fn st -> put_in(st.paint.all, all) end)
    pixels = Vole.picture([@line], @size)
    :sys.replace_state(Vole, fn st -> put_in(st.paint.ways, %{}) end)
    broken.("A_LOST")
    assert Vole.picture([@line], @size) == pixels
    assert_receive {:vole, :new_card}
    assert GenServer.whereis(Vole) == vole
    Supervisor.stop(Demo)
  end

  test "a lost card is one loss for all windows, and an order of one window leaves the other one" do
    vole = open()
    :ok = Vole.show([@line])
    before = Vole.read()
    # shortcut: nothing opens a second window yet, so the test puts one into the state. Each new card fills it.
    :sys.replace_state(Vole, &put_in(&1.windows[:second], %{&1.windows.main | chain: nil, orders: %{}, pics: %{}}))
    lost = fn id -> send(vole, {:frame, :stopped, id, :VK_ERROR_DEVICE_LOST}) end
    windows = fn -> :sys.get_state(Vole).windows end
    losses = fn -> length(:ets.lookup_element(Vole, :losses, 2)) end
    lost.(windows.().main.id)
    # Each window has only its last order by then, so its id is one that `Vole` knows.
    wait(fn -> Enum.all?(windows.(), fn {_, w} -> not w.dirty and map_size(w.orders) == 1 end) end)
    %{main: main, second: second} = windows.()
    assert losses.() == 1 and main.chain != second.chain and main.id != second.id
    # The threads of both windows say it, one after the other.
    for w <- [main, second], do: lost.(w.id)
    %{main: main, second: second} = windows.()
    assert losses.() == 2 and Vole.read() == before
    send(vole, {:draw, :second})
    wait(fn -> windows.().second.id > second.id and map_size(windows.().second.orders) == 1 end)
    assert is_map_key(windows.().main.orders, windows.().main.id) and windows.().main.id >= main.id
    log = ExUnit.CaptureLog.capture_log(fn -> Vole.close() end)
    refute log =~ "Vulkan's test layer"
    Supervisor.stop(Demo)
  end

  test "one more look at the card starts no second timer" do
    vole = open()
    for _ <- 1..10, do: send(vole, :look)
    :sys.get_state(Vole)
    :erlang.trace(vole, true, [:receive])
    Process.sleep(1600)
    :erlang.trace(vole, false, [:receive])
    looks = for _ <- 1..100, m <- [receive do {:trace, ^vole, :receive, m} -> m after 0 -> nil end], m in [:look, :look_again], do: m
    assert looks in [[:look_again], [:look_again, :look_again]]
    Supervisor.stop(Demo)
  end

  test "Vole.picture: bytes for a surface of the program, beside the picture that shows" do
    vole = open(fonts: %{reg: @font})
    items = fn text -> [{:rect, 0, 0, 400, 320, fill: "0a141e"}, @line, {:text, 20, 200, 40, "ffffff", text, []}] end
    swap = fn bytes -> for(<<b, g, r, a <- bytes>>, into: <<>>, do: <<r, g, b, a>>) end
    :ok = Vole.show(items.("Hello"))
    {400, 320, shown} = before = Vole.read()
    assert colors(before) == [{255, 255, 255}, {10, 20, 30}]
    assert swap.(Vole.picture(items.("Hello"), @size)) == shown
    # The size is the one of the call.
    bar = Vole.picture([{:rect, 0, 0, 640, 40, fill: "f1ece0"}], {640, 40})
    assert byte_size(bar) == 640 * 40 * 4 and binary_part(bar, 0, 3) == <<0xE0, 0xEC, 0xF1>>

    # Two processes at the same time, each with its own size and letters.
    ask = fn {text, size} -> for _ <- 1..20, uniq: true, do: Vole.picture(items.(text), size) end
    both = [{"Wjgk", {200, 260}}, {"Q&%9", {333, 250}}]
    [[one], [two]] = both |> Enum.map(&Task.async(fn -> ask.(&1) end)) |> Task.await_many(60_000)
    assert {byte_size(one), byte_size(two)} == {200 * 260 * 4, 333 * 250 * 4}
    assert [[one], [two]] == Enum.map(both, ask)
    assert Vole.read() == before

    # Until the letters of these pictures fill the image: a new one takes its place, and what shows stays.
    image = fn -> :sys.get_state(Vole).paint.letters end
    first = image.()
    big = fn n -> [{:text, 20, 300, 39 + n / 1000, "000000", to_string(Enum.to_list(?!..?~)), []}] end
    n = Enum.find(1..400, fn n -> Vole.picture(big.(n), {100, 100}); image.() != first end)
    assert n
    assert Vole.read() == before
    assert swap.(Vole.picture(items.("Hello"), @size)) == shown

    assert_raise ArgumentError, fn -> Vole.picture([{:rect, 0, 0, 9, 9, fill: "red"}], {10, 10}) end
    assert_raise ArgumentError, ~r/not a size/, fn -> Vole.picture([@line], {0, 10}) end
    assert_raise ArgumentError, "the image of the letters is full", fn -> Vole.picture(for(n <- 0..99, do: {:text, 0, 300, 30 + n / 10, "000000", to_string(Enum.to_list(?!..?~)), []}), {10, 10}) end
    assert Vole.read() == before and GenServer.whereis(Vole) == vole
    # No picture of a call stays.
    assert map_size(:sys.get_state(Vole).windows.main.pics) == 1
    Supervisor.stop(Demo)
  end

  test "Vole.png, and the bytes of a picture and of read/1 in both orders" do
    open()
    # Red at one half over nothing, and a whole color.
    items = [{:rect, 0, 0, 4, 4, fill: "ff000080"}, {:rect, 4, 0, 4, 4, fill: "0a5a61"}]
    pixel = fn bytes, x -> binary_part(bytes, x * 4, 4) end
    rgba = Vole.picture(items, {12, 4}, format: :rgba8)
    assert for(x <- [1, 5, 9], do: pixel.(rgba, x)) == [<<128, 0, 0, 128>>, <<0x0A, 0x5A, 0x61, 255>>, <<0::32>>]
    assert pixel.(Vole.picture(items, {12, 4}), 5) == <<0x61, 0x5A, 0x0A, 255>>
    # In the file, the alpha stands beside the color.
    file = Vole.TestSetup.out("items.png")
    assert :ok = Vole.png(items, {12, 4}, file)
    assert File.read!(file) == Vole.png(items, {12, 4})
    assert {12, 4, pixels} = Vole.Png.read(file)
    assert for(x <- [1, 5, 9], do: pixel.(pixels, x)) == [<<255, 0, 0, 128>>, <<0x0A, 0x5A, 0x61, 255>>, <<0::32>>]
    {12, 4, pixels} = Vole.Png.read("white.png", Vole.png(items, {12, 4}, clear: "ffffff"))
    assert pixel.(pixels, 9) == <<255, 255, 255, 255>> and not Vole.Png.clear?(pixels)

    :ok = Vole.show(items)
    {400, 320, shown} = Vole.read()
    assert pixel.(shown, 5) == <<0x0A, 0x5A, 0x61, 255>> and Vole.read(format: :rgba8) == {400, 320, shown}
    assert {400, 320, turned} = Vole.read(format: :bgra8)
    assert Screen.rgba(turned, :bgra8) == shown and pixel.(turned, 5) == <<0x61, 0x5A, 0x0A, 255>>
    assert_raise ArgumentError, ~r/format: is :rgba8 or :bgra8/, fn -> Vole.read(format: :rgba16f) end
    assert_raise ArgumentError, ~r/format: is :bgra8, :rgba8 or :rgba16f/, fn -> Vole.picture(items, {12, 4}, format: :png) end
    assert_raise ArgumentError, ~r/allowed keys are: \[:clear\]/, fn -> Vole.png(items, {12, 4}, format: :rgba8) end
    Supervisor.stop(Demo)
  end

  test "a target that fails leaves no image on the card" do
    open()
    # The first one gets no memory, and the second one fails after its image. The layer says what is left when the device goes.
    for {change, opts} <- [{%{memory: nil}, []}, {%{}, [input: :wrong]}], do: catch_error(Vole.card(&Screen.target(Map.merge(&1, change), {64, 64}, opts)))
    log = ExUnit.CaptureLog.capture_log(fn -> Vole.close() end)
    refute log =~ "Vulkan's test layer"
    Supervisor.stop(Demo)
  end

  test "the image of the program as the target" do
    s = Screen.open(window: false, layer: @layer, extensions: ["VK_KHR_maintenance5"])
    {w, h} = @size
    ok = fn {:VK_SUCCESS, [v]} -> v end
    image = ok.(Vk.vkCreateImage(s.device, %{imageType: :VK_IMAGE_TYPE_2D, format: Screen.format(), extent: %{width: w, height: h, depth: 1}, mipLevels: 1, arrayLayers: 1,
      samples: :VK_SAMPLE_COUNT_1_BIT, usage: [:VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT, :VK_IMAGE_USAGE_TRANSFER_SRC_BIT]}, nil, :out))
    {nil, [need]} = Vk.vkGetImageMemoryRequirements(s.device, image, :out)
    kind = Enum.find(0..31, &(Bitwise.band(Bitwise.bsr(need.memoryTypeBits, &1), 1) == 1))
    memory = ok.(Vk.vkAllocateMemory(s.device, %{allocationSize: need.size, memoryTypeIndex: kind}, nil, :out))
    {:VK_SUCCESS, []} = Vk.vkBindImageMemory(s.device, image, memory, 0)

    fill = fn l, [r, g, b], x, y, w, h -> {:vkCmdClearAttachments, [l, 1, [%{aspectMask: :VK_IMAGE_ASPECT_COLOR_BIT, clearValue: %{color: %{float32: [r / 255, g / 255, b / 255, 1.0]}}}],
      1, [%{rect: %{offset: %{x: x, y: y}, extent: %{width: w, height: h}}, layerCount: 1}]]} end
    [own, theirs] = for opts <- [[], [image: image, layout: :VK_IMAGE_LAYOUT_GENERAL]] do
      t = Screen.target(s, @size, opts)
      lists = Screen.record(s, t, fn l, _, _ -> [fill.(l, [10, 20, 30], 0, 0, w, h), fill.(l, [255, 255, 255], 0, 30, 100, 40)] end)
      :ok = Screen.draw(s, t, lists, 0)
      # A target can be read again and again.
      picture = Screen.read(s, t, lists, 0)
      assert Screen.read(s, t, lists, 0) == picture
      # The image has the layout that `layout:` says, or the layer speaks here.
      [l] = ok.(Vk.vkAllocateCommandBuffers(s.device, %{commandPool: t.lists, commandBufferCount: 1}, {:out, 1}))
      [_, _, _, {:VK_SUCCESS, []}, {:VK_SUCCESS, []}] = Vk.Call.play([{:vkBeginCommandBuffer, [l, %{}]},
        {:vkCmdPipelineBarrier2, [l, %{pImageMemoryBarriers: [%{image: hd(t.images), oldLayout: t.layout, newLayout: t.layout, srcQueueFamilyIndex: :VK_QUEUE_FAMILY_IGNORED,
          dstQueueFamilyIndex: :VK_QUEUE_FAMILY_IGNORED, subresourceRange: %{aspectMask: :VK_IMAGE_ASPECT_COLOR_BIT, levelCount: 1, layerCount: 1}}]}]},
        {:vkEndCommandBuffer, [l]}, {:vkQueueSubmit, [s.uploads, 1, [%{pCommandBuffers: [l]}], 0]}, {:vkQueueWaitIdle, [s.uploads]}])
      :ok = Screen.free(s, t)
      picture
    end
    assert colors(own) == [{255, 255, 255}, {10, 20, 30}] and theirs == own
    # The image is still there after `free`, or the layer says that this one is wrong.
    Vk.vkDestroyImage(s.device, image, nil)
    Vk.vkFreeMemory(s.device, memory, nil)
    :ok = Screen.close(s)
    refute_received {:vulkan, _, _, _, _}
  end

  @tag skip: Vole.TestSetup.skip(["VK_KHR_calibrated_timestamps"])
  test "the program can ask for an extension that a window uses" do
    s = Screen.open(window: false, layer: @layer, extensions: ["VK_KHR_calibrated_timestamps"])
    assert Vk.Call.address(:vkGetCalibratedTimestampsKHR)
    :ok = Screen.close(s)
    refute_received {:vulkan, _, _, _, _}
  end

  # The wave at a fixed time, so the pictures of two systems can be compared. The file has the pixels and no header.
  test "the demo" do
    System.put_env(%{"VOLE_WINDOW" => "0", "VOLE_FONT" => @font})
    on_exit(fn -> for(name <- ["VOLE_WINDOW", "VOLE_FONT"], do: System.delete_env(name)) end)
    {:ok, _} = Demo.start()
    {:ok, _} = Vole.open(Demo.options())
    assert %{text: text, wave: wave} = ink(full())
    assert text > 500 and wave > 500
    {w, h, pixels} = still_at(1_000_000)
    assert {w, h} == {900, 420}
    File.write!(Vole.TestSetup.out("demo.rgba"), pixels)
    Vole.Png.write(Vole.TestSetup.out("demo.png"), w, pixels)
    Supervisor.stop(Demo)
  end
  defp still_at(micros) do
    %{screen: s, windows: %{main: %{chain: c, orders: orders, id: id}}} = :sys.get_state(Vole)
    Screen.read(s, c, elem(orders[id], 0), micros)
  end
end
