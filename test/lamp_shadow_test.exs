# The shadows of the lamps of `Vole.World`: pictures in a room against rays that Elixir sends from each pixel to a wall and from there to the lamp. This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
for file <- ["setup", "gltf"], do: Code.require_file("support/#{file}.ex", __DIR__)
Code.require_file("../demo/demo.ex", __DIR__)

defmodule LampShadowTest do
  use ExUnit.Case
  alias Vole.{Card, Model, TestSetup, World}
  alias Vole.Test.Gltf
  @moduletag skip: TestSetup.skip()

  @width 160
  @height 120
  @dark {:sky, {"000000", "000000"}}
  # Half of the room, whose middle is {0, 0, 0}.
  @room {2.5, 1.5, 2}
  @lamp {0.3, 0.2, -0.25}
  @ways [{1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}, {0, 0, 1}, {0, 0, -1}]
  # `{middle, half of the side}`: one between the lamp and each wall, and two whose shadows go over a seam and a corner of the cube.
  @boxes [{{1.1, 0.3, -0.2}, 0.15}, {{-0.6, 0.1, -0.4}, 0.2}, {{0.4, 0.75, -0.3}, 0.12}, {{0.2, -0.6, -0.1}, 0.2}, {{0.35, 0.3, 0.6}, 0.15}, {{0.2, 0.25, -0.95}, 0.15}, {{0.9, -0.5, -0.3}, 0.12}, {{-0.4, 0.8, 0.45}, 0.1}]

  setup do
    test = self()
    :ok = :logger.add_handler(:lamp_shadow_test, __MODULE__, %{config: %{to: test}})
    TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: {@width, @height}, layer: System.get_env("VOLE_LAYER") == "1")
    on_exit(fn -> :logger.remove_handler(:lamp_shadow_test); TestSetup.no_demo() end)
  end
  def log(%{msg: {:string, text}}, %{config: %{to: test}}), do: with(text = IO.chardata_to_string(text), true <- text =~ "Vulkan's test layer", do: send(test, {:layer, text}))
  def log(_, _), do: :ok
  defp close do
    Vole.close()
    refute_received {:layer, _}
  end

  defp model(name, shape, material \\ %{}, more \\ %{}) do
    material = Map.merge(%{pbrMetallicRoughness: %{baseColorFactor: [0.8, 0.8, 0.8, 1], metallicFactor: 0}}, material)
    %{materials: [material], meshes: [%{primitives: [%{attributes: %{POSITION: 0, NORMAL: 1}, indices: 2, material: 0}]}]} |> Map.merge(more) |> shape.() |> Gltf.write("lamp-shadow-#{name}.glb") |> Model.load!()
  end
  defp box, do: model("box", &Gltf.box/1)
  defp room(half \\ @room), do: {:model, model("room", &Gltf.box/1, %{doubleSided: true}), matrix: long(half)}
  defp long({a, b, c}, {x, y, z} \\ {0, 0, 0}), do: {a, 0, 0, 0, 0, b, 0, 0, 0, 0, c, 0, x, y, z, 1}
  defp all(box, boxes \\ @boxes), do: for({at, half} <- boxes, do: {:model, box, at: at, scale: half})
  # From the middle of the room to a wall. Its whole angle is 90 degrees, so the wall on the side of the lamp is not whole.
  defp to({x, y, z}), do: %{from: {-0.01 * x, -0.01 * y, -0.01 * z}, to: {x, y, z}, angle: 1.9}
  defp picture(things, camera, opts \\ []), do: (assert(World.show(things, [camera: camera, tone: :none, samples: 1] ++ opts) == :ok); Vole.read())
  defp greens({_, _, pixels}), do: for(<<_, g, _, _ <- pixels>>, do: g)
  defp images, do: Card.stats().images

  # ---- What geometry says

  defp add({a, b, c}, k, {d, e, f}), do: {a + k * d, b + k * e, c + k * f}
  defp dot({a, b, c}, {d, e, f}), do: a * d + b * e + c * f
  defp cross({a, b, c}, {d, e, f}), do: {b * f - c * e, c * d - a * f, a * e - b * d}
  defp one(v), do: add({0, 0, 0}, 1 / :math.sqrt(dot(v, v)), v)
  # `{from, way}` of the ray through the middle of the pixel `i`.
  defp ray(%{from: from, to: to, angle: angle}, i) do
    ahead = one(add(to, -1, from))
    right = if(abs(elem(ahead, 1)) > 0.999999, do: {1, 0, 0}, else: one(cross(ahead, {0, 1, 0})))
    {u, v, t} = {(2 * rem(i, @width) + 1 - @width) / @height, (@height - 2 * div(i, @width) - 1) / @height, :math.tan(angle / 2)}
    {from, ahead |> add(u * t, right) |> add(v * t, cross(right, ahead))}
  end
  # Where the ray is in the box: `{in, out}`, in lengths of `way`.
  defp through({a, b, c}, {d, e, f}, {x, y, z}, {h, i, j}) do
    for {from, way, middle, half} <- [{a, d, x, h}, {b, e, y, i}, {c, f, z, j}], reduce: {-1.0e9, 1.0e9} do
      {near, far} when abs(way) < 1.0e-12 -> if(abs(from - middle) < half, do: {near, far}, else: {1, 0})
      {near, far} -> with({s, t} <- {(middle - half - from) / way, (middle + half - from) / way}, do: {max(near, min(s, t)), min(far, max(s, t))})
    end
  end
  defp blocked?(from, to, boxes), do: Enum.any?(boxes, fn {at, h} -> with({near, far} <- through(from, add(to, -1, from), at, {h, h, h}), do: near < far and far > 0 and near < 1) end)
  # The place on the wall of the room behind the pixel, or nil when a box is in front of it. The camera is in the room.
  defp wall(camera, i, boxes, half \\ @room) do
    {from, way} = ray(camera, i)
    {_, out} = through(from, way, {0, 0, 0}, half)
    place = add(from, out, way)
    if(blocked?(from, place, boxes), do: nil, else: place)
  end
  # How far a place on a wall is from the next wall.
  defp edge({x, y, z}, {a, b, c} \\ @room), do: [a - abs(x), b - abs(y), c - abs(z)] |> Enum.sort() |> Enum.at(1)
  # The size of a pixel of the shadow there, with the two directions of the image. `cone` is `{way, angle}`, or nil for the side of a cube.
  defp pixel(place, lamp, size, cone \\ nil) do
    {x, y, z} = q = add(place, -1, lamp)
    {way, angle} = cone || {with(far <- Enum.max([abs(x), abs(y), abs(z)]), do: cond do abs(x) == far -> {x, 0, 0}; abs(y) == far -> {0, y, 0}; true -> {0, 0, z} end), :math.pi() / 2}
    right = if(abs(elem(one(way), 1)) > 0.999999, do: {1, 0, 0}, else: one(cross(way, {0, 1, 0})))
    {2 * :math.tan(angle / 2) * dot(q, one(way)) / (size - 16), right, cross(one(way), right)}
  end
  # `:lit` or `:dark`, or nil when that is not the same everywhere up to so many pixels from the place in the image of the lamp.
  defp said(place, lamp, boxes, {pixel, right, up}, most) do
    case Enum.uniq(for({s, t} <- [{0, 0}, {1, 0}, {-1, 0}, {0, 1}, {0, -1}, {0.7, 0.7}, {-0.7, 0.7}, {0.7, -0.7}, {-0.7, -0.7}], do: blocked?(place |> add(s * most * pixel, right) |> add(t * most * pixel, up), lamp, boxes))) do
      [true] -> :dark
      [false] -> :lit
      _ -> nil
    end
  end
  # The pixels of the walls that are not as geometry says, and how many it says of each kind. `most` pixels of the image from an edge, a place is on its side of the middle. Five pixels away it has no light, or all of it.
  # Beside another wall the thin line of `guides/limits.md` can be, so these places do not count.
  defp wrong(picture, whole, camera, lamp, boxes, size, cone \\ nil, most \\ 2) do
    for {{g, all}, i} <- greens(picture) |> Enum.zip(greens(whole)) |> Enum.with_index(), all > 40, place = wall(camera, i, boxes), pixel = pixel(place, lamp, size, cone), edge(place) > 5 * elem(pixel, 0), reduce: {[], 0, 0} do
      {wrong, lit, dark} ->
        said = said(place, lamp, boxes, pixel, most)
        # Half of the light is 0.73 of the byte.
        bad = (said == :lit and g < 0.7 * all) or (said == :dark and g > 0.76 * all) or
          (said != nil and g not in if(said == :lit, do: (all - 1)..(all + 1), else: 0..1) and said(place, lamp, boxes, pixel, 5) != nil)
        {if(bad, do: [{rem(i, @width), div(i, @width), said, g, all} | wrong], else: wrong), lit + if(said == :lit, do: 1, else: 0), dark + if(said == :dark, do: 1, else: 0)}
    end
  end

  test "the shadows in a room have their edges where geometry says, on all six sides, over the seams, and in cones" do
    {box, room} = {box(), room()}
    for way <- @ways, camera = to(way), size <- [128, 512] do
      show = fn shadow -> picture([@dark, room, {:lamp, @lamp, light: 3, shadow: shadow} | all(box)], camera) end
      {wrong, lit, dark} = wrong(show.([size: size]), show.(false), camera, @lamp, @boxes, size)
      assert wrong == [], inspect({way, size, length(wrong), Enum.take(wrong, 9)})
      assert lit > 2000 and dark > 200, inspect({way, lit, dark})
    end
    # Cones along each way, askew ones, and one as wide as an image goes.
    for {way, angle, look} <- for(way <- @ways, do: {way, 1.4, way}) ++ [{{1, -0.5, 0.3}, 1.2, {1, 0, 0}}, {{0.2, -1, -0.6}, 2.4, {0, -1, 0}}, {{-2, 0.7, -2}, 1.6, {-1, 0, 0}}], camera = to(look) do
      show = fn shadow -> picture([@dark, room, {:lamp, @lamp, light: 5, toward: way, angle: angle, shadow: shadow} | all(box)], camera) end
      {wrong, lit, dark} = wrong(show.([size: 256]), show.(false), camera, @lamp, @boxes, 256, {way, angle})
      assert wrong == [], inspect({way, angle, length(wrong), Enum.take(wrong, 9)})
      assert lit > 500 and dark > 50, inspect({way, lit, dark})
    end
    close()
  end

  test "a closed box with a lamp in it leaves the world outside dark" do
    {box, ball} = {box(), model("ball", &Gltf.ball(16, &1))}
    things = [@dark, {:model, box, matrix: long({9, 0.1, 9}, {0, -1.1, 0})}, {:model, ball, at: {2.2, 0, 0.4}}, {:model, box, at: {-2, 0, -1.5}, scale: 0.7}, {:model, ball, at: {0, 2.4, 0}}]
    # The walls are six boxes, a tenth of a meter thick.
    walls = for {x, y, z} <- @ways, do: {:model, box, matrix: long({if(x == 0, do: 1, else: 0.05), if(y == 0, do: 1, else: 0.05), if(z == 0, do: 1, else: 0.05)}, {0.95 * x, 0.95 * y, 0.95 * z})}
    # Also with a very long reach.
    for reach <- [1.0e6, 1.0e15], opts <- [[], [toward: {1, -1, 0.5}, angle: 2.2]] do
      assert [{:lamp, {0, 0, 0}, [light: 20, reach: reach, shadow: true] ++ opts}, {:model, box, scale: 0.9} | things] |> picture(%{from: {4, 5, 6}, to: {0, 0, 0}}) |> greens() |> Enum.max() == 0
    end
    for lamp <- [{0, 0, 0}, {0.7, -0.6, 0.8}], opts <- [[], [toward: {1, -1, 0.5}, angle: 2.2]], from <- [{4, 5, 6}, {-6, 1, 5}, {1, 4, -7}], camera = %{from: from, to: {0, 0, 0}} do
      show = fn shadow, more -> picture([{:lamp, lamp, [light: 20, shadow: shadow] ++ opts} | things] ++ more, camera) |> greens() end
      assert Enum.max(show.(false, walls)) > 100
      assert Enum.max(show.(true, walls)) == 0, inspect({lamp, opts, from})
      # One box with no thickness that floats over the ground.
      assert Enum.max(show.(true, [{:model, box, scale: 0.9}])) == 0, inspect({lamp, opts, from})
    end
    # Lamps at round numbers, four in each picture: there an edge of the box goes exactly through the middle of pixels. A real card had holes of one pixel there.
    :rand.seed(:exsss, {1, 2, 3})
    lamps = for(x <- -8..8, y <- -8..8, z <- -8..8, do: {x / 10, y / 10, z / 10}) |> Enum.shuffle() |> Enum.take(160) |> Enum.chunk_every(4)
    for four <- lamps, reach <- [5, 80], from <- [{4, 5, 6}, {-6, 1, 5}] do
      things = [@dark, {:model, box, matrix: long({9, 0.1, 9}, {0, -1.1, 0})}, {:model, box, scale: 0.9}] ++ for(at <- four, do: {:lamp, at, light: 80, reach: reach, shadow: true})
      assert things |> picture(%{from: from, to: {0, 0, 0}, angle: 0.8}) |> greens() |> Enum.max() == 0, inspect({four, reach, from})
    end
    close()
  end

  test "a bare room, a floor and a ball have no dots, and no line at the seams of the cube" do
    room = room()
    balls = for n <- [6, 16, 48], do: model("ball-#{n}", &Gltf.ball(n, &1))
    for lamp <- [{0, 0, 0}, @lamp, {-1.7, 1.3, 1.1}, {2.3, -1.4, -1.9}], way <- @ways, camera = to(way), size <- [128, 512] do
      [a, b] = for shadow <- [false, [size: size]], do: greens(picture([@dark, room, {:lamp, lamp, light: 2, shadow: shadow}], camera))
      wrong = for {{g, h}, i} <- Enum.with_index(Enum.zip(a, b)), abs(g - h) > 1, place = wall(camera, i, []), edge(place) > 3 * elem(pixel(place, lamp, size), 0), do: {rem(i, @width), div(i, @width), g, h}
      assert wrong == [], inspect({lamp, way, size, length(wrong), Enum.take(wrong, 9)})
    end
    for ball <- balls, lamp <- [{1.5, 0, 0}, {2, 2, 2}, {-1, 5, 3}, {0, 0, 30}], from <- [{4, 1, 2}, {-1, 3, 4}], opts <- [[], [toward: add({0, 0, 0}, -1, lamp), angle: 2.0]] do
      [a, b] = for shadow <- [false, true], do: greens(picture([@dark, {:model, ball}, {:lamp, lamp, [light: 3 * dot(lamp, lamp) / 4, shadow: shadow] ++ opts}], %{from: from, to: {0, 0, 0}}))
      assert Enum.zip_reduce(a, b, 0, &max(abs(&1 - &2), &3)) <= 1, inspect({lamp, from, opts})
    end
    close()
  end

  test "a lamp that moves makes no new scene, and one more shadow does" do
    {box, room, camera, count} = {box(), room(), to({0, 0, -1}), images()}
    things = [@dark, room | all(box)]
    show = fn lamps -> {picture(lamps ++ things, camera), Card.input(:main)} end
    lamp = fn at, opts -> {:lamp, at, [shadow: [size: 128]] ++ opts} end
    {first, input} = show.([lamp.(@lamp, [])])
    assert images() == count + 6
    for {at, opts} <- [{{0.4, 0.2, -0.25}, []}, {@lamp, [color: "ff8000"]}, {@lamp, [light: 0.3]}, {@lamp, [reach: 1.9]}] do
      {picture, same} = show.([lamp.(at, opts)])
      assert same == input and picture != first
    end
    assert show.([lamp.(@lamp, [])]) == {first, input}
    # Another lamp with no shadow is no new scene, in each order of the list.
    assert {_, ^input} = show.([{:lamp, {1, 1, 1}}, lamp.(@lamp, [])])
    # One image for a cone, six for a wide one, and none in the end.
    for {opts, more} <- [{[toward: {0, 0, -1}], 1}, {[toward: {0, 0, -1}, angle: 2.4], 1}, {[toward: {0, 0, -1}, angle: 2.5], 6}, {[shadow: false], 0}, {[shadow: true], 6}, {[shadow: []], 6}] do
      show.([{:lamp, @lamp, Keyword.merge([shadow: [size: 128]], opts)}])
      assert images() == count + more
    end
    # A world with nothing to throw a shadow has no image.
    World.show([lamp.(@lamp, [])], camera: camera)
    assert images() == count
    names = fn things -> with({passes, _} <- World.passes(things, camera: camera), do: for({_, _, o} <- passes, do: o[:name])) end
    assert names.([{:lamp, @lamp}, {:lamp, {0, 0, 0}, shadow: false} | things]) == ["world"]
    assert names.([{:sun, {0, -1, 0}}, {:lamp, {0, 0, 0}, toward: {1, 0, 0}, shadow: true}, lamp.(@lamp, []) | things]) == List.duplicate("world shadow", 4) ++ List.duplicate("world lamp shadow", 7) ++ ["world"]
    close()
  end

  test "each lamp finds its own images, beside other lamps and a sun" do
    {box, room} = {box(), room()}
    for way <- @ways, camera = to(way) do
      show = fn lights -> picture(lights ++ [@dark, room | all(box)], camera) end
      {cube, cone} = {{:lamp, @lamp, light: 3, shadow: [size: 128]}, {:lamp, {0.6, 0.1, 0.1}, light: 3, toward: way, angle: 1.2, shadow: [size: 256]}}
      off = [{:lamp, {1, 0, 0}, light: 0, shadow: [size: 128]}, {:lamp, {1, 0, 0}, light: 0, toward: {0, 1, 1}, shadow: [size: 200]}, {:lamp, {1, 1, 0}, light: 0}]
      # So weak that no byte has it, and it still has its four views.
      sun = {:sun, {1, -2, 1}, light: 1.0e-7, shadow: [size: 256]}
      for lamp <- [cube, cone], alone = show.([lamp]), more <- [off, [sun | off]] do
        assert show.(more ++ [lamp]) == alone
        assert show.([lamp | more]) == alone
      end
    end
    close()
  end

  # A box from -1 to 1 whose clip "Go" moves its node, or its only joint, from {0, 0, 0} to {4, 0, 0} in two seconds.
  defp mover(skin) do
    {box, bytes} = Gltf.box()
    lists = for({%{type: type, componentType: kind}, view} <- Enum.zip(box.accessors, box.bufferViews), do: {kind, type, binary_part(bytes, view.byteOffset, view.byteLength)}) ++
      [{5126, "SCALAR", <<0::32, 2.0::float-little-32>>}, {5126, "VEC3", <<0::96, 4.0::float-little-32, 0::64>>}, {5121, "VEC4", <<0::size(24 * 32)>>}, {5126, "VEC4", :binary.copy(<<1.0::float-little-32, 0::96>>, 24)}]
    attributes = Map.merge(%{POSITION: 0, NORMAL: 1}, if(skin, do: %{JOINTS_0: 5, WEIGHTS_0: 6}, else: %{}))
    Gltf.new(lists, Map.merge(%{meshes: [%{primitives: [%{attributes: attributes, indices: 2}]}], animations: [%{name: "Go", samplers: [%{input: 3, output: 4}], channels: [%{sampler: 0, target: %{node: 0, path: "translation"}}]}]},
      if(skin, do: %{scenes: [%{nodes: [0, 1]}], nodes: [%{}, %{mesh: 0, skin: 0}], skins: [%{joints: [0]}]}, else: %{})))
    |> Gltf.write("lamp-shadow-mover-#{skin}.glb") |> Model.load!()
  end

  test "one model at many places and models that move throw the same shadows" do
    {box, room} = {box(), room()}
    # The other places are behind the walls, so some views see none of them.
    many = {:many, box, for({{x, y, z}, h} <- @boxes, do: {x, y, z, 0, h}) ++ for(i <- 1..600, do: {i, 40, 9, 0, 0.1})}
    # After half a second the clip is one length of the box to the right.
    moving = for skin <- [false, true], model = mover(skin), do: for({{x, y, z}, h} <- @boxes, do: {:model, model, at: {x - h, y, z}, scale: h, play: {"Go", at: 0.5}})
    for way <- @ways, camera = to(way), lamp <- [{:lamp, @lamp, light: 3, shadow: [size: 256]}, {:lamp, @lamp, light: 3, toward: way, angle: 1.4, shadow: [size: 256]}] do
      # The walls count, and not the material of the boxes.
      walls = fn things -> for({g, i} <- Enum.with_index(greens(picture([@dark, room, lamp | things], camera))), wall(camera, i, @boxes), do: g) end
      one = walls.(all(box))
      # The pose of a clip has other last digits, so a pixel of the image that lies on an edge can go to the other side.
      for {things, most} <- [{[many], 0} | Enum.map(moving, &{&1, 4})], do: assert(Enum.count(Enum.zip(one, walls.(things)), fn {a, b} -> abs(a - b) > 1 end) <= most, inspect({way, elem(hd(things), 0), elem(lamp, 2)}))
    end
    close()
  end

  # Flat, from (-1, 0, -1) to (1, 0, 1). The left half of its texture has no alpha.
  defp sheet(name, material) do
    pixels = :binary.copy(<<255, 255, 255, 0, 255, 255, 255, 0, 255, 255, 255, 255, 255, 255, 255, 255>>, 4)
    [normals, uvs] = for list <- [List.duplicate([0, 1, 0], 4), [0, 1, 1, 1, 1, 0, 0, 0]], do: for(v <- List.flatten(list), into: <<>>, do: <<v::float-little-32>>)
    Gltf.new([Gltf.points([{-1, 0, 1}, {1, 0, 1}, {1, 0, -1}, {-1, 0, -1}]), {5126, "VEC3", normals}, {5126, "VEC2", uvs}, Gltf.indices([0, 1, 2, 0, 2, 3]), {5121, "SCALAR", Vole.Png.pack(4, pixels)}],
      %{meshes: [%{primitives: [%{attributes: %{POSITION: 0, NORMAL: 1, TEXCOORD_0: 2}, indices: 3, material: 0}]}], textures: [%{source: 0, sampler: 0}], samplers: [%{magFilter: 9728, minFilter: 9728}], images: [%{bufferView: 4, mimeType: "image/png"}],
        materials: [Map.merge(%{doubleSided: true, pbrMetallicRoughness: %{metallicFactor: 0, baseColorTexture: %{index: 0}}}, material)]})
    |> Gltf.write("lamp-shadow-#{name}.glb") |> Model.load!()
  end

  test "glass throws none, and a part with holes has them in its shadow" do
    # The sheet is one meter under the lamp and has half a meter to each side. On the floor of the room, two meters under the lamp, its shadow goes to one meter.
    {room, camera} = {room({2.5, 1.5, 2}), %{from: {0, -0.2, 0}, to: {0, -1.5, 0}, angle: 1.9}}
    look = fn things, x -> with({_, _, pixels} <- picture([@dark, room | things], camera), do: :binary.at(pixels, 4 * (div(@height, 2) * @width + x) + 1)) end
    {left, right, lamp} = {60, 100, fn shadow -> {:lamp, {0, 0.5, 0}, light: 4, shadow: shadow} end}
    for {name, material, dark} <- [{"solid", %{}, [true, true]}, {"holes", %{alphaMode: "MASK"}, [false, true]}, {"glass", %{alphaMode: "BLEND"}, [false, false]}], sheet = sheet(name, material),
        things <- [[{:model, sheet, at: {0, 0, 0}, scale: 0.5}], [{:many, sheet, [{0, 0, 0, 0, 0.5}]}]] do
      for {x, dark} <- Enum.zip([left, right], dark), do: assert(look.([lamp.(true) | things], x) == if(dark, do: 0, else: look.([lamp.(false) | things], x)), inspect({name, x}))
    end
    close()
  end

  test "a world of a millimeter, one of a kilometer, and one far from its middle" do
    {box, camera} = {box(), to({0, 0, -1})}
    for {k, far} <- [{0.001, 0}, {500, 0}, {1, 1000}] do
      place = fn {x, y, z} -> {k * x + far, k * y, k * z - far} end
      things = [@dark, {:model, elem(room(), 1), matrix: with({x, y, z} <- @room, do: long({k * x, k * y, k * z}, place.({0, 0, 0})))} | for({at, h} <- @boxes, do: {:model, box, at: place.(at), scale: k * h})]
      view = %{from: place.(camera.from), to: place.(camera.to), angle: camera.angle, near: 0.01 * k}
      for {opts, cone} <- [{[], nil}, {[toward: {0.1, 0, -1}, angle: 1.4], {{0.1, 0, -1}, 1.4}}] do
        # With such a light the walls are as bright as in a room of meters.
        show = fn shadow -> picture([{:lamp, place.(@lamp), [light: 3 * k * k, shadow: shadow] ++ opts} | things], view) end
        {wrong, lit, dark} = wrong(show.([size: 256]), show.(false), camera, @lamp, @boxes, 256, cone)
        assert wrong == [], inspect({k, far, cone, length(wrong), Enum.take(wrong, 9)})
        assert lit > 500 and dark > 50, inspect({k, far, cone, lit, dark})
      end
    end
    close()
  end

  test "each mistake has a sentence" do
    lamp = fn opts -> {:lamp, {0, 1, 0}, opts} end
    for {things, text} <- [
      {[lamp.(shadow: 5)], ~r/shadow: of a lamp is true, false, or options such as \[size: 1024\], and not 5/},
      {[lamp.(shadow: nil)], ~r/shadow: of a lamp is true, false/},
      {[lamp.(shadow: [size: 127])], ~r/size: of shadow: of a lamp is a whole number from 128 to 4096, and not 127/},
      {[lamp.(shadow: [size: 4097])], ~r/and not 4097/},
      {[lamp.(shadow: [size: 512.0])], ~r/and not 512.0/},
      {[lamp.(shadow: [to: 5])], ~r/unknown keys \[:to\]/},
      {List.duplicate(lamp.(shadow: true), 5), ~r/at most 24 images, and here are 30\. A lamp with a cone \(toward: with an angle: up to 2\.4\) takes one, and each other lamp takes six/},
      {[lamp.(shadow: true, toward: {0, -1, 0}, angle: 2.5) | List.duplicate(lamp.(shadow: true, toward: {0, -1, 0}), 19)], ~r/and here are 25/}
    ], do: assert_raise(ArgumentError, text, fn -> World.show(things) end)
    # All 24 images, and each of them takes the room of three parts.
    box = box()
    lamps = List.duplicate(lamp.(shadow: [size: 128]), 3) ++ List.duplicate(lamp.(shadow: [size: 128], toward: {0, -1, 0}), 6)
    picture([{:model, box} | lamps], %{from: {3, 3, 3}, to: {0, 0, 0}})
    assert_raise ArgumentError, ~r/room for 21769 parts of models, and here are 21761, and 9 lamps/, fn -> World.passes(lamps ++ List.duplicate({:model, box}, 21_761)) end
    {_, live} = World.passes(lamps ++ List.duplicate({:model, box}, 21_760))
    assert byte_size(live) <= 1_048_520
    close()
  end
end
