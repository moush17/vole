# This file also runs without mix. `VOLE_KHRONOS` is a folder with the sample files of Khronos, for the pictures of the last tests.
Process.whereis(ExUnit.Server) || ExUnit.start()
for file <- ["setup", "gltf"], do: Code.require_file("support/#{file}.ex", __DIR__)
Code.require_file("../demo/demo.ex", __DIR__)

# The shadows of the sun of `Vole.World`: the pictures against rays that Elixir sends from each pixel to a floor and from there to the sun.
defmodule ShadowTest do
  use ExUnit.Case
  alias Vole.{Card, Model, TestSetup, World}
  alias Vole.Test.Gltf
  @moduletag skip: TestSetup.skip()

  @width 256
  @height 128
  @above %{from: {0, 10, 0}, to: {0, 0, 0}, flat: 4}
  # Boxes on a floor: `{x, z, half of the side}`, or `{x, z, half, y}` with the bottom at y. The floor is at y = 0.
  @boxes [{0, 0, 0.5}, {2.5, -1.5, 0.25}, {-3, 1, 0.75}]

  setup do
    test = self()
    :ok = :logger.add_handler(:shadow_test, __MODULE__, %{config: %{to: test}})
    TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: {@width, @height}, layer: System.get_env("VOLE_LAYER") == "1")
    on_exit(fn -> :logger.remove_handler(:shadow_test); TestSetup.no_demo() end)
  end
  def log(%{msg: {:string, text}}, %{config: %{to: test}}), do: with(text = IO.chardata_to_string(text), true <- text =~ "Vulkan's test layer", do: send(test, {:layer, text}))
  def log(_, _), do: :ok
  defp close do
    Vole.close()
    refute_received {:layer, _}
  end

  defp paint(r, g, b, a \\ 1), do: %{pbrMetallicRoughness: %{baseColorFactor: [r, g, b, a], metallicFactor: 0}}
  defp model(name, shape, material \\ paint(0.7, 0.7, 0.7), more \\ %{}),
    do: %{materials: [material], meshes: [%{primitives: [%{attributes: %{POSITION: 0, NORMAL: 1}, indices: 2, material: 0}]}]} |> Map.merge(more) |> shape.() |> Gltf.write("shadow-#{name}.glb") |> Model.load!()
  defp box(name \\ "box"), do: model(name, &Gltf.box/1)
  # The top of the floor is at y = 0.
  defp ground(model, half \\ 40), do: {:model, model, matrix: {half, 0, 0, 0, 0, 0.5, 0, 0, 0, 0, half, 0, 0, -0.5, 0, 1}}
  defp on_floor(model, boxes), do: for({x, z, h} <- boxes, do: {:model, model, at: {x, h, z}, scale: h})
  # A sun at so many degrees over the ground, and around the up axis.
  defp sun(up, around, opts \\ []) do
    {up, around} = {up * :math.pi() / 180, around * :math.pi() / 180}
    {:sun, {-:math.cos(up) * :math.sin(around), -:math.sin(up), -:math.cos(up) * :math.cos(around)}, Keyword.merge([shadow: [size: 512]], opts)}
  end
  defp picture(things, camera), do: (assert(World.show(things, camera: camera, tone: :none, samples: 1) == :ok); Vole.read())
  defp at({_, _, pixels}, x, y), do: :binary.at(pixels, 4 * (y * @width + x) + 1)
  defp images, do: Card.stats().images
  defp greens({_, _, pixels}), do: for(<<_, g, _, _ <- pixels>>, do: g)
  # How much darker the second picture is at most, in one byte.
  defp darker({w, h, a}, {w, h, b}), do: Enum.zip_reduce(:binary.bin_to_list(a), :binary.bin_to_list(b), 0, &max(&1 - &2, &3))

  # ---- What geometry says

  defp add({a, b, c}, k, {d, e, f}), do: {a + k * d, b + k * e, c + k * f}
  defp dot({a, b, c}, {d, e, f}), do: a * d + b * e + c * f
  defp cross({a, b, c}, {d, e, f}), do: {b * f - c * e, c * d - a * f, a * e - b * d}
  defp one(v), do: add({0, 0, 0}, 1 / :math.sqrt(dot(v, v)), v)
  # `{from, way}` of the ray through the middle of the pixel.
  defp ray(%{from: from, to: to} = camera, x, y) do
    ahead = one(add(to, -1, from))
    right = if(abs(elem(ahead, 1)) > 0.999999, do: {1, 0, 0}, else: one(cross(ahead, {0, 1, 0})))
    up = cross(right, ahead)
    {u, v} = {(2 * x + 1 - @width) / @height, (@height - 2 * y - 1) / @height}
    case camera do
      %{flat: flat} -> {from |> add(u * flat / 2, right) |> add(v * flat / 2, up), ahead}
      _ -> with(t <- :math.tan(Map.get(camera, :angle, 0.8) / 2), do: {from, ahead |> add(u * t, right) |> add(v * t, up)})
    end
  end
  # Where the ray meets the first box, or nil.
  defp hit({from, way}, boxes) do
    for box <- boxes, {x, z, h, y} = if(tuple_size(box) == 3, do: Tuple.insert_at(box, 3, 0), else: box), {near, far} = through(from, way, {x - h, y, z - h}, {x + h, y + 2 * h, z + h}), near < far and far > 1.0e-6, reduce: nil do t -> min(t, near) end
  end
  defp through({a, b, c}, {d, e, f}, {l, m, n}, {o, p, q}) do
    for {from, way, least, most} <- [{a, d, l, o}, {b, e, m, p}, {c, f, n, q}], reduce: {-1.0e9, 1.0e9} do
      {near, far} when abs(way) < 1.0e-12 -> if(from > least and from < most, do: {near, far}, else: {1, 0})
      {near, far} -> with({s, t} <- {(least - from) / way, (most - from) / way}, do: {max(near, min(s, t)), min(far, max(s, t))})
    end
  end
  # For each pixel: `:lit` or `:dark` on the floor, or nil. Row after row in one tuple.
  defp truth(camera, {:sun, sun, _}, boxes, half \\ 40) do
    for y <- 0..(@height - 1), x <- 0..(@width - 1) do
      {from, way} = ray(camera, x, y)
      t = if(elem(way, 1) < 0, do: -elem(from, 1) / elem(way, 1))
      box = hit({from, way}, boxes)
      {a, _, b} = place = add(from, t || 0, way)
      cond do
        t == nil or abs(a) > half or abs(b) > half or (box != nil and box < t) -> nil
        hit({place, add({0, 0, 0}, -1, sun)}, boxes) -> :dark
        true -> :lit
      end
    end |> List.to_tuple()
  end
  # The pixels that are dark where geometry says light, or the other way, and more than `most` pixels from the next edge. A pixel is dark when it is nearer to the darkest one of the floor than to the brightest one. A gray in the middle is the edge itself, for example at a corner of the soft shadow.
  defp wrong(picture, truth, most) do
    greens = greens(picture)
    floor = for({g, t} <- Enum.zip(greens, Tuple.to_list(truth)), t, do: g)
    {least, high} = Enum.min_max(floor)
    assert high - least > 60
    for {g, i} <- Enum.with_index(greens), said = elem(truth, i), abs(2 * g - least - high) > 10, said != if(2 * g < least + high, do: :dark, else: :lit), {x, y} = {rem(i, @width), div(i, @width)},
        not Enum.any?(for(b <- max(y - most, 0)..min(y + most, @height - 1), a <- max(x - most, 0)..min(x + most, @width - 1), do: elem(truth, b * @width + a) not in [said, nil])), do: {x, y, said, g}
  end

  test "the shadow of a box has its edges where geometry says" do
    box = box()
    # A place on the floor goes up by two pixels of an image of the sun, so a lower sun moves the edge by more: at 30 degrees by up to three pixels of this small window.
    for sun <- [sun(45, 30), sun(40, -100), sun(60, 200)],
        camera <- [%{from: {0, 10, 0}, to: {0, 0, 0}, flat: 6}, %{from: {3, 5, 7}, to: {0, 0, 0}, flat: 6}, %{from: {2, 4, 6}, to: {0, 0, 0}}] do
      picture = picture([sun, ground(box) | on_floor(box, @boxes)], camera)
      assert wrong(picture, truth(camera, sun, @boxes), 2) == [], inspect({sun, camera})
    end
    close()
  end

  test "a bare floor and a lone ball have no dots" do
    {box, balls} = {box(), for(n <- [6, 16, 48], do: model("ball-#{n}", &Gltf.ball(n, &1)))}
    for up <- [10, 30, 50, 80], around <- [0, 70, 160], from <- [{0, 2, 4}, {4, 9, 30}, {1, 0.5, 38}] do
      camera = %{from: from, to: {0, 0, 0}}
      for things <- [[ground(box)] | for(ball <- balls, do: [{:model, ball}])] do
        [a, b] = for shadow <- [false, [size: 512]], do: picture([sun(up, around, shadow: shadow) | things], camera)
        assert darker(a, b) <= 1, inspect({up, around, from, things |> hd() |> elem(1) |> Map.get(:box)})
      end
    end
    close()
  end

  test "a far shadow stays where it is while the camera moves and turns" do
    {box, sun, boxes} = {box(), sun(45, 60), [{0, -30, 2}, {5, -24, 1}, {-9, -36, 2.5}]}
    for turn <- [0, 0.01], i <- 0..19 do
      {x, angle} = {0.13 * i, turn * (i - 10)}
      camera = %{from: {x, 9 + 0.05 * i, 0.07 * i}, to: {x + 30 * :math.sin(angle), 0, 0.07 * i - 30 * :math.cos(angle)}, angle: 0.5}
      truth = truth(camera, sun, boxes, 60)
      assert :dark in Tuple.to_list(truth)
      assert wrong(picture([sun, ground(box, 90) | on_floor(box, boxes)], camera), truth, 1) == [], inspect({turn, i})
    end
    close()
  end

  test "a thing out of the view throws its shadow into it" do
    {box, sun, boxes} = {box(), sun(40, 90), [{6, 0, 1.5}, {12.5, 0, 0.5, 9}]}
    many = {:many, box, for({x, z, h, y} <- [{6, 0, 1.5, 0}, {12.5, 0, 0.5, 9}], do: {x, y + h, z, 0, h})}
    things = [{:model, box, at: {6, 1.5, 0}, scale: 1.5}, {:model, box, at: {12.5, 9.5, 0}, scale: 0.5}]
    # From above, and from beside the first box with the view away from it.
    for camera <- [@above, %{from: {3.5, 3, 0}, to: {0, 0, 0}}], things <- [things, [many]] do
      truth = truth(camera, sun, boxes)
      assert :dark in Tuple.to_list(truth)
      assert wrong(picture([sun, ground(box) | things], camera), truth, 2) == [], inspect(camera)
    end
    close()
  end

  test "to: ends the shadows, and with no shadows there is no pass and no image" do
    box = box()
    count = images()
    {boxes, camera} = {for(z <- [-4, -12, -30], do: {0, z, 1}), %{from: {0, 5, 0}, to: {0, 0, -10}}}
    show = fn shadow -> picture([sun(45, 90, shadow: shadow), ground(box) | on_floor(box, boxes)], camera) end
    [all, some, none] = Enum.map([[size: 512], [size: 512, to: 20], false], show)
    assert images() == count
    # The least green of the floor at some distances from the camera.
    least = fn picture, in? ->
      for {g, i} <- Enum.with_index(greens(picture)), {from, way} = ray(camera, rem(i, @width), div(i, @width)), elem(way, 1) < 0, t = -elem(from, 1) / elem(way, 1), hit({from, way}, boxes) == nil, t * :math.sqrt(dot(way, way)) |> in?.(), reduce: 255 do least -> min(g, least) end
    end
    [near, far] = [fn far -> far > 5 and far < 17 end, fn far -> far > 20 and far < 40 end]
    lit = least.(none, near)
    assert least.(some, near) < lit - 60 and least.(some, near) == least.(all, near)
    assert least.(all, far) < lit - 60 and least.(some, far) == least.(none, far)
    names = fn things -> with({passes, _} <- World.passes(things, camera: camera), do: for({:render, _, o} <- passes, do: o[:name])) end
    things = [ground(box) | on_floor(box, boxes)]
    for lights <- [[], [sun(45, 90, shadow: false)], [sun(45, 90, light: 0)]] do
      assert names.(lights ++ things) == ["world"]
      picture(lights ++ things, camera)
      assert images() == count
    end
    assert names.([sun(45, 90)]) == ["world"]
    assert names.([sun(45, 90) | things]) == List.duplicate("world shadow", 4) ++ ["world"]
    assert images() == count + 4
    names.([])
    assert images() == count
    close()
  end

  defp until(check), do: check.() || (Process.sleep(2); until(check))
  defp lost?(device), do: with(st <- :sys.get_state(Vole), do: st.card != nil and st.card.making == 0 and st.screen.id != device)
  # The card is lost now, or right behind the next call of this kind.
  defp lose(kind \\ nil, fun \\ fn -> nil end) do
    st = :sys.get_state(Vole)
    gone = {:frame, :stopped, st.id, :VK_ERROR_DEVICE_LOST}
    lose = fn once, event, _ ->
      call = with({:in, {:"$gen_call", _, {_, _, inner}}} <- event, do: with({:card_ask, inner} <- inner, do: inner))
      if(is_tuple(call) and elem(call, 0) == kind, do: (send(Vole, gone); :done), else: once)
    end
    if kind, do: :ok = :sys.install(Vole, {lose, nil}), else: send(Vole, gone)
    answer = fun.()
    until(fn -> lost?(st.screen.id) end)
    answer
  end

  test "the images stay for the same size, and go when nothing needs them" do
    {box, arm} = {box(), mover()}
    count = images()
    made = fn -> with({size, [_, _, _, _] = images} <- Process.get({World, {:shadow, :main}}), do: {size, images}) end
    things = fn size -> [sun(45, 90, shadow: size && [size: size]), ground(box), {:model, box, at: {0, 1, 0}}] end
    first = picture(things.(512), @above)
    {512, four} = made.()
    assert images() == count + 4
    # Another camera, sun or list of things needs no new ones, and a world with no sun needs none.
    for {things, camera} <- [{things.(512), %{@above | flat: 6}}, {[sun(60, 0) | tl(things.(512))], @above}, {things.(512) ++ [{:model, arm, play: "Go"}], @above}], do: (picture(things, camera); assert made.() == {512, four} and images() == count + 4)
    buffers = Card.stats().buffers
    # They stay after `Vole.scene(nil)`, as the buffer of what moves does, until the next world.
    :ok = Vole.scene(nil)
    assert {images(), Card.stats().buffers} == {count + 4, buffers}
    picture(things.(false), @above)
    assert {images(), Card.stats().buffers} == {count, buffers - 1}
    assert picture(things.(512), @above) == first
    picture(things.(256), @above)
    assert {256, small} = made.()
    assert images() == count + 4 and small != four
    # A call that fails leaves the ones from before with their scene.
    before = Vole.read()
    gone = model("gone", &Gltf.box/1)
    :ok = Model.free(gone)
    for things <- [things.(512), things.(false)], do: assert_raise(ArgumentError, ~r/is free already/, fn -> World.show([{:model, gone} | things], camera: @above) end)
    assert made.() == {256, small} and images() == count + 4 and Vole.read() == before
    # Another process, and its end.
    World.show([])
    :ok = Vole.scene(nil)
    assert images() == count
    assert Task.await(Task.async(fn -> {picture(things.(512), @above) == first, images()} end)) == {true, count + 4}
    until(fn -> images() == count end)
    close()
  end

  test "a lost card: the same bytes again, also when it goes in the call" do
    box = box()
    things = [sun(45, 90), ground(box), {:model, box, at: {0, 1, 0}}]
    count = images()
    show = fn -> World.show(things, camera: @above, tone: :none, samples: 1) end
    # Behind the call with the scene, whose shaders are new then, and behind the one that makes the first image. A loss counts when there is a frame that it can stop.
    pictures = for kind <- [:scene, :make] do
      World.show([])
      Vole.read()
      assert images() == count
      answer = lose(kind, show)
      assert answer in [:ok, {:error, :new_card}]
      assert images() == if(answer == :ok, do: count + 4, else: count)
      assert show.() == :ok and images() == count + 4
      Vole.read()
    end
    lose()
    assert Enum.uniq([Vole.read() | pictures]) == [picture(things, @above)]
    assert picture([sun(45, 90, shadow: false) | tl(things)], @above) not in pictures
    refute_received {:vole, {:reset, _}}
    close()
  end

  # Flat, from (-1, 0, -1) to (1, 0, 1), with its front up. The left half of its texture has no alpha.
  defp sheet(name, material) do
    pixels = :binary.copy(<<255, 255, 255, 0, 255, 255, 255, 0, 255, 255, 255, 255, 255, 255, 255, 255>>, 4)
    [normals, uvs] = for list <- [[0, 1, 0], nil], do: for(v <- if(list, do: List.flatten(List.duplicate(list, 4)), else: [0, 1, 1, 1, 1, 0, 0, 0]), into: <<>>, do: <<v::float-little-32>>)
    Gltf.new([Gltf.points([{-1, 0, 1}, {1, 0, 1}, {1, 0, -1}, {-1, 0, -1}]), {5126, "VEC3", normals}, {5126, "VEC2", uvs}, Gltf.indices([0, 1, 2, 0, 2, 3]), {5121, "SCALAR", Vole.Png.pack(4, pixels)}],
      %{meshes: [%{primitives: [%{attributes: %{POSITION: 0, NORMAL: 1, TEXCOORD_0: 2}, indices: 3, material: 0}]}], textures: [%{source: 0, sampler: 0}], samplers: [%{magFilter: 9728, minFilter: 9728}], images: [%{bufferView: 4, mimeType: "image/png"}],
        materials: [Map.merge(%{doubleSided: true, pbrMetallicRoughness: %{metallicFactor: 0, baseColorTexture: %{index: 0}}}, material)], extensionsUsed: ["KHR_materials_unlit"]})
    |> Gltf.write("shadow-#{name}.glb") |> Model.load!()
  end

  test "glass, parts with holes, and parts that need no light" do
    # The sun comes from the right at 45 degrees. So a sheet at {2, 2, 0} has its shadow in the middle, and its left half that of the holes. A meter is 32 pixels.
    {box, sun} = {box(), sun(45, 90)}
    [solid, holes, glass, bare] = for {name, material} <- [solid: %{}, holes: %{alphaMode: "MASK"}, glass: %{alphaMode: "BLEND", pbrMetallicRoughness: %{baseColorFactor: [1, 1, 1, 0.5], metallicFactor: 0}}, bare: %{extensions: %{KHR_materials_unlit: %{}}}], do: sheet(name, material)
    {left, right} = {{112, 64}, {144, 64}}
    look = fn things, {x, y} -> at(picture(things, @above), x, y) end
    lit = look.([sun, ground(box)], left)
    for {sheet, dark} <- [{solid, {true, true}}, {holes, {false, true}}, {glass, {false, false}}, {bare, {true, true}}] do
      one = picture([sun, ground(box), {:model, sheet, at: {2, 2, 0}}], @above)
      assert for({x, y} <- [left, right], do: at(one, x, y) < lit - 60) == Tuple.to_list(dark)
      assert picture([sun, ground(box), {:many, sheet, [{2, 2, 0}]}], @above) == one
    end
    # What lies on the floor of the shadow: the same sheet with another one over it, and with none.
    for {sheet, dark} <- [{glass, true}, {holes, true}, {bare, false}] do
      [alone, under] = for more <- [[], [{:model, solid, at: {2, 2, 0}}]], do: look.([sun, {:model, sheet} | more], right)
      assert if(dark, do: under < alone - 40, else: under == alone), inspect({sheet, alone, under})
    end
    close()
  end

  # A box from -1 to 1 whose clip "Go" moves its node, or its only joint, from {0, 0, 0} to `to` in two seconds.
  defp mover(to \\ [4, 0, 0], skin \\ false) do
    {box, bytes} = Gltf.box()
    lists = for({%{type: type, componentType: kind}, view} <- Enum.zip(box.accessors, box.bufferViews), do: {kind, type, binary_part(bytes, view.byteOffset, view.byteLength)}) ++
      [{5126, "SCALAR", <<0::32, 2.0::float-little-32>>}, {5126, "VEC3", <<0::96, for(v <- to, into: <<>>, do: <<v::float-little-32>>)::binary>>}, {5121, "VEC4", <<0::size(24 * 32)>>}, {5126, "VEC4", :binary.copy(<<1.0::float-little-32, 0::96>>, 24)}]
    attributes = Map.merge(%{POSITION: 0, NORMAL: 1}, if(skin, do: %{JOINTS_0: 5, WEIGHTS_0: 6}, else: %{}))
    Gltf.new(lists, Map.merge(%{materials: [paint(0.7, 0.7, 0.7)], meshes: [%{primitives: [%{attributes: attributes, indices: 2, material: 0}]}], animations: [%{name: "Go", samplers: [%{input: 3, output: 4}], channels: [%{sampler: 0, target: %{node: 0, path: "translation"}}]}]},
      if(skin, do: %{scenes: [%{nodes: [0, 1]}], nodes: [%{}, %{mesh: 0, skin: 0}], skins: [%{joints: [0]}]}, else: %{})))
    |> Gltf.write("shadow-mover-#{skin}-#{hd(to)}.glb") |> Model.load!()
  end

  test "what moves throws the shadow of its pose, also far out of its box" do
    {box, sun} = {box(), sun(45, 90)}
    # The box stands at {-0.5, 1, 0}. After one second it is 2 meters to the right, and 200 meters to the right and up, where its shadow comes back to the first place.
    for {to, moved} <- [{[4, 0, 0], {1.5, 0, 1, 0}}, {[400, 400, 0], {199.5, 0, 1, 200}}], skin <- [false, true], model = mover(to, skin),
        things <- [[{:model, model, at: {-0.5, 1, 0}, play: {"Go", at: 1}}], [{:many, model, [{-0.5, 1, 0}], play: {"Go", at: 1}}]] do
      truth = truth(@above, sun, [moved])
      assert :dark in Tuple.to_list(truth)
      assert wrong(picture([sun, ground(box) | things], @above), truth, 2) == [], inspect({to, skin, elem(hd(things), 0)})
    end
    close()
  end

  test "a world of a micrometer and one of a million kilometers" do
    box = box()
    for k <- [1.0e-6, 1.0e12], camera <- [@above, %{from: {2, 4, 6}, to: {0, 0, 0}}], sun = sun(45, 30) do
      large = fn {x, y, z} -> {k * x, k * y, k * z} end
      things = [{:model, box, matrix: {40 * k, 0, 0, 0, 0, 0.5 * k, 0, 0, 0, 0, 40 * k, 0, 0, -0.5 * k, 0, 1}} | for({x, z, h} <- @boxes, do: {:model, box, at: large.({x, h, z}), scale: k * h})]
      far = %{from: large.(camera.from), to: large.(camera.to)} |> Map.merge(if(camera[:flat], do: %{flat: k * camera.flat}, else: %{near: 0.01 * k}))
      assert wrong(picture([sun | things], far), truth(camera, sun, @boxes), 2) == [], inspect({k, camera})
    end
    close()
  end

  test "a sun along each axis, and a camera in a closed room" do
    box = box()
    room = model("room", &Gltf.box/1, Map.put(paint(0.7, 0.7, 0.7), :doubleSided, true))
    for way <- [{1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}, {0, 0, 1}, {0, 0, -1}], from <- [{4, 5, 6}, {-6, -4, -5}, {0, 9, 0}], things <- [[{:model, box}], [ground(box)]] do
      [a, b] = for shadow <- [false, [size: 512]], do: picture([{:sun, way, shadow: shadow} | things], %{from: from, to: {0, 0, 0}})
      assert darker(a, b) <= 1, inspect({way, from})
    end
    # In a room no sun is left, on no side and in no corner. Its walls are two boxes, because the soft edge of a shadow goes through one with no thickness at its foot.
    for up <- [20, 45, 90], to <- [{1, 0.2, 0}, {-1, -1, -1}, {0, 0.3, 1}] do
      [dark, none] = for light <- [1.0, 0], do: picture([sun(up, 30, light: light), ground(box), {:model, room}, {:model, room, scale: 1.2}], %{from: {0.1, 0.2, 0}, to: to})
      assert dark == none, inspect({up, to})
    end
    close()
  end

  test "each mistake of shadow: has a sentence" do
    for {shadow, text} <- [{nil, ~r/shadow: of a sun is false, or options such as/}, {[to: 0], ~r/to: of shadow: is how far the shadows go in meters, a number over 0, and not 0/}, {[size: 255], ~r/size: of shadow: is a whole number from 256 to 8192, and not 255/},
          {[size: 512.0], ~r/size: of shadow:/}, {[soft: 2], ~r/unknown keys \[:soft\]/}, {[{:to, 5} | 5], ~r/./}], do: assert_raise(ArgumentError, text, fn -> World.show([{:sun, {0, -1, 0}, shadow: shadow}]) end)
    close()
  end
end
