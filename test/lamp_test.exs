# The lamps and the sky of `Vole.World`: the pictures of white sheets against the formulas in Elixir. This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
for file <- ["setup", "gltf"], do: Code.require_file("support/#{file}.ex", __DIR__)
Code.require_file("../demo/demo.ex", __DIR__)

defmodule LampTest do
  use ExUnit.Case
  alias Vole.{Card, Model, TestSetup, World}
  alias Vole.Test.Gltf
  @moduletag skip: TestSetup.skip()

  # 8 meters are the 64 pixels of the shorter side, so a pixel is 1/8 of a meter, and the middle of the pixel {64, 32} is at `@x` and `-@x`.
  @front %{from: {0, 0, 9}, to: {0, 0, 0}, flat: 8}
  @x 1 / 16
  @dark {:sky, {"000000", "000000"}}

  setup do
    test = self()
    :ok = :logger.add_handler(:lamp_test, __MODULE__, %{config: %{to: test}})
    TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: {128, 64}, layer: System.get_env("VOLE_LAYER") == "1")
    on_exit(fn -> :logger.remove_handler(:lamp_test); TestSetup.no_demo() end)
  end
  def log(%{msg: {:string, text}}, %{config: %{to: test}}), do: with(text = IO.chardata_to_string(text), true <- text =~ "Vulkan's test layer", do: send(test, {:layer, text}))
  def log(_, _), do: :ok
  defp close do
    Vole.close()
    refute_received {:layer, _}
  end

  defp model(shape, more \\ %{}),
    do: %{materials: [%{pbrMetallicRoughness: %{metallicFactor: 0}}], meshes: [%{primitives: [%{attributes: %{POSITION: 0, NORMAL: 1}, indices: 2, material: 0}]}]} |> Map.merge(more) |> shape.() |> Gltf.write("lamp-#{map_size(more)}.glb") |> Model.load!()
  # A white sheet of 16 by 16 meters. The front is at z = 0.
  @flat [at: {0, 0, -1}, matrix: {8, 0, 0, 0, 0, 8, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}]
  defp sheet, do: {:model, model(&Gltf.box/1), @flat}
  defp picture(things, opts \\ []), do: (assert(World.show(things, Keyword.merge([camera: @front, tone: :none], opts)) == :ok); Vole.read())
  defp at({w, _, pixels}, x, y \\ 32), do: with(<<r, g, b, _>> <- binary_part(pixels, 4 * (y * w + x), 4), do: {r, g, b})
  defp row(picture, y \\ 32), do: for(x <- 0..127, do: picture |> at(x, y) |> elem(1))

  # ---- The formulas

  defp curve(c), do: with(c <- min(c, 1.0), do: round(255 * if(c <= 0.0031308, do: 12.92 * c, else: 1.055 * :math.pow(c, 1 / 2.4) - 0.055)))
  # The light that the white sheet sends to the camera from {x, y, 0}, for a lamp at `lamp` with `light`. `reach` is a number, and `cone` the whole angle around -z, or nil.
  # N = V = {0, 0, 1}, the roughness is 1 and the color white, as in test/world_test.exs: ((1 - F) + F / (2 (1 + NL)) x 1.088889) NL, with F = 0.04 + 0.96 (1 - VH)^5.
  defp shone({x, y}, {a, b, c}, light, reach, cone \\ nil) do
    far = :math.sqrt((a - x) ** 2 + (b - y) ** 2 + c * c)
    nl = c / far
    f = 0.04 + 0.96 * (1 - :math.sqrt((1 + nl) / 2)) ** 5
    clamp = &min(max(&1, 0.0), 1.0)
    part = if cone, do: clamp.((nl - :math.cos(cone / 2)) / (:math.cos(0.8 * cone / 2) - :math.cos(cone / 2))) ** 2, else: 1
    light * part * clamp.(1 - (far / reach) ** 4) / (far * far) * ((1 - f) + f / 2 / (1 + nl) * 1.088889) * nl
  end
  defp place(x, y \\ 32), do: {(x - 63.5) / 8, (31.5 - y) / 8}
  defp near(all, others, most \\ 1), do: assert(Enum.zip_reduce(all, others, 0, &max(abs(&1 - &2), &3)) <= most, "#{inspect(all, limit: :infinity)} is not #{inspect(others, limit: :infinity)}")

  test "one meter, two meters, the reach and the edge of a cone have the bytes of the formula" do
    sheet = sheet()
    # Straight under the lamp, half of the light comes back as 0.485444 from one meter, and a quarter of that from two.
    for {far, byte} <- [{1, 185}, {2, 98}], do: assert_in_delta(elem(at(picture([sheet, @dark, {:lamp, {@x, -@x, far}, light: 0.5}]), 64), 1), byte, 1)
    # Whole rows of pixels, up to 8 meters to each side. The first lamp ends by itself, the second one at 3 meters, and the cones have their edge at 1.37 and 0.4 meters from the middle.
    for {lamp, opts, reach, cone} <- [{{@x, -@x, 1}, [], 81.17, nil}, {{0.5, 0.3, 1.5}, [reach: 3], 3, nil}, {{@x, -@x, 2}, [toward: {0, 0, -5}, angle: 1.2], 114.8, 1.2}, {{@x, -@x, 2}, [toward: {0, 0, -1}, angle: 0.4, reach: 4], 4, 0.4}] do
      light = if(elem(lamp, 2) == 2, do: 2, else: 1)
      picture = picture([sheet, @dark, {:lamp, lamp, [light: light] ++ opts}])
      for y <- [20, 32, 40], do: near(row(picture, y), for(x <- 0..127, do: curve(shone(place(x, y), lamp, light, reach, cone))))
    end
    # Two meters under the cone of 1.2 the light ends between the pixels 10 and 11 from the middle, and it is whole up to 8.
    assert [a, b, 0] = for(x <- [72, 74, 75], do: elem(at(picture([sheet, @dark, {:lamp, {@x, -@x, 2}, light: 2, toward: {0, 0, -1}, angle: 1.2}]), x), 1))
    assert a > 150 and b > 0 and b < 100
    # A sheet as far as the reach gets nothing, and one a bit nearer something.
    assert [0, more] = for(far <- [2, 1.9], do: elem(at(picture([sheet, @dark, {:lamp, {@x, -@x, far}, reach: 2, light: 4}]), 64), 1))
    assert more > 0
    close()
  end

  test "lamps add up and have colors, one behind the surface gives nothing, and one on the surface gives no wrong number" do
    sheet = sheet()
    black = picture([sheet, @dark])
    assert black |> row() |> Enum.max() == 0
    three = [{{@x, -@x, 2}, 1.0, "ff0000"}, {{-3, 0, 1}, 0.4, "00ff00"}, {{4, 0, 3}, 2, "ffffff"}]
    picture = picture([sheet, @dark | for({lamp, light, color} <- three, do: {:lamp, lamp, light: light, color: color})])
    parts = for {lamp, light, _} <- three, do: for(x <- 0..127, do: shone(place(x), lamp, light, 81.17 * :math.sqrt(light)))
    for {i, colored} <- [{0, 0}, {1, 1}], do: near(for(x <- 0..127, do: elem(at(picture, x), i)), Enum.zip_with([Enum.at(parts, colored), Enum.at(parts, 2)], &curve(Enum.sum(&1))))
    for lamp <- [{0, 0, -1}, {0, 0, -0.001}, {0, 0, 0}, {@x, -@x, 0}], tone <- [:none, :neutral], do: assert(picture([sheet, @dark, {:lamp, lamp, light: 1.0e6}], tone: tone) == picture([sheet, @dark], tone: tone))
    # A tenth of a millimeter over the pixel, and much nearer: that one is white, and the next ones see the lamp only from the side.
    for z <- [1.0e-4, 1.0e-9, 1.0e-25], tone <- [:none, :neutral] do
      picture = picture([sheet, @dark, {:lamp, {@x, -@x, z}}], tone: tone, samples: 1)
      if z == 1.0e-4, do: assert(elem(at(picture, 64), 1) >= 250)
      # The next pixel has NL = 0.0008 and 64 times the light of one meter: 0.05 -> 63.
      assert picture |> row() |> List.delete_at(64) |> Enum.max() <= 80
    end
    # The largest numbers, without a light of no number, which is black here.
    assert at(picture([sheet, @dark | for(_ <- 1..64, do: {:lamp, {@x, -@x, 0.001}, light: 1.0e6})], samples: 1), 64) == {255, 255, 255}
    assert picture([sheet, @dark, {:lamp, {0, 0, 1}, light: 0}, {:lamp, {0, 0, 1}, color: "000000"}, {:lamp, {1.0e30, -1.0e30, 1.0e30}}]) == black
    close()
  end

  test "a lamp that moves, comes or goes makes no new scene, also with shadows" do
    for sun <- [[], [{:sun, {-1, -1, -2}, light: 0.3, shadow: [size: 256]}]] do
      things = [sheet(), @dark | sun]
      black = picture(things)
      input = Card.input(:main)
      pictures = for lamps <- [[{:lamp, {0, 0, 1}, light: 0.3}], [{:lamp, {1, 0, 1}, light: 0.3}], [{:lamp, {1, 0, 1}, light: 0.3, color: "ff0000", toward: {0, 1, -1}}], for(i <- 1..64, do: {:lamp, {i / 8 - 4, 0, 1}, light: 0.05})], do: picture(things ++ lamps)
      assert length(Enum.uniq([black | pictures])) == 5
      assert picture(things) == black
      assert picture([{:sky, {"ffffff", "ffffff"}, light: 0.5} | List.delete(things, @dark)]) != black
      assert Card.input(:main) == input
    end
    # The same in the form for own passes.
    {passes, live} = World.passes([sheet(), @dark], camera: @front, tone: :none)
    :ok = Vole.scene(passes, live: live)
    {_, live} = World.passes([sheet(), @dark, {:lamp, {@x, -@x, 1}}], camera: @front, tone: :none)
    :ok = Card.live(live)
    near(row(Vole.read()), for(x <- 0..127, do: curve(shone(place(x), {@x, -@x, 1}, 1, 81.17))))
    close()
  end

  test "models at many places, models that move, and clear ones get the light" do
    box = model(&Gltf.box/1)
    lamps = [@dark, {:lamp, {0.3, 0.2, 2.5}, light: 2}, {:lamp, {-3, 1, 3}, light: 3, color: "ff8040", toward: {1, 0, -1}}]
    one = picture([{:model, box}, {:model, box, at: {3, 0, 0}} | lamps])
    assert one |> row() |> Enum.max() > 150
    assert picture([{:many, box, [{0, 0, 0}, {3, 0, 0}]} | lamps]) == one
    # A clip that holds the node at 0.
    {json, bytes} = Gltf.box()
    keys = <<0::float-little-32, 1::float-little-32, 0::192>>
    views = [%{buffer: 0, byteOffset: byte_size(bytes), byteLength: 8}, %{buffer: 0, byteOffset: byte_size(bytes) + 8, byteLength: 24}]
    n = length(json.bufferViews)
    clips = %{nodes: [%{mesh: 0}], scenes: [%{nodes: [0]}], bufferViews: json.bufferViews ++ views, buffers: [%{byteLength: byte_size(bytes) + 32}],
      accessors: json.accessors ++ [%{bufferView: n, componentType: 5126, type: "SCALAR", count: 2}, %{bufferView: n + 1, componentType: 5126, type: "VEC3", count: 2}],
      animations: [%{name: "Stay", samplers: [%{input: length(json.accessors), output: length(json.accessors) + 1}], channels: [%{sampler: 0, target: %{node: 0, path: "translation"}}]}],
      materials: [%{pbrMetallicRoughness: %{metallicFactor: 0}}], meshes: [%{primitives: [%{attributes: %{POSITION: 0, NORMAL: 1}, indices: 2, material: 0}]}]}
    moves = {Map.merge(json, clips), bytes <> keys} |> Gltf.write("lamp-moves.glb") |> Model.load!()
    assert picture([{:model, moves, play: "Stay"}, {:model, moves, at: {3, 0, 0}, play: "Stay"} | lamps]) == one
    # Half of the light through a clear sheet over black.
    clear = model(&Gltf.box/1, %{materials: [%{alphaMode: "BLEND", pbrMetallicRoughness: %{metallicFactor: 0, baseColorFactor: [1, 1, 1, 0.5]}}]})
    {solid, glass} = {elem(at(picture([{:model, box} | lamps]), 64), 1), elem(at(picture([{:model, clear} | lamps]), 64), 1)}
    assert_in_delta glass, solid / 2, 2
    close()
  end

  test "the sky of today's numbers has the bytes of no sky, and another one is from above and from below" do
    ball = model(&Gltf.ball(24, &1))
    # From the light of `Vole.World` to sRGB.
    [above, below] = for {r, g, b} <- [{0.20, 0.22, 0.25}, {0.10, 0.09, 0.08}], do: {:srgb, Vole.Paints.curve(r), Vole.Paints.curve(g), Vole.Paints.curve(b), 1}
    things = [{:model, ball, scale: 3}, {:sun, {-1, -2, -1}, light: 0.5}]
    assert picture([{:sky, {above, below}} | things]) == picture(things)
    half = for {r, g, b} <- [{0.10, 0.11, 0.125}, {0.05, 0.045, 0.04}], do: {:srgb, Vole.Paints.curve(r), Vole.Paints.curve(g), Vole.Paints.curve(b), 1}
    assert picture([{:sky, List.to_tuple(half), light: 2} | things]) == picture(things)
    picture = picture([{:model, ball, scale: 3}, {:sky, {"ff0000", "0000ff"}}])
    {r, _, b} = at(picture, 64, 12)
    {s, _, c} = at(picture, 64, 52)
    assert r > b + 50 and c > s + 50
    close()
  end

  test "each mistake has a sentence, and a lamp takes the room of a part" do
    lamp = {:lamp, {0, 1, 0}}
    for {things, text} <- [
      {List.duplicate(lamp, 65), ~r/at most 64 lamps, and here are 65/},
      {[@dark, @dark], ~r/one sky, and here are 2/},
      {[{:lamp, 5}], ~r/the place of a lamp is \{x, y, z\}, and not 5/},
      {[{:lamp, {0, 1, 0}, light: -1}], ~r/light: of a lamp is a number from 0 to 1,000,000, and not -1/},
      {[{:lamp, {0, 1, 0}, color: "red"}], ~r/not a color/},
      {[{:lamp, {0, 1, 0}, reach: 1.0e16}], ~r/reach: of a lamp .* to 1.0e15, and not 1.0e16/},
      {[{:lamp, {0, 1, 0}, angle: 1}], ~r/needs toward:/},
      {[{:lamp, {0, 1, 0}, toward: {0, 0, 0}}], ~r/has a length/},
      {[{:lamp, {0, 1, 0}, toward: {0, 0, 1}, angle: 7}], ~r/from 0.001 to 2 pi, and not 7/},
      {[{:lamp, {0, 1, 0}, bright: true}], ~r/unknown keys \[:bright\]/},
      {[{:sky, {"000000"}}], ~r/a sky are \{above, below\}/},
      {[{:sky, {"000000", "red"}}], ~r/not a color/},
      {[{:sky, {"000000", "000000"}, light: "1"}], ~r/light: of a sky/}
    ], do: assert_raise(ArgumentError, text, fn -> World.show(things) end)
    box = model(&Gltf.box/1)
    boxes = List.duplicate({:model, box}, 21_840)
    assert_raise ArgumentError, ~r/room for 21841 parts of models, and here are 21840, and 2 lamps with the room of one part each/, fn -> World.passes([lamp, lamp | boxes]) end
    {_, live} = World.passes([lamp | boxes])
    assert byte_size(live) <= 1_048_520
    close()
  end
end
