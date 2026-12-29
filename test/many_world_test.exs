# This file also runs without mix. `VOLE_KHRONOS` is a folder with the sample files of Khronos, for the test with the foxes.
Process.whereis(ExUnit.Server) || ExUnit.start()
for file <- ["setup", "gltf"], do: Code.require_file("support/#{file}.ex", __DIR__)
Code.require_file("../demo/demo.ex", __DIR__)

# `{:many, model, places}` of `Vole.World`: the pictures against those of single models, and what the shaders leave out against Elixir.
defmodule ManyWorldTest do
  use ExUnit.Case
  alias Vole.{Card, Model, TestSetup, World}
  alias Vole.Test.Gltf
  @moduletag skip: TestSetup.skip()

  defmodule Mover do
    use Vole.Shader
    defgpustruct Push, places: address(f32), by: f32, count: u32
    defshader :compute, all(p :: push(Push)), size: 64 do
      i = global_id().x
      if i < p.count, do: store(p.places[12 * i + 3], p.places[12 * i + 3] + p.by)
    end
  end

  @screen [skip: System.get_env("VOLE_SCREEN") == nil && "needs VOLE_SCREEN, a place for windows"]

  # From the front: a meter is 16 pixels, and {0, 0} is the pixel {64, 32}.
  @front %{from: {0, 0, 5}, to: {0, 0, 0}, flat: 4}
  @sun {:sun, {-1, -2, -1.5}}
  # Nobody knows the box around the places of a buffer, so its images of the shadows cover other places than those of a list, and the edges are not the same to the pixel.
  @bare {:sun, {-1, -2, -1.5}, shadow: false}

  setup do
    test = self()
    :ok = :logger.add_handler(:many_world_test, __MODULE__, %{config: %{to: test}})
    TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: {128, 64}, layer: System.get_env("VOLE_LAYER") == "1")
    on_exit(fn -> :logger.remove_handler(:many_world_test); TestSetup.no_demo() end)
  end
  def log(%{msg: {:string, text}}, %{config: %{to: test}}), do: with(text = IO.chardata_to_string(text), true <- text =~ "Vulkan's test layer", do: send(test, {:layer, text}))
  def log(_, _), do: :ok
  defp close do
    Vole.close()
    refute_received {:layer, _}
  end

  defp color(r, g, b, a \\ 1), do: %{pbrMetallicRoughness: %{baseColorFactor: [r, g, b, a], metallicFactor: 0}}
  defp box(name, material \\ color(0.8, 0.4, 0.2), more \\ %{}), do: %{materials: [material], meshes: [%{primitives: [%{attributes: %{POSITION: 0, NORMAL: 1}, indices: 2, material: 0}]}]} |> Map.merge(more) |> Gltf.box() |> Gltf.write("many-#{name}.glb") |> Model.load!()
  # Two parts: a box, and a small one two meters above it.
  defp tree(name \\ "tree"), do: box(name, color(0.2, 0.8, 0.3), %{scenes: [%{nodes: [0, 1]}], nodes: [%{mesh: 0}, %{mesh: 0, translation: [0, 2, 0], scale: [0.5, 0.5, 0.5]}]})
  # A triangle whose only joint goes up two meters in two seconds.
  defp jumper do
    reals = fn kind, all -> {5126, kind, for(v <- all, into: <<>>, do: <<v::float-little-32>>)} end
    Gltf.new([Gltf.points([{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]), {5121, "VEC4", <<0::96>>}, reals.("VEC4", List.flatten(List.duplicate([1, 0, 0, 0], 3))), reals.("MAT4", [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]),
      reals.("SCALAR", [0, 2]), reals.("VEC3", [0, 0, 0, 0, 2, 0])], %{scenes: [%{nodes: [0, 1]}], nodes: [%{mesh: 0, skin: 0}, %{}], skins: [%{joints: [1], inverseBindMatrices: 3}],
      meshes: [%{primitives: [%{attributes: %{POSITION: 0, JOINTS_0: 1, WEIGHTS_0: 2}}]}], animations: [%{name: "Up", samplers: [%{input: 4, output: 5}], channels: [%{sampler: 0, target: %{node: 1, path: "translation"}}]}]})
    |> Gltf.write("many-jumper.glb") |> Model.load!()
  end

  defp picture(things, camera \\ @front), do: (assert(World.show(things, camera: camera) == :ok); Vole.read())
  # The largest difference of a byte.
  defp far({w, h, a}, {w, h, b}), do: Enum.zip_reduce(:binary.bin_to_list(a), :binary.bin_to_list(b), 0, &max(abs(&1 - &2), &3))
  defp blank, do: picture([])
  defp buffer(places), do: Card.buffer(for(place <- places, into: <<>>, do: for(v <- Tuple.to_list(place), into: <<>>, do: <<v::float-little-32>>)))
  defp field, do: Process.get({World, {:places, :main}}) |> hd()

  # The box around places with a turn is larger than the one around the same single models. With two things far out of view, both worlds have the same box, and so the same images for the shadows.
  defp marks(model), do: for(k <- [-1, 1], do: {:model, model, at: {1000 * k, 20 * k, 1000 * k}})

  # What the last frame left out, from the passes of `World.passes/2`: the numbers of the places in the list of each part.
  defp lists(passes) do
    {:compute, _, opts} = Enum.find(passes, &match?({:compute, _, [_, _, _, {:name, "world sum"}]}, &1))
    {push, words} = {opts[:push], Card.read(hd(opts[:writes]))}
    for k <- 0..(elem(opts[:groups], 0) - 1) do
      <<count::little-32, n::little-32, _::little-32, 0::64>> = binary_part(words, 4 * (push.commands + 5 * k), 20)
      assert count > 0
      for <<i::little-32 <- binary_part(words, 4 * (push.list + push.room * k), 4 * n)>>, do: i
    end
  end
  # The same with no test: a radius under 0 in the table of each part.
  defp all(passes, live, parts) do
    {:compute, _, opts} = Enum.find(passes, &match?({:compute, _, [_, _, _, {:name, "world sum"}]}, &1))
    Enum.reduce(0..(parts - 1), live, fn k, live ->
      at = 16 * (opts[:push].at + 4 + 2 * k) + 12
      <<a::binary-size(^at), r::float-little-32, b::binary>> = live
      assert r > 0
      <<a::binary, -1.0::float-little-32, b::binary>>
    end)
  end

  test "each place looks as a single model there: a list, a buffer, turns, scales, mirrors, and a matrix around all" do
    tree = tree()
    places = [{-2, 0, 0}, {1.5, -1, 0.5, 0.7, 0.5}, {0, 0.5, -3, 2, 0.8}, {3, 1, 0, 4, -0.6}, {-3.2, -1.5, 1, 0.3, 0.3}, {0, 0, 0, 0, 0}, {900, 0, 0}]
    single = fn {x, y, z} -> [at: {x, y, z}]; {x, y, z, turn, scale} -> [at: {x, y, z}, turn: turn, scale: scale] end
    for camera <- [@front, %{from: {3, 4, 9}, to: {0, 0, 0}}] do
      dark = picture([@sun | marks(tree) ++ for(p <- places, do: {:model, tree, single.(p)})], camera)
      assert far(dark, picture([@sun, {:many, tree, places} | marks(tree)], camera)) <= 2
      one = picture([@bare | for(p <- places, do: {:model, tree, single.(p)})], camera)
      assert one not in [dark, blank()]
      whole = {0.8, 0, -0.6, 0, 0, 1, 0, 0, -0.6, 0, -0.8, 0, 0.5, 0.25, 0, 1}
      # The matrix of the group is a mirror, and the places in it. `:model` has no way to say this, so the buffer has the places of the list.
      group = picture([@bare, {:many, tree, places, matrix: whole}], camera)
      rows = for p <- places do
        {x, y, z, turn, k} = if(tuple_size(p) == 3, do: Tuple.insert_at(p, 3, 0) |> Tuple.insert_at(4, 1), else: p)
        {s, c} = {k * :math.sin(turn), k * :math.cos(turn)}
        {{c, 0, s, x, 0, k, 0, y, -s, 0, c, z}, {0.8 * c + 0.6 * s, 0, 0.8 * s - 0.6 * c, 0.8 * x - 0.6 * z + 0.5, 0, k, 0, y + 0.25, -0.6 * c + 0.8 * s, 0, -0.6 * s - 0.8 * c, -0.6 * x - 0.8 * z}}
      end
      assert far(one, picture([@bare, {:many, tree, buffer(Enum.map(rows, &elem(&1, 0)))}], camera)) <= 2
      assert far(group, picture([@bare, {:many, tree, buffer(Enum.map(rows, &elem(&1, 1)))}], camera)) <= 2
      assert far(one, group) > 50
    end
    # Two groups, beside single ones.
    [a, b] = [Enum.take(places, 3), Enum.drop(places, 3)]
    assert far(picture([@sun, {:many, tree, a}, {:model, tree, at: {0, -1, 2}}, {:many, tree, b, at: {0, 0.5, 0}} | marks(tree)]), picture([@sun, {:model, tree, at: {0, -1, 2}}, {:many, tree, a ++ for({x, y, z, t, k} <- Enum.take(b, 3), do: {x, y + 0.5, z, t, k})} | marks(tree)])) <= 2
    assert picture([{:many, tree, []}]) == blank()
    # Without a camera, all places are in view.
    assert far(picture([{:many, tree, Enum.take(places, 2)}], nil), blank()) > 50
    close()
  end

  # A driver can sum in another order, and a group multiplies one matrix more. So a pixel of the fox can be one level away. With `NoContraction` on all sums its pictures were the same too.
  test "with shadows, places with no turn give the bytes of the same single models, also with play:" do
    {tree, ground, jumper} = {tree(), box("ground"), jumper()}
    floor = {:model, ground, matrix: {30, 0, 0, 0, 0, 0.5, 0, 0, 0, 0, 30, 0, 0, -1.5, 0, 1}}
    places = [{-2, 0, 0}, {1.5, -0.5, 0.5}, {0, 0.5, -3}, {3, 1, 0}, {-3, 2, 1}, {20, 0, -9}]
    fox = Path.join(System.get_env("VOLE_KHRONOS", "/none"), "Fox.glb")
    small = %{from: {3, 4, 9}, to: {0, 0, 0}}
    all = [{tree, places, nil, [floor], @front}, {tree, places, nil, [floor], small}, {jumper, places, {"Up", at: 1.5}, [floor], small}, {jumper, places, {"Up", at: 1.5}, [], @front}] ++
      if(File.exists?(fox), do: [{Model.load!(fox), for({x, y, z} <- places, do: {60 * x, 60 * y, 60 * z}), {"Run", at: 0.3}, [{:model, ground, matrix: {900, 0, 0, 0, 0, 1, 0, 0, 0, 0, 900, 0, 0, -31, 0, 1}}], %{from: {150, 220, 460}, to: {0, 40, 0}}}], else: [])
    for {model, places, play, more, camera} <- all do
      [one, many, bare] = for {things, shadow} <- [{for(at <- places, do: {:model, model, at: at, play: play}), true}, {[{:many, model, places, play: play}], true}, {[{:many, model, places, play: play}], false}],
        do: picture([{:sun, {-1, -2, -1.5}, shadow: shadow && [size: 512]} | more ++ things], camera)
      assert far(one, many) <= if(match?({"Run", _}, play), do: 1, else: 0), inspect({play, camera, far(one, many)})
      if more != [], do: assert(far(many, bare) > 30)
    end
    close()
  end

  # A square with a clip "Go" that moves its node, twice: one with a target, tangents and a normal texture, and a glass one that hangs on a joint. `nodes: [3]` is one whose node alone moves.
  defp mover(name, nodes) do
    reals = fn kind, all -> {5126, kind, for(v <- all, into: <<>>, do: <<v::float-little-32>>)} end
    four = fn list -> List.flatten(List.duplicate(list, 4)) end
    square = %{POSITION: 0, NORMAL: 1, TEXCOORD_0: 2}
    Gltf.new([Gltf.points([{-1, -1, 0}, {1, -1, 0}, {1, 1, 0}, {-1, 1, 0}]), reals.("VEC3", four.([0, 0, 1])), reals.("VEC2", [0, 1, 1, 1, 1, 0, 0, 0]), reals.("VEC4", four.([1, 0, 0, 1])), Gltf.indices([0, 1, 2, 0, 2, 3]),
      reals.("VEC3", [0, 0, 0, 1, 0, 0.5, 0, 1, 0, 0, 0, -0.5]), {5121, "VEC4", <<0::128>>}, reals.("VEC4", four.([1, 0, 0, 0])), reals.("MAT4", [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]),
      reals.("SCALAR", [0, 2]), reals.("VEC3", [0, 0, 0, 0.4, 0.6, 0.3]), reals.("SCALAR", [0, 1]), {5121, "SCALAR", Vole.Png.pack(4, :binary.copy(<<190, 100, 210, 255>>, 16))}],
      %{scenes: [%{nodes: nodes}], nodes: [%{mesh: 0}, %{mesh: 1, skin: 0}, %{translation: [0, 0, 0]}, %{mesh: 2}], skins: [%{joints: [2], inverseBindMatrices: 8}],
        materials: [Map.put(color(0.9, 0.3, 0.2), :normalTexture, %{index: 0}), Map.put(color(0.2, 0.4, 0.9, 0.5), :alphaMode, "BLEND"), color(0.7, 0.7, 0.1)], textures: [%{source: 0}], images: [%{bufferView: 12, mimeType: "image/png"}],
        meshes: [%{primitives: [%{attributes: Map.put(square, :TANGENT, 3), indices: 4, material: 0, targets: [%{POSITION: 5}]}]}, %{primitives: [%{attributes: Map.merge(square, %{JOINTS_0: 6, WEIGHTS_0: 7}), indices: 4, material: 1}]}, %{primitives: [%{attributes: square, indices: 4, material: 2}]}],
        animations: [%{name: "Go", samplers: [%{input: 9, output: 10}, %{input: 9, output: 11}], channels: for({node, path, i} <- [{0, "translation", 0}, {0, "weights", 1}, {2, "translation", 0}, {3, "translation", 0}], do: %{sampler: i, target: %{node: node, path: path}})}]})
    |> Gltf.write("many-#{name}.glb")
  end

  test "things of one model share their draws, and each byte is that of a world where each thing has a model of its own" do
    glass = Map.put(color(0.1, 0.9, 0.9, 0.4), :alphaMode, "BLEND")
    tree(); box("glass", glass); box("once")
    mover("mover", [0, 1, 2]); mover("swing", [3])
    # `one` gives the model of a name: always the same one, or a new one from the file. `k` moves all, and `s` is the scale of one tree and one mover.
    things = fn one, k, s ->
      go = &{"Go", at: &1 + k}
      tinted = with(tree <- one.("tree"), do: %{tree | parts: Enum.map(tree.parts, &put_in(&1.material.color, {0.9, 0.1, 0.6, 1.0}))})
      [@sun, {:model, one.("tree"), at: {-3, k, 0}, scale: 0.4}, {:model, one.("mover"), at: {0, 1.2, 1}, scale: 0.5, play: go.(0.3)}, {:model, one.("glass"), at: {-2.6, 0.2, 2}, scale: 0.3}, {:model, one.("tree"), at: {-1.5 + k, 0, -1}, turn: 0.7, scale: 0.4},
        {:model, one.("once"), at: {3, -1.2, k}, turn: 0.4, scale: 0.4}, {:model, one.("tree"), at: {-0.3, -1.2, 0}, turn: 0.4, scale: -0.35}, {:model, tinted, at: {1, -1.4, -2}, scale: 0.3}, {:model, one.("mover"), at: {1.6, 1, 0}, turn: 0.5, scale: 0.6},
        {:model, one.("swing"), at: {2.6, 0, 0}, scale: 0.3}, {:many, one.("mover"), [{-3, -1.5, 0.5}, {-2, -1.5, 0.5}], scale: 0.8, play: go.(0.9)}, {:model, one.("mover"), at: {0.4, 0, 0.5}, scale: s, play: go.(1.4)},
        {:model, one.("tree"), at: {2, 0.3, 0}, scale: s}, {:model, one.("glass"), at: {0.5, 0.3, 3}, turn: 1, scale: 0.4}, {:model, one.("swing"), at: {3.2, 0.7, 0.2}, scale: 0.3, play: go.(1)}, {:model, one.("mover"), at: {-0.6, 0.1, -0.5}, scale: -0.4, play: go.(0.6)},
        {:model, one.("swing"), at: {3.1, -0.4, 0.4}, scale: 0.4, play: go.(0.1)}, {:model, one.("glass"), at: {-0.4, -1, 2.5}, scale: -0.3}]
    end
    load = &Model.load!(TestSetup.out("many-#{&1}.glb"))
    same = Map.new(~w(tree mover glass once swing), &{&1, load.(&1)})
    for camera <- [@front, %{from: {2, 3, 9}, to: {0, 0, 0}, angle: 0.6}] do
      worlds = [&things.(&1, 0, 0.45), &things.(&1, 0.05, 0.4), &things.(&1, 0, -0.45), &Enum.reverse(things.(&1, 0, 0.45))]
      {shared, inputs} = Enum.unzip(for world <- worlds, do: {picture(world.(&same[&1]), camera), Card.input(:main)})
      assert length(Enum.uniq(Enum.take(shared, 3))) == 3
      # New places and moments make no new scene. A thing that becomes a mirror does, because it goes to other draws.
      [a, b, c, _] = inputs
      assert a == b and b != c
      for {world, picture} <- Enum.zip(worlds, shared), do: assert(picture(world.(load), camera) == picture)
      draws = fn things -> with({passes, _} <- World.passes(things, camera: camera), {:render, draws, _} <- List.last(passes), do: for({:draw, _, _, o} <- draws, do: {o[:instances], o[:blend] == :alpha})) end
      # The trees: 3 with two parts, the mirror, and the one with another color. The movers: 3, the mirror and the group, one part of two. The swings: one that stands and two that go. One box.
      # Clear ones have a draw each: 3 of glass, 4 movers and the group.
      all = draws.(hd(worlds).(&same[&1]))
      assert Enum.sort(for {n, false} <- all, do: n) == Enum.sort([nil, 3, 3, 1, 1, 1, 1, 3, 1, 1, 2, 1])
      assert Enum.frequencies(for {n, true} <- all, do: n) == %{nil => 1, 1 => 7}
      assert length(draws.(hd(worlds).(load))) == 5 * 2 + 5 * 2 + 3 + 1 + 3
    end
    close()
  end

  # A camera as six planes `{x, y, z, d}` that point inside. The window is two times as wide as it is high.
  defp planes(%{from: {a, b, c}, to: {d, e, f}} = camera) do
    one = fn v -> with(k <- :math.sqrt(Enum.sum(for(x <- v, do: x * x))), do: Enum.map(v, &(&1 / k))) end
    cross = fn [a, b, c], [d, e, f] -> [b * f - c * e, c * d - a * f, a * e - b * d] end
    ahead = one.([d - a, e - b, f - c])
    right = one.(cross.(ahead, [0, 1, 0]))
    up = cross.(right, ahead)
    mix = fn u, s, v, t -> Enum.zip_with(u, v, &(s * &1 + t * &2)) end
    through = fn n, at -> {n, -(Enum.zip_with(n, at, &*/2) |> Enum.sum())} end
    eye = [a, b, c]
    case camera do
      %{flat: high} -> for({side, half} <- [{right, high}, {up, high / 2}], k <- [1, -1], do: through.(mix.(side, k, side, 0), mix.(eye, 1, side, -k * half)))
      %{angle: angle} ->
        t = :math.tan(angle / 2)
        [through.(ahead, mix.(eye, 1, ahead, 0.01)) | for({side, t} <- [{right, 2 * t}, {up, t}], k <- [1, -1], do: through.(one.(mix.(ahead, t, side, k)), eye))]
    end
  end

  test "10,000 boxes: the same bytes with and without the test against the view, and the lists are those of Elixir" do
    tree = tree()
    :rand.seed(:exsss, {1, 2, 3})
    places = for _ <- 1..10_000, do: {200 * :rand.uniform() - 100, 6 * :rand.uniform() - 3, 200 * :rand.uniform() - 100, 7 * :rand.uniform(), 0.3 + :rand.uniform()}
    counts = for camera <- [%{from: {0, 12, 110}, to: {0, 0, 0}, angle: 0.8}, %{from: {30, 40, 50}, to: {5, 0, -5}, flat: 60}, %{from: {80, 2, 80}, to: {130, 1, 125}, angle: 0.5}] do
      {passes, live} = World.passes([@sun, {:many, tree, places}], camera: camera)
      :ok = Vole.scene(passes, live: live)
      picture = Vole.read()
      lists = lists(passes)
      planes = planes(camera)
      # The balls around the two boxes: the place of the middle over the ground, and half the diagonal.
      seen = for {up, r} <- [{0, :math.sqrt(3)}, {2, :math.sqrt(0.75)}] do
        for {{x, y, z, _, k}, i} <- Enum.with_index(places), Enum.all?(planes, fn {[a, b, c], d} -> a * x + b * (y + up * k) + c * z + d >= -r * k end), do: i
      end
      assert lists == seen
      :ok = Card.live(all(passes, live, 2))
      assert Vole.read() == picture
      assert lists(passes) == List.duplicate(Enum.to_list(0..9999), 2)
      assert picture != blank()
      Enum.map(lists, &length/1)
    end
    assert [[a, _], [b, _], [c, _]] = counts
    assert a in 1000..9999 and b in 200..9000 and c in 1..100
    close()
  end

  test "the same list goes to the card one time, one that fits makes no new scene, and the room grows and goes" do
    tree = tree()
    :ok = World.show([{:model, tree}], camera: @front)
    count = Card.stats().buffers
    places = for i <- 1..200, do: {4 * (rem(i, 3) - 1), 0, -i}
    first = picture([{:many, tree, places}])
    assert Card.stats().buffers == count + 2
    input = Card.input(:main)
    # With zeros in its buffer, the same list with another camera shows nothing, so nobody sent it again.
    :ok = Card.write(field().buffer, <<0::size(48 * 200)-unit(8)>>)
    assert picture([{:many, tree, places}], %{@front | flat: 5}) == blank_now()
    assert picture([{:many, tree, places, at: {1, 0, 0}}]) == blank_now()
    # One place is other, then the old ones, fewer, none, and more in the same room.
    other = picture([{:many, tree, List.replace_at(places, 0, {2, 0, 1})}])
    assert other != first
    assert picture([{:many, tree, places}]) == first
    assert picture([{:many, tree, Enum.take(places, 2)}]) not in [first, other]
    assert picture([{:many, tree, []}]) == blank_now()
    assert far(picture([{:many, tree, places ++ for(i <- 1..56, do: {0, 0, -300 - i})}]), first) == 0
    assert Card.input(:main) == input
    assert Card.stats().buffers == count + 2
    # A mirror needs both sides, and more places need more room, here over 1 MB.
    mirror = picture([{:many, tree, [{0, 0, 0, 0, -1} | places]}])
    assert mirror not in [first, blank_now()]
    assert picture([{:many, tree, places ++ for(i <- 1..30_000, do: {0, 0, -300 - i})}]) == first
    assert field().room == 32_768
    assert Card.stats().buffers == count + 2
    # A mistake leaves all as it was, also in the middle of a list that changed.
    assert_raise ArgumentError, ~r/The place 1, counted from 0, is \{1, 2\}/, fn -> World.show([{:many, tree, [{0, 0, 0}, {1, 2}]}], camera: @front) end
    assert_raise ArgumentError, ~r/camera:/, fn -> World.show([{:many, tree, [{0, 0, 0}]}], camera: 5) end
    assert Vole.read() == first
    assert Card.stats().buffers == count + 2
    # `passes/2` has its own.
    {passes, live} = World.passes([{:many, tree, places}], camera: @front)
    {_, other} = World.passes([{:many, tree, tl(places)}], camera: @front)
    assert Card.stats().buffers == count + 4
    assert Vole.read() == first
    :ok = Vole.scene(passes, live: live)
    now = Vole.read()
    :ok = Card.live(other)
    assert Vole.read() == now
    # A scene keeps what its program gave back.
    World.passes([])
    assert Card.stats().buffers == count + 4
    assert picture([{:model, tree}]) != first
    assert Card.stats().buffers == count
    close()
  end
  # The background alone, with no new scene.
  test "a short list after a very long one, also of a model with many parts, takes little memory" do
    [solid, used] = [box("solid"), fn -> Card.stats().used end]
    city = %{solid | parts: List.duplicate(hd(solid.parts), 100)}
    few = picture([@sun, {:many, city, [{0, 0, 0}]}])
    least = used.()
    :ok = World.show([{:many, solid, for(i <- 1..20_000, do: {i, 0, 0})}], camera: @front)
    assert picture([@sun, {:many, city, [{0, 0, 0}]}]) == few
    assert used.() == least
    # The room stays for a list that is a little shorter.
    for {n, room} <- [{1000, 1024}, {300, 1024}, {200, 1024}, {0, 1024}, {5000, 8192}, {2000, 8192}, {1000, 1024}] do
      :ok = World.show([{:many, solid, for(i <- 1..n//1, do: {i, 0, 0})}], camera: @front)
      assert field().room == room
    end
    close()
  end

  defp blank_now, do: {128, 64, String.duplicate(<<0, 0, 0, 255>>, 128 * 64)}

  test "an own shader changes the places, and numbers that are none show nothing" do
    tree = tree()
    row = fn x -> {1, 0, 0, x, 0, 1, 0, 0, 0, 0, 1, 0} end
    places = buffer([row.(0), row.(3)])
    things = [@sun, {:many, tree, places}]
    before = picture(things)
    assert far(before, picture([@sun, {:many, tree, [{0, 0, 0}, {3, 0, 0}]}])) <= 1
    :ok = Card.run([{:compute, Mover.all(), groups: {1, 1, 1}, push: %Mover.Push{places: places, by: -1.0, count: 2}, writes: [places]}])
    assert far(picture(things), picture([@sun, {:many, tree, [{-1, 0, 0}, {2, 0, 0}]}])) <= 1
    # In the frame, before the passes of the world.
    {passes, live} = World.passes(things, camera: @front)
    :ok = Vole.scene([{:compute, Mover.all(), groups: {1, 1, 1}, push: %Mover.Push{places: places, by: 0.0, count: 2}, writes: [places]} | passes], live: live)
    assert Vole.read() == picture(things)
    # NaN, endless and huge numbers in each place of the rows. The others still show.
    bad = for v <- [<<0, 0, 0xC0, 0x7F>>, <<0, 0, 0x80, 0x7F>>, <<0, 0, 0x80, 0xFF>>, <<3.0e38::float-little-32>>, <<-1.0e36::float-little-32>>, <<1.0e19::float-little-32>>], k <- 0..11, into: <<>> do
      {:binary.copy(<<0::32>>, k), :binary.copy(<<0::32>>, 11 - k)} |> then(fn {a, b} -> a <> v <> b end)
    end
    all = bad <> Card.read(places) <> bad <> :binary.copy(<<0, 0, 0xC0, 0x7F>>, 1200)
    for camera <- [@front, %{from: {3, 4, 9}, to: {0, 0, 0}}] do
      {passes, live} = World.passes([@sun, {:many, tree, Card.buffer(all)}], camera: camera)
      :ok = Vole.scene(passes, live: live)
      assert {_, _, _} = Vole.read()
      for list <- lists(passes), do: assert(72 in list and 73 in list and Enum.max(list) < 146)
    end
    random = for _ <- 1..5000, into: <<>>, do: :crypto.strong_rand_bytes(48)
    for flat <- [%{}, %{flat: 1.0e20}, %{flat: 0.001}], do: assert({_, _, _} = picture([{:sun, {-1, -2, -1.5}, shadow: [size: 256]}, {:many, tree, Card.buffer(random)}], Map.merge(%{from: {3, 4, 9}, to: {0, 0, 0}}, flat)))
    close()
  end

  test "glass in the order of the list, behind all that is solid, also with two sides" do
    for sided <- [false, true] do
      glass = box("glass-#{sided}", Map.merge(color(0.9, 0.2, 0.1, 0.5), %{alphaMode: "BLEND", doubleSided: sided}))
      tree = tree()
      places = [{-1, 0, -4, 0, 1}, {0, 0.5, 0, 0.6, 1}, {1, 0, 3, 0, 1}]
      one = picture([@sun, {:model, tree, at: {0, 0, -2}} | for({x, y, z, turn, _} <- places, do: {:model, glass, at: {x, y, z}, turn: turn})])
      many = picture([@sun, {:many, glass, places}, {:model, tree, at: {0, 0, -2}}])
      # With two sides, the back sides of all places come before all front sides.
      if sided, do: assert(many != blank()), else: assert(far(one, many) <= 2)
      assert picture([@sun, {:many, glass, Enum.reverse(places)}, {:model, tree, at: {0, 0, -2}}]) != many
    end
    close()
  end

  test "play: gives all places the same pose, and no clip leaves the view" do
    jumper = jumper()
    places = [{-2, -4, 0}, {1, -1, 0, 0.5, 1.5}, {2, 0, 0, 0, -1}]
    single = fn play -> for({x, y, z, turn, k} <- [{-2, -4, 0, 0, 1}, {1, -1, 0, 0.5, 1.5}, {2, 0, 0, 0, -1}], do: {:model, jumper, at: {x, y, z}, turn: turn, scale: k, play: play}) end
    # The first one is under the view at rest, and comes into it.
    for play <- [nil, {"Up", at: 0}, {"Up", at: 2}, {"Up", at: 1.5}], do: assert(far(picture([@sun | marks(jumper) ++ single.(play)]), picture([@sun, {:many, jumper, places, play: play} | marks(jumper)])) <= 2)
    assert picture([{:many, jumper, places, play: {"Up", at: 2}}]) != picture([{:many, jumper, places, play: {"Up", at: 0}}])
    assert Card.stats().buffers == 3
    :ok = World.show([@sun, {:many, jumper, places, play: "Up"}], camera: @front)
    first = Vole.read()
    Process.sleep(300)
    assert Vole.read() != first
    fox = Path.join(System.get_env("VOLE_KHRONOS", "/none"), "Fox.glb")
    if File.exists?(fox) do
      fox = Model.load!(fox)
      camera = %{from: {150, 120, 260}, to: {0, 40, 0}}
      one = picture([@sun | marks(fox)] ++ [{:model, fox, play: {"Run", at: 0.3}}, {:model, fox, at: {90, 0, 0}, turn: 1, scale: 0.7, play: {"Run", at: 0.3}}], camera)
      assert far(one, picture([@sun, {:many, fox, [{0, 0, 0}, {90, 0, 0, 1, 0.7}], play: {"Run", at: 0.3}} | marks(fox)], camera)) <= 3
    end
    close()
  end

  defp until(check), do: check.() || (Process.sleep(2); until(check))
  defp lost?(device), do: with(st <- :sys.get_state(Vole), do: st.card != nil and st.card.making == 0 and st.screen.id != device)
  defp lose do
    st = :sys.get_state(Vole)
    send(Vole, {:frame, :stopped, st.id, :VK_ERROR_DEVICE_LOST})
    until(fn -> lost?(st.screen.id) end)
  end

  # The card is lost right behind the next call of this kind.
  defp lose_behind(kind) do
    id = :sys.get_state(Vole).id
    lose = fn once, event, _ ->
      call = with({:in, {:"$gen_call", _, {_, _, inner}}} <- event, do: with({:card_ask, inner} <- inner, do: inner))
      if(is_tuple(call) and elem(call, 0) == kind, do: (send(Vole, {:frame, :stopped, id, :VK_ERROR_DEVICE_LOST}); :done), else: once)
    end
    :ok = :sys.install(Vole, {lose, nil})
  end

  test "a lost card: the last places are there again, and no message about the buffers" do
    tree = tree()
    places = [{2, 0, 0} | for(i <- 1..50, do: {4 * (rem(i, 3) - 1), 0, -i})]
    first = picture([{:many, tree, places}])
    lose()
    assert Vole.read() == first
    other = picture([{:many, tree, tl(places)}])
    assert other != first
    lose()
    assert Vole.read() == other
    assert picture([{:many, tree, places}]) == first
    refute_received {:vole, {:reset, _}}
    close()
  end

  test "a card that goes while a list is on its way: the call says so or not, and the next one shows the list" do
    tree = tree()
    places = [{2, 0, 0} | for(i <- 1..50, do: {4 * (rem(i, 3) - 1), 0, -i})]
    first = picture([{:many, tree, places}])
    count = Card.stats().buffers
    # The message of the loss comes right behind the call that writes the places into the buffer from before, then behind the one with a new scene for more places.
    for {kind, list} <- [write: tl(places), scene: places ++ for(i <- 1..300, do: {0, 0, -300 - i})] do
      device = :sys.get_state(Vole).screen.id
      lose_behind(kind)
      assert World.show([{:many, tree, list}], camera: @front) in [:ok, {:error, :new_card}]
      until(fn -> lost?(device) end)
      assert picture([{:many, tree, places}]) == first
      assert Card.stats().buffers == count
    end
    close()
  end

  test "the end of the process that shows it, a model or a buffer that goes, and a new Vole" do
    [tree, solid] = [tree(), box("solid")]
    before = picture([{:model, solid}])
    count = Card.stats().buffers
    Vole.scene(nil)
    task = Task.async(fn -> World.show([{:many, Model.load!(TestSetup.out("many-tree.glb")), [{0, 0, 0}]}, {:many, tree, [{1, 0, 0}]}], camera: @front); {Vole.read() != before, Card.stats().buffers} end)
    assert Task.await(task) == {true, count + 4}
    until(fn -> Card.stats().buffers == count end)
    assert {_, _, _} = Vole.read()
    places = buffer([{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0}])
    things = [{:many, tree, [{0, 0, 0}]}, {:many, solid, places, at: {2, 0, 0}}]
    picture = picture(things)
    :ok = Model.free(tree)
    :ok = Card.free(places)
    assert Vole.read() == picture
    assert World.show(things, camera: %{@front | flat: 6}) == :ok
    assert Vole.read() != picture
    for things <- [tl(things), Enum.take(things, 1) ++ [{:model, solid}]], do: assert_raise(ArgumentError, ~r/is free already/, fn -> World.show(things, camera: @front) end)
    assert {_, _, _} = Vole.read()
    # The same list in a program that opened Vole again.
    list = [{0, 0, 0}, {1, 0, 0}]
    first = picture([{:many, box("again"), list}])
    Vole.close()
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: {128, 64}, layer: System.get_env("VOLE_LAYER") == "1")
    assert picture([{:many, box("again"), list}]) == first
    close()
  end

  @tag @screen
  test "two windows of one process, each with its own places, and one that closes and opens again" do
    :ok = Vole.close()
    {:ok, _} = Vole.open(supervisor: Demo, size: {128, 64}, layer: System.get_env("VOLE_LAYER") == "1")
    {:ok, :two, _} = Vole.window(:two, size: {128, 64})
    [tree, solid] = [tree(), box("solid")]
    count = Card.stats().buffers
    shown = fn window, model, places -> :ok = World.show([@sun, {:many, model, places}], camera: @front, window: window); Vole.read(window: window) end
    [one, two] = [[{0, 0, 0}, {2, 0, 0, 0.5, 0.7}], [{-2, 0, 0}, {-1, 1, -2}, {3, 0, 0}]]
    [a, b] = [shown.(:main, tree, one), shown.(:two, solid, two)]
    assert a != b and Vole.read() == a
    # Two buffers for each window: the places, and those in view.
    assert Card.stats().buffers == count + 4
    # New places in one window change nothing in the other, also with the same list in both.
    assert shown.(:two, tree, one) == a
    assert shown.(:two, tree, tl(one)) != a
    assert Vole.read() == a
    assert shown.(:two, solid, two) == b
    :ok = Vole.close(:two)
    assert Vole.read() == a
    # The next new scene gives back what the closed window had.
    assert shown.(:main, solid, two) == b
    assert Card.stats().buffers == count + 2
    assert shown.(:main, tree, one) == a
    # The same list again in a new window with the old name.
    {:ok, :two, _} = Vole.window(:two, size: {128, 64})
    assert shown.(:two, solid, two) == b
    assert Vole.read() == a
    assert Card.stats().buffers == count + 4
    close()
  end

  test "each mistake has a sentence" do
    tree = tree()
    # At one place it is far below the limit.
    large = %{tree | parts: Enum.map(tree.parts, &%{&1 | count: 1_500_000})}
    for {text, thing} <- [
          {"The place 2, counted from 0, is {1, 2, :a}", {:many, tree, [{0, 0, 0}, {0, 0, 0, 0, 1}, {1, 2, :a}]}}, {"The place 0, counted from 0, is {1.0e31, 0, 0}", {:many, tree, [{1.0e31, 0, 0}]}},
          {"The place 1, counted from 0, is nil", {:many, tree, [{1, 1, 1}, nil]}}, {"its last part is not []", {:many, tree, [{1, 1, 1} | 5]}}, {"are a list of {x, y, z}", {:many, tree, %{}}},
          {"a model is one of Vole.Model.load/2", {:many, 5, []}}, {"no whole number of places", {:many, tree, Card.buffer(50)}}, {"unknown keys [:blur]", {:many, tree, [], blur: 5}},
          {"this model has no clip \"Run\"", {:many, tree, [], play: "Run"}}, {"too large or too far away", {:many, tree, [{0, 0, 0, 0, 1.0e20}], scale: 1.0e20}}, {"at most 268435456 corners", {:many, large, List.duplicate({0, 0, 0}, 100)}},
          {"needs camera:", {:many, tree, Card.buffer(48)}}] do
      assert_raise ArgumentError, ~r/#{Regex.escape(text)}/, fn -> World.show([thing]) end
    end
    close()
  end
end
