# The formats of a picture, and the colors outside of sRGB. This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)

defmodule ColorTest.Own do
  use Vole.Shader
  alias Vole.Filter
  defshader :fragment, same(at :: Filter.At, values :: push(Filter.Values)), do: Filter.color(at, values, at.p)
  defshader :fragment, gray(), do: vec4(0.25, 0.25, 0.25, 1)
end

defmodule ColorTest do
  use ExUnit.Case
  import ExUnit.CaptureLog
  alias Vole.{Path, Png}

  @skip Vole.TestSetup.skip()
  @moduletag skip: @skip
  @size {240, 160}
  @p3 {:p3, 1, 0, 0, 1}
  # The numbers of CSS Color 4 for this red.
  @red [1.0930, -0.2267, -0.1501, 1.0]

  setup_all do
    if !@skip do
      {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: ColorTest.S)
      {:ok, _} = Vole.open(supervisor: ColorTest.S, window: false, size: @size, layer: System.get_env("VOLE_LAYER") == "1", fonts: Map.new([:reg, :bold], &{&1, Elixir.Path.join(__DIR__, "fonts/DejaVuSans.ttf")}))
      on_exit(fn -> try do Supervisor.stop(ColorTest.S) catch :exit, _ -> :ok end end)
    end
    :ok
  end

  defp quiet(work) do
    log = capture_log(fn -> work.(); Vole.Card.stats() end)
    refute log =~ "Vulkan's test layer", log
  end
  defp wide(items, opts \\ []), do: items |> List.wrap() |> Vole.picture(@size, [format: :rgba16f] ++ opts)
  defp at(bytes, x, y), do: for(<<v::float-little-16 <- binary_part(bytes, (y * 240 + x) * 8, 8)>>, do: v)
  defp near(a, b, far \\ 0.003), do: assert(Enum.zip_with(a, b, &abs(&1 - &2)) |> Enum.max() <= far, "#{inspect(a)} is not #{inspect(b)}")
  # Each way to draw, each kind of group, and paints. `blend: :add` has an opaque ground, because over another one the alpha is not the same in both formats.
  defp all do
    grad = {:gradient, {:line, {0, 0}, {100, 0}}, [{0, "ff0000"}, {1, "0000ff80"}], []}
    star = for({n, i} <- Enum.with_index([0, 2, 4, 1, 3]), do: {if(i == 0, do: :from, else: :line), {60 + 55 * :math.sin(n * 1.2566), 62 - 55 * :math.cos(n * 1.2566)}})
    card = {:rect, 30, 20, 70, 50, fill: "c0392b", radius: 8}
    [
      [{:rect, 0, 0, 240, 160, fill: "f1ece0"}, {:rect, 5, 5, 90, 40, fill: grad, radius: 9, stroke: {4, "204060"}}, {:line, {10, 20}, {90, 70}, 9, "2f80ed80"}, {:text, 5, 100, 22, "2b2118", "Wide words", []}],
      [{:path, star, fill: grad}, {:path, Path.new(star), fill: "2f80ed", at: {100, 20}, stroke: {3, "000000"}}, {:many, {:circle, 0, 0, 9, fill: "c0392b80"}, [{150, 120}, {155, 125}], []}],
      [{:rect, 0, 0, 240, 90, fill: "2f80ed"}, {:group, [opacity: 0.5, turn: 0.3], [card, {:rect, 60, 40, 70, 50, fill: grad}]}, {:group, [blend: :multiply], [card]}, {:group, [blend: :add, at: {90, 10}], [card]}, {:group, [blend: :screen, at: {90, 0}], [card]}],
      [{:rect, 0, 0, 120, 160, fill: "2f80ed"}, {:group, [filter: [{:blur, 4}]], [card]}, {:group, [filter: [{:colors, [0, 0, 1, 0, 0, 0, 0.5, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0]}], at: {80, 40}], [card]}, {:group, [behind: {:blur, 6}, clip: {:rect, 90, 60, 60, 60}], [{:rect, 90, 60, 60, 60, fill: "ffffff40"}]}],
      [{:group, [filter: [{:shader, ColorTest.Own.same(), []}]], [card]}]
    ]
  end

  test "a picture with half floats has the colors of one with 8 bits" do
    quiet(fn ->
      # The numbers of a gradient in 8 bits have a pattern of half a step, and its layers round again.
      for {items, i} <- Enum.with_index(all()), clear <- ["00000000", "10203080"] do
        small = Vole.picture(items, @size, clear: clear)
        assert small != :binary.copy(binary_part(small, 0, 4), 240 * 160)
        large = wide(items, clear: clear)
        assert {i, for(<<_::48, a::float-little-16 <- large>>, a < 0 or a > 1, uniq: true, do: a)} == {i, []}
        large = for <<r::float-little-16, g::float-little-16, b::float-little-16, a::float-little-16 <- large>>, into: <<>>, do: for(v <- [b, g, r, a], into: <<>>, do: <<min(max(round(v * 255), 0), 255)>>)
        most = Enum.zip_with(:binary.bin_to_list(small), :binary.bin_to_list(large), &abs(&1 - &2)) |> Enum.max()
        assert {i, most} == {i, min(most, 2)}
      end
      # The other format changes nothing for the first one.
      assert Vole.picture(hd(all()), @size) == Vole.picture(hd(all()), @size, format: :bgra8, clear: "00000000")
    end)
  end

  test "blend: :add keeps the alpha at 1 in half floats, as 8 bits do" do
    quiet(fn ->
      {ground, more} = {{:rect, 0, 0, 240, 160, fill: "808080"}, {:rect, 0, 0, 240, 160, fill: "404040"}}
      sum = 0xC0 / 255
      # One item, and a group that needs a layer.
      for group <- [{:group, [blend: :add], [more]}, {:group, [blend: :add, opacity: 0.5], [more, more, {:group, [blend: :add], [more]}]}] do
        near(at(wide([ground, group]), 120, 80), [sum, sum, sum, 1])
        # The layer around it goes over the white with its alpha.
        half = (1 + sum) / 2
        near(at(wide([{:rect, 0, 0, 240, 160, fill: "ffffff"}, {:group, [opacity: 0.5], [ground, group]}]), 120, 80), [half, half, half, 1])
      end
      near(at(wide({:group, [blend: :add], [{:rect, 0, 0, 240, 160, fill: "ffffff80"}]}, clear: "00000080"), 3, 3), [0.502, 0.502, 0.502, 0.752])
    end)
  end

  test "a color outside of sRGB stays in half floats, and 8 bits cut it" do
    quiet(fn ->
      box = {:rect, 0, 0, 240, 160, fill: @p3}
      flat = {:gradient, {:line, {0, 0}, {240, 0}}, [{0, @p3}, {1, @p3}], []}
      light = put_elem(flat, 3, mix: :linear)
      for item <- [box, {:rect, 0, 0, 240, 160, fill: flat}, {:rect, 0, 0, 240, 160, fill: light}, {:group, [filter: [{:shader, ColorTest.Own.same(), []}]], [box]}, {:group, [filter: [{:blur, 2}]], [box]}] do
        near(at(wide(item), 120, 80), @red)
        assert <<b, g, r, 255>> = binary_part(Vole.picture([item], @size), (80 * 240 + 120) * 4, 4)
        assert r >= 254 and g <= 1 and b <= 1
      end
      # A turned layer mixes sixteen pixels and must not cut.
      near(at(wide({:group, [opacity: 0.5, turn: 0.2, around: {120, 80}], [box, {:rect, 0, 0, 50, 50, fill: "000000"}]}), 120, 80), Enum.map(@red, &(&1 / 2)))
      near(at(wide([], clear: @p3), 3, 3), @red)
      near(at(wide([], clear: {:srgb, 4, 0, 0, 0.5}), 3, 3), [2, 0, 0, 0.5])
      near(at(wide({:rect, 0, 0, 9, 9, fill: {:srgb, 1.0e6, -1.0e6, 0, 1}}), 3, 3), [100, -100, 0, 1], 0.1)
      # Nothing of this stays for the next picture of the process.
      assert binary_part(Vole.picture([], @size, clear: @p3), 0, 4) == <<0, 0, 255, 255>>
    end)
  end

  test "a wrong option raises in the caller, and the next picture is right" do
    for opts <- [[format: :rgb8], [format: nil], [format: "rgba16f"], [clear: "00zz00"], [clear: nil], [clear: {:p3, 1, 0, 0, 2}], [clear: {:srgb, nil, 0, 0, 1}], [clear: {:gradient, 1, 2, 3}], [size: 3], [format: :rgba16f, clear: :red], %{clear: "000000"}, [1], nil] do
      e = try do Vole.picture([], @size, opts) rescue e in [ArgumentError, FunctionClauseError] -> e end
      assert {opts, is_exception(e)} == {opts, true}
    end
    assert_raise ArgumentError, fn -> wide({:rect, 0, 0, 9, 9, fill: "nothing"}) end
    assert_raise ArgumentError, ~r/not a size/, fn -> Vole.picture([], {0, 5}, format: :rgba16f) end
    assert binary_part(Vole.picture([], @size, clear: "ff000080"), 0, 4) == <<0, 0, 128, 128>>
  end

  test "both formats after a lost card" do
    quiet(fn ->
      items = all() |> List.last()
      was = {Vole.picture(items, @size), wide(items)}
      :ok = Vole.subscribe()
      send(Vole, {:frame, :stopped, :sys.get_state(Vole).windows.main.id, :VK_ERROR_DEVICE_LOST})
      assert_receive {:vole, :new_card}, 10_000
      assert {Vole.picture(items, @size), wide(items)} == was
    end)
  end

  test "a chart" do
    quiet(fn ->
      values = [12, 30, 22, 48, 41, 60, 75, 58]
      points = for {v, i} <- Enum.with_index(values), do: {60 + i * 70, 260 - v * 2.5}
      line = Vole.Path.points(points)
      area = Vole.Path.points(points ++ [{550, 260}, {60, 260}])
      sky = {:gradient, {:line, {0, 60}, {0, 260}}, [{0, "2f80edaa"}, {1, "2f80ed00"}], []}
      chart = [
        {:rect, 0, 0, 640, 320, fill: "ffffff"},
        for(y <- 60..260//50, do: {:line, {60, y}, {550, y}, 1, "e0e0e0"}),
        {:path, area, fill: sky},
        {:path, line, stroke: {3, "2f80ed", join: :round, cap: :round}},
        {:many, {:circle, 0, 0, 5, fill: "ffffff", stroke: {2, "2f80ed"}}, points, []},
        for({{x, _}, i} <- Enum.with_index(points), do: {:text, x - 8, 285, 13, "707070", "Q#{i + 1}", []}),
        {:text, 60, 36, 18, "202020", "Sales", font: :bold}
      ]
      pixels = for <<b, g, r, a <- Vole.picture(chart, {640, 320})>>, into: <<>>, do: <<r, g, b, a>>
      Png.write(Vole.TestSetup.out("chart.png"), 640, pixels)
      look = fn x, y -> pixels |> binary_part((y * 640 + x) * 4, 3) |> :binary.bin_to_list() end
      # The middle of the last mark, the line before it, the area below, and the paper beside.
      assert {look.(550, 115), look.(235, 300)} == {[255, 255, 255], [255, 255, 255]}
      near(look.(515, 94), [0x2F, 0x80, 0xED], 2)
      [r, g, b] = look.(480, 150)
      assert r < 200 and g < 230 and b > 240
    end)
  end

  test "a PNG file with alpha has the colors beside it" do
    # Every color with every alpha that it can have in it comes back.
    pixels = for a <- 0..255, c <- 0..a, into: <<>>, do: <<c, a - c, 0, a>>
    assert pixels |> Png.straight() |> Png.multiply() == pixels
    assert Png.straight(<<9, 9, 9, 0, 64, 0, 128, 128, 200, 1, 0, 100, 1, 2, 3, 255>>) == <<0, 0, 0, 0, 128, 0, 255, 128, 255, 3, 0, 100, 1, 2, 3, 255>>
    file = Vole.TestSetup.out("color-alpha.png")
    pixels = for <<b, g, r, a <- Vole.picture([{:circle, 80, 80, 60, fill: "c0392b80"}, {:text, 90, 90, 40, "2f80ed", "alpha", []}], @size)>>, into: <<>>, do: <<r, g, b, a>>
    Png.write(file, 240, pixels, alpha: false)
    assert {240, 160, <<_, _, _, 255, _::binary>>} = Png.read(file)
    assert_raise ArgumentError, fn -> Png.write(file, 240, pixels, clear: true) end
    Png.write(file, 240, pixels, alpha: true)
    {240, 160, read} = Png.read(file)
    assert Png.multiply(read) == pixels
    near(:binary.bin_to_list(read, (80 * 240 + 60) * 4, 4), [0xC0, 0x39, 0x2B, 128], 1)
  end
end

defmodule ColorTest.Window do
  # Windows with `color:`. The numbers are those of the last pass.
  use ExUnit.Case
  import ExUnit.CaptureLog
  alias Vole.{Card, Paints, Screen, Shown, Vk}

  @skip Vole.TestSetup.skip()
  @moduletag skip: @skip
  @size {120, 80}
  @linear :VK_COLOR_SPACE_EXTENDED_SRGB_LINEAR_EXT
  @p3 :VK_COLOR_SPACE_DISPLAY_P3_NONLINEAR_EXT
  @pq :VK_COLOR_SPACE_HDR10_ST2084_EXT
  @layer System.get_env("VOLE_LAYER") == "1"

  setup do
    Vole.TestSetup.no_demo()
    start_supervised!(%{id: Demo, start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: Demo]]}, type: :supervisor})
    :ok
  end
  defp open(opts), do: {:ok, _} = Vole.open(Keyword.merge([supervisor: Demo, window: false, size: @size, layer: @layer], opts))
  # The place of the tests, without the focus of the person.
  defp place do
    [x, y | _] = System.get_env("VOLE_SCREEN") |> String.split(",") |> Enum.map(&String.to_integer/1)
    [window: true, at: {x + 80, y + 80}, focus: false]
  end
  defp quiet(work) do
    log = capture_log(fn -> work.(); Card.stats(); Vole.close() end)
    refute log =~ "Vulkan's test layer", log
  end
  defp at({w, _, pixels}, x, y), do: pixels |> binary_part((y * w + x) * 4, 4) |> :binary.bin_to_list()
  defp near(a, b, far), do: assert(Enum.zip_with(a, b, &abs(&1 - &2)) |> Enum.max() <= far, "#{inspect(a)} is not #{inspect(b)}")
  # The curve PQ of BT.2100, from nits to 0 to 255.
  defp pq(nits), do: (p = :math.pow(nits / 10_000, 2610 / 16_384); 255 * :math.pow((3424 / 4096 + 2413 / 128 * p) / (1 + 2392 / 128 * p), 2523 / 32))

  test "the format comes from what the screen has" do
    {ten, half, eight} = {:VK_FORMAT_A2B10G10R10_UNORM_PACK32, :VK_FORMAT_R16G16B16A16_SFLOAT, :VK_FORMAT_B8G8R8A8_UNORM}
    srgb = {eight, :VK_COLOR_SPACE_SRGB_NONLINEAR_KHR}
    all = [srgb, {eight, @p3}, {half, @linear}, {ten, @p3}, {ten, @pq}]
    for {color, pairs, clear, want} <- [
          {:p3, all, false, {:rgb10a2, @p3}}, {:p3, all, true, {:rgba16f, @linear}}, {:p3, [srgb, {eight, @p3}, {ten, @p3}], true, {:bgra8, @p3}}, {:p3, [{ten, @p3}], true, {:rgb10a2, @p3}},
          {:p3, [srgb, {half, @linear}, {ten, @pq}], false, {:rgb10a2, @pq}}, {:p3, [srgb, {eight, @linear}], false, nil}, {:hdr, all, nil, {:rgb10a2, @pq}}, {:hdr, all, true, {:rgba16f, @linear}}, {:hdr, [srgb, {half, @linear}], nil, {:rgba16f, @linear}},
          {:hdr, [srgb, {eight, @p3}, {ten, @p3}], nil, nil}, {:hdr, [], nil, nil}] do
      assert {color, pairs, clear, Screen.color(color, pairs, clear)} == {color, pairs, clear, want}
    end
    assert Screen.rgba(<<3::2, 0::10, 512::10, 1023::10>> |> :binary.decode_unsigned() |> then(&<<&1::little-32>>), :rgb10a2) == <<255, 128, 0, 255>>
    assert Screen.rgba(<<2.0::float-little-16, -1.0::float-little-16, 0.5::float-little-16, 1.0::float-little-16>>, :rgba16f) == <<255, 0, 128, 255>>
  end

  test "the numbers of the last pass, for each color space" do
    quiet(fn ->
      open([])
      half = fn numbers -> for(v <- numbers, into: <<>>, do: <<v::float-little-16>>) end
      # A red of P3 and a gray that is brighter than white, both with alpha in them.
      {red, light} = {Paints.wide(true, fn -> Tuple.to_list(Paints.color({:p3, 1, 0, 0, 1})) end), [Paints.curve(4), Paints.curve(4), Paints.curve(4), 1]}
      # The last alpha is over 1, as a shader can write it, and counts as 1.
      colors = [red, Enum.map(red, &(&1 / 2)), light, [0, 0, 0, 0], List.replace_at(light, 3, 2)]
      from = Card.image({5, 1, Enum.map_join(colors, half)}, format: :rgba16f)
      to = Card.image({5, 1}, format: :rgba16f)
      numbers = fn space ->
        :ok = Card.run([{:render, [{:draw, Shown.all(), Shown.shown(), count: 6, push: Shown.push(from, space)}], to: to}])
        for <<v::binary-8 <- elem(Card.read(to), 2)>>, do: for(<<n::float-little-16 <- v>>, do: n)
      end
      for {space, want} <- [
            {:VK_COLOR_SPACE_SRGB_NONLINEAR_KHR, colors},
            {@linear, [[1.2249, -0.0421, -0.0196, 1], [0.6125, -0.021, -0.0098, 0.5], [4, 4, 4, 1], [0, 0, 0, 0], [4, 4, 4, 1]]},
            {@p3, [[1, 0, 0, 1], [0.5, 0, 0, 0.5], light, [0, 0, 0, 0], light]},
            # A red of P3 in BT.2020 is 0.7538, 0.0457, -0.0012 of its light.
            {@pq, [[pq(0.7538 * 203) / 255, pq(0.0457 * 203) / 255, 0, 1], [pq(0.7538 * 203) / 510, pq(0.0457 * 203) / 510, 0, 0.5], List.duplicate(pq(812) / 255, 3) ++ [1], [0, 0, 0, 0], List.duplicate(pq(812) / 255, 3) ++ [1]]}] do
        # The curve is steep at 0, and half floats round before it.
        for {is, should} <- Enum.zip(numbers.(space), want), do: near(is, should, 0.006)
      end
    end)
  end

  @p3_red {:rect, 0, 0, 40, 80, fill: {:p3, 1, 0, 0, 1}}
  @red [{:rect, 0, 0, 120, 80, fill: "ffffff"}, @p3_red, {:rect, 40, 0, 40, 80, fill: "ff0000"}]
  test "P3 with a scene, a blend, a picture, a lost card and two windows" do
    quiet(fn ->
      open(color: :p3)
      looks = fn read, right -> near(at(read, 20, 40), [255, 0, 0, 255], 1); near(at(read, 60, 40), [234, 51, 35, 255], 1); near(at(read, 100, 40), right, 1) end
      :ok = Vole.show(@red)
      looks.(Vole.read(), [255, 255, 255, 255])
      # The blend draws all into a layer first, below it is a list of passes, and then all goes to the screen.
      :ok = Vole.scene([{:render, [], clear: {0.0, 0.0, 1.0, 1.0}}])
      :ok = Vole.show([@p3_red, {:rect, 40, 0, 40, 80, fill: "ff0000"}, {:group, [blend: :multiply], [{:rect, 80, 0, 40, 80, fill: "ffffff"}]}])
      # The blue of sRGB in P3.
      looks.(Vole.read(), [0, 0, 245, 255])
      :ok = Vole.scene(nil)
      :ok = Vole.show(@red)
      # A picture has its own colors, and its pipelines come beside those of the window.
      assert <<0, 0, 255, 255>> == binary_part(Vole.picture(@red, @size), 0, 4)
      <<r::float-little-16, _::binary>> = Vole.picture(@red, @size, format: :rgba16f)
      near([r], [1.093], 0.002)
      assert_raise ArgumentError, ~r/list of passes/, fn -> Vole.scene(fn _ -> [] end) end
      # A second window. With `window: false` it gets its images with the next card.
      me = self()
      :sys.replace_state(Vole, fn st -> put_in(st.windows[:second], %{st.windows.main | chain: nil, orders: %{}, pics: %{}, scene: nil, to: MapSet.new(), owner: me}) end)
      send(Vole, {:frame, :stopped, :sys.get_state(Vole).windows.main.id, :VK_ERROR_DEVICE_LOST})
      assert_receive {:vole, :new_card}, 10_000
      :ok = Vole.show(Enum.reverse(@red), window: :second)
      looks.(Vole.read(), [255, 255, 255, 255])
      near(at(Vole.read(window: :second), 20, 40), [255, 255, 255, 255], 0)
      looks.(Vole.read(), [255, 255, 255, 255])
      assert %{main: %{chain: %{wide: a}}, second: %{chain: %{wide: b}}} = :sys.get_state(Vole).windows
      assert a != b
    end)
  end

  test "HDR has white at 203 nits, and the default has no pass and no image more" do
    quiet(fn ->
      open(color: :hdr)
      :ok = Vole.show([{:rect, 0, 0, 60, 80, fill: "ffffff"}, {:rect, 60, 0, 60, 80, fill: {:linear, 4, 4, 4, 1}}])
      read = Vole.read()
      near(at(read, 20, 40), List.duplicate(pq(203), 3) ++ [255], 1)
      near(at(read, 90, 40), List.duplicate(pq(812), 3) ++ [255], 1)
    end)
    quiet(fn ->
      open([])
      st = :sys.get_state(Vole)
      assert {st.windows.main.chain.shown, st.windows.main.chain[:wide], st.paint.shown} == {nil, nil, %{}}
    end)
    capture_log(fn -> assert_raise ArgumentError, ~r/color: is :srgb, :p3 or :hdr/, fn -> open(color: :rec2020) end end)
  end

  test "blend: :add in a window with color: is as bright as without it" do
    quiet(fn ->
      open(color: :hdr)
      {ground, more} = {{:rect, 0, 0, 120, 80, fill: "808080"}, {:rect, 0, 0, 120, 80, fill: "404040"}}
      nits = fn v -> List.duplicate(pq(203 * :math.pow((v + 0.055) / 1.055, 2.4)), 3) ++ [255] end
      sum = 0xC0 / 255
      :ok = Vole.show([ground, {:group, [blend: :add], [more]}])
      near(at(Vole.read(), 20, 40), nits.(sum), 1)
      :ok = Vole.show([{:rect, 0, 0, 120, 80, fill: "ffffff"}, {:group, [opacity: 0.5], [ground, {:group, [blend: :add], [more]}]}])
      near(at(Vole.read(), 20, 40), nits.((1 + sum) / 2), 1)
      # A list of passes, and then a blend that reads what it drew.
      :ok = Vole.show([])
      add = {:draw, Shown.all(), ColorTest.Own.gray(), count: 6, blend: :add}
      :ok = Vole.scene([{:render, [add, add], clear: {0.0, 0.0, 0.0, 1.0}}])
      near(at(Vole.read(), 20, 40), nits.(0.5), 1)
      :ok = Vole.show([{:group, [blend: :multiply], [{:rect, 0, 0, 120, 80, fill: "ffffff"}]}])
      near(at(Vole.read(), 20, 40), nits.(0.5), 1)
    end)
  end

  test "Vole.Card.stats counts no pipeline of Vole" do
    for color <- [:srgb, :p3] do
      quiet(fn ->
        open(color: color)
        count = fn -> Card.stats().pipelines end
        assert count.() == 0
        for format <- [:bgra8, :rgba16f], do: Vole.picture(@red, @size, format: format)
        assert count.() == 0
        Vole.picture([{:group, [filter: [{:shader, ColorTest.Own.same(), []}]], @red}], @size)
        assert count.() == 1
      end)
    end
  end

  @tag skip: @skip || !System.get_env("VOLE_SCREEN")
  test "an open that raises for color: closes its window before the card" do
    # The card of `Vole` ends in one call of the door, with all that is on it.
    calls = [{Vk, :vkDestroySurfaceKHR, 3}, {Vole.Leftover, :finish, 1}]
    quiet(fn ->
      for color <- [:p3, :hdr] do
        :erlang.trace(:new_processes, true, [:call, :receive])
        for call <- calls, do: :erlang.trace_pattern(call, true, [])
        # The last message of a window. Without it, `open` waits a second for it.
        :erlang.trace_pattern(:receive, [{[:_, :_, {:window, :_, 0x0002, :_, :_}], [], []}], [])
        why = try do open([color: color] ++ place()); nil rescue e in RuntimeError -> Exception.message(e) end
        :erlang.trace(:all, false, [:call, :receive])
        for call <- [:receive | calls], do: :erlang.trace_pattern(call, call == :receive, [])
        ref = :erlang.trace_delivered(:all)
        receive do {:trace_delivered, :all, ^ref} -> :ok end
        seen = traced()
        if why do
          assert why =~ "the screen has no format for color: #{inspect(color)}"
          assert seen == [:vkDestroySurfaceKHR, :finish, :window]
        else
          IO.puts("this screen has a format for color: #{inspect(color)}")
          Vole.close()
        end
      end
      open(place())
      :ok = Vole.show(@red)
      assert {_, _, _} = Vole.read()
    end)
  end
  defp traced do
    receive do
      {:trace, _, :call, {_, name, _}} -> [name | traced()]
      {:trace, _, :receive, message} -> [elem(message, 0) | traced()]
    after 0 -> []
    end
  end

  @tag skip: @skip || !System.get_env("VOLE_SCREEN")
  test "a window shows P3, or open says what the screen has" do
    quiet(fn ->
      why = try do open([color: :p3] ++ place()); Vole.show(@red); assert({_, _, _} = Vole.read()); nil rescue e in RuntimeError -> Exception.message(e) end
      IO.puts(why || "this screen shows P3 with #{inspect(:sys.get_state(Vole).windows.main.chain.shown)}")
      if why, do: (assert why =~ ~r/the screen has no format for color: :p3. It has .+ with /; open([]))
    end)
  end
end
