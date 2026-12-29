# KTX2 files with UASTC and ETC1S of Basis Universal. For ETC1S there are three files of Khronos, see test/images/etc1s.txt. test/images/uastc.bin has 20 random blocks of each mode, with the pixels and the BC7 block that the reference transcoder makes of them: the mode, 16 bytes, 64 bytes and 16 bytes.
# This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
for file <- ["setup", "card_shaders", "gltf"], do: Code.require_file("support/#{file}.ex", __DIR__)

defmodule BasisTest do
  use ExUnit.Case
  # The files are packed here, with what Erlang/OTP has since 28.
  unless Code.ensure_loaded?(:zstd), do: @moduletag(skip: "needs Erlang/OTP 28")
  alias Vole.{Card, Ktx2, Model, TestSetup, World}
  alias Vole.Basis.Uastc
  alias Vole.CardShaders.Numbers
  alias Vole.Test.Gltf
  @moduletag skip: Vole.TestSetup.skip()

  setup context do
    Vole.TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: {120, 90}, layer: System.get_env("VOLE_LAYER") == "1", without: context[:without] || [])
    path = Path.join(System.tmp_dir!(), "vole-#{System.unique_integer([:positive])}.ktx2")
    on_exit(fn -> File.rm(path); try do Supervisor.stop(Demo) catch :exit, _ -> :ok end end)
    all = for <<mode, block::binary-16, pixels::binary-64, bc7::binary-16 <- File.read!(Path.join(__DIR__, "images/uastc.bin"))>>, do: {mode, block, pixels, bc7}
    {:ok, path: path, all: all}
  end

  # A file with the descriptor that an encoder of Basis writes: the color model, and 1 for linear or 2 for sRGB.
  defp ktx2({w, h}, levels, o \\ []) do
    o = Map.merge(%{scheme: 0, model: 166, light: 1, sides: <<3, 3, 0, 0>>, total: 44}, Map.new(o))
    packed = for l <- levels, do: if(o.scheme == 2, do: IO.iodata_to_binary(:zstd.compress(l)), else: l)
    about = <<o.total::little-32, 0::32, 2::little-16, 40::little-16, o.model, 1, o.light, 0, o.sides::binary, 16, 0::56, 0::16, 127, 3, 0::32, 0::32, 0xFFFFFFFF::32>>
    start = 80 + 24 * length(levels)
    {places, _} = packed |> Enum.reverse() |> Enum.map_reduce(start + 44, &{&2, &2 + byte_size(&1)})
    index = for {at, data, l} <- Enum.zip([Enum.reverse(places), packed, levels]), into: <<>>, do: <<at::little-64, byte_size(data)::little-64, byte_size(l)::little-64>>
    numbers = for n <- [0, 1, w, h, 0, 0, 1, length(levels), o.scheme, start, 44, 0, 0], into: <<>>, do: <<n::little-32>>
    IO.iodata_to_binary([<<0xAB, "KTX 20", 0xBB, "\r\n", 0x1A, "\n">>, numbers, <<0::128>>, index, about, Enum.reverse(packed)])
  end
  defp load(path, file, opts \\ []), do: (File.write!(path, file); Card.image({:file, path}, opts))
  # The blocks and the pixels of a level, put together from those of the reference.
  defp level(all, from, {w, h}) do
    {across, down} = {div(w + 3, 4), div(h + 3, 4)}
    some = Enum.slice(all, from, across * down)
    pixels = for y <- 0..(h - 1), x <- 0..(w - 1), into: <<>>, do: some |> Enum.at(div(y, 4) * across + div(x, 4)) |> elem(2) |> binary_part((rem(y, 4) * 4 + rem(x, 4)) * 4, 4)
    {for({_, b, _, _} <- some, into: <<>>, do: b), pixels, for({_, _, _, o} <- some, into: <<>>, do: o)}
  end
  # What a shader reads from an image, as floats.
  defp at(image, at, level) do
    out = Card.buffer(32)
    :ok = Card.run([{:compute, Numbers.look(), groups: {1, 1, 1}, push: [out, image, image, Card.sampler(filter: :nearest), at, level], writes: [out]}])
    <<r::float-little-32, g::float-little-32, b::float-little-32, a::float-little-32, _::binary>> = Card.read(out)
    Card.free(out)
    [r, g, b, a]
  end

  test "each mode to pixels and to BC7", %{all: all} do
    assert Enum.frequencies_by(all, &elem(&1, 0)) == Map.new(0..18, &{&1, 20})
    for {mode, block, pixels, bc7} <- all do
      assert Uastc.pixels(block, {4, 4}) == pixels, "pixels of the mode #{mode}: #{inspect(block)}"
      # The same bytes as the reference, so the difference to the pixels is the same too.
      assert Uastc.bc7(block) == bc7, "BC7 of the mode #{mode}: #{inspect(block)}"
    end
    # No mode, and the patterns that do not exist: purple, as the specification says.
    purple = :binary.copy(<<255, 0, 255, 255>>, 16)
    same = Uastc.bc7(<<0x45, 0::120>>)
    for block <- [<<0x45, 0::120>>, <<0xF3, 0xFF, 0xFF, 0xFF, 0::96>>, <<0xE3, 0xFF, 0xFF, 0xFF, 0::96>>, <<0xE7, 0xFF, 0xFF, 0xFF, 0::96>>], do: assert({Uastc.pixels(block, {4, 4}), Uastc.bc7(block)} == {purple, same})
    # Many blocks go to many tasks, and stay in their order.
    many = List.duplicate(all, 20) |> List.flatten()
    {blocks, pixels, bc7} = level(many, 0, {398, 301})
    assert Uastc.pixels(blocks, {398, 301}) == pixels
    assert Uastc.bc7(blocks) == bc7
  end

  test "the card reads the BC7 blocks as the pixels of the reference", %{path: path, all: all} do
    blocks = for {_, b, _, _} <- all, into: <<>>, do: b
    image = load(path, ktx2({80, 76}, [blocks]))
    assert image.format == :bc7
    # 20 blocks in a row, and here two of each mode.
    some = all |> Enum.with_index() |> Enum.group_by(fn {{mode, _, _, _}, _} -> mode end) |> Enum.flat_map(fn {_, list} -> Enum.take(list, 2) end)
    for {{mode, _, pixels, _}, n} <- some do
      far = for {x, y} <- [{0, 0}, {3, 1}, {2, 3}] do
        got = at(image, {(rem(n, 20) * 4 + x + 0.5) / 80, (div(n, 20) * 4 + y + 0.5) / 76}, 0.0)
        Enum.zip_with(got, :binary.bin_to_list(pixels, (y * 4 + x) * 4, 4), &abs(&1 * 255 - &2)) |> Enum.sum()
      end
      # Few bits for a color make the largest difference: 5 in the modes 3, 7, 9 and 16.
      assert Enum.sum(far) / 12 < 8, "mode #{mode}, block #{n}: #{inspect(far)}"
    end
  end

  @sizes [{10, 6}, {5, 3}, {2, 1}, {1, 1}]
  defp levels(all), do: @sizes |> Enum.with_index() |> Enum.map(fn {size, n} -> level(all, 50 + n * 90, size) end)

  test "10 x 6 pixels with all levels", %{path: path, all: all} do
    levels = levels(all)
    for scheme <- [0, 2], {light, format} <- [{1, :bc7}, {2, :bc7_srgb}] do
      image = load(path, ktx2({10, 6}, Enum.map(levels, &elem(&1, 0)), scheme: scheme, light: light))
      assert image.format == format
      assert Card.read(image) == {10, 6, elem(hd(levels), 2)}
      assert Ktx2.read("a", File.read!(path)).bytes == Enum.map(levels, &elem(&1, 2))
    end
  end

  @tag without: [:blocks]
  test "a card with no BC gets pixels", %{path: path, all: all} do
    levels = levels(all)
    for scheme <- [0, 2], {light, format} <- [{1, :rgba8}, {2, :srgba8}] do
      image = load(path, ktx2({10, 6}, Enum.map(levels, &elem(&1, 0)), scheme: scheme, light: light))
      assert image.format == format
      assert Card.read(image) == {10, 6, elem(hd(levels), 1)}
      if light == 1, do: for({{_, <<r, g, b, a, _::binary>>, _}, n} <- Enum.with_index(levels), do: for({got, want} <- Enum.zip(at(image, {0.01, 0.01}, n * 1.0), [r, g, b, a]), do: assert_in_delta(got * 255, want, 0.1)))
    end
  end

  test "a thousand broken files", %{path: path, all: all} do
    blocks = all |> levels() |> Enum.map(&elem(&1, 0))
    files = {ktx2({10, 6}, blocks), ktx2({10, 6}, blocks, scheme: 2), ktx2({4, 4}, [hd(blocks) |> binary_part(0, 16)], light: 2)}
    thousand(path, fn i -> elem(files, rem(i, 3)) end)
  end
  # Cut, or with changed bytes. Each one raises, or is an image.
  defp thousand(path, file) do
    :rand.seed(:exsss, {1, 2, 3})
    {time, ends} = :timer.tc(fn -> for i <- 1..1000 do
      file = file.(i)
      size = byte_size(file)
      broken = if rem(i, 4) == 0, do: binary_part(file, 0, 12 + :rand.uniform(size - 13)), else: Enum.reduce(1..:rand.uniform(3), file, fn _, file ->
        at = 11 + :rand.uniform(size - 12)
        <<a::binary-size(^at), _, b::binary>> = file
        <<a::binary, Enum.random([0, 1, 2, 3, 255, :rand.uniform(256) - 1]), b::binary>>
      end)
      try do
        if rem(i, 10) == 0, do: Card.free(load(path, broken)), else: %Ktx2{} = Ktx2.read("a", broken, rem(i, 2) == 0)
        :image
      rescue
        e in ArgumentError -> assert(e.message =~ ~r/^(a|#{Regex.escape(path)}) (is|has) /); :raised
      end
    end end)
    assert %{image: _, raised: _} = Enum.frequencies(ends)
    assert time < 20_000_000
    assert Card.read(Card.image({1, 1, <<1, 2, 3, 4>>})) == {1, 1, <<1, 2, 3, 4>>}
  end

  # --- ETC1S ---

  defp etc1s(name), do: File.read!(Path.join(__DIR__, "images/#{name}_blze.ktx2"))
  defp put(file, at, bytes), do: binary_part(file, 0, at) <> bytes <> binary_part(file, at + byte_size(bytes), byte_size(file) - at - byte_size(bytes))
  defp u32(file, at), do: file |> binary_part(at, 4) |> :binary.decode_unsigned(:little)

  test "ETC1S: each level has the pixels of the reference" do
    [_ | lines] = __DIR__ |> Path.join("images/etc1s.txt") |> File.stream!() |> Enum.map(&String.split/1)
    for {name, lines} <- Enum.group_by(lines, &hd/1) do
      image = Ktx2.read(name, etc1s(name), false)
      assert {image.format, image.levels} == {:srgba8, length(lines)}
      assert for(level <- List.wrap(image.bytes), do: Base.encode16(:crypto.hash(:sha256, level), case: :lower)) == Enum.map(lines, &List.last/1)
    end
  end

  test "ETC1S: the card reads BC7 near the pixels", %{path: path} do
    :rand.seed(:exsss, {1, 2, 3})
    for {name, first} <- [{"alpha_simple", 1}, {"r8g8b8a8_srgb_mip", 7}, {"color_grid", 1}] do
      # The descriptor says linear here, so a shader gets the numbers of the file.
      file = etc1s(name)
      file = put(file, u32(file, 48) + 14, <<1>>)
      %{size: {w, h}, bytes: want} = Ktx2.read(name, file, false)
      image = load(path, file)
      assert image.format == :bc7
      far = for {want, level} <- want |> List.wrap() |> Enum.take(first) |> Enum.with_index(), {w, h} = {max(div(w, 2 ** level), 1), max(div(h, 2 ** level), 1)}, _ <- 1..40 do
        {x, y} = {:rand.uniform(w) - 1, :rand.uniform(h) - 1}
        got = at(image, {(x + 0.5) / w, (y + 0.5) / h}, level * 1.0)
        Enum.sum(Enum.zip_with(got, :binary.bin_to_list(want, (y * w + x) * 4, 4), &abs(&1 * 255 - &2))) / 4
      end
      assert Enum.sum(far) / length(far) < 1.5, "#{name}: #{Enum.sum(far) / length(far)}"
    end
  end

  test "ETC1S: a thousand broken files", %{path: path} do
    [a, b, c] = for name <- ~w(alpha_simple r8g8b8a8_srgb_mip color_grid), do: etc1s(name)
    thousand(path, fn i -> cond do rem(i, 20) == 1 -> c; rem(i, 2) == 0 -> a; true -> b end end)
  end

  test "ETC1S: what raises, with its sentence", %{all: [{_, block, _, _} | _]} do
    file = etc1s("alpha_simple")
    # The global data, with 20 bytes before the description of the image: its flags, and the place and the length of each slice.
    {global, about} = {u32(file, 64), u32(file, 48)}
    for {bad, why} <- [{put(file, global + 20, <<2>>), "is a video (it has P frames), and Vole takes one picture"}, {put(file, global + 36, <<0::32>>), "is a broken KTX2 file: a slice is not in its level"},
          {put(file, about + 10, <<40>>), "is a broken KTX2 file: it has alpha that its data format descriptor does not name"}, {put(file, global, <<0, 0>>), "is a broken KTX2 file: its global data is wrong"},
          {put(file, global + 16, <<1>>), "is a broken KTX2 file: its global data is wrong"}, {put(file, 44, <<0>>), "is a broken KTX2 file: its data format descriptor says ETC1S, and it is packed in the way 0"},
          {ktx2({4, 4}, [block], scheme: 1), "is a broken KTX2 file: its data format descriptor says UASTC, and it is packed in the way 1"}, {put(file, 20, <<100_000_000::little-32, 1::little-32>>), "has 100000000 x 1 pixels, and Vole takes at most 32768 in each direction"}] do
      assert_raise ArgumentError, "a " <> why, fn -> Ktx2.read("a", bad) end
    end
  end

  test "what raises, with its sentence", %{path: path, all: [{_, block, _, _} | _]} do
    for {want, o} <- [{"has the format UASTC HDR of Basis", [model: 167]},
          {"has a format that Vulkan does not know (the color model 1)", [model: 1]}, {"has UASTC with the transfer function 3", [light: 3]}, {"is a broken KTX2 file: its data format descriptor is wrong", [total: 45]},
          {"is a broken KTX2 file: its UASTC blocks are not 4 x 4 pixels", [sides: <<5, 3, 0, 0>>]}] do
      e = assert_raise ArgumentError, fn -> load(path, ktx2({4, 4}, [block], o)) end
      assert e.message =~ want and String.starts_with?(e.message, path)
    end
    assert_raise ArgumentError, ~r/level 0 needs 16 bytes, and the file says 15/, fn -> load(path, ktx2({4, 4}, [binary_part(block, 0, 15)])) end
  end

  # --- in a model ---

  # A square with two images: the first is its color, with no light on it, and the second is the normal texture of its back, which the camera does not see. The other sources of a texture do not exist, so an error comes when one of them goes first.
  # With no sampler in the file, glTF leaves the filter to the reader, and Vole asks for smaller copies.
  defp square(images, more \\ %{}) do
    floats = fn all -> for v <- all, into: <<>>, do: <<v::float-little-32>> end
    lists = [Gltf.points([{-1, -1, 0}, {1, -1, 0}, {1, 1, 0}, {-1, 1, 0}]), Gltf.points(List.duplicate({0, 0, 1}, 4)), {5126, "VEC2", floats.([0, 1, 1, 1, 1, 0, 0, 0])}, Gltf.indices([0, 1, 2, 0, 2, 3]), Gltf.indices([0, 2, 1, 0, 3, 2])]
    json = %{extensionsUsed: ~w(KHR_texture_basisu KHR_materials_unlit EXT_texture_webp), extensionsRequired: ["KHR_texture_basisu"], images: for(i <- [5, 6], do: %{bufferView: i, mimeType: "image/ktx2"}),
      textures: for(i <- [0, 1], do: %{source: 7, extensions: %{KHR_texture_basisu: %{source: i}, EXT_texture_webp: %{source: 8}}}),
      materials: [%{pbrMetallicRoughness: %{baseColorTexture: %{index: 0}}, extensions: %{KHR_materials_unlit: %{}}}, %{normalTexture: %{index: 1}}],
      meshes: [%{primitives: for(i <- [0, 1], do: %{attributes: %{POSITION: 0, NORMAL: 1, TEXCOORD_0: 2}, indices: 3 + i, material: i})}]}
    Gltf.new(lists ++ for(b <- images, do: {5121, "SCALAR", b}), Map.merge(json, more))
  end
  defp until(check), do: check.() || (Process.sleep(2); until(check))
  defp lose do
    device = :sys.get_state(Vole).screen.id
    send(Vole, {:frame, :stopped, :sys.get_state(Vole).id, :VK_ERROR_DEVICE_LOST})
    until(fn -> with(st <- :sys.get_state(Vole), do: st.card != nil and st.card.making == 0 and st.screen.id != device) end)
  end

  for {without, color, normal, copies, bytes} <- [{[], :bc7_srgb, :bc7, 1, 2}, {[:blocks], :srgba8, :rgba8, 4, 1}] do
    @tag without: without
    test "a model on a card without #{inspect(without)}: colors, formats, levels and a lost card", %{all: all} do
      [{up, above}, {down, below} | _] = for {8, block, <<r, g, b, _::binary>>, _} <- all, do: {block, [r, g, b]}
      levels = levels(all)
      # Each descriptor says the other light, and the use in the material counts. The first file has one level.
      files = [ktx2({4, 8}, [up <> down], light: 1), ktx2({10, 6}, Enum.map(levels, &elem(&1, 0)), light: 2)]
      for {file, name} <- Enum.zip(files, ["basis a.ktx2", "basis-b.ktx2"]), do: File.write!(TestSetup.out(name), file)
      for model <- [square(files), square([], %{images: [%{uri: "basis%20a.ktx2"}, %{uri: "basis-b.ktx2"}]})] do
        model = model |> Gltf.write("basis.glb") |> Model.load!()
        [%{material: %{textures: %{color: %{image: a}}}}, %{material: %{textures: %{normal: %{image: b}}}}] = model.parts
        assert {a.format, b.format} == {unquote(color), unquote(normal)}
        assert for(i <- [a, b], [{_, row}] = :ets.lookup(Vole, {:card, i.id}), do: row.levels) == [unquote(copies), 4]
        assert Card.read(b) == {10, 6, elem(hd(levels), unquote(bytes))}
        assert World.show([{:model, model}], camera: %{from: {0, 0, 5}, to: {0, 0, 0}, flat: 4}, tone: :none) == :ok
        {120, 90, pixels} = shown = Vole.read()
        # The first row of the file is the top of the square, and the alpha in it does not make the color darker.
        for {y, want} <- [{30, above}, {60, below}], {got, want} <- Enum.zip(:binary.bin_to_list(pixels, 4 * (y * 120 + 60), 3), want), do: assert_in_delta(got, want, 2)
        before = {shown, Card.read(a), Card.read(b)}
        lose()
        assert {Vole.read(), Card.read(a), Card.read(b)} == before
        :ok = Vole.scene(nil)
        Process.delete({World, :main})
        :ok = Model.free(model)
      end
    end
  end

  test "a model with ETC1S for its color and UASTC for its normals", %{all: all} do
    # Its first level is red, as the material needs it: 253, 0, 0. The camera looks from near, so no smaller one counts.
    model = [etc1s("r8g8b8a8_srgb_mip"), ktx2({10, 6}, Enum.map(levels(all), &elem(&1, 0)))] |> square() |> Gltf.write("basis-etc1s.glb") |> Model.load!()
    [%{material: %{textures: %{color: %{image: a}}}}, %{material: %{textures: %{normal: %{image: b}}}}] = model.parts
    assert {a.format, b.format} == {:bc7_srgb, :bc7}
    assert World.show([{:model, model}], camera: %{from: {0, 0, 5}, to: {0, 0, 0}, flat: 1}, tone: :none) == :ok
    {120, 90, pixels} = Vole.read()
    for {got, want} <- Enum.zip(:binary.bin_to_list(pixels, 4 * (45 * 120 + 60), 3), [253, 0, 0]), do: assert_in_delta(got, want, 2)
    :ok = Model.free(model)
  end

  test "a wrong image in a model gives an error with its name", %{all: [{_, block, _, _} | _]} do
    good = ktx2({4, 4}, [block])
    <<head::binary-12, _::32, kind::32, _::64, rest::binary>> = good
    sized = fn w, h -> <<head::binary, 0::32, kind::32, w::little-32, h::little-32, rest::binary>> end
    error = fn bad, max -> with({:error, text} <- [good, bad] |> square() |> Gltf.write("basis-wrong.glb") |> Model.load(max_bytes: max), do: text) end
    for {bad, why} <- [{ktx2({4, 4}, [block], model: 163), "is a broken KTX2 file: its data format descriptor says ETC1S, and it is packed in the way 0"}, {binary_part(good, 0, byte_size(good) - 1), "is a broken KTX2 file: it ends too early"},
          {binary_part(good, 0, 20), "is a broken KTX2 file: it ends too early"}, {sized.(0, 0), "is a broken KTX2 file: it is 0 pixels wide"}, {sized.(4, 0), "is a 1D image"},
          {<<head::binary, 145::little-32, kind::32, 4::little-32, 4::little-32, rest::binary>>, "has the format :bc7, and a KTX2 file of a model has UASTC or ETC1S of Basis"}] do
      text = error.(bad, 1_000_000)
      assert text =~ "images[1] of the model" and text =~ why, text
    end
    # A size counts before a pixel is read: 100 million bytes of BC7, and a third more for the smaller copies.
    assert error.(sized.(10_000, 10_000), 130_000_000) =~ "max_bytes"
    assert error.(sized.(10_000, 10_000), 140_000_000) =~ "level 0 needs 100000000 bytes"
    assert error.(sized.(0xFFFFFFFF, 0xFFFFFFFF), 1_000_000_000) =~ "max_bytes"
  end
end
