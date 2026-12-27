# `Vole.Card` with no window, or in one with `VOLE_SCREEN` as in vole_test.exs. `VOLE_LAYER=1` turns the validation layer on, with its checks of the barriers.
# It must say nothing, and each test looks at that.
# The shaders are in test/support/card_shaders.ex.
Code.require_file("support/setup.ex", __DIR__)
Code.require_file("support/card_shaders.ex", __DIR__)
Code.require_file("support/look.ex", __DIR__)
Code.require_file("../demo/demo.ex", __DIR__)
Process.whereis(ExUnit.Server) || ExUnit.start()

defmodule Vole.CardTest do
  use ExUnit.Case
  import Vole.CardShaders
  import VoleTest.Look
  alias Vole.CardShaders.{Flat, Numbers, Particles, Picture, Triangle, Whole}
  alias Vole.{Card, Screen, Vk}
  alias Vole.Vk.Door
  @moduletag skip: Vole.TestSetup.skip()
  @layer System.get_env("VOLE_LAYER") == "1"
  @window System.get_env("VOLE_SCREEN") != nil
  @size {400, 320}

  setup context do
    Vole.TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    if @window, do: window(context[:open] || []), else: {:ok, _} = Vole.open([supervisor: Demo, window: false, size: @size, layer: @layer])
    test = self()
    :ok = :logger.add_handler(:vole_card_test, __MODULE__, %{config: %{to: test}})
    on_exit(fn ->
      :logger.remove_handler(:vole_card_test)
      if pid = Process.whereis(Demo), do: catch_exit(Supervisor.stop(pid))
    end)
    :ok
  end
  defp window(more) do
    {:ok, _} = Vole.open(Keyword.merge(Demo.options(), [size: @size] ++ more))
    wait(fn -> :sys.get_state(Vole).windows.main.chain.size == @size end)
  end
  # The messages of the layer, as a handler of the logger.
  def log(%{msg: {:string, text}}, %{config: %{to: test}}), do: with(text = IO.chardata_to_string(text), true <- text =~ "Vulkan's test layer", do: send(test, {:layer, text}))
  def log(_, _), do: :ok

  # Closes everything. The layer looks for things that nobody destroyed then, and `Vole` logs all that it said.
  defp silent do
    Vole.close()
    refute_received {:layer, _}
  end
  defp layer, do: receive(do: ({:layer, text} -> [text | layer()]), after: (0 -> []))
  defp words(list), do: for(n <- list, into: <<>>, do: <<n::little-32>>)
  defp double(buffer, n), do: {:compute, Numbers.double(), groups: {div(n + 63, 64), 1, 1}, push: [buffer, n], writes: [buffer]}

  test "buffers: bytes, writing, reading, a shader, and free" do
    a = Card.buffer(words(1..100), name: "numbers")
    assert Card.read(a) == words(1..100)
    assert Card.stats().buffers == 1
    assert Card.run([double(a, 100)]) == :ok
    assert Card.read(a) == words(for i <- 1..100, do: i * 2)
    # Each pass sees what the one before it wrote.
    assert Card.run([double(a, 10), double(a, 10), double(a, 10)]) == :ok
    assert Card.read(a) == words(for i <- 1..100, do: if(i <= 10, do: i * 16, else: i * 2))
    assert Card.write(a, words([7, 8]), 4) == :ok
    assert binary_part(Card.read(a), 0, 16) == words([16, 7, 8, 64])
    b = Card.buffer(12)
    assert Card.read(b) == <<0::96>>
    # Over 8 MB goes in parts.
    large = :crypto.strong_rand_bytes(20_000_003)
    c = Card.buffer(fn -> large end)
    assert Card.read(c) == large
    assert Card.address(a) != Card.address(b)
    # The docs of `address(type, align: 16)` say so.
    for x <- [a, b, c], do: assert(rem(Card.address(x), 16) == 0)
    assert %{buffers: 3, images: 0, waiting: 0, pipelines: 1} = Card.stats()
    for x <- [a, b, c], do: assert(Card.free(x) == :ok)
    assert %{buffers: 0, used: 0} = Card.stats()
    assert_raise ArgumentError, ~r/the buffer "numbers" is free already/, fn -> Card.read(a) end
    assert_raise ArgumentError, ~r/the buffer "numbers" is free already/, fn -> Card.run([double(a, 1)]) end
    silent()
  end

  test "a buffer that does not fit raises in the caller and leaves nothing" do
    a = Card.buffer(8)
    before = Card.stats()
    assert_raise RuntimeError, ~r/the card has no room for 1048577 MB more/, fn -> Card.buffer(2 ** 40) end
    assert_raise ArgumentError, ~r/has no bytes/, fn -> Card.buffer("") end
    assert Card.stats() == before
    assert Card.read(a) == <<0::64>>
    # The next one takes the same place.
    assert Card.free(a) == :ok
    assert Card.read(Card.buffer(300_001)) == <<0::2_400_008>>
    silent()
  end

  test "when the second target that Vole makes finds no room, the first one goes too" do
    a = Card.image({5120, 2048}, format: :r8)
    b = Card.buffer(8)
    # With 4 samples, the colors need 40 MB, which is a piece of memory of its own, and the depth needs 160 MB.
    :sys.replace_state(Vole, fn st -> put_in(st.screen.memory, for(m <- st.screen.memory, do: %{m | room: 100_000_000})) end)
    before = Card.stats()
    pass = {:render, [], to: a, depth: true, samples: 4}
    assert_raise RuntimeError, ~r/the card has no room for \d+ MB more/, fn -> Card.run([pass]) end
    assert_raise RuntimeError, ~r/the card has no room for \d+ MB more/, fn -> Vole.scene([pass, {:render, []}]) end
    assert Card.stats() == before
    assert Card.read(b) == <<0::64>>
    # The layer names each image and each piece of memory that is left at the end.
    silent()
  end

  test "a name that is no text raises in the caller" do
    before = Card.stats()
    for call <- [&Card.buffer(8, name: &1), &Card.image({8, 8}, name: &1), &Card.run([{:compute, Numbers.double(), groups: {1, 1, 1}, writes: [], name: &1}]), &Card.run([{:render, [], name: &1}])], name <- [{1, 2}, :wall, <<255>>] do
      assert_raise ArgumentError, ~r/name: is a text, and not/, fn -> call.(name) end
    end
    assert Card.stats() == before
    silent()
  end

  test "each call that is on the way ends when Vole closes" do
    a = Card.buffer(words(1..64))
    large = :binary.copy(<<1>>, 30_000_000)
    calls = for call <- [fn -> Card.run([double(a, 64)]) end, fn -> Card.read(a) end, fn -> Card.buffer(large) end, fn -> Vole.scene([double(a, 1), {:render, []}]) end, fn -> Card.write(a, words([1])) end, fn -> Card.run([double(a, 1)]) end] do
      fn -> try do call.() catch :exit, {:normal, _} -> :gone end end
    end
    # `Vole` holds still until all of them wait.
    :sys.suspend(Vole)
    tasks = Enum.map(calls, &Task.async/1)
    until(fn -> came(&match?({:"$gen_call", _, _}, &1)) == 6 end)
    :sys.resume(Vole)
    Vole.close()
    # What the card did in time has its answer. The others end with `Vole`, because no new card comes.
    answers = Task.await_many(tasks)
    assert Enum.at(answers, 2) == :gone
    for answer <- answers, do: assert(answer in [:ok, :gone, words(1..64), words(for i <- 1..64, do: i * 2)])
    refute_received {:layer, _}
  end
  defp until(check), do: check.() || (Process.sleep(2); until(check))
  # How many such messages wait for `Vole`.
  defp came(which), do: Process.whereis(Vole) |> Process.info(:messages) |> elem(1) |> Enum.count(which)

  # A picture where each pixel says its place.
  defp places(w, h), do: for(y <- 0..(h - 1), x <- 0..(w - 1), into: <<>>, do: <<x, y, 77, 255>>)
  defp look(images, at, level \\ 0.0) do
    out = Card.buffer(32)
    [a, b] = images
    :ok = Card.run([{:compute, Numbers.look(), groups: {1, 1, 1}, push: [out, a, b, Card.sampler(filter: :nearest), at, level], writes: [out]}])
    colors = for <<r::float-little-32, g::float-little-32, b::float-little-32, a::float-little-32 <- Card.read(out)>>, do: {r, g, b, a} |> Tuple.to_list() |> Enum.map(&round(&1 * 255)) |> List.to_tuple()
    Card.free(out)
    colors
  end

  test "images: odd sizes, formats, a part of an image, slots and samplers" do
    pixels = places(13, 7)
    a = Card.image({13, 7, pixels}, name: "places")
    assert Card.read(a) == {13, 7, pixels}
    small = Card.image({5, 3, :binary.copy(<<9>>, 15)}, format: :r8)
    assert Card.read(small) == {5, 3, :binary.copy(<<9>>, 15)}
    wide = :crypto.strong_rand_bytes(3 * 5 * 16)
    assert Card.read(Card.image(fn -> {3, 5, wide} end, format: :rgba32f)) == {3, 5, wide}
    assert Card.read(Card.image({4, 4}, format: :rgba16f)) == {4, 4, <<0::1024>>}
    assert Card.read(Card.image({4, 4}, format: :depth)) == {4, 4, <<0::512>>}
    # `Vole` has a size of 400 x 320 here.
    assert {200, 160, _} = Card.read(Card.image({:screen, 0.5}))

    assert Card.write(a, :binary.copy(<<1, 2, 3, 4>>, 6), {10, 5, 3, 2}) == :ok
    {13, 7, now} = Card.read(a)
    for y <- 0..6, x <- 0..12, do: assert(binary_part(now, (y * 13 + x) * 4, 4) == if(x >= 10 and y >= 5, do: <<1, 2, 3, 4>>, else: <<x, y, 77, 255>>))
    assert_raise ArgumentError, ~r/"places" has 13 x 7 pixels, so {10, 6, 3, 2} does not fit/, fn -> Card.write(a, <<0::192>>, {10, 6, 3, 2}) end
    assert_raise ArgumentError, ~r/13 x 7 pixels of :rgba8 are 364 bytes, and not 3/, fn -> Card.image({13, 7, "abc"}) end

    # The shader finds two images by their slots, and a slot of a freed image comes again.
    b = Card.image({1, 1, <<10, 20, 30, 40>>})
    assert look([a, b], {0.5 / 13, 2.5 / 7}) == [{0, 2, 77, 255}, {10, 20, 30, 40}]
    Card.free(b)
    c = Card.image({1, 1, <<50, 60, 70, 80>>})
    assert c.slot == b.slot
    assert look([c, a], {0.1, 0.1}) == [{50, 60, 70, 80}, {1, 0, 77, 255}]
    assert Card.sampler() == Card.sampler(wrap: :clamp, filter: :linear)
    assert Card.sampler() != Card.sampler(compare: :less)

    # A shader writes an image.
    d = Card.image({20, 9}, written: true)
    assert Card.run([{:compute, Numbers.fill(), groups: {:each, d, 8}, push: [d, 0.2], writes: [d]}]) == :ok
    assert Card.read(d) == {20, 9, :binary.copy(<<51, 0, 255, 255>>, 180)}
    assert_raise ArgumentError, ~r/only when it is made with written: true/, fn -> Card.run([{:compute, Numbers.fill(), groups: {:each, a, 8}, push: [a, 0.2], writes: [a]}]) end
    silent()
  end

  test "mipmaps are the middle of the pixels above them" do
    # Four squares of 4 x 4 pixels. Each level has the same four colors, and the last one their middle.
    colors = for y <- 0..7, x <- 0..7, into: <<>>, do: Enum.at([<<200, 0, 0, 255>>, <<0, 200, 0, 255>>, <<0, 0, 200, 255>>, <<100, 100, 100, 255>>], div(x, 4) + 2 * div(y, 4))
    a = Card.image({8, 8, colors}, mipmaps: true)
    assert Card.read(a) == {8, 8, colors}
    for level <- [0.0, 1.0, 2.0], do: assert([{0, 200, 0, 255}, {0, 200, 0, 255}] = look([a, a], {0.9, 0.1}, level))
    assert [{75, 75, 75, 255}, _] = look([a, a], {0.9, 0.1}, 3.0)
    # A new part of the first level makes the others again.
    assert Card.write(a, :binary.copy(<<40, 0, 0, 255>>, 16), {4, 0, 4, 4}) == :ok
    assert [{40, 0, 0, 255}, _] = look([a, a], {0.9, 0.1}, 2.0)
    # Sides that are no power of two.
    b = Card.image({5, 3, :binary.copy(<<30, 60, 90, 255>>, 15)}, mipmaps: true)
    assert [{30, 60, 90, 255}, _] = look([b, a], {0.5, 0.5}, 2.0)
    silent()
  end

  defp at({w, _, pixels}, {x, y}), do: with(<<r, g, b, a>> <- binary_part(pixels, (y * w + x) * 4, 4), do: {r, g, b, a})
  # Cards round a number between two bytes in their own way.
  defp close?(some, others), do: Enum.zip_with(some, others, fn a, b -> Enum.zip_with(Tuple.to_list(a), Tuple.to_list(b), &(abs(&1 - &2) <= 1)) |> Enum.all?() end) |> Enum.all?()
  # A rectangle in the coordinates of the screen, where -1 is left or top and 1 is right or bottom.
  defp flat(place, color, opts \\ []) do
    {depth, opts} = Keyword.pop(opts, :at, 0.5)
    {fragment, opts} = Keyword.pop(opts, :fragment, Flat.paint())
    {:draw, Flat.corner(), fragment, [count: 6, push: [place, color, depth]] ++ opts}
  end
  @left {-1.0, -1.0, 1.0, 2.0}
  @all {-1.0, -1.0, 2.0, 2.0}
  @red {1.0, 0.0, 0.0, 1.0}
  @green {0.0, 1.0, 0.0, 1.0}
  @blue {0.0, 0.0, 1.0, 1.0}

  test "a render pass into images: colors, blending, sides, depth, samples and indices" do
    a = Card.image({64, 32}, name: "a")
    now = fn -> with(p <- Card.read(a), do: for(x <- [8, 40], do: at(p, {x, 16}))) end
    draw = fn draws, opts -> assert(Card.run([{:render, draws, [to: a] ++ opts}]) == :ok); now.() end
    assert draw.([flat(@left, @red)], []) == [{255, 0, 0, 255}, {0, 0, 0, 255}]
    assert draw.([], clear: {0.2, 0.4, 0.6, 0.0}) == [{51, 102, 153, 0}, {51, 102, 153, 0}]
    assert draw.([flat(@left, {0.2, 0.0, 0.0, 0.0}, blend: :add), flat(@all, {0.0, 0.2, 0.0, 0.5}, blend: :alpha)], clear: :keep) |> close?([{51, 102, 77, 128}, {26, 102, 77, 128}])
    # The back of a rectangle goes the other way around.
    {x, y, w, h} = @all
    assert draw.([flat(@left, @green, cull: :back), flat({x + w, y, -w, h}, @red, cull: :back)], []) == [{0, 255, 0, 255}, {0, 0, 0, 255}]
    # The near one wins, whoever comes first.
    assert draw.([flat(@left, @red, at: 0.2), flat(@all, @green, at: 0.4)], depth: true) == [{255, 0, 0, 255}, {0, 255, 0, 255}]
    assert draw.([flat(@left, @red, at: 0.2, depth: {:less, :read}), flat(@all, @green, at: 0.4)], depth: true) == [{0, 255, 0, 255}, {0, 255, 0, 255}]
    assert draw.([flat(@left, @red, at: 0.2), flat(@all, @green, at: 0.4, depth: :always)], depth: true) == [{0, 255, 0, 255}, {0, 255, 0, 255}]

    # Half a pixel is covered with 4 samples.
    half = {-1.0, -1.0, 1.0 + 1 / 64, 2.0}
    draw.([flat(half, @red)], samples: 4)
    assert close?([at(Card.read(a), {32, 16})], [{128, 0, 0, 255}])
    draw.([flat(half, @red)], samples: 4, depth: true)
    assert close?([at(Card.read(a), {32, 16})], [{128, 0, 0, 255}])
    if match?({:unix, _}, :os.type()), do: assert_raise(ArgumentError, ~r/this card has no samples: 8. It has 1, 4/, fn -> Card.run([{:render, [], to: a, samples: 8}]) end)

    # Three numbers of the six: one triangle of the left half.
    three = Card.buffer(words([0, 1, 2]))
    draw.([flat(@left, @blue, indices: three, count: 3)], [])
    assert {at(Card.read(a), {2, 2}), at(Card.read(a), {30, 30})} == {{0, 0, 255, 255}, {0, 0, 0, 255}}

    # The second three of six, and with no indices the second triangle of the rectangle.
    six = Card.buffer(words([0, 0, 0, 0, 1, 2]))
    draw.([flat(@left, @blue, indices: six, first: 3, count: 3)], [])
    assert {at(Card.read(a), {2, 2}), at(Card.read(a), {30, 30})} == {{0, 0, 255, 255}, {0, 0, 0, 255}}
    draw.([flat(@left, @blue, first: 3, count: 3)], [])
    assert {at(Card.read(a), {2, 2}), at(Card.read(a), {30, 30})} == {{0, 0, 0, 255}, {0, 0, 255, 255}}

    # A shader writes the command of a draw in the same run: 6 indices from the third one on, or none.
    commands = Card.buffer(words(List.duplicate(0, 5) ++ [3, 1, 1, 0, 0]))
    {:draw, vertex, fragment, opts} = flat(@left, @blue, indices: Card.buffer(words([9, 9, 0, 1, 2, 3, 4, 5])))
    drawn = fn n -> {:render, [{:draw, vertex, fragment, [counts: {commands, n}] ++ Keyword.drop(opts, [:count])}], to: a} end
    assert Card.run([double(commands, 8), drawn.(1)]) == :ok
    assert Card.read(commands) == words(List.duplicate(0, 5) ++ [6, 2, 2, 0, 0])
    assert now.() == [{0, 0, 255, 255}, {0, 0, 0, 255}]
    assert Card.run([drawn.(0)]) == :ok
    assert now.() == [{0, 0, 0, 255}, {0, 0, 0, 255}]

    # The depth turned around: 1.0 is near, and what stands at 0.0 is as far as nothing.
    for samples <- [1, 4] do
      assert draw.([flat(@left, @red, at: 0.4, depth: :greater), flat(@all, @green, at: 0.2, depth: :greater)], depth: true, clear_depth: 0.0, samples: samples) == [{255, 0, 0, 255}, {0, 255, 0, 255}]
      assert draw.([flat(@left, @red, at: 0.0, depth: :greater)], depth: true, clear_depth: 0, samples: samples) == [{0, 0, 0, 255}, {0, 0, 0, 255}]
    end

    # Two images in one pass, and a depth that a later pass keeps.
    b = Card.image({64, 32}, name: "b")
    depth = Card.image({64, 32}, format: :depth)
    for samples <- [1, 4] do
      assert Card.run([{:render, [flat(@left, @red, at: 0.25, fragment: Flat.two())], to: [a, b], depth: depth, samples: samples}]) == :ok
      assert now.() == [{255, 0, 0, 255}, {0, 0, 0, 255}]
      assert at(Card.read(b), {8, 16}) == {0, 0, 255, 255}
      # The first pixel is in the rectangle, and pixel 40 is beside it.
      {64, 32, <<near::float-little-32, _::binary-156, far::float-little-32, _::binary>>} = Card.read(depth)
      assert {near, far} == {0.25, 1.0}
    end
    assert Card.run([{:render, [flat(@all, @green, at: 0.5)], to: a, depth: depth, clear: :keep}]) == :ok
    assert now.() == [{255, 0, 0, 255}, {0, 255, 0, 255}]
    # A pass with no color.
    assert Card.run([{:render, [flat(@all, @green, at: 0.75, fragment: nil)], to: [], depth: depth}]) == :ok
    assert look([depth, depth], {0.5, 0.5}) |> hd() |> elem(0) == 191

    # The targets that Vole made for a size go when a list needs another one, so the last run has the same bytes in use as the first.
    small = Card.image({8, 8}, name: "small")
    used = for to <- [a, small, a], samples <- [1, 4], do: (:ok = Card.run([{:render, [], to: to, depth: true, samples: samples}]); Card.stats().used)
    assert Enum.take(used, 2) == Enum.take(used, -2)
    assert_raise ArgumentError, ~r/all targets of a pass need one size, and the image "a" has .64, 32., the image "small" .8, 8./, fn -> Card.run([{:render, [], to: [a, small]}]) end
    silent()
  end

  test "passes in one list see what those before them drew" do
    a = Card.image({16, 16})
    b = Card.image({16, 16}, mipmaps: true)
    c = Card.image({16, 16}, written: true)
    d = Card.image({16, 16})
    smooth = Card.sampler()
    copy = fn from, to -> {:render, [{:draw, Whole.corner(), Whole.copy(), count: 3, push: [from, smooth]}], to: to} end
    assert Card.run([
      {:compute, Numbers.fill(), groups: {:each, c, 8}, push: [c, 0.2], writes: [c]},
      copy.(c, a),
      {:render, [flat({-1.0, -1.0, 1.0, 1.0}, @green)], to: a, clear: :keep, name: "green"},
      copy.(a, b),
      {:mipmaps, b},
      copy.(b, d)
    ]) == :ok
    for i <- [a, b, d], do: assert({at(Card.read(i), {2, 2}), at(Card.read(i), {12, 12})} == {{0, 255, 0, 255}, {51, 0, 255, 255}})
    assert close?(look([b, b], {0.5, 0.5}, 4.0), [{38, 64, 191, 255}, {38, 64, 191, 255}])
    silent()
  end

  # With the layer it makes a message, and a run with a window counts the messages in the log.
  @tag skip: @window
  test "the layer says the names of an image and of the shaders of a pipeline" do
    if @layer do
      # The name of the pipeline is seen on its way to Vulkan: a wrong call with a pipeline ends the BEAM in the driver of NVIDIA.
      :erlang.trace_pattern({Vk, :vkSetDebugUtilsObjectNameEXT, 2}, true, [])
      :erlang.trace(Process.whereis(Vole), true, [:call])
    end
    a = Card.image({4, 4}, name: "my picture")
    # No other test has this mix with this cull, so the pipeline is a new one.
    assert Card.run([{:render, [flat(@all, @red, blend: :screen, cull: :back)], to: a}]) == :ok
    if @layer do
      st = :sys.get_state(Vole)
      d = st.screen.device
      # A wrong call: a view in a format that the image does not have.
      Vk.vkCreateImageView(d, %{image: :ets.lookup_element(Vole, {:card, a.id}, 2).vk, viewType: :VK_IMAGE_VIEW_TYPE_2D, format: :VK_FORMAT_R32_SFLOAT, subresourceRange: %{aspectMask: [:VK_IMAGE_ASPECT_COLOR_BIT], levelCount: 1, layerCount: 1}}, nil, :out)
      |> then(fn {:VK_SUCCESS, [view]} -> Vk.vkDestroyImageView(d, view, nil) end)
      :sys.get_state(Vole)
      assert Enum.join(layer()) =~ "[my picture]"
      :erlang.trace(Process.whereis(Vole), false, [:call])
      :erlang.trace_pattern({Vk, :vkSetDebugUtilsObjectNameEXT, 2}, false, [])
      assert_received {:trace, _, :call, {Vk, _, [_, %{objectType: :VK_OBJECT_TYPE_PIPELINE, pObjectName: "Vole.CardShaders.Flat.corner(), Vole.CardShaders.Flat.paint()"}]}}
    else
      assert Vk.Call.address(:vkSetDebugUtilsObjectNameEXT) == nil
    end
    silent()
  end

  # It makes a message, and a run with a window counts the messages in the log.
  @tag skip: !@layer or @window
  test "the layer looks at the barriers" do
    a = Card.buffer(64)
    Vole.card(fn s ->
      %{vk: vk} = Vole.Card.Desk.object(a)
      pool = Vole.Screen.ok(Vole.Vk.vkCreateCommandPool(s.device, %{queueFamilyIndex: 0}, nil, :out))
      [l] = Vole.Screen.ok(Vole.Vk.vkAllocateCommandBuffers(s.device, %{commandPool: pool, commandBufferCount: 1}, {:out, 1}))
      # Two calls write the same bytes, and no barrier stands between them. The card never gets this list.
      Vole.Screen.play!([{:vkBeginCommandBuffer, [l, %{}]}, {:vkCmdFillBuffer, [l, vk, 0, 64, 1]}, {:vkCmdFillBuffer, [l, vk, 0, 64, 2]}, {:vkEndCommandBuffer, [l]}])
      Vole.Vk.vkDestroyCommandPool(s.device, pool, nil)
    end)
    Vole.close()
    assert_received {:layer, text}
    assert text =~ "SYNC-HAZARD-WRITE-AFTER-WRITE"
  end

  # The picture of now. With no window, each reading is one frame. In a window the frames go on by themselves.
  defp pixels(places), do: with(picture <- Vole.read(), do: for(p <- places, do: at(picture, p)))

  test "a scene of passes, new values, its times, and its end" do
    places = [{100, 160}, {300, 160}]
    assert Vole.scene([{:render, [flat(@left, @red)]}]) == :ok
    assert pixels(places) == [{255, 0, 0, 255}, {0, 0, 0, 255}]
    # The pictures are above it.
    :ok = Vole.show([{:rect, 200, 0, 200, 320, fill: "0a141e"}])
    assert pixels(places) == [{255, 0, 0, 255}, {10, 20, 30, 255}]
    :ok = Vole.show([])

    # The place of the first particle follows the values, and each frame moves it once.
    start = <<-0.5::float-little-32, 0.0::float-little-32, 0::64>>
    p = Card.buffer(start)
    x = fn -> with(<<x::float-little-32, _::binary>> <- Card.read(p), do: Float.round(x, 3)) end
    scene = [{:compute, Particles.move(), groups: {1, 1, 1}, push: [p, :live, 1], writes: [p], name: "move"},
             {:render, [{:draw, Particles.corner(), Particles.paint(), count: 6, push: [p, :size]}], name: "draw"}]
    assert_raise ArgumentError, ~r/no scene with live:/, fn -> Card.live([0.0, {0.0, 0.0}]) end
    assert Vole.scene(scene, live: [10.0, {0.0, 0.0}]) == :ok
    if @window do
      goes = fn way -> (a = x.(); until(fn -> b = x.(); way.(b - a) and abs(b - a) < 1 end)) end
      goes.(&(&1 > 0.05))
      assert Card.live([-20.0, {0.0, 0.0}]) == :ok
      goes.(&(&1 < -0.05))
      # It stands still when the frames with the old values are over.
      assert Card.live([0.0, {0.0, 0.0}]) == :ok
      Process.sleep(200)
      now = x.()
      assert close?(pixels([{round((now + 1) * 200), 160}]), [{128, 64, 0, 255}])
      assert x.() == now
    else
      before = x.()
      assert close?(pixels([{100 + round((before + 0.1 + 0.5) * 200), 160}]), [{128, 64, 0, 255}])
      assert x.() == Float.round(before + 0.1, 3)
      assert Card.live([-20.0, {0.0, 0.0}]) == :ok
      Vole.read()
      assert x.() == Float.round(before - 0.1, 3)
    end
    assert_raise ArgumentError, ~r/no pass of the scene names it/, fn -> Card.live([1.0, Card.image({1, 1}), 1.0]) end
    assert_raise ArgumentError, ~r/live: of this scene has 12 bytes, and these are 4/, fn -> Card.live([1.0]) end
    assert [{"move", a}, {"draw", b}] = times()
    assert a >= 0 and a < 1_000_000 and b >= 0 and b < 1_000_000
    assert Task.async(fn -> try do Vole.scene([{:render, []}]) rescue e -> Exception.message(e) end end) |> Task.await() == "the scene belongs to another process"

    # The scene keeps what its program freed, and a new list with it raises.
    assert Card.free(p) == :ok
    assert Card.stats().buffers == 1
    assert length(pixels(places)) == 2
    assert_raise ArgumentError, ~r/is free already/, fn -> Vole.scene(scene, live: [0.0, {0.0, 0.0}]) end
    assert Vole.scene([{:render, [flat(@all, @blue)]}]) == :ok
    until(fn -> Card.stats().buffers == 0 end)
    assert pixels(places) == [{0, 0, 255, 255}, {0, 0, 255, 255}]
    assert Vole.scene(nil) == :ok
    assert pixels(places) == [{0, 0, 0, 0}, {0, 0, 0, 0}]
    silent()
  end

  # A picture takes the bytes of each call of the last one that is in it again, and the lists of one before.
  test "a picture that differs only in what it uses never draws with what is gone" do
    {w, h} = @size
    smooth = Card.sampler(filter: :nearest)
    look = fn {a, b, c} ->
      pixel = fn {r, g, b, a} -> {1, 1, for(v <- [r, g, b, a], into: <<>>, do: <<round(v * 255)>>)} end
      [left, right] = for color <- [a, b], do: Card.image(pixel.(color))
      [half, place] = for all <- [[0.0, 0.0, w / 2, h * 1.0], [w * 0.75, 0.0, 0.0, 1.0]], do: Card.buffer(for(v <- all, into: <<>>, do: <<v::float-little-32>>))
      to = Card.image({8, 8})
      assert Vole.scene([{:render, [flat(@all, c)], to: to}, {:render, [{:draw, Picture.corner(), Picture.paint(), count: 6, push: [half, :size, left, smooth]}], reads: [to]}]) == :ok
      :ok = Vole.show([{:image, w / 2, 0, w / 4, h, right, []}, {:many, {:image, 0, 0, w / 4, h, to, []}, {place, 1}, []}])
      assert pixels([{50, 160}, {250, 160}, {350, 160}]) == for({r, g, b, a} <- [a, b, c], do: {round(r * 255), round(g * 255), round(b * 255), round(a * 255)})
      [left, right, half, place, to]
    end
    for {colors, i} <- Enum.with_index([{@red, @green, @blue}, {@green, @blue, @red}, {@blue, @red, @green}, {@red, @blue, @green}, {@green, @red, @blue}]) do
      all = look.(colors)
      # The pictures go first or the objects do, and one time the device goes with its pipelines.
      if i == 2, do: lose()
      if rem(i, 2) == 0, do: (:ok = Vole.show([]); :ok = Vole.scene(nil))
      for x <- all, do: :ok = Card.free(x)
      # A scene with another pipeline, and no picture.
      assert Vole.scene([{:render, [flat(@all, @green, blend: :alpha)]}]) == :ok
      :ok = Vole.show([])
      assert pixels([{50, 160}]) == [{0, 255, 0, 255}]
      until(fn -> match?(%{buffers: 0, images: 0}, Card.stats()) end)
    end
    silent()
  end

  test "lists with the bytes of the last ones have the new image, buffer, pipeline and shader, when the old ones are gone" do
    seen = Vole.card(fn s ->
      t = Screen.target(s, {8, 8})
      {seen, _} = for _ <- 1..4, reduce: {[], []} do
        {seen, kept} ->
          u = Screen.target(s, {8, 8})
          out = Screen.buffer(s, 256)
          Door.poke(out.host, <<0::2048>>)
          {pipe, layout} = Screen.pipeline(s, Flat.corner().code, Flat.paint().code, 48)
          draw = fn f, view -> [
            {:vkCmdBeginRendering, [f.list, %{renderArea: %{extent: %{width: 8, height: 8}}, layerCount: 1, pColorAttachments: [%{imageView: view, imageLayout: :VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, loadOp: :VK_ATTACHMENT_LOAD_OP_CLEAR, storeOp: :VK_ATTACHMENT_STORE_OP_STORE}]}]},
            {:vkCmdSetViewport, [f.list, 0, 1, [%{width: 8.0, height: 8.0, maxDepth: 1.0}]]}, {:vkCmdSetScissor, [f.list, 0, 1, [%{extent: %{width: 8, height: 8}}]]},
            {:vkCmdBindPipeline, [f.list, :VK_PIPELINE_BIND_POINT_GRAPHICS, pipe]},
            {:vkCmdPushConstants, [f.list, layout, [:VK_SHADER_STAGE_VERTEX_BIT, :VK_SHADER_STAGE_FRAGMENT_BIT], 0, 48, for(v <- [-1.0, -1.0, 2.0, 2.0, 1.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0], into: <<>>, do: <<v::float-little-32>>)]},
            {:vkCmdDraw, [f.list, 6, 1, 0, 0]}, {:vkCmdEndRendering, [f.list]}] end
          change = fn f, old, new -> {:vkCmdPipelineBarrier2, [f.list, %{pImageMemoryBarriers: [%{image: hd(u.images), subresourceRange: Screen.range(), srcQueueFamilyIndex: :VK_QUEUE_FAMILY_IGNORED, dstQueueFamilyIndex: :VK_QUEUE_FAMILY_IGNORED,
            srcStageMask: :VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, srcAccessMask: :VK_ACCESS_2_MEMORY_WRITE_BIT, dstStageMask: :VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, dstAccessMask: [:VK_ACCESS_2_MEMORY_READ_BIT, :VK_ACCESS_2_MEMORY_WRITE_BIT], oldLayout: old, newLayout: new}]}]} end
          {lists, kept} = Screen.lists(s, t, {:same, fn f -> [change.(f, :VK_IMAGE_LAYOUT_UNDEFINED, :VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL)] ++ draw.(f, hd(u.views)) ++ [change.(f, :VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, :VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL),
            {:vkCmdCopyImageToBuffer, [f.list, hd(u.images), :VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, out.buffer, 1, [%{imageSubresource: %{aspectMask: :VK_IMAGE_ASPECT_COLOR_BIT, layerCount: 1}, imageExtent: %{width: 8, height: 8, depth: 1}}]]}] ++ draw.(f, f.view) end}, nil, kept)
          made = {hd(u.images), hd(u.views), out.buffer, pipe}
          seen = [{made, Screen.read(s, t, lists, 0) |> at({4, 4}), Door.peek(out.host, 4)} | seen]
          # All of it goes, and what comes next can get its numbers and its memory.
          Screen.free(s, u)
          Screen.free_buffer(s, out)
          Vk.vkDestroyPipeline(s.device, pipe, nil)
          Vk.vkDestroyPipelineLayout(s.device, layout, nil)
          {seen, kept}
      end
      Screen.free(s, t)
      seen
    end)
    for {_, a, b} <- seen, do: assert({a, b} == {{255, 0, 0, 255}, <<0, 0, 255, 255>>})
    if !@layer, do: IO.puts("numbers that came again: #{4 * 4 - (seen |> Enum.flat_map(&Tuple.to_list(elem(&1, 0))) |> Enum.uniq() |> length())} of 12")
    silent()
  end

  test "what a process made goes with it" do
    test = self()
    pid = spawn(fn ->
      a = Card.image({64, 64})
      b = Card.buffer(100)
      c = Card.buffer(8, owner: test)
      :ok = Vole.scene([{:render, [flat(@all, @red)], to: a}, {:render, [flat(@all, @green)], samples: 4, depth: true}])
      send(test, {:made, a, b, c})
      receive do :end -> :ok end
    end)
    assert_receive {:made, _, _, c}, 20_000
    assert pixels([{5, 5}]) == [{0, 255, 0, 255}]
    assert %{buffers: 2, images: 1} = Card.stats()
    send(pid, :end)
    until(fn -> match?(%{buffers: 1, images: 0}, Card.stats()) end)
    assert pixels([{5, 5}]) == [{0, 0, 0, 0}]
    assert Card.read(c) == <<0::64>>
    silent()
  end

  test "a process that ends while its object waits for a shader, a source or a scene" do
    test = self()
    # A buffer that another process owns. Each time its bytes are asked for, the source waits for `:go`.
    made = fn source ->
      pid = spawn(fn -> send(test, {:made, Card.buffer(source)}); receive do :end -> :ok end end)
      {pid, fn -> receive do {:made, b} -> b after 20_000 -> flunk("no buffer") end end}
    end
    {pid, get} = made.(words(1..4))
    a = get.()
    # The list arrives first, then the end of the owner, and the shader is not there yet.
    :sys.suspend(Vole)
    task = Task.async(fn -> Card.run([double(a, 4)]) end)
    until(fn -> came(&match?({:"$gen_call", _, _}, &1)) == 1 end)
    Process.exit(pid, :kill)
    until(fn -> came(&match?({:DOWN, _, _, ^pid, _}, &1)) == 1 end)
    :sys.resume(Vole)
    assert Task.await(task) == :ok
    until(fn -> Card.stats().buffers == 0 end)

    {pid, get} = made.(fn -> send(test, {:asked, self()}); receive do :go -> words(1..4) end end)
    assert_receive {:asked, from}, 20_000
    send(from, :go)
    get.()
    new_card()
    assert_receive {:asked, from}, 20_000
    Process.exit(pid, :kill)
    until(fn -> :sys.get_state(Vole).card.owners == %{} end)
    send(from, :go)
    assert Card.stats().buffers == 0
    silent()
  end

  # The test breaks the state in a way that a window does not have.
  @tag skip: @window
  test "a card that is lost inside of the call of a scene" do
    # The scene keeps what its program frees, also on the next card.
    p = Card.buffer(<<0::128>>)
    draw = fn color -> [{:render, [flat(@all, color)], reads: [p]}] end
    assert Vole.scene(draw.(@red)) == :ok
    :sys.replace_state(Vole, fn st -> put_in(st.windows.main.chain.size, :A_LOST) end)
    assert Vole.scene(draw.(@green)) == :ok
    assert_receive {:vole, :new_card}
    assert Card.free(p) == :ok
    assert Card.stats().buffers == 1
    assert pixels([{5, 5}]) == [{0, 255, 0, 255}]
    # The state that this test broke has no place for what the drawing had made, so only this message can come.
    Vole.close()
    for text <- layer(), do: assert(text =~ "vkDestroyDevice-device-05137")
  end

  # Runs `work`, in which `Vole` loses its card. No image, view or memory of the old card may reach the driver a second time. The layer sees that by itself. Without it, a second end
  # would end the BEAM, so a function that does nothing and answers with a number stands in for those of the driver, and the trace has the calls that came to it.
  defp once(work) do
    if @layer do
      work.()
    else
      {vole, nothing} = {Process.whereis(Vole), Door.test_echo(3)}
      # The next card gets its own functions.
      :persistent_term.put(Vk, Map.merge(:persistent_term.get(Vk), Map.new([:vkDestroyImage, :vkDestroyImageView, :vkFreeMemory], &{&1, nothing})))
      :erlang.trace_pattern({Door, :play, 3}, [{:_, [], [{:return_trace}]}], [])
      :erlang.trace(vole, true, [:call])
      work.()
      :erlang.trace(vole, false, [:call])
      :erlang.trace_pattern({Door, :play, 3}, false, [])
      ended = ended(nothing, nil)
      assert ended != [] and ended -- Enum.uniq(ended) == []
    end
  end
  # Each end that came to the function `nothing`: the place of its kind, and the object.
  defp ended(nothing, last) do
    receive do
      {:trace, _, :call, {Door, :play, args}} -> ended(nothing, args)
      {:trace, _, :return_from, {Door, :play, 3}, {results, _}} ->
        [calls, bytes, _] = last
        for({<<^nothing::little-64, bits::little-32, at::little-32>>, <<result::little-64>>} <- Enum.zip(for(<<c::binary-16 <- calls>>, do: c), for(<<r::binary-8 <- results>>, do: r)), result != 0,
          do: {Bitwise.bsr(bits, 24), bytes |> binary_part(at + 8, 8) |> :binary.decode_unsigned(:little)}) ++ ended(nothing, nil)
      {:trace, _, _, _, _} -> ended(nothing, nil)
    after
      0 -> []
    end
  end

  # In `Vole.draw/3` the image of the sums gets another size, so the old one goes. Then the images for groups say that the card is lost.
  @tag skip: @window
  test "a card that is lost after the image of the sums got another size" do
    list = [from: {0, 0}, line: {400, 0}, line: {400, 320}, line: {0, 320}]
    once(fn ->
      :sys.replace_state(Vole, fn st -> put_in(st.paint.needs, :A_LOST) end)
      :ok = Vole.show([{:path, list, fill: "ff0000"}, {:group, [opacity: 0.5], [{:rect, 0, 0, 100, 100, fill: "00ff00"}, {:rect, 50, 0, 100, 100, fill: "0000ff"}]}])
      assert_receive {:vole, :new_card}, 20_000
    end)
    assert [{255, 0, 0, 255}] = pixels([{300, 200}])
    assert :sys.get_state(Vole).paint.layers_size |> elem(1) == 1
    silent()
  end

  # `Desk.resize/2` ends the old image before it makes the new one, and the memory for that one says that the card is lost.
  @tag skip: @window
  test "a card that is lost while an image of the size of the screen gets another size" do
    a = Card.image({:screen, 10})
    once(fn ->
      :sys.replace_state(Vole, fn st -> put_in(st.screen.memory, for(m <- st.screen.memory, do: m |> Map.delete(:room) |> Map.put(:A_LOST, 0))) end)
      size({410, 320})
      Vole.scene([{:render, [flat(@all, @green)]}], live: [1.0])
      assert_receive {:vole, :new_card}, 20_000
    end)
    assert {4100, 3200, _} = Card.read(a)
    assert [{0, 255, 0, 255}] = pixels([{5, 5}])
    silent()
  end

  # The image is gone and no other one has room, so no state is true any more.
  @tag skip: @window
  @tag capture_log: true
  test "`Vole` starts again when an image of the size of the screen has no room, not even for one pixel" do
    :ok = Vole.show([{:rect, 0, 0, 400, 320, fill: "ff0000"}])
    a = Card.image({:screen, 10})
    old = Process.whereis(Vole)
    room(-1)
    size({410, 320})
    assert {{%RuntimeError{message: "the card has no room" <> _}, _}, _} = catch_exit(Vole.scene([{:render, []}], live: [1.0]))
    wait(fn -> Process.whereis(Vole) not in [nil, old] end)
    assert pixels([{5, 5}]) == [{255, 0, 0, 255}]
    assert {4000, 3200, _} = Card.read(a)
    silent()
  end

  # The four examples of the docs. Each picture goes into a file, and each comes back on a new card.
  defp picture(name) do
    {w, _, pixels} = picture = Vole.read()
    Vole.Png.write(Vole.TestSetup.out("card-#{name}.png"), w, pixels)
    picture
  end
  # `Vole` believes that its card is lost, and makes everything again. In a window the next frame sees it, and a new picture makes one.
  if @window, do: defp(new_card, do: (Vole.TestSetup.lose(); Vole.show([]))), else: defp(new_card, do: send(Vole, {:frame, :stopped, :sys.get_state(Vole).id, :VK_ERROR_DEVICE_LOST}))
  defp lose do
    new_card()
    assert_receive {:vole, :new_card}, 20_000
    until(fn -> :sys.get_state(Vole).card.making == 0 end)
  end

  test "example 1: a triangle, also after a lost card and after a crash" do
    :ok = Vole.scene([{:render, [{:draw, Triangle.corner().code, Triangle.paint().code, count: 3}]}])
    picture = picture("triangle")
    assert at(picture, {10, 10}) == {0, 0, 0, 255}
    assert {r, g, b, 255} = at(picture, {200, 90})
    assert r > 220 and g < 25 and b < 25
    assert {_, g, _, 255} = at(picture, {290, 236})
    assert g > 220
    lose()
    assert Vole.read() == picture
    refute_received {:vole, {:reset, _}}
    Process.exit(Process.whereis(Vole), :kill)
    assert_receive {:vole, :new_card}, 20_000
    until(fn -> :sys.get_state(Vole).card.making == 0 end)
    assert Vole.read() == picture
    refute_received {:layer, _}
  end

  test "example 2: an image from a file with mipmaps, many times" do
    file = Vole.TestSetup.out("wall.png")
    colors = for y <- 0..63, x <- 0..63, into: <<>>, do: if(rem(div(x, 32) + div(y, 32), 2) == 0, do: <<220, 60, 20, 255>>, else: <<20, 60, 220, 255>>)
    Vole.Png.write(file, 64, colors)
    wall = Card.image({:file, file}, mipmaps: true)
    places = Card.buffer(for(i <- 0..99, into: <<>>, do: for(v <- [rem(i, 10) * 40.0, div(i, 10) * 32.0, 32.0, 24.0], into: <<>>, do: <<v::float-little-32>>)))
    :ok = Vole.scene([
      {:render, [{:draw, Picture.corner(), Picture.paint(), count: 6, instances: 100, blend: :alpha, push: [places, :size, wall, Card.sampler(filter: :linear)]}], clear: {0.2, 0.2, 0.2, 1.0}}
    ])
    picture = picture("image")
    for x <- [0, 360], y <- [0, 288] do
      assert close?([at(picture, {x + 6, y + 5}), at(picture, {x + 25, y + 5}), at(picture, {x + 36, y + 28})], [{220, 60, 20, 255}, {20, 60, 220, 255}, {51, 51, 51, 255}])
    end
    lose()
    assert Vole.read() == picture
    refute_received {:vole, {:reset, _}}
    # The program frees its image, and the scene still has it on the next card. A file that is gone leaves an empty image.
    :ok = Card.free(wall)
    File.rm!(file)
    lose()
    assert at(Vole.read(), {6, 5}) == {51, 51, 51, 255}
    assert_received {:vole, {:reset, [^wall]}}
    silent()
  end

  test "example 3: a compute shader moves particles, and they are drawn" do
    n = 1000
    start = fn -> for(i <- 1..n, into: <<>>, do: for(v <- [rem(i * 37, 199) / 100 - 1, rem(i * 91, 197) / 100 - 1, 0.1, 0.3], into: <<>>, do: <<v::float-little-32>>)) end
    particles = Card.buffer(start, name: "particles")
    :ok = Vole.scene([
      {:compute, Particles.move(), groups: {div(n + 63, 64), 1, 1}, push: [particles, :live, n], writes: [particles], name: "move"},
      {:render, [{:draw, Particles.corner(), Particles.paint(), count: 6, instances: n, blend: :add, push: [particles, :size]}], name: "draw"}
    ], live: [0.0, {0.0, 0.0}])
    before = picture("particles")
    # Each square has one of these colors, or a sum of them, at the place that the buffer says. In a window they went on since the picture, so all bright pixels count: a square has 16, and some lie on others.
    seen = if @window, do: fn {_, _, pixels} -> div(length(for <<r, g, _, _ <- pixels>>, r >= 127 and g >= 63, do: 1), 12) end, else: fn picture ->
      for <<x::float-little-32, y::float-little-32, _::64 <- Card.read(particles)>>, px = floor((x + 1) * 200), py = floor((y + 1) * 160), px in 0..399 and py in 0..319 do
        {r, g, 0, _} = at(picture, {px, py})
        assert r >= 127 and g >= 63
      end |> length()
    end
    assert seen.(before) > 950
    Card.live([5.0, {0.0, 0.0}])
    later = Vole.read()
    assert later != before and seen.(later) > 950
    assert [{"move", _}, {"draw", _}] = times()
    lose()
    assert_received {:vole, {:reset, [^particles]}}
    assert seen.(Vole.read()) > 950
    silent()
  end

  test "example 4: depth, samples, a blur and the screen" do
    {list, {scene, half, blurred}} = chain()
    :ok = Vole.scene(list)
    picture("chain")
    # The near cube is in the middle: its color, and half of the blur of it.
    # It turns, so an edge can be at one of these places, but not at both.
    middle = fn -> with(p <- Vole.read(), do: for(x <- [190, 215], {r, g, b, _} = at(p, {x, 160}), do: Enum.sort([r, g, b]))) end
    assert Enum.any?(middle.(), &close?([List.to_tuple(&1)], [{76, 76, 255}]))
    {400, 320, <<r::binary-2, _::binary>>} = Card.read(scene)
    assert {200, 160, _} = Card.read(half)
    lose()
    assert Enum.any?(middle.(), &close?([List.to_tuple(&1)], [{76, 76, 255}]))
    assert_received {:vole, {:reset, [^blurred]}}
    assert {400, 320, <<^r::binary, _::binary>>} = Card.read(scene)
    silent()
  end

  # In a window, `Vole.read/0` makes the images again, and the first frame after it is on its way.
  defp times do
    if @window, do: until(fn -> Card.times() != [] end)
    Card.times()
  end

  # --- wrong and late calls: the error goes to the caller, and `Vole` goes on ---

  # Memory of the card for new blocks, in bytes. The rooms of before come back.
  defp room(room) when is_integer(room), do: room(List.duplicate(room, length(:sys.get_state(Vole).screen.memory)))
  defp room(rooms) do
    old = for m <- :sys.get_state(Vole).screen.memory, do: m.room
    :sys.replace_state(Vole, fn st -> put_in(st.screen.memory, for({m, room} <- Enum.zip(st.screen.memory, rooms), do: %{m | room: room})) end)
    old
  end
  # With `true`, jobs wait as they do behind two long ones. With `false`, the next call starts them.
  defp busy(on), do: :sys.replace_state(Vole, fn st -> update_in(st.card.running, &(&1 + if(on, do: 2, else: -2))) end)
  # Sends these calls to `Vole` in this order, and nothing happens between them.
  defp at_once(calls) do
    :sys.suspend(Vole)
    tasks = for {call, i} <- Enum.with_index(calls, 1) do
      task = Task.async(call)
      until(fn -> came(&match?({:"$gen_call", _, _}, &1)) == i end)
      task
    end
    :sys.resume(Vole)
    Task.await_many(tasks, 20_000)
  end
  # With no window: the next chain has this size, and new `live:` values make one.
  defp size(size), do: :sys.replace_state(Vole, fn st -> put_in(st.opts[:size], size) end)
  defp own, do: Map.keys(:sys.get_state(Vole).card.own)

  describe "a wrong or a late call" do
    @describetag timeout: 25_000

    # What a minimized window leaves: no chain and no orders.
    @tag skip: @window
    test "a list of passes for a minimized window" do
      [a, b] = [Card.image({8, 8}), Card.image({4, 4})]
      scene = fn color -> [{:render, [flat(@all, color)], to: a, depth: true}, {:render, [flat(@all, color)], samples: 4}] end
      assert Vole.scene(scene.(@red)) == :ok
      %{chain: chain, orders: orders} = :sys.replace_state(Vole, & &1).windows.main
      :sys.replace_state(Vole, &update_in(&1.windows.main, fn w -> %{w | chain: nil, orders: %{}} end))
      assert Vole.scene(scene.(@green)) == :ok
      # What has nothing to do with the window still raises.
      assert_raise ArgumentError, ~r/need one size/, fn -> Vole.scene([{:render, [], to: [a, b]}, {:render, []}]) end
      :sys.replace_state(Vole, &update_in(&1.windows.main, fn w -> %{w | chain: chain, orders: orders} end))
      assert pixels([{5, 5}]) == [{0, 255, 0, 255}]
      silent()
    end

    test "free/1 while the card reads the object" do
      a = Card.image({64, 32})
      b = Card.buffer(words(1..4))
      zeros = <<0::size(64 * 32 * 32)>>
      assert [{64, 32, ^zeros}, :ok] = at_once([fn -> Card.read(a) end, fn -> Card.free(a) end])
      assert at_once([fn -> Card.read(b) end, fn -> Card.free(b) end]) == [words(1..4), :ok]
      assert %{buffers: 0, images: 0, used: 0} = Card.stats()
      silent()
    end

    test "an object that waits for the card when the card is lost" do
      busy(true)
      task = Task.async(fn -> b = Card.buffer(words(1..4)); {b, Card.read(b)} end)
      until(fn -> :sys.get_state(Vole).card.waiting |> :queue.len() == 1 end)
      new_card()
      assert {_, bytes} = Task.await(task, 20_000)
      assert bytes == words(1..4)
      silent()
    end

    test "a source whose own process crashes on a new card" do
      calls = :atomics.new(1, [])
      b = Card.buffer(fn -> if :atomics.add_get(calls, 1, 1) == 1, do: words(1..4), else: Task.await(Task.async(fn -> raise "no bytes" end)) end)
      # The same source works for the next one, so the others are not lost with it.
      c = Card.buffer(words(5..8))
      lose()
      assert_received {:vole, {:reset, [^b]}}
      assert Card.read(b) == <<0::128>>
      assert Card.read(c) == words(5..8)
      silent()
    end

    test "a source that fails, and one that finds no room on a new card" do
      test = self()
      times = :atomics.new(1, [])
      # Over 8 MB, so it goes in parts.
      large = :binary.copy(<<7>>, 9_000_000)
      bytes = fn -> if(:atomics.add_get(times, 1, 1) > 1, do: (send(test, {:asked, self()}); receive do :go -> :ok end)); large end
      a = Card.buffer(bytes)
      picture = {8, 8, :binary.copy(<<9>>, 256)}
      i = Card.image(fn -> if(:atomics.get(times, 1) > 1, do: raise("no picture"), else: picture) end)
      c = Card.buffer(words(1..4))
      :erlang.trace_pattern({Vole.Screen, :play!, 1}, true)
      new_card()
      assert_receive {:asked, from}, 20_000
      :erlang.trace(Process.whereis(Vole), true, [:call])
      # Only the last part finds room.
      :sys.replace_state(Vole, fn st -> put_in(st.card.memory.block, 2_000_000) end)
      old = room(4_000_000)
      send(from, :go)
      until(fn -> :sys.get_state(Vole).card.making == 0 end)
      room(old)
      assert_received {:vole, {:reset, objects}}
      assert Enum.sort(objects) == Enum.sort([a, i])
      assert Card.read(a) == <<0::72_000_000>>
      assert Card.read(i) == {8, 8, <<0::2048>>}
      assert Card.read(c) == words(1..4)
      silent()
    end

    test "each buffer is empty before its source comes on a new card" do
      for n <- 1..3, do: Card.buffer(words(1..n))
      :erlang.trace_pattern({Vole.Screen, :play!, 1}, true)
      :erlang.trace(Process.whereis(Vole), true, [:call])
      lose()
      :erlang.trace(Process.whereis(Vole), false, [:call])
      assert length(fills()) == 3
      silent()
    end
    defp fills, do: receive(do: ({:trace, _, :call, {_, :play!, [calls]}} -> for({:vkCmdFillBuffer, _} = c <- calls, do: c) ++ fills()), after: (0 -> []))

    test "a scene that writes a buffer, after each lost card" do
      p = Card.buffer(words([1, 2]))
      assert Vole.scene([double(p, 1), {:render, []}]) == :ok
      for _ <- 1..2 do
        lose()
        assert_received {:vole, {:reset, [^p]}}
      end
      silent()
    end

    test "a job that waits starts after the new scene is there" do
      test = self()
      job = %{uses: [], how: [], bytes: 0, memory: nil, then: fn st, _ -> st end, calls: fn _, _ -> send(test, {:scene, :ets.lookup(Vole, {:scene, :main})}); [] end}
      :sys.replace_state(Vole, fn st -> update_in(st.card.waiting, &:queue.in(job, &1)) end)
      assert Vole.scene([{:render, []}]) == :ok
      assert_receive {:scene, [_]}
      silent()
    end

    @tag skip: @window
    test "images of the size of the screen, when the card has no room for the new size" do
      a = Card.image({:screen, 2}, format: :rgba32f)
      b = Card.image({:screen, 8}, format: :r8)
      assert {800, 640, _} = Card.read(a)
      old = room(0)
      size({2100, 320})
      assert Vole.scene([{:render, [flat(@all, @red)], to: a}, {:render, [flat(@all, @green)]}], live: [1.0]) == :ok
      assert {2100, 320, <<0, 255, 0, 255, _::binary>>} = Vole.read()
      # The old size, empty and ready for each use.
      assert {800, 640, <<1.0::float-little-32, 0::32, _::binary>>} = Card.read(a)
      room(old)
      assert {3200, 2560, _} = Card.read(b)
      size({410, 320})
      assert Vole.scene([{:render, []}]) == :ok
      assert {820, 640, _} = Card.read(a)
      assert {3280, 2560, _} = Card.read(b)
      silent()
    end

    @tag skip: @window
    test "run/1 with targets of the size of the screen, when the size changes before it starts" do
      a = Card.image(:screen)
      busy(true)
      task = Task.async(fn -> Card.run([{:render, [flat(@left, @red, at: 0.2), flat(@all, @green, at: 0.4)], to: a, depth: true, samples: 4}]) end)
      until(fn -> :sys.get_state(Vole).card.waiting |> :queue.len() == 1 end)
      size({440, 320})
      assert Vole.scene([{:render, []}], live: [1.0]) == :ok
      busy(false)
      Card.buffer(8)
      assert Task.await(task) == :ok
      assert {440, 320, _} = picture = Card.read(a)
      assert for(p <- [{10, 10}, {430, 10}], do: at(picture, p)) == [{255, 0, 0, 255}, {0, 255, 0, 255}]
      silent()
    end

    # Without the layer, a second end of an image can stop the whole BEAM. The layer keeps it away from the driver and says so.
    @tag skip: @window or not @layer
    test "free/1 of an image of the size of the screen, when the size changes while the card reads it" do
      a = Card.image(:screen)
      b = Card.image(:screen)
      size({440, 320})
      assert [{400, 320, _}, :ok, :ok] = at_once([fn -> Card.read(a) end, fn -> Card.free(a) end, fn -> Vole.scene([{:render, []}], live: [1.0]) end])
      assert %{images: 1} = Card.stats()
      assert {440, 320, _} = Card.read(b)
      silent()
    end

    # Without a window of the system, `:main` has no images after a lost card when the options say that it has a window, as a minimized one.
    @tag skip: @window
    test "images of the size of the screen, when the card is lost while the window is minimized" do
      [a, half] = [Card.image(:screen), Card.image({:screen, 0.5})]
      minimized = fn on -> :sys.replace_state(Vole, fn st -> put_in(st.opts[:window], on) end) end
      minimized.(true)
      lose()
      assert :sys.get_state(Vole).windows.main.chain == nil
      assert {400, 320, _} = Card.read(a)
      assert {200, 160, _} = Card.read(half)
      # Nobody knows the size for a new one.
      assert {1, 1, _} = Card.read(Card.image(:screen))
      size({440, 320})
      minimized.(false)
      assert Vole.scene([{:render, []}], live: [1.0]) == :ok
      assert {440, 320, _} = Card.read(a)
      assert {220, 160, _} = Card.read(half)
      silent()
    end

    test "more images to draw into than the card has" do
      most = :sys.get_state(Vole).card.colors
      images = for _ <- 0..most, do: Card.image({8, 8})
      assert_raise ArgumentError, ~r/at most #{most} images/, fn -> Card.run([{:render, [], to: images}]) end
      assert Card.run([{:render, [], to: tl(images)}]) == :ok
      silent()
    end

    test "an upload whose first part finds no room" do
      a = Card.buffer(9_000_000)
      :sys.replace_state(Vole, fn st -> put_in(st.card.memory.block, 2_000_000) end)
      old = room(4_000_000)
      assert_raise RuntimeError, ~r/the card has no room for \d+ MB more/, fn -> Card.write(a, :binary.copy(<<7>>, 9_000_000)) end
      room(old)
      assert Card.write(a, :binary.copy(<<7>>, 9_000_000)) == :ok
      silent()
    end

    test "an owner that ends before the last part of its upload fails" do
      Card.buffer(8)
      busy(true)
      pid = spawn(fn -> Card.buffer(words(1..4)) end)
      until(fn -> :sys.get_state(Vole).card.waiting |> :queue.len() == 1 end)
      Process.exit(pid, :kill)
      until(fn -> not is_map_key(:sys.get_state(Vole).card.owners, pid) end)
      room(0)
      busy(false)
      Card.buffer(8)
      assert %{buffers: 2} = Card.stats()
      silent()
    end

    test "scenes with targets of many sizes" do
      for n <- 1..4 do
        assert Vole.scene([{:render, [], to: Card.image({n * 8, 8}), depth: true, samples: 4}, {:render, []}]) == :ok
        Vole.read()
      end
      until(fn -> length(own()) == 2 end)
      assert Vole.scene([{:render, []}]) == :ok
      Vole.read()
      until(fn -> own() == [] end)
      silent()
    end

    test "an owner that is no process" do
      for call <- [&Card.buffer(8, owner: &1), &Card.image({8, 8}, owner: &1)], do: assert_raise(ArgumentError, ~r/owner: is a process/, fn -> call.(Demo) end)
      silent()
    end

    @tag skip: @window
    test "write/3 to an image of the size of the screen, when the size changes on the way" do
      a = Card.image(:screen, format: :r8)
      size({440, 330})
      assert [:ok, :ok] = at_once([fn -> Vole.scene([{:render, []}], live: [1.0]) end, fn -> Card.write(a, :binary.copy(<<7>>, 400 * 320)) end])
      # The rectangle that the caller knew has the bytes.
      assert {440, 330, bytes} = Card.read(a)
      assert for({x, y} <- [{0, 0}, {399, 319}, {400, 0}, {0, 320}], do: :binary.at(bytes, y * 440 + x)) == [7, 7, 0, 0]
      silent()
    end
  end

  @tag timeout: 300_000
  test "20,000 buffers and 5,000 images come and go, and nothing stays in use" do
    many = fn n, make ->
      {us, all} = :timer.tc(fn -> for i <- 1..n, do: make.(i) end)
      stats = Card.stats()
      {gone, _} = :timer.tc(fn -> for o <- all, do: :ok = Card.free(o) end)
      IO.puts("#{n}: #{Float.round(us / n, 1)} us to make one and #{Float.round(gone / n, 1)} us to free one, #{inspect(stats)}")
      stats
    end
    assert %{buffers: 20_000} = many.(20_000, fn i -> Card.buffer(:binary.copy(<<i::little-32>>, 64)) end)
    assert %{buffers: 0, used: 0} = Card.stats()
    assert %{images: 5_000} = many.(5_000, fn i -> Card.image({64, 64, :binary.copy(<<i::little-32>>, 4096)}) end)
    assert %{images: 0, used: 0, waiting: 0} = stats = Card.stats()
    IO.puts("after them: #{inspect(stats)}")
    silent()
  end

  # Each write stops the frames for a moment, because the scene reads the buffer. After the 16 frames of the log the system has no place for more times.
  @tag skip: !@window, open: [log: 16]
  test "a log and writes to a buffer of the running scene: the window keeps its swapchain" do
    b = Card.buffer(<<0::128>>)
    assert Vole.scene([{:render, [flat(@all, @red)], reads: [b]}]) == :ok
    log = :sys.get_state(Vole).windows.main.chain.log
    for i <- 1..60 do
      assert Card.write(b, <<i::128>>) == :ok
      last = List.last(Vole.log())
      until = fn until -> (f = List.last(Vole.log())) && f.id > ((last && last.id) || 0) || (Process.sleep(1); until.(until)) end
      until.(until)
    end
    assert :sys.get_state(Vole).windows.main.chain.log == log
    silent()
  end

  # In turns, because Windows makes gaps of its own: half a second with nothing, then an upload of 100 MB, and a new list with `samples:` that has to wait for it.
  @tag skip: !@window, open: [log: 5000], timeout: 120_000
  test "frames go on beside uploads of 100 MB" do
    bytes = :binary.copy(<<7>>, 100_000_000)
    draw = fn color, samples -> [{:render, [flat(@all, color)], samples: samples}] end
    assert Vole.scene(draw.(@red, 1)) == :ok
    # The first second of a window has the longest gaps of Windows.
    Process.sleep(2500)
    turns = for i <- 1..5 do
      a = Vole.now()
      Process.sleep(500)
      b = Vole.now()
      up = Task.async(fn -> Card.free(Card.buffer(bytes)) end)
      # Its targets are new in the first turn, and they need a place on the queue of the uploads.
      if i > 1, do: assert(Vole.scene(draw.(@green, if(rem(i, 2) == 0, do: 4, else: 1))) == :ok)
      assert Task.await(up, 30_000) == :ok
      {a, b, Vole.now()}
    end
    frames = for f <- Vole.log(), do: f.presented
    longest = fn from, to ->
      # Also the gaps that begin before this time or end after it.
      gaps = for [a, b] <- Enum.chunk_every(frames, 2, 1, :discard), b >= from and a <= to, do: b - a
      {length(gaps), Enum.max(gaps), Enum.at(Enum.sort(gaps), div(length(gaps), 2))}
    end
    {quiet, busy} = {for({a, b, _} <- turns, do: longest.(a, b)), for({_, b, c} <- turns, do: longest.(b, c))}
    IO.puts("uploads of 100 MB took #{inspect(for {_, b, c} <- turns, do: div(c - b, 1000))} ms. {gaps, longest, middle} in us: quiet #{inspect(quiet)}, with uploads #{inspect(busy)}")
    # Windows makes a long gap now and then, so one or two turns can have one.
    middle = fn turns, n -> turns |> Enum.map(&elem(&1, n)) |> Enum.sort() |> Enum.at(2) end
    assert middle.(quiet, 0) > 5 and middle.(busy, 1) < 3 * middle.(quiet, 2)
    assert pixels([{5, 5}]) == [{255, 0, 0, 255}] or pixels([{5, 5}]) == [{0, 255, 0, 255}]
    silent()
  end
end
