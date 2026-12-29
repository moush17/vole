# This file also runs without mix. With `VOLE_SCREEN` it has a real window, as test/card_test.exs.
Process.whereis(ExUnit.Server) || ExUnit.start()
for file <- ["setup", "card_shaders"], do: Code.require_file("support/#{file}.ex", __DIR__)
if System.get_env("VOLE_SCREEN"), do: Code.require_file("../demo/demo.ex", __DIR__)

defmodule ImagesTest do
  use ExUnit.Case
  alias Vole.{Card, Drawing, Paint, Png}
  alias Vole.Card.{Desk, Image, Passes}
  alias Vole.CardShaders.{Flat, Numbers}
  @moduletag skip: Vole.TestSetup.skip()
  @window System.get_env("VOLE_SCREEN") != nil
  @size {120, 90}
  @red <<255, 0, 0, 255>>
  @green <<0, 255, 0, 255>>
  @blue <<0, 0, 255, 255>>
  @black {0, 0, 0}

  if !@window, do: defp(place, do: [window: false]), else: defp(place, do: Demo.options())

  setup do
    Vole.TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    opts = [supervisor: Demo, size: @size, layer: System.get_env("VOLE_LAYER") == "1"]
    {:ok, _} = Vole.open(Keyword.merge(place(), opts))
    :ok = :logger.add_handler(:vole_images_test, __MODULE__, %{config: %{to: self()}})
    on_exit(fn ->
      :logger.remove_handler(:vole_images_test)
      try do Supervisor.stop(Demo) catch :exit, _ -> :ok end
    end)
    :ok
  end
  def log(%{msg: {:string, text}}, %{config: %{to: test}}), do: send(test, {:log, IO.chardata_to_string(text)})
  def log(_, _), do: :ok
  # At the end the layer also names what nobody destroyed.
  defp silent, do: (Vole.close(); refute(Enum.any?(logs(), &(&1 =~ "test layer"))))
  defp logs, do: receive(do: ({:log, text} -> [text | logs()]), after: (0 -> []))
  defp until(check), do: check.() || (Process.sleep(2); until(check))

  test "an image that the card refuses leaves none of its bytes" do
    sources = fn -> :ets.match(Vole, {{:source, :"$1"}, :_}) end
    before = sources.()
    assert_raise ArgumentError, fn -> plain(@red, {100_000, 1}) end
    assert sources.() == before
    image = plain(@red)
    assert length(sources.()) == length(before) + 1
    :ok = Card.free(image)
    until(fn -> sources.() == before end)
    silent()
  end

  defp plain(color, {w, h} \\ {8, 8}, opts \\ []), do: Card.image({w, h, :binary.copy(color, w * h)}, opts)
  # The colors on the screen, and those of a picture of its own.
  defp shown(places), do: with({w, _, pixels} <- Vole.read(), do: for({x, y} <- places, do: (<<r, g, b>> = binary_part(pixels, (y * w + x) * 4, 3); {r, g, b})))
  defp drawn(items, places) do
    pixels = Vole.picture(items, @size)
    for {x, y} <- places, do: (<<b, g, r>> = binary_part(pixels, (y * elem(@size, 0) + x) * 4, 3); {r, g, b})
  end
  defp near(a, b, most \\ 1), do: for({x, y} <- Enum.zip(a, b), {v, w} <- Enum.zip(Tuple.to_list(x), Tuple.to_list(y)), do: assert_in_delta(v, w, most))
  # A window finds it with its next frame, so another process shows something.
  if @window, do: defp(new_card, do: (Vole.TestSetup.lose(); spawn(fn -> Vole.show([], layer: 9) end))), else: defp(new_card, do: send(Vole, {:frame, :stopped, :sys.get_state(Vole).id, :VK_ERROR_DEVICE_LOST}))
  defp lose do
    device = :sys.get_state(Vole).screen.id
    new_card()
    until(fn -> with(st <- :sys.get_state(Vole), do: st.card != nil and st.card.making == 0 and st.screen.id != device) end)
  end
  defp flat(color), do: {:draw, Flat.corner(), Flat.paint(), count: 6, push: [{-1.0, -1.0, 2.0, 2.0}, color, 0.5]}

  test "the alpha of a file goes into its color, and with multiply: false it does not" do
    file = Vole.TestSetup.out("images-half.png")
    pixels = <<200, 100, 50, 128, 255, 255, 255, 0, 10, 20, 30, 255, 1, 255, 77, 254>>
    half = <<100, 50, 25, 128, 0, 0, 0, 0, 10, 20, 30, 255, 1, 254, 77, 254>>
    File.write!(file, Png.pack(2, pixels))
    a = Card.image({:file, file})
    b = Card.image({:file, file}, multiply: false)
    c = Card.image(fn -> {:file, file} end)
    d = Card.image({2, 2, pixels})
    all = fn -> for i <- [a, b, c, d], do: elem(Card.read(i), 2) end
    assert all.() == [half, pixels, half, pixels]
    lose()
    assert all.() == [half, pixels, half, pixels]
    # The light of 200 at one half is that of 147.
    assert {2, 2, <<147, _, _, 128, 0, 0, 0, 0, 10, 20, 30, 255, _::binary>>} = Card.read(Card.image({:file, file}, format: :srgba8))
    # Without a clear pixel, these are the bytes themselves.
    full = :binary.copy(@red, 100)
    assert :erts_debug.same(Png.multiply(full), full)
    # The first bytes say what a file is, so a JPEG file can have the name of a PNG file.
    File.cp!(Path.join(__DIR__, "images/420.jpg"), file)
    assert Card.read(Card.image({:file, file})) == Vole.Jpeg.read(file)
    File.write!(file, "GIF89a")
    assert_raise ArgumentError, ~r/images-half.png is no PNG, JPEG, WebP or KTX2 file/, fn -> Card.image({:file, file}) end
    assert_raise ArgumentError, ~r/multiply: is true or false/, fn -> Card.image({:file, file}, multiply: nil) end
    # A half clear white on black is gray, and no pixel beside it gets brighter.
    File.write!(file, Png.pack(2, <<255, 255, 255, 128, 255, 255, 255, 0>>))
    near(drawn([{:image, 0, 0, 60, 60, Card.image({:file, file}), []}], [{5, 30}, {30, 30}, {55, 30}]), [{128, 128, 128}, {64, 64, 64}, @black], 2)
    silent()
  end

  test "a part, the filters, the alpha, a turn and the smaller copies" do
    a = Card.image({2, 1, @red <> @blue})
    at = [{5, 20}, {30, 20}, {55, 20}]
    near(drawn([{:image, 0, 0, 60, 40, a, filter: :nearest}], [{28, 20}, {31, 20}, {61, 20}]), [{255, 0, 0}, {0, 0, 255}, @black])
    near(drawn([{:image, 0, 0, 60, 40, a, []}], at), [{255, 0, 0}, {124, 0, 131}, {0, 0, 255}], 3)
    near(drawn([{:image, 0, 0, 60, 40, a, part: {1, 0, 1, 1}, alpha: 0.5}], at), List.duplicate({0, 0, 128}, 3))
    near(drawn([{:image, 0, 0, 60, 40, a, filter: :nearest, turn: :math.pi(), around: {30, 20}}], at) |> Enum.take_every(2), [{0, 0, 255}, {255, 0, 0}])
    # Small, each pixel is the mean of the lines.
    lines = Card.image({64, 64, :binary.copy(<<255, 255, 255, 255, 0, 0, 0, 255>>, 2048)}, mipmaps: true)
    near(drawn([{:image, 0, 0, 16, 16, lines, []}, {:rect, 20, 0, 40, 40, fill: {:image, lines, scale: 0.25, extend: :repeat}}], [{4, 4}, {9, 11}, {30, 9}]), List.duplicate({128, 128, 128}, 3), 2)
    # A clip, a group with opacity, and one item for many places, that also a buffer can have.
    places = for({x, y} <- [{0, 0}, {40, 0}, {80, 50}], v <- [x, y, 0, 1], into: <<>>, do: <<v::float-little-32>>)
    items = [{:group, [clip: {:rect, 0, 0, 100, 60}], [{:many, {:image, 0, 0, 30, 30, a, part: {0, 0, 1, 1}}, {Card.buffer(places), 3}, []}]}, {:group, [opacity: 0.5], [{:image, 0, 40, 30, 30, a, part: {0, 0, 1, 1}}]}]
    near(drawn(items, [{15, 15}, {35, 15}, {55, 15}, {95, 55}, {95, 65}, {15, 55}]), [{255, 0, 0}, @black, {255, 0, 0}, {255, 0, 0}, @black, {128, 0, 0}])
    silent()
  end

  test "the cubic filter keeps the pixels at the own size, is the formula when it is larger, and :linear when it is smaller" do
    far = fn a, b -> Enum.zip_reduce(:binary.bin_to_list(a), :binary.bin_to_list(b), 0, fn a, b, most -> max(most, abs(a - b)) end) end
    pixels = for i <- 0..255, a = Enum.at([255, 255, 128, 0], rem(i * 5, 7) |> min(3)), into: <<>>, do: <<div(rem(i * 97, 256) * a, 255), div(rem(i * 41, 256) * a, 255), if(rem(i, 3) == 0, do: a, else: 0), a>>
    for opts <- [[], [mipmaps: true]], a = Card.image({16, 16, pixels}, opts), part <- [[], [part: {3, 2, 7, 9}]] do
      {w, h} = if(part == [], do: {16, 16}, else: {7, 9})
      draw = fn w, h, o -> Vole.picture([{:image, 4, 3, w, h, a, o ++ part}], {40, 40}, clear: "00000000") end
      assert draw.(w, h, filter: :cubic) == draw.(w, h, [])
      assert far.(draw.(w / 2, h / 2, filter: :cubic), draw.(w / 2, h / 2, [])) <= 1
      assert far.(draw.(w * 2, h * 2, filter: :cubic), draw.(w * 2, h * 2, [])) > 10
    end
    # A 4 x 4 part, 8 times as large. The pixels beside the part are held at its edge.
    at = fn x, y -> (<<r, g, b, a>> = binary_part(pixels, ((y |> max(0) |> min(3)) + 5) * 64 + ((x |> max(0) |> min(3)) + 6) * 4, 4); [r, g, b, a]) end
    weight = fn d -> if(d < 1, do: 1.5 * d ** 3 - 2.5 * d ** 2 + 1, else: if(d < 2, do: -0.5 * d ** 3 + 2.5 * d ** 2 - 4 * d + 2, else: 0)) end
    want = for y <- 0..31, x <- 0..31, {u, v} = {(x + 0.5) / 8 - 0.5, (y + 0.5) / 8 - 0.5}, into: <<>> do
      reads = for j <- (floor(v) - 1)..(floor(v) + 2), i <- (floor(u) - 1)..(floor(u) + 2), do: Enum.map(at.(i, j), &(&1 * weight.(abs(u - i)) * weight.(abs(v - j))))
      [r, g, b, a] = Enum.zip_with(reads, &Enum.sum/1)
      a = a |> max(0) |> min(255)
      for c <- [b, g, r, a], into: <<>>, do: <<c |> max(0) |> min(a) |> round()>>
    end
    four = Card.image({4, 4, for(y <- 0..3, x <- 0..3, into: <<>>, do: :binary.list_to_bin(at.(x, y)))})
    for item <- [{:image, 0, 0, 32, 32, four, filter: :cubic}, {:image, 0, 0, 32, 32, Card.image({16, 16, pixels}, mipmaps: true), filter: :cubic, part: {6, 5, 4, 4}}] do
      assert far.(Vole.picture([item], {32, 32}, clear: "00000000"), want) <= 2
    end
    # A file has no word for it, so there it is a smooth image.
    file = fn f -> with(items <- [{:image, 0, 0, 32, 32, four, filter: f}], do: {Vole.pdf([{items, {32, 32}}]), Vole.svg(items, {32, 32})}) end
    assert file.(:cubic) == file.(:linear) and file.(:cubic) != file.(:nearest)
    # A pixel costs 16 reads and what `:full` costs, so a stranger cannot ask for more than the limit.
    huge = List.duplicate({:image, 0, 0, 4000, 4000, four, filter: :cubic}, 30)
    assert_raise ArgumentError, ~r/asks too much of the card/, fn -> Drawing.make(huge, size: {4000, 4000}) end
    assert Drawing.make(tl(tl(huge)), size: {4000, 4000})
    # Light over white stays in an image of floats.
    light = Card.image({2, 1, for(v <- [4.0, 1.0, -0.25, 1.0, 1.0, 2.0, 0.5, 1.0], into: <<>>, do: <<v::float-little-16>>)}, format: :rgba16f)
    seen = for <<v::float-little-16 <- Vole.picture([{:image, 0, 0, 2, 1, light, filter: :cubic}], {2, 1}, format: :rgba16f)>>, do: v
    for {a, b} <- Enum.zip(seen, [4.0, 1.0, -0.25, 1.0, 1.0, 2.0, 0.5, 1.0]), do: assert_in_delta(a, b, 0.01)
    silent()
  end

  test "no pixel beside a part comes in from the smaller copies" do
    # Red in the part and green beside it. No side of the part stands on a pixel of a smaller copy.
    for {x, y, w, h} = part <- [{33, 0, 30, 30}, {33, 17, 30, 29}, {21, 9, 1, 40}, {5, 7, 3, 3}] do
      pixels = for(j <- 0..63, i <- 0..63, into: <<>>, do: if(i >= x and i < x + w and j >= y and j < y + h, do: @red, else: @green))
      a = Card.image({64, 64, pixels}, mipmaps: true)
      for size <- [30, 20, 15, 10, 6, 3], o <- [[], [turn: 0.3]] do
        all = Vole.picture([{:image, 40, 30, size, size, a, [part: part] ++ o}], @size)
        assert {part, size, o, for(<<_, g, _, _ <- all>>, reduce: 0, do: (most -> max(most, g)))} == {part, size, o, 0}
        assert for(<<_, _, r, _ <- all>>, reduce: 0, do: (most -> max(most, r))) == 255
      end
    end
    silent()
  end

  test "a part at many places has a way of its own, and looks as in the way :full" do
    # Each part has another color at its sides than the pixels beside it. No side of the second one stands on a pixel of a smaller copy.
    pixels = for j <- 0..63, i <- 0..63, into: <<>>, do: <<rem(i * 37, 256), rem(j * 53, 256), rem((i + j) * 11, 256), if(rem(div(i, 8) + div(j, 8), 3) == 0, do: 90, else: 255)>>
    a = Card.image({64, 64, pixels}, mipmaps: true)
    size = {400, 300}
    places = for i <- 0..199, do: {rem(i * 83, 400) + 0.3, rem(i * 59, 300) + 0.6, i * 0.37, Enum.at([1, 0.5, 0.3, 0.13, 1.7, -0.8, 0.51], rem(i, 7))}
    floats = &for(v <- &1, into: <<>>, do: <<v::float-little-32>>)
    whole = for {x, y, turn, scale} <- places, into: <<>>, do: floats.([x, y, turn, scale])
    own = for {{x, y, turn, scale}, i} <- Enum.with_index(places), into: <<>>, do: floats.([x, y, turn, scale] ++ if(rem(i, 5) == 0, do: [0, 0, 0, 0], else: [rem(i, 30), rem(i, 11), 1 + rem(i, 34), 20]) ++ [1, 0.5, 1, 0.75])
    for {part, many} <- [{{32, 0, 32, 32}, [whole, []]}, {{21, 9, 13, 40}, [whole, []]}, {{0, 0, 32, 32}, [own, [own: true]]}], opts <- [[], [alpha: 0.6, scale: {1.4, 0.6}, turn: 0.2]] do
      items = [{:rect, 0, 0, 400, 300, fill: "204060"}, List.to_tuple([:many, {:image, -16, -12, 32, 24, a, [part: part] ++ opts} | many])]
      clipped = [{:group, [clip: {:rect, -10, -10, 500, 500}], items}]
      assert {[:plain, :part], [:full, :full]} = {Enum.map(Drawing.make(items).pieces, &elem(&1, 0)), Enum.map(Drawing.make(clipped).pieces, &elem(&1, 0))}
      {one, two} = {Vole.picture(items, size), Vole.picture(clipped, size)}
      most = Enum.zip_reduce(:binary.bin_to_list(one), :binary.bin_to_list(two), 0, &max(abs(&1 - &2), &3))
      assert {part, opts, most} == {part, opts, min(most, 2)}
    end
    silent()
  end

  test "the work for a picture grows with its images, and not with the images times the draws" do
    :ok = Vole.show([{:image, 0, 0, 9, 9, plain(@red), []}, {:rect, 20, 0, 9, 9, fill: "ffffff", turn: 0.3}])
    st = :sys.get_state(Vole)
    [pic] = Map.values(st.windows.main.pics)
    work = fn n, run ->
      images = for(i <- 1..n, do: %Image{id: 1_000_000 + i, slot: 30_000 + i})
      pic = %{pic | pieces: List.flatten(List.duplicate(pic.pieces, n)), images: images}
      {_, draws} = Paint.bytes([pic], st.arena, 0, @size, st.card.most)
      {:reductions, before} = Process.info(self(), :reductions)
      run.(pic, draws)
      elem(Process.info(self(), :reductions), 1) - before
    end
    for run <- [fn _, draws -> Paint.passes(st.paint, st.arena.handle, 0, draws, :keep) end, fn pic, _ -> Paint.without(pic, pic.images) end] do
      # 4 times the images and draws are 4 times the work, and 16 times when each draw looks at each image.
      assert work.(1600, run) < 7 * work.(400, run)
    end
    silent()
  end

  test "a wrong image, part or option raises in the caller" do
    vole = Process.whereis(Vole)
    a = plain(@red)
    b = Card.buffer(64)
    free = plain(@red)
    Card.free(free)
    images = [free, b, %Image{id: b.id, slot: 0}, %Image{id: nil}, %Image{id: "x", name: {1}}, %Image{id: 4_000_000_000, slot: 3}, %{id: a.id}, nil, 1, Card.image({4, 4}, format: :depth)]
    for i <- images, item <- [{:image, 0, 0, 9, 9, i, []}, {:rect, 0, 0, 9, 9, fill: {:image, i, []}}, {:line, {0, 0}, {9, 9}, 2, {:image, i, []}}, {:many, {:image, 0, 0, 9, 9, i, []}, [{0, 0}], []}], do: assert_raise(ArgumentError, fn -> Vole.show([item]) end)
    parts = [{0, 0, 9, 8}, {-1, 0, 2, 2}, {0, 0, 0, 1}, {0, 0, 1, -1}, {8, 0, 1, 1}, {0, 0, 1}, {0, nil, 1, 1}, {1.0e300, 0, 1, 1}, :all]
    for o <- [[filter: :cubic, slice: {1, 1, 1, 1}], [filter: :lanczos], [alpha: 2], [alpha: -0.1], [alpha: nil], [no: 1], [turn: "1"], [scale: 1.0e300], :no] ++ for(p <- parts, do: [part: p]), do: assert_raise(ArgumentError, fn -> Vole.show([{:image, 0, 0, 9, 9, a, o}]) end)
    for {w, h} <- [{-1, 5}, {5, nil}, {1.0e300, 5}, {5, 1.0e12}], do: assert_raise(ArgumentError, fn -> Vole.show([{:image, 0, 0, w, h, a, []}]) end)
    for o <- [[extend: :clamp], [filter: nil], [filter: :cubic], [part: {0, 0, 1, 1}], [at: 1], [matrix: {1, 2}], [scale: 1.0e300], :no], do: assert_raise(ArgumentError, fn -> Vole.show([{:rect, 0, 0, 9, 9, fill: {:image, a, o}}]) end)
    # Only the id of a handle counts, so a wrong number of the table reads nothing else.
    green = plain(@green)
    near(drawn([{:image, 0, 0, 50, 50, %Image{id: a.id, slot: green.slot, format: :r8}, []}, {:rect, 60, 0, 50, 50, fill: {:image, %Image{id: a.id, slot: 60_000}, extend: :repeat}}], [{20, 20}, {80, 20}]), [{255, 0, 0}, {255, 0, 0}])
    assert Process.whereis(Vole) == vole
    silent()
  end

  test "sizes of 0 and huge numbers draw something harmless" do
    vole = Process.whereis(Vole)
    a = plain(@red, {8, 8}, mipmaps: true)
    big = 1_000_000
    for {w, h} <- [{0, 5}, {5, 0}, {0, 0}], do: assert(Drawing.make([{:image, 0, 0, w, h, a, []}]).pieces == [])
    for o <- [[scale: 0], [scale: {1, 0}]], do: assert(Drawing.make([{:image, 0, 0, 9, 9, a, o}]).pieces == [])
    huge = [{:image, -big, -big, 2 * big - 1, 2 * big - 1, a, []}, {:image, 0, 0, 1.0e-30, 1.0e-30, a, []}, {:image, 0, 0, 1.0e-6, big, a, turn: 1.0e6}, {:image, big, big, 1, 1, a, scale: 1000}] ++
      for(o <- [[at: {-big, big}], [scale: 1.0e-6], [scale: 1.0e6], [scale: 0], [matrix: {1.0e-6, 0, 0, 1.0e6, big, -big}], [turn: 1.0e6, extend: :mirror], [extend: :repeat, at: {big, big}, scale: 0.001]], do: {:rect, 0, 0, 120, 90, fill: {:image, a, o}})
    for item <- huge do
      # Each pixel is red, or black where it draws nothing.
      try do
        for <<b, g, _, _ <- Vole.picture([item], @size)>>, do: assert({b, g} == {0, 0})
      rescue
        e in ArgumentError -> assert is_binary(e.message)
      end
    end
    # The numbers of a buffer have no check. The first place of these is good, and the others are none.
    bits = [0, 0, 0x3F800000, 0, 0x7FC00000, 0, 0x3F800000, 0, 0x7F800000, 0xFF800000, 0x7F7FFFFF, 0x7FC00000, 0, 0, 0xFFFFFFFF, 0x7F7FFFFF]
    [x, y, s, t | rest] = bits
    places = Card.buffer(for(n <- [x, y, t, s | rest], into: <<>>, do: <<n::little-32>>))
    for item <- [{:image, 0, 0, 20, 20, a, []}, {:rect, 0, 0, 20, 20, fill: {:image, a, extend: :repeat}}] do
      assert [{255, 0, 0}, {_, 0, 0}] = drawn([{:many, item, {places, 4}, []}], [{10, 10}, {60, 60}])
    end
    assert Process.whereis(Vole) == vole
    silent()
  end

  test "a free image shows until the next frames, and nothing takes its number before" do
    a = plain(@red)
    b = plain(@blue)
    items = [{:image, 0, 0, 50, 50, a, []}, {:rect, 60, 0, 50, 50, fill: {:image, a, extend: :repeat}}, {:image, 0, 60, 20, 20, b, []}]
    at = [{25, 25}, {85, 25}, {10, 70}]
    drawing = Drawing.make(items)
    :ok = Vole.show(items)
    all = [{255, 0, 0}, {255, 0, 0}, {0, 0, 255}]
    assert shown(at) == all
    Card.free(a)
    # The frames still have it, so a new image gets another number.
    c = plain(@green)
    assert c.slot != a.slot
    assert Card.stats().images == 3
    assert_raise ArgumentError, ~r/is free already/, fn -> Vole.show(items) end
    # New frames, here for `read/0`, leave its items out.
    assert shown(at) == [@black, @black, {0, 0, 255}]
    assert Enum.any?(logs(), &(&1 =~ "a picture has the image #{a.id}, which is free now"))
    until(fn -> Card.stats().images == 2 end)
    # Now another image has its number, and the old picture does not read it. A drawing from before the end of the image does not too.
    d = plain(@green)
    assert d.slot == a.slot
    assert shown(at) == [@black, @black, {0, 0, 255}]
    assert :ok = Vole.ask({:show, :main, drawing, 0})
    assert shown(at) == [@black, @black, {0, 0, 255}]
    # It stays so on the next card and after a crash.
    lose()
    assert shown(at) == [@black, @black, {0, 0, 255}]
    old = Process.whereis(Vole)
    Process.exit(old, :kill)
    until(fn -> Process.whereis(Vole) not in [nil, old] and :sys.get_state(Vole).card.making == 0 end)
    assert shown(at) == [@black, @black, {0, 0, 255}]
    :ok = Vole.show([{:image, 0, 0, 50, 50, d, []}])
    assert shown(at) == [{0, 255, 0}, @black, @black]
    silent()
  end

  test "the image of an owner that ended" do
    {:ok, owner} = Agent.start(fn -> plain(@red) end)
    a = Agent.get(owner, & &1)
    :ok = Vole.show([{:image, 0, 0, 50, 50, a, []}, {:rect, 60, 0, 50, 50, fill: "ffffff"}])
    Agent.stop(owner)
    until(fn -> not Desk.here?(a) end)
    assert shown([{25, 25}, {85, 25}]) == [@black, {255, 255, 255}]
    assert_raise ArgumentError, ~r/its owner ended/, fn -> Vole.picture([{:image, 0, 0, 9, 9, a, []}], @size) end
    :ok = Vole.show([])
    until(fn -> Card.stats().images == 0 end)
    silent()
  end

  test "an image that is not ready" do
    # No job starts, so the image waits for its pixels, and its number can be guessed.
    :sys.replace_state(Vole, &put_in(&1.card.running, 1000))
    task = Task.async(fn -> i = plain(@red); receive do :end -> i end end)
    until(fn -> :queue.len(:sys.get_state(Vole).card.waiting) == 1 end)
    [id] = for {{:card, id}, _} <- :ets.tab2list(Vole), do: id
    for item <- [{:image, 0, 0, 9, 9, %Image{id: id}, []}, {:rect, 0, 0, 9, 9, fill: {:image, %Image{id: id}, []}}], do: assert_raise(ArgumentError, fn -> Vole.show([item]) end)
    # The next job makes the queue go on.
    :sys.replace_state(Vole, &put_in(&1.card.running, 0))
    Card.free(plain(@blue))
    until(fn -> :sys.get_state(Vole).card.running == 0 end)
    assert drawn([{:image, 0, 0, 50, 50, %Image{id: id}, []}], [{25, 25}]) == [{255, 0, 0}]
    send(task.pid, :end)
    assert %Image{id: ^id} = Task.await(task)
    silent()
  end

  test "after a lost card an image comes back by its source, and the picture with it" do
    file = Vole.TestSetup.out("images-red.png")
    File.write!(file, Png.pack(2, :binary.copy(@red, 4)))
    test = self()
    times = :atomics.new(1, [])
    slow = Card.image(fn -> if(:atomics.add_get(times, 1, 1) > 1, do: (send(test, {:asked, self()}); receive do :go -> :ok end)); {2, 2, :binary.copy(@green, 4)} end)
    a = Card.image({:file, file})
    items = [{:image, 0, 0, 50, 50, a, []}, {:rect, 60, 0, 50, 50, fill: {:image, slow, extend: :mirror, filter: :nearest}}, {:rect, 0, 60, 9, 9, fill: "ffffff"}]
    at = [{25, 25}, {85, 25}, {4, 64}]
    all = [{255, 0, 0}, {0, 255, 0}, {255, 255, 255}]
    :ok = Vole.show(items)
    assert shown(at) == all
    new_card()
    assert_receive {:asked, from}, 20_000
    # Until all of them are back, the picture has the other items only, and a picture of its own waits.
    :ok = Vole.show(items)
    assert shown(at) == [@black, @black, {255, 255, 255}]
    task = Task.async(fn -> drawn(items, at) end)
    refute Task.yield(task, 100)
    send(from, :go)
    assert Task.await(task, 20_000) == all
    until(fn -> :sys.get_state(Vole).card.making == 0 end)
    assert shown(at) == all
    # A file that is gone leaves a clear image.
    File.rm!(file)
    :atomics.put(times, 1, 0)
    lose()
    assert shown(at) == [@black | tl(all)]
    assert_received {:vole, {:reset, [^a]}}
    silent()
  end

  test "passes write an image before the pictures read it" do
    a = Card.image(@size, written: true, mipmaps: true)
    items = [{:image, 0, 0, 120, 90, a, part: {0, 0, 60, 90}}, {:rect, 60, 0, 60, 90, fill: {:image, a, []}}]
    :ok = Vole.show(items)
    assert shown([{20, 20}, {90, 20}]) == [@black, @black]
    render = {:render, [flat({1.0, 0.0, 0.0, 1.0})], to: a}
    compute = {:compute, Numbers.fill(), groups: {:each, a, 8}, push: [a, 0.0], writes: [a]}
    screen = {:render, [], clear: {0.0, 1.0, 0.0, 1.0}}
    # Each frame clears the image first, so a picture that read too early shows black.
    for {passes, color} <- [{[render, screen], {255, 0, 0}}, {[render, {:mipmaps, a}, screen], {255, 0, 0}}, {[render, compute, screen], {0, 0, 255}}, {[screen, compute], {0, 0, 255}}] do
      :ok = Vole.scene(passes)
      assert shown([{20, 20}, {90, 20}]) == [color, color]
      # `picture/2` reads the same image between two frames.
      assert drawn(items, [{20, 20}, {90, 20}]) == [color, color]
      :ok = Vole.show(items)
    end
    # The pass keeps the image, and the picture leaves it out.
    Card.free(a)
    :ok = Vole.show([{:rect, 0, 0, 9, 9, fill: "ffffff"}])
    assert shown([{4, 4}, {90, 20}]) == [{255, 255, 255}, {0, 255, 0}]
    :ok = Vole.scene(nil)
    until(fn -> Card.stats().images == 0 end)
    silent()
  end

  # The layer cannot see which image a shader reads through the table.
  test "a barrier stands between a pass that writes an image and the picture" do
    a = Card.image(@size, written: true)
    render = {:render, [], to: a}
    compute = {:compute, Numbers.fill(), groups: {:each, a, 8}, push: [a, 0.0], writes: [a]}
    reads = :VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT
    for {item, image} <- [{{:image, 0, 0, 9, 9, a, []}, true}, {{:rect, 0, 0, 9, 9, fill: {:image, a, []}}, true}, {{:rect, 0, 0, 9, 9, fill: "ffffff"}, false}],
        {pass, stage, write} <- [{render, :VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT, :VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT}, {compute, :VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT, :VK_ACCESS_2_SHADER_WRITE_BIT}] do
      :ok = Vole.show([item])
      st = :sys.get_state(Vole)
      {_, draws} = Paint.bytes(Map.values(st.windows.main.pics), st.arena, 0, @size, st.card.most)
      passes = Passes.check!([pass, {:render, []}], :scene, &Desk.object/1) ++ Paint.passes(st.paint, st.arena.handle, 0, draws, :keep)
      {from, made, to, _} = passes |> Passes.uses(fn _ -> @size end) |> Passes.barriers() |> List.last()
      assert (stage in from and write in made and reads in to) == image
    end
    silent()
  end

  test "write/3 while a picture shows, and at the same time as a show" do
    # Over 8 MB, so the bytes go in more than one part.
    size = {2048, 1500}
    a = plain(@red, size, mipmaps: true)
    items = [{:image, 0, 0, 120, 90, a, []}, {:rect, 0, 0, 1, 1, fill: "ffffff"}]
    :ok = Vole.show(items)
    for {color, rgb} <- [{@green, {0, 255, 0}}, {@blue, {0, 0, 255}}, {@red, {255, 0, 0}}] do
      bytes = :binary.copy(color, 2048 * 1500)
      task = Task.async(fn -> Card.write(a, bytes) end)
      for _ <- 1..5, do: (:ok = Vole.show(items); Vole.picture(items, @size))
      assert Task.await(task, 20_000) == :ok
      assert shown([{60, 45}]) == [rgb]
      assert drawn(items, [{60, 45}]) == [rgb]
    end
    silent()
  end

  test "a write stops the frames that still have the picture before" do
    [a, b, c] = for(color <- [@red, @green, @blue], do: plain(color))
    :ok = Vole.show([{:image, 0, 0, 9, 9, a, []}])
    st = :sys.get_state(Vole)
    # The moment after the next picture, when its order is not made yet. Without a window nothing must stop, so the state gets one.
    [{pid, pic}] = Map.to_list(st.windows.main.pics)
    st = update_in(st.windows.main, &%{&1 | hwnd: &1.hwnd || 1, pics: %{pid => %{pic | images: [b]}}})
    assert for(i <- [a, b, c], how <- [:write, :read], do: Desk.clashes(st, [{i.id, how}])) == [[:main], [], [:main], [], [], []]
    silent()
  end

  test "show/2 waits for a write into its image, and not for a read" do
    a = plain(@red)
    items = [{:image, 0, 0, 50, 50, a, []}]
    test = self()
    # The write comes first, because later the frames of a window stop for it, and then it is no job beside Vole.
    for {message, waits} <- [{{:write, a, :binary.copy(@green, 64), {0, 0, 8, 8}}, true}, {{:read, a}, false}] do
      # The job runs as long as the test wants: Vole hears of its end from the test.
      :sys.replace_state(Vole, fn st ->
        {:noreply, st} = Desk.handle(message, {test, make_ref()}, st)
        [{job, more}] = Map.to_list(st.card.jobs)
        receive do {:card, ^job, {:ok, :VK_SUCCESS}} -> put_in(st.card.jobs, %{test => more}) end
      end)
      show = Task.async(fn -> Vole.show(items) end)
      assert Task.yield(show, if(waits, do: 200, else: 4000)) == if(waits, do: nil, else: {:ok, :ok})
      send(Vole, {:card, test, {:ok, :VK_SUCCESS}})
      if waits, do: assert(Task.await(show) == :ok)
    end
    assert drawn(items, [{25, 25}]) == [{0, 255, 0}]
    silent()
  end

  # The frames of a window must stop for a new size of the image that they read.
  if @window do
    test "an image of the size of the screen, while the size of the window changes" do
      a = Card.image(:screen)
      :ok = Vole.scene([{:render, [flat({1.0, 0.0, 0.0, 1.0})], to: a}, {:render, []}])
      :ok = Vole.show([{:rect, 0, 0, 2000, 2000, fill: {:image, a, extend: :repeat}}])
      for size <- [{300, 200}, {150, 260}, {400, 90}] do
        {:ok, _} = Vole.set(:main, size: size)
        until(fn -> with({w, h, _} <- Card.read(a), do: {w, h} == size) end)
        assert shown([{20, 20}, {140, 80}]) == [{255, 0, 0}, {255, 0, 0}]
      end
      silent()
    end
  end
end
