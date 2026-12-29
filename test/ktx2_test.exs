# KTX2 files with BC blocks, written here by hand. The expected colors come from the Khronos Data Format Specification, and not from the card.
# This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
for file <- ["setup", "card_shaders"], do: Code.require_file("support/#{file}.ex", __DIR__)

defmodule Ktx2Test do
  use ExUnit.Case
  # The files are packed here, with what Erlang/OTP has since 28.
  unless Code.ensure_loaded?(:zstd), do: @moduletag(skip: "needs Erlang/OTP 28")
  import Bitwise
  alias Vole.{Card, Ktx2}
  alias Vole.CardShaders.{Flat, Numbers}
  @moduletag skip: Vole.TestSetup.skip()
  # The numbers of Vulkan, as they are in a file.
  @bc1 131
  @bc7 145
  @rgba8 37

  setup context do
    Vole.TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: {120, 90}, layer: System.get_env("VOLE_LAYER") == "1", without: context[:without] || [])
    :ok = :logger.add_handler(:vole_ktx2_test, __MODULE__, %{config: %{to: self()}})
    path = Path.join(System.tmp_dir!(), "vole-#{System.unique_integer([:positive])}.ktx2")
    on_exit(fn ->
      :logger.remove_handler(:vole_ktx2_test)
      File.rm(path)
      try do Supervisor.stop(Demo) catch :exit, _ -> :ok end
    end)
    {:ok, path: path}
  end
  def log(%{msg: {:string, text}}, %{config: %{to: test}}), do: send(test, {:log, IO.chardata_to_string(text)})
  def log(_, _), do: :ok
  defp logs, do: receive(do: ({:log, text} -> [text | logs()]), after: (0 -> []))
  # At the end the layer also names what nobody destroyed.
  defp silent, do: (Vole.close(); refute(Enum.any?(logs(), &(&1 =~ "test layer"))))
  defp until(check), do: check.() || (Process.sleep(2); until(check))

  # A file of these levels, the largest one first. In the file the smallest one comes first, as the specification wants it.
  defp ktx2(format, {w, h}, levels, o \\ []) do
    o = Map.merge(%{depth: 0, layers: 0, faces: 1, scheme: 0, levels: length(levels)}, Map.new(o))
    packed = for l <- levels, do: (case o.scheme do 2 -> IO.iodata_to_binary(:zstd.compress(l)); 3 -> :zlib.compress(l); _ -> l end)
    start = 80 + 24 * length(levels)
    {places, _} = packed |> Enum.reverse() |> Enum.map_reduce(start + 16, &{&2, &2 + byte_size(&1)})
    index = for {at, data, l} <- Enum.zip([Enum.reverse(places), packed, levels]), into: <<>>, do: <<at::little-64, byte_size(data)::little-64, byte_size(l)::little-64>>
    numbers = for n <- [format, 1, w, h, o.depth, o.layers, o.faces, o.levels, o.scheme, start, 16, 0, 0], into: <<>>, do: <<n::little-32>>
    IO.iodata_to_binary([<<0xAB, "KTX 20", 0xBB, "\r\n", 0x1A, "\n">>, numbers, <<0::128>>, index, <<0::128>>, Enum.reverse(packed)])
  end
  defp load(path, file, opts \\ []), do: (File.write!(path, file); Card.image({:file, path}, opts))

  # What a shader reads from two images at one place, as floats.
  defp look([a, b], at, level) do
    out = Card.buffer(32)
    :ok = Card.run([{:compute, Numbers.look(), groups: {1, 1, 1}, push: [out, a, b, Card.sampler(filter: :nearest), at, level], writes: [out]}])
    colors = for <<r::float-little-32, g::float-little-32, b::float-little-32, a::float-little-32 <- Card.read(out)>>, do: {r, g, b, a}
    Card.free(out)
    colors
  end
  defp at(image, {x, y}, level \\ 0.0), do: hd(look([image, image], {x, y}, level))
  defp near(got, want, what, most \\ 0.006), do: for({a, b} <- Enum.zip(Tuple.to_list(got), Tuple.to_list(want)), do: assert_in_delta(a, b, most, "#{inspect(what)}: #{inspect(got)}, and not #{inspect(want)}"))

  # Blocks of one color.
  defp c565({r, g, b}), do: r <<< 11 ||| g <<< 5 ||| b
  defp bc1(c), do: <<c565(c)::little-16, c565(c)::little-16, 0::32>>
  defp of565({r, g, b}), do: {r / 31, g / 63, b / 31, 1.0}
  # The lowest bits come first.
  defp bits(list), do: with({n, 128} <- Enum.reduce(list, {0, 0}, fn {v, size}, {n, at} -> {n ||| (v &&& (1 <<< size) - 1) <<< at, at + size} end), do: <<n::little-128>>)
  # Mode 6: one pair of colors with 7 bits and a last bit that all four channels share.
  defp bc7({r, g, b, a}, p \\ 1), do: bits([{64, 7}] ++ for(v <- [r, r, g, g, b, b, a, a], do: {v, 7}) ++ [{p, 1}, {p, 1}, {0, 63}])
  defp of7({r, g, b, a}, p \\ 1), do: {(2 * r + p) / 255, (2 * g + p) / 255, (2 * b + p) / 255, (2 * a + p) / 255}
  # One pair of colors with 10 bits for each channel, and no differences.
  defp bc6h({r, g, b}), do: bits([{3, 5}] ++ for(v <- [r, g, b, r, g, b], do: {v, 10}) ++ [{0, 63}])
  defp of6h({r, g, b}, shift) do
    [r, g, b] = for x <- [r, g, b] do
      half = (((abs(x) <<< 15) + 0x4000) >>> 9) * 31 >>> shift
      <<v::float-16>> = <<half::16>>
      if x < 0, do: -v, else: v
    end
    {r, g, b, 1.0}
  end
  defp linear({r, g, b, a}), do: ([r, g, b] = for(v <- [r, g, b], do: if(v <= 0.04045, do: v / 12.92, else: :math.pow((v + 0.055) / 1.055, 2.4))); {r, g, b, a})

  test "a block of each format", %{path: path} do
    c = {5, 30, 25}
    one = of565(c)
    two = put_elem(one, 3, 5 / 15)
    three = put_elem(one, 3, 100 / 255)
    half = {300, 420, 150}
    minus = {-300, 420, -150}
    all = [
      {:bc1_rgb, 131, bc1(c), one}, {:bc1_rgb_srgb, 132, bc1(c), linear(one)}, {:bc1_rgba, 133, bc1(c), one}, {:bc1_rgba_srgb, 134, bc1(c), linear(one)},
      {:bc2, 135, <<0x5555555555555555::64>> <> bc1(c), two}, {:bc2_srgb, 136, <<0x5555555555555555::64>> <> bc1(c), linear(two)},
      {:bc3, 137, <<100, 100, 0::48>> <> bc1(c), three}, {:bc3_srgb, 138, <<100, 100, 0::48>> <> bc1(c), linear(three)},
      {:bc4, 139, <<90, 90, 0::48>>, {90 / 255, 0, 0, 1}}, {:bc4_signed, 140, <<-64, -64, 0::48>>, {-64 / 127, 0, 0, 1}},
      {:bc5, 141, <<90, 90, 0::48, 200, 200, 0::48>>, {90 / 255, 200 / 255, 0, 1}}, {:bc5_signed, 142, <<-64, -64, 0::48, 100, 100, 0::48>>, {-64 / 127, 100 / 127, 0, 1}},
      {:bc6h, 143, bc6h(half), of6h(half, 6)}, {:bc6h_signed, 144, bc6h(minus), of6h(minus, 5)},
      {:bc7, 145, bc7({20, 60, 110, 40}), of7({20, 60, 110, 40})}, {:bc7_srgb, 146, bc7({20, 60, 110, 40}), linear(of7({20, 60, 110, 40}))}]
    for {format, number, block, want} <- all do
      image = load(path, ktx2(number, {4, 4}, [block]))
      assert image.format == format
      assert Card.read(image) == {4, 4, block}
      near(at(image, {0.6, 0.4}), want, format)
    end

    # Four colors in one block, at places that no turn and no mirror gives.
    # A card can mix the two end colors with less precision: 1/255 + 0.03 * their difference (Direct3D 11.3 specification, 19.5.2).
    # Here that is 0.020 or more for each channel. NVIDIA cards are 0.014 away.
    a = {28, 10, 3}
    b = {4, 50, 20}
    rows = [[0, 1, 2, 3], [1, 1, 0, 2], [3, 0, 0, 1], [2, 3, 1, 0]]
    block = fn a, b -> <<c565(a)::little-16, c565(b)::little-16>> <> for([p, q, r, s] <- rows, into: <<>>, do: <<s::2, r::2, q::2, p::2>>) end
    mix = fn k -> [a, b] |> Enum.map(&Tuple.to_list(of565(&1))) |> Enum.zip_with(fn [v, w] -> v + (w - v) * k end) |> List.to_tuple() end
    colors = {mix.(0), mix.(1), mix.(1 / 3), mix.(2 / 3)}
    image = load(path, ktx2(@bc1, {4, 4}, [block.(a, b)]))
    for {row, y} <- Enum.with_index(rows), {n, x} <- Enum.with_index(row), do: near(at(image, {(x + 0.5) / 4, (y + 0.5) / 4}), elem(colors, n), {x, y}, if(n > 1, do: 0.02, else: 0.006))
    # With the smaller color first, the number 3 is black, and clear only in the format with alpha.
    near(at(load(path, ktx2(131, {4, 4}, [block.(b, a)])), {0.9, 0.1}), {0, 0, 0, 1}, :black)
    near(at(load(path, ktx2(133, {4, 4}, [block.(b, a)])), {0.9, 0.1}), {0, 0, 0, 0}, :clear)
    silent()
  end

  test "10 x 6 pixels with all levels", %{path: path} do
    # Six blocks, and the last ones of a row and of a column are not whole.
    large = for n <- 0..5, do: {n * 6, 60 - n * 10, 20}
    file = ktx2(@bc1, {10, 6}, [for(c <- large, into: <<>>, do: bc1(c)), bc1({31, 0, 0}) <> bc1({31, 63, 0}), bc1({0, 63, 0}), bc1({0, 0, 31})])
    image = load(path, file)
    for {c, n} <- Enum.with_index(large), do: near(at(image, {(rem(n, 3) * 4 + 0.5) / 10, (div(n, 3) * 4 + 0.5) / 6}), of565(c), n)
    near(at(image, {9.5 / 10, 5.5 / 6}), of565(List.last(large)), :corner)
    near(at(image, {0.5 / 5, 0.5}, 1.0), {1, 0, 0, 1}, 1)
    near(at(image, {4.5 / 5, 0.5}, 1.0), {1, 1, 0, 1}, 1)
    near(at(image, {0.5, 0.5}, 2.0), {0, 1, 0, 1}, 2)
    near(at(image, {0.5, 0.5}, 3.0), {0, 0, 1, 1}, 3)
    # A drawing with one pixel for all of it takes the smallest level.
    <<b, g, r, _::binary>> = Vole.picture([{:image, 0, 0, 1, 1, image, []}], {4, 4})
    assert b > 200 and r < 50 and g < 90
    assert {10, 6, blocks} = Card.read(image)
    assert blocks == for(c <- large, into: <<>>, do: bc1(c))

    # A plain format has its levels from the file too, and with one level the card can make them.
    level = fn c, n -> :binary.copy(c, n) end
    plain = load(path, ktx2(@rgba8, {4, 2}, [level.(<<255, 0, 0, 255>>, 8), level.(<<0, 255, 0, 255>>, 2), <<0, 0, 255, 255>>]))
    assert plain.format == :rgba8
    assert Card.read(plain) == {4, 2, level.(<<255, 0, 0, 255>>, 8)}
    for {want, n} <- Enum.with_index([{1, 0, 0, 1}, {0, 1, 0, 1}, {0, 0, 1, 1}]), do: near(at(plain, {0.5, 0.5}, n * 1.0), want, n)
    made = load(path, ktx2(@rgba8, {4, 2}, [level.(<<255, 0, 0, 255>>, 8)]), mipmaps: true)
    near(at(made, {0.5, 0.5}, 2.0), {1, 0, 0, 1}, :made)
    silent()
  end

  test "an image that goes to the card in more than one part", %{path: path} do
    # A part has 8 MB, which are 512 rows of blocks here.
    {w, h} = {4096, 2302}
    marks = %{(511 * 1024 + 7) => {100, 0, 0, 127}, (512 * 1024 + 7) => {0, 100, 0, 127}, (576 * 1024 - 1) => {0, 0, 100, 127}}
    plain = bc7({30, 30, 30, 127})
    {blocks, last} = Enum.map_reduce(Enum.sort(marks), 0, fn {n, c}, from -> {[:binary.copy(plain, n - from), bc7(c)], n + 1} end)
    blocks = IO.iodata_to_binary(blocks)
    assert last * 16 == byte_size(blocks) and byte_size(blocks) > 8 * 1024 * 1024
    image = load(path, ktx2(@bc7, {w, h}, [blocks]))
    for {n, c} <- marks, do: near(at(image, {(rem(n, 1024) * 4 + 1.5) / w, (div(n, 1024) * 4 + 0.5) / h}), of7(c), n)
    near(at(image, {0.5, 0.95}), of7({30, 30, 30, 127}), :plain)
    assert Card.read(image) == {w, h, blocks}
    silent()
  end

  test "packed with Zstandard or ZLIB", %{path: path} do
    :rand.seed(:exsss, {7, 7, 7})
    levels = for n <- [96, 32, 8, 8, 8], do: :rand.bytes(n)
    plain = Ktx2.read("a", ktx2(@bc1, {16, 10}, levels))
    assert %{size: {16, 10}, format: :bc1_rgb, levels: 5, bytes: ^levels} = plain
    for scheme <- [2, 3] do
      file = ktx2(@bc1, {16, 10}, levels, scheme: scheme)
      assert Ktx2.read("a", file) == plain
      assert Card.read(load(path, file)) == {16, 10, hd(levels)}
      # A larger level, so it comes in many pieces.
      large = :binary.copy(:rand.bytes(1000), 2000)
      assert Ktx2.read("a", ktx2(@rgba8, {1000, 500}, [large], scheme: scheme)).bytes == large
      # 64 MB of zeros in some kilobytes, and the level needs 8 bytes. The process that reads ends when it takes more than 16 MB.
      zeros = :binary.copy(<<0>>, 1 <<< 20)
      zeros = for _ <- 1..64, do: zeros
      bomb = if scheme == 2, do: IO.iodata_to_binary(:zstd.compress(zeros)), else: :zlib.compress(zeros)
      file = ktx2(@bc1, {4, 4}, [bomb])
      <<head::binary-44, _::32, rest::binary-48, _::64, tail::binary>> = file
      file = <<head::binary, scheme::little-32, rest::binary, 8::little-64>> <> tail
      {pid, ref} = spawn_monitor(fn ->
        Process.flag(:max_heap_size, %{size: 2 <<< 20, kill: true, error_logger: false, include_shared_binaries: true})
        exit(try do Ktx2.read("bomb", file) rescue e in ArgumentError -> e.message end)
      end)
      assert_receive {:DOWN, ^ref, _, ^pid, "bomb is a broken KTX2 file: a level unpacks to more than its 8 bytes"}, 10_000
    end
    silent()
  end

  test "a thousand broken files", %{path: path} do
    :rand.seed(:exsss, {1, 2, 3})
    vole = Process.whereis(Vole)
    blocks = for n <- [48, 16, 8, 8], do: :rand.bytes(n)
    files = [ktx2(@bc1, {10, 6}, blocks), ktx2(@bc1, {10, 6}, blocks, scheme: 2), ktx2(@bc1, {10, 6}, blocks, scheme: 3), ktx2(@rgba8, {5, 5}, [:rand.bytes(100)]), ktx2(@bc7, {4, 4}, [:rand.bytes(16)], scheme: 2)]
    ends = for i <- 1..1000 do
      file = Enum.at(files, rem(i, 5))
      size = byte_size(file)
      # Most changes go into the numbers at the front.
      broken = if rem(i, 3) == 0, do: binary_part(file, 0, 12 + :rand.uniform(size - 13)), else: Enum.reduce(1..:rand.uniform(3), file, fn _, file ->
        at = 11 + :rand.uniform(if(rem(i, 3) == 1, do: 68, else: size - 12))
        <<a::binary-size(^at), _, b::binary>> = file
        <<a::binary, Enum.random([0, 1, 2, 3, 4, 255, :rand.uniform(256) - 1]), b::binary>>
      end)
      try do
        if rem(i, 10) < 1 or rem(i, 97) == 0, do: Card.free(load(path, broken)), else: %Ktx2{} = Ktx2.read("a", broken)
        :image
      rescue
        e in ArgumentError -> assert(e.message =~ ~r/^(a|#{Regex.escape(path)}) (is|has) /); :raised
      end
    end
    assert %{image: _, raised: raised} = Enum.frequencies(ends)
    assert raised > 500
    assert Process.whereis(Vole) == vole
    silent()
  end

  test "what raises, with its sentence", %{path: path} do
    block = bc1({5, 30, 25})
    for {want, file} <- [
          {"is a cube of six images", ktx2(@bc1, {4, 4}, [block], faces: 6)}, {"is an array of 3 images", ktx2(@bc1, {4, 4}, [block], layers: 3)},
          {"is a 3D image", ktx2(@bc1, {4, 4}, [block], depth: 2)}, {"is a 1D image", ktx2(@bc1, {4, 0}, [block])}, {"it is 0 pixels wide", ktx2(@bc1, {0, 4}, [block])},
          {"its data format descriptor is wrong", ktx2(0, {4, 4}, [block])}, {"its data format descriptor is wrong", ktx2(0, {4, 4}, [block], scheme: 1)},
          {"has the format VK_FORMAT_ASTC_4x4_UNORM_BLOCK, and Vole takes BC1 to BC7", ktx2(157, {4, 4}, [block <> block])}, {"has the format 4000000000", ktx2(4_000_000_000, {4, 4}, [block])},
          {"is packed in the way 9", ktx2(@bc1, {4, 4}, [block], scheme: 9)}, {"level 0 needs 8 bytes, and the file says 7", ktx2(@bc1, {4, 4}, [<<0::56>>])},
          {"4 x 4 pixels cannot have 4 levels", ktx2(@bc1, {4, 4}, List.duplicate(block, 4))}, {"has 20000 x 5001 pixels, and Vole takes at most 100 million", ktx2(@bc1, {20_000, 5001}, [block])},
          {"has 5001 x 5000 pixels of :rgba32f, which are 400080000 bytes, and Vole takes at most 400 million", ktx2(109, {5001, 5000}, [block], scheme: 2)},
          {"level 0 needs 400000000 bytes", ktx2(109, {5000, 5000}, [block], scheme: 2)}] do
      e = assert_raise ArgumentError, fn -> load(path, file) end
      assert e.message =~ want and String.starts_with?(e.message, path)
    end
    one = ktx2(@bc1, {4, 4}, [block])
    assert_raise ArgumentError, ~r/sets the format of its image, here :bc1_rgb, so leave out format:/, fn -> load(path, one, format: :rgba8) end
    assert_raise ArgumentError, ~r/has one level, and the card cannot make the others/, fn -> load(path, one, mipmaps: true) end
    assert_raise ArgumentError, ~r/a shader cannot write an image of the format :bc1_rgb/, fn -> load(path, one, written: true) end
    assert_raise ArgumentError, ~r/format: is one of/, fn -> Card.image({4, 4}, format: :bc1_rgb) end
    # Level count 0 and an array of one are one image.
    assert Card.read(load(path, ktx2(@bc1, {4, 4}, [block], levels: 0, layers: 1))) == {4, 4, block}
    image = load(path, ktx2(@bc1, {4, 4}, [block, block, block]), mipmaps: true, name: "wall")
    assert_raise ArgumentError, ~r/the image "wall" has the format :bc1_rgb, and only its file has the pixels/, fn -> Card.write(image, block) end
    assert_raise ArgumentError, ~r/the card cannot make the levels of the image "wall"/, fn -> Card.run([{:mipmaps, image}]) end
    assert_raise ArgumentError, ~r/no pass can draw into the image "wall"/, fn -> Card.run([{:render, [{:draw, Flat.corner(), Flat.paint(), count: 6, push: [{-1.0, -1.0, 2.0, 2.0}, {1.0, 0.0, 0.0, 1.0}, 0.5]}], to: [image]}]) end
    silent()
  end

  @tag without: [:blocks]
  test "a card with no BC", %{path: path} do
    assert_raise ArgumentError, ~r/this card cannot read the BC formats, and the KTX2 file of this image has :bc1_rgb/, fn -> load(path, ktx2(@bc1, {4, 4}, [bc1({5, 30, 25})])) end
    plain = load(path, ktx2(@rgba8, {1, 1}, [<<1, 2, 3, 4>>]))
    assert Card.read(plain) == {1, 1, <<1, 2, 3, 4>>}
    silent()
  end

  test "a new card", %{path: path} do
    paths = for n <- 1..4, do: "#{path}-#{n}"
    on_exit(fn -> Enum.each(paths, &File.rm/1) end)
    [same, other, gone, png] = paths
    blocks = [bc1({5, 30, 25}), bc1({31, 0, 0}), bc1({0, 63, 0})]
    images = for p <- paths, do: load(p, ktx2(@bc1, {4, 4}, blocks))
    File.write!(other, ktx2(@bc1, {4, 4}, [hd(blocks)]))
    File.rm!(gone)
    File.write!(png, Vole.Png.pack(4, :binary.copy(<<255>>, 64)))
    %{screen: %{id: device}, id: id} = :sys.get_state(Vole)
    send(Vole, {:frame, :stopped, id, :VK_ERROR_DEVICE_LOST})
    until(fn -> with(st <- :sys.get_state(Vole), do: st.card != nil and st.card.making == 0 and st.screen.id != device) end)
    [first | rest] = images
    assert Card.read(first) == {4, 4, hd(blocks)}
    for {c, n} <- Enum.with_index([{5, 30, 25}, {31, 0, 0}, {0, 63, 0}]), do: near(at(first, {0.5, 0.5}, n * 1.0), of565(c), n)
    # The others are black, and the log says why.
    for image <- rest, n <- 0..2, do: near(at(image, {0.5, 0.5}, n * 1.0), {0, 0, 0, 1}, image)
    logs = logs()
    for {image, p} <- Enum.zip(images, paths), do: assert(Enum.count(logs, &(&1 =~ "the image number #{inspect(image.id)} is empty after a new card")) == if(p == same, do: 0, else: 1), inspect(logs))
    refute Enum.any?(logs, &(&1 =~ "test layer"))
    silent()
  end
end
