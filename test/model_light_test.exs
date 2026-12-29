# The lights of glTF files (`KHR_lights_punctual`): what `Vole.Model` reads, and pictures with `lights:` against the same lamps by hand. This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
for file <- ["setup", "gltf"], do: Code.require_file("support/#{file}.ex", __DIR__)
Code.require_file("../demo/demo.ex", __DIR__)

defmodule ModelLightTest do
  use ExUnit.Case
  @moduletag timeout: 100_000
  alias Vole.{Model, TestSetup, World}
  alias Vole.Test.Gltf
  @moduletag skip: TestSetup.skip()

  @name "KHR_lights_punctual"
  @pi :math.pi()
  # A quarter turn around x, after which -Z looks down.
  @down [-:math.sqrt(0.5), 0, 0, :math.sqrt(0.5)]

  setup do
    TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: {160, 120}, layer: System.get_env("VOLE_LAYER") == "1")
    on_exit(fn -> TestSetup.no_demo() end)
  end

  # A floor of 4 x 4 meters with these lights and these nodes beside it.
  defp file(name, lights, nodes, more \\ %{}) do
    nodes = [%{mesh: 0, scale: [2, 0.1, 2], translation: [0, -0.1, 0]} | nodes]
    json = %{extensionsUsed: [@name], extensions: %{@name => %{lights: lights}}, nodes: nodes, scenes: [%{nodes: Enum.to_list(0..(length(nodes) - 1)) -- Enum.flat_map(nodes, &Map.get(&1, :children, []))}],
      materials: [%{pbrMetallicRoughness: %{baseColorFactor: [0.8, 0.8, 0.8, 1], metallicFactor: 0}}], meshes: [%{primitives: [%{attributes: %{POSITION: 0, NORMAL: 1}, indices: 2, material: 0}]}]}
    json |> Map.merge(more) |> Gltf.box() |> Gltf.write("model-light-#{name}.glb")
  end
  defp holder(i, more \\ %{}), do: Map.merge(%{extensions: %{@name => %{light: i}}}, more)
  defp near?(a, b) when is_number(a) and is_number(b), do: abs(a - b) < 1.0e-6
  defp near?(a, b) when is_tuple(a) and is_tuple(b), do: near?(Tuple.to_list(a), Tuple.to_list(b))
  defp near?([a | as], [b | bs]), do: near?(a, b) and near?(as, bs)
  defp near?(a, b), do: a == b

  test "a file gives its lamps and suns, where its nodes put them" do
    lights = [%{type: "point"}, %{type: "spot", intensity: 100, color: [1, 0.5, 0], range: 7, spot: %{outerConeAngle: 0.5, innerConeAngle: 0.2}}, %{type: "directional", intensity: 2 * @pi}, %{type: "spot", spot: %{}}]
    # The nodes 2 to 5 are in the node 1, which stands to the side, looks down and is three times as large.
    model = Model.load!(file("read", lights, [%{children: [2, 3, 4, 5], translation: [1, 2, 3], rotation: @down, scale: [3, 3, 3]}, holder(0, %{translation: [1, 0, 0]}), holder(1), holder(2), holder(3, %{rotation: [0, 1, 0, 0]})]))
    white = {:linear, 1.0, 1.0, 1.0, 1.0}
    assert near?(model.lights, [
      {:lamp, {4.0, 2.0, 3.0}, [light: 1 / @pi, color: white]},
      {:lamp, {1.0, 2.0, 3.0}, [light: 100 / @pi, color: {:linear, 1.0, 0.5, 0.0, 1.0}, reach: 7.0, toward: {0.0, -1.0, 0.0}, angle: 1.0]},
      {:sun, {0.0, -1.0, 0.0}, [light: 2.0, color: white]},
      {:lamp, {1.0, 2.0, 3.0}, [light: 1 / @pi, color: white, toward: {0.0, 1.0, 0.0}, angle: @pi / 2]}]), inspect(model.lights)
    # A file that needs the extension opens too, and one that does not name it has no lights.
    assert [{:lamp, _, _}] = Model.load!(file("needed", [%{type: "point"}], [holder(0)], %{extensionsRequired: [@name]})).lights
    assert Model.load!(file("none", [%{type: "point"}], [holder(0)], %{extensionsUsed: []})).lights == []
    # A node with no size has no direction, and a wide cone ends at half a ball.
    assert [{:lamp, _, opts}] = Model.load!(file("flat", [%{type: "spot", range: 0, intensity: -4, color: [2, 0, 0], spot: %{outerConeAngle: 9}}], [holder(0, %{scale: [0, 0, 0]})])).lights
    assert near?(opts, [light: 0.0, color: {:linear, 1.0, 0.0, 0.0, 1.0}, toward: {0.0, 0.0, -1.0}, angle: @pi])
    # A wrong light is left out, and the model and the other lights are there.
    good = %{type: "point"}
    for {wrong, n} <- Enum.with_index([%{type: "area"}, %{}, %{type: "point", intensity: "9"}, %{type: "point", intensity: 2.0e12}, %{type: "point", color: [1, 1, 1, 1]}, %{type: "spot", spot: 3}, 7]) do
      assert [{:lamp, _, _}] = Model.load!(file("wrong-#{n}", [wrong, good], [holder(0), holder(1), holder(5), holder(nil)])).lights
    end
    assert Model.load!(file("wrong-list", 5, [holder(0)])).lights == []
    assert [{:lamp, _, opts}] = Model.load!(file("endless", [%{type: "point", range: 3.4e38}], [holder(0)])).lights
    refute opts[:reach]
  end

  test "lights: puts them in the world with the model" do
    model = Model.load!(file("show", [%{type: "point", intensity: 3, color: [1, 0.6, 0.3]}, %{type: "spot", intensity: 9, range: 6, spot: %{outerConeAngle: 0.6}}, %{type: "directional", intensity: 0.5}],
      [holder(0, %{translation: [-1, 1, 0]}), holder(1, %{translation: [1, 1.5, 0], rotation: @down}), holder(2, %{rotation: @down})]))
    block = {:model, model, at: {0, 0.6, 0}, scale: 0.15}
    show = fn things -> assert(World.show([{:sky, {"000000", "000000"}}, block | things], camera: %{from: {0, 5, 5}, to: {0, 0, 0}}, tone: :none) == :ok); Vole.read() end
    [{:lamp, a, one}, {:lamp, b, two}, {:sun, c, three}] = model.lights
    dark = show.([{:model, model}])
    assert show.([{:model, model, lights: false}]) == dark
    lit = show.([{:model, model, lights: true}])
    assert lit != dark
    assert lit == show.([{:model, model}, {:lamp, a, one}, {:lamp, b, two}, {:sun, c, three}])
    # A part of the light, with shadows.
    half = fn opts, shadow -> Keyword.update!(opts, :light, &(&1 * 0.5)) ++ [shadow: shadow] end
    dim = show.([{:model, model, lights: [light: 0.5, shadow: true]}])
    assert dim == show.([{:model, model}, {:lamp, a, half.(one, true)}, {:lamp, b, half.(two, true)}, {:sun, c, half.(three, true)}])
    assert dim != show.([{:model, model, lights: [light: 0.5]}])
    # Twice as large, a quarter turn around the up axis and to the side: x goes to -z. The light stays the same.
    {ax, ay, az} = a
    {bx, by, bz} = b
    moved = show.([{:model, model, at: {0.5, 0, 0}, turn: @pi / 2, scale: 2, lights: true}])
    assert moved == show.([{:model, model, at: {0.5, 0, 0}, turn: @pi / 2, scale: 2}, {:lamp, {0.5 + 2 * az, 2 * ay, -2 * ax}, one}, {:lamp, {0.5 + 2 * bz, 2 * by, -2 * bx}, two}, {:sun, c, three}])
    # With no size, the directions are those of the file.
    assert show.([{:model, model, scale: 0, lights: true}]) == show.([{:model, model, scale: 0}, {:lamp, {0, 0, 0}, one}, {:lamp, {0, 0, 0}, two}, {:sun, c, three}])
    # Lights that the program put there.
    own = %{model | lights: [{:lamp, {0, 1, 0}}, {:lamp, {1, 1, 0}, reach: 5, shadow: true}]}
    assert show.([{:model, own, lights: [light: 2, shadow: false]}]) == show.([{:model, model}, {:lamp, {0, 1, 0}, light: 2}, {:lamp, {1, 1, 0}, light: 2, reach: 5}])
    for {opts, text} <- [{[lights: [shadow: [size: 512]]], "shadow: of lights: is true or false"}, {[lights: 3], "lights: is true, false"}, {[lights: [reach: 3]], "unknown keys [:reach]"}, {[lights: [light: -1]], "light: of a lamp"}, {[lights: [light: "1"]], "light: of lights:"}] do
      assert_raise ArgumentError, ~r/#{Regex.escape(text)}/, fn -> World.show([{:model, model, opts}]) end
    end
    assert_raise ArgumentError, ~r/lights: is for {:model, model}/, fn -> World.show([{:many, model, [{0, 0, 0}], lights: true}]) end
    assert_raise ArgumentError, ~r/one sun, and here are 2/, fn -> World.show([{:model, model, lights: true}, {:sun, {0, -1, 0}}]) end
  end
end
