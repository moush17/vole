# This file also runs without mix. With `VOLE_SCREEN` (see demo/demo.ex) the program of the last test has a real window.
Process.whereis(ExUnit.Server) || ExUnit.start()
for file <- ["setup", "gltf"], do: Code.require_file("support/#{file}.ex", __DIR__)
Code.require_file("../demo/demo.ex", __DIR__)

defmodule WorldTest do
  use ExUnit.Case
  alias Vole.{Card, Model, TestSetup, World}
  alias Vole.Test.Gltf
  @moduletag skip: TestSetup.skip()

  # From the front with no perspective: 4 meters are the 64 pixels of the shorter side, so a meter is 16 pixels, and {0, 0} is the pixel {64, 32}.
  @front %{from: {0, 0, 5}, to: {0, 0, 0}, flat: 4}
  @black {0, 0, 0}

  setup do
    test = self()
    :ok = :logger.add_handler(:world_test, __MODULE__, %{config: %{to: test}})
    TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: {128, 64}, layer: System.get_env("VOLE_LAYER") == "1")
    on_exit(fn -> :logger.remove_handler(:world_test); TestSetup.no_demo() end)
  end
  def log(%{msg: {:string, text}}, %{config: %{to: test}}), do: with(text = IO.chardata_to_string(text), true <- text =~ "Vulkan's test layer", do: send(test, {:layer, text}))
  def log(_, _), do: :ok
  defp close do
    Vole.close()
    refute_received {:layer, _}
  end

  # A model with one material. `shape` is a function of `Vole.Test.Gltf` that takes the JSON.
  defp model(name, shape, material, more \\ %{}, attributes \\ %{POSITION: 0, NORMAL: 1}, indices \\ 2) do
    primitive = Map.merge(%{attributes: attributes, material: 0}, if(indices, do: %{indices: indices}, else: %{}))
    %{materials: [material], meshes: [%{primitives: [primitive]}]} |> Map.merge(more) |> shape.() |> Gltf.write("world-#{name}.glb") |> Model.load!()
  end
  defp ball(name, r, g, b, metallic, roughness, attributes \\ %{POSITION: 0, NORMAL: 1}),
    do: model(name, &Gltf.ball(48, &1), %{pbrMetallicRoughness: %{baseColorFactor: [r, g, b, 1], metallicFactor: metallic, roughnessFactor: roughness}}, %{}, attributes)
  # Black metal, and it glows: from the front it gives no light back, so with no sun its color on the screen is 0 or 255 in each part.
  defp glow(name, shape, color, more \\ %{}), do: model(name, shape, Map.merge(%{pbrMetallicRoughness: %{baseColorFactor: [0, 0, 0, 1], metallicFactor: 1}, emissiveFactor: color}, more))
  defp triangle(name, color, more \\ %{}),
    do: model(name, &Gltf.triangle/1, Map.merge(%{pbrMetallicRoughness: %{baseColorFactor: [0, 0, 0, 1], metallicFactor: 1}, emissiveFactor: color}, more), %{}, %{POSITION: 0}, nil)

  defp picture(things, opts \\ []), do: (assert(World.show(things, Keyword.merge([camera: @front, tone: :none], opts)) == :ok); Vole.read())
  defp at({w, _, pixels}, x, y), do: with(<<r, g, b, _>> <- binary_part(pixels, 4 * (y * w + x), 4), do: {r, g, b})
  defp middle(picture), do: at(picture, 64, 32)
  defp near({a, b, c} = color, {d, e, f}, most \\ 3), do: assert(Enum.max([abs(a - d), abs(b - e), abs(c - f)]) <= most, "#{inspect(color)} is not #{inspect({d, e, f})}")
  # The largest difference of a byte.
  defp far({w, h, a}, {w, h, b}), do: Enum.zip_reduce(:binary.bin_to_list(a), :binary.bin_to_list(b), 0, &max(abs(&1 - &2), &3))

  # The sun comes 60 degrees from the right. At the middle of the ball N = V = {0, 0, 1} and L = {sin 60, 0, cos 60}, so NV = 1 and NL = 0.5.
  # H lies between L and V, 30 degrees from both: NH = VH = 0.866025, NH^2 = 0.75, and (1 - VH)^5 = 0.0000432.
  # The light of the sun is pi times `light:`, so each pi goes away. N points at the horizon, so the sky is the middle of its two colors: {0.15, 0.155, 0.165}.
  # The middle of the pixel {64, 32} is half a pixel right of {0, 0} and half a pixel below it. The light on a metal changes quickly there, so the ball stands at `@pixel`.
  # The formulas of the light that hits more than one facet are in `lib/vole/world/shaders.ex`. With NV = 1 no light comes from (1 - VH)^5, and `e` is 0.310345 with the roughness 1 and 0.935720 with 0.5.
  # The specular light of the sun grows by 1 + F0 (1 / e - 1). The clear layer on a surface that is no metal gives k = 0.04 e / (1 - (1 - e) (0.04 + 0.96 / 21)) of the sky back, and the color under it gets 1 - k. That is k = 0.013194 with the roughness 1.
  # The last step is the sRGB curve: 255 (1.055 c^(1/2.4) - 0.055).
  @pixel {1 / 32, -1 / 32, 0}
  @side {:sun, {-:math.sin(:math.pi() / 3), 0, -0.5}}

  test "a plain ball: metallic 0, roughness 1" do
    # a2 = 1: pi D = 1, V = 1 / (2 (NV + NL)) = 1/3, F = 0.04 + 0.96 x 0.0000432 = 0.040041.
    # c = ((1 - F) base + F / 3 x 1.088889) 0.5 + (0.986806 base + 0.013194) sky = (0.959959 base + 0.014533) 0.5 + (0.986806 base + 0.013194) sky
    # red 0.5: 0.247256 + 0.075990 = 0.323246 -> 154.0. green 0.25: 0.127262 + 0.040284 = 0.167545 -> 113.8. blue 0.8: 0.391250 + 0.132435 = 0.523686 -> 191.4
    plain = ball("plain", 0.5, 0.25, 0.8, 0, 1)
    near(middle(picture([{:model, plain, at: @pixel}, @side])), {154, 114, 191})
    # The dark side has the sky alone: 0.075990 -> 77.9, 0.040284 -> 56.5, 0.132435 -> 101.8.
    near(middle(picture([{:model, plain}, {:sun, {0, 0, 1}}])), {78, 56, 102})
    # From above, straight along the up axis, the sky is {0.2, 0.22, 0.25}: 0.101319 -> 89.6, 0.057177 -> 67.6, 0.200660 -> 123.7.
    near(middle(picture([{:model, plain}], camera: %{@front | from: {0, 5, 0}})), {90, 68, 124})
    close()
  end

  test "a metal ball: metallic 1, roughness 0.5" do
    # a = 0.25 and a2 = 0.0625: pi D = 0.0625 / (0.75 (0.0625 - 1) + 1)^2 = 0.0625 / 0.296875^2 = 0.709141.
    # V = 0.5 / (NV sqrt(a2 + (1 - a2) NL^2) + NL sqrt(a2 + (1 - a2) NV^2)) = 0.5 / (sqrt(0.296875) + 0.5 x 1) = 0.5 / 1.044862 = 0.478532. F = base, nearly.
    # With light: 2, c = 0.709141 x 0.478532 x 0.5 x 2 base (1 + 0.068695 base) + k sky (the mirror direction is N here), with k = base e / (1 - (1 - e) (base + (1 - base) / 21)).
    # red 1.0: 0.362658 + 0.15 = 0.512658 -> 189.6. green 0.6: 0.212006 + 0.090628 = 0.302635 -> 149.5. blue 0.2: 0.068814 + 0.031359 = 0.100172 -> 89.1
    metal = ball("metal", 1.0, 0.6, 0.2, 1, 0.5)
    near(middle(picture([{:model, metal, at: @pixel}, Tuple.insert_at(@side, 2, light: 2)])), {190, 149, 89})
    close()
  end

  test "a white sheet in the sun is white, and about 240 with the soft curve" do
    white = model("white", &Gltf.box/1, %{pbrMetallicRoughness: %{metallicFactor: 0}})
    # 0.96 + 0.04 / 4 x 1.088889 + the sky 0.15 is over 1. With the curve: x = 1.1209 - 0.04 = 1.0809, 1 - 0.0576 / 0.5609 = 0.8973, and white stays white, so 0.8973 -> 242.7.
    assert {255, 255, 255} = middle(picture([{:model, white}, {:sun, {0, 0, -1}}]))
    near(middle(picture([{:model, white}, {:sun, {0, 0, -1}}], tone: :neutral)), {243, 243, 243})
    # The color of the sun, and no light at all.
    assert {255, g, _} = middle(picture([{:model, white}, {:sun, {0, 0, -1}, color: "ff0000"}]))
    near({0, g, 0}, {0, 109, 0})
    assert middle(picture([{:model, white}, {:sun, {0, 0, -1}, light: 0}])) == middle(picture([{:model, white}]))
    close()
  end

  test "a near part hides a far one in both orders, and an item lies on top" do
    [red, green] = for {name, color} <- [red: [1, 0, 0], green: [0, 1, 0]], do: glow(name, &Gltf.box/1, color)
    # The green box is behind, and half of it stands out on the right.
    things = [{:model, red}, {:model, green, at: {1, 0, -3}}]
    for camera <- [@front, %{from: {0, 0, 9}, to: {0, 0, 0}, angle: 0.5}], things <- [things, Enum.reverse(things)] do
      picture = picture(things, camera: camera)
      assert middle(picture) == {255, 0, 0}
      assert at(picture, 84, 32) == {0, 255, 0}
      assert at(picture, 40, 32) == @black
    end
    :ok = Vole.show([{:rect, 60, 28, 8, 8, fill: "0000ff"}])
    picture = Vole.read()
    assert {middle(picture), at(picture, 70, 32)} == {{0, 0, 255}, {255, 0, 0}}
    close()
  end

  test "the places on the screen, with and without perspective" do
    red = glow("red", &Gltf.box/1, [1, 0, 0])
    edges = fn picture -> for {x, y} <- [{49, 32}, {78, 32}, {64, 17}, {64, 46}], do: at(picture, x, y) end
    outside = fn picture -> for {x, y} <- [{46, 32}, {81, 32}, {64, 14}, {64, 49}], do: at(picture, x, y) end
    # Flat, 2 meters are 32 pixels, near and far, and also when the camera stands inside of the box.
    for {z, from} <- [{0, 5}, {-50, 5}, {0, 0.5}] do
      picture = picture([{:model, red, at: {0, 0, z}}], camera: %{@front | from: {0, 0, from}})
      assert edges.(picture) == List.duplicate({255, 0, 0}, 4)
      assert outside.(picture) == List.duplicate(@black, 4)
    end
    # The front of the box is 4 meters away. With tan(angle / 2) = 0.5 the shorter side sees 4 meters there, so it is the same picture.
    picture = picture([{:model, red}], camera: %{from: {0, 0, 5}, to: {0, 0, 0}, angle: 2 * :math.atan(0.5)})
    assert edges.(picture) == List.duplicate({255, 0, 0}, 4)
    assert outside.(picture) == List.duplicate(@black, 4)
    # near: cuts the front of the box, and its back has its other side here.
    assert middle(picture([{:model, red}], camera: %{from: {0, 0, 5}, to: {0, 0, 0}, near: 4.5})) == @black
    # Up is up, right is right: the triangle has corners at {0, 0}, {1, 0} and {0, 2}. at:, turn:, scale: and matrix: move it.
    corner = triangle("corner", [1, 0, 0])
    assert at(picture([{:model, corner}]), 66, 20) == {255, 0, 0}
    assert at(picture([{:model, corner, at: {-2, -1, 0}}]), 34, 36) == {255, 0, 0}
    assert at(picture([{:model, corner, turn: {{0, 0, 1}, :math.pi() / 2}}]), 52, 30) == {255, 0, 0}
    assert at(picture([{:model, corner, scale: 0.5}]), 66, 14) == @black
    moved = [{:model, corner, matrix: {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 2, 0, 0, 1}}]
    assert {at(picture(moved), 66, 20), at(picture(moved), 98, 20)} == {@black, {255, 0, 0}}
    # turn: goes from z to x around the up axis: a box that stands one meter to the front comes to the right.
    front = model("pointer", &Gltf.box/1, %{pbrMetallicRoughness: %{baseColorFactor: [0, 0, 0, 1], metallicFactor: 1}, emissiveFactor: [1, 0, 0]}, %{nodes: [%{mesh: 0, translation: [0, 0, 1]}]})
    assert {at(picture([{:model, front, turn: :math.pi() / 2}]), 94, 32), at(picture([{:model, front}]), 94, 32)} == {{255, 0, 0}, @black}
    # Without camera: all of it is in view, also a small model that is far away from 0.
    # The camera looks at the front from the side, with NV = cos 0.5 x cos 0.3 = 0.8384, so black metal gives b / (1 - (1 - e) / 21) = 0.0021 of the sky back: 1.1 and 1.2.
    assert {255, 1, 1} = middle(picture([{:model, red, at: {900, 0, 0}, scale: 0.001}], camera: nil))
    close()
  end

  test "a mirrored part shows its right side, and a part with two sides both" do
    # x to -x. The ball is the same from both sides, so the picture is the same with the light from the right.
    mirror = {-1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}
    ball = ball("plain", 0.5, 0.25, 0.8, 0, 1)
    whole = picture([{:model, ball}, @side])
    assert far(whole, picture([{:model, ball, matrix: mirror}, @side])) <= 6
    assert far(whole, picture([{:model, ball, scale: -1}, @side])) <= 6
    # In the file: two mirrors make none.
    twice = model("twice", &Gltf.ball(48, &1), %{pbrMetallicRoughness: %{baseColorFactor: [0.5, 0.25, 0.8, 1], metallicFactor: 0}}, %{nodes: [%{mesh: 0, scale: [-1, 1, 1]}]})
    for more <- [[], [matrix: mirror]], do: assert(far(whole, picture([{:model, twice, more}, @side])) <= 6)
    # One side of the triangle is there, and from behind there is nothing.
    behind = %{@front | from: {0, 0, -5}}
    {one, two} = {triangle("one", [1, 0, 0]), triangle("two", [1, 0, 0], %{doubleSided: true})}
    # From behind, x goes to the left on the screen, and in the mirror too.
    assert {at(picture([{:model, one}]), 66, 20), at(picture([{:model, one}], camera: behind), 62, 20)} == {{255, 0, 0}, @black}
    assert {at(picture([{:model, one, matrix: mirror}]), 62, 20), at(picture([{:model, one, matrix: mirror}], camera: behind), 66, 20)} == {{255, 0, 0}, @black}
    assert {at(picture([{:model, two}]), 66, 20), at(picture([{:model, two}], camera: behind), 62, 20)} == {{255, 0, 0}, {255, 0, 0}}
    # Inside of a box with two sides, the back wall has its light from the side of the viewer: the normals of the file point away.
    room = model("room", &Gltf.box/1, %{pbrMetallicRoughness: %{baseColorFactor: [0.5, 0.25, 0.8, 1], metallicFactor: 0}, doubleSided: true})
    inside = %{from: {0, 0, 0.5}, to: {0, 0, 0}, angle: 0.5}
    for more <- [[], [matrix: mirror]], do: near(middle(picture([{:model, room, more}, Tuple.insert_at(@side, 2, shadow: false)], camera: inside)), {154, 114, 191})
    close()
  end

  test "wrong normals in the file, and a matrix that makes a model flat" do
    # Each triangle has its own slope then, as with no normals at all.
    material = %{pbrMetallicRoughness: %{baseColorFactor: [0.5, 0.25, 0.8, 1], metallicFactor: 0}}
    none = model("none", &Gltf.ball(8, &1), material, %{}, %{POSITION: 0})
    slopes = picture([{:model, none}, @side])
    assert middle(slopes) != @black
    for {name, word} <- [zero: <<0::32>>, nan: <<0x7FC00000::little-32>>, endless: <<0x7F800000::little-32>>, tiny: <<1::little-32>>] do
      shape = fn json ->
        {json, <<places::binary-size(1836), _::binary-size(1836), rest::binary>>} = Gltf.ball(8, json)
        {json, places <> :binary.copy(word, 459) <> rest}
      end
      assert far(slopes, picture([{:model, model(name, shape, material)}, @side])) <= 1, "#{name}"
    end
    # The ball becomes a disc that faces the viewer, so its middle has the color of the plain ball.
    ball = ball("plain", 0.5, 0.25, 0.8, 0, 1)
    flat = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1}
    near(middle(picture([{:model, ball, matrix: flat}, @side])), {154, 114, 191})
    # A line and a point draw nothing, a mirror of metal has a number in each pixel, and very small and very large models work.
    assert middle(picture([{:model, ball, scale: 0}, @side])) == @black
    assert {_, _, _} = middle(picture([{:model, ball("mirror", 1, 1, 1, 1, 0)}, @side, {:model, ball, at: {3, 0, 0}}]))
    for k <- [1.0e-9, 1.0e9], more <- [[], [camera: nil]], do: near(middle(picture([{:model, none, scale: k}, @side], Keyword.merge([camera: %{from: {0, 0, 5 * k}, to: {0, 0, 0}, flat: 4 * k}], more))), if(more == [], do: middle(slopes), else: middle(picture([{:model, none}, @side], camera: nil))))
    close()
  end

  test "a new camera, place or sun makes no new scene, and another model does" do
    red = glow("red", &Gltf.box/1, [1, 0, 0])
    scene = fn -> :sys.get_state(Vole).windows.main.scene end
    assert middle(picture([{:model, red}, @side])) != @black
    first = scene.()
    # The camera looks beside the box, the box goes away, and it comes back with another sun and another curve.
    assert middle(picture([{:model, red}, @side], camera: %{from: {9, 0, 5}, to: {9, 0, 0}, flat: 4})) == @black
    assert middle(picture([{:model, red, at: {9, 0, 0}}, @side])) == @black
    assert middle(picture([{:model, red}, {:sun, {0, -1, 0}, light: 0.5}], tone: :neutral)) != @black
    assert scene.() === first
    # Another color behind, no smooth edges, a mirror, and another number of models.
    for {things, opts} <- [{[{:model, red}], [back: "102030"]}, {[{:model, red}], [samples: 1]}, {[{:model, red, scale: -1}], []}, {[{:model, red}, {:model, red, at: {2, 0, 0}}], []}] do
      last = scene.()
      picture = picture(things, opts)
      assert scene.() !== last
      assert middle(picture) == {255, 0, 0}
      if opts[:back], do: assert(at(picture, 3, 3) == {16, 32, 48})
    end
    # When another scene took its place, the same world comes back.
    :ok = Vole.scene(nil)
    assert middle(picture([{:model, red}, {:model, red, at: {2, 0, 0}}])) == {255, 0, 0}
    # An empty world is the color behind.
    assert middle(picture([], back: "102030")) == {16, 32, 48}
    close()
  end

  test "a lost card gives the same picture again, and the next call works" do
    ball = ball("plain", 0.5, 0.25, 0.8, 0, 1)
    before = picture([{:model, ball}, @side])
    device = :sys.get_state(Vole).screen.id
    send(Vole, {:frame, :stopped, :sys.get_state(Vole).id, :VK_ERROR_DEVICE_LOST})
    until(fn -> with(st <- :sys.get_state(Vole), do: st.card != nil and st.card.making == 0 and st.screen.id != device) end)
    assert Vole.read() == before
    assert at(picture([{:model, ball, at: {2, 0, 0}}, @side]), 96, 32) == middle(before)
    close()
  end
  test "a card that is lost while a world is made: the next call shows the new world" do
    [box, glass] = for {name, more} <- [{"red", %{}}, {"glass", %{alphaMode: "BLEND"}}], do: model(name, &Gltf.box/1, Map.merge(%{emissiveFactor: [1, 0, 0]}, more))
    picture([{:model, box}])
    # The shader of clear parts is not there yet, so the call waits for it, and then the card is gone.
    many = for i <- 0..299, do: {:model, glass, at: {0, 0, -i}}
    task = Task.async(fn -> until(fn -> with(st <- :sys.get_state(Vole), do: st.card.jobs != %{} and st.card.jobs != [] && send(Vole, {:frame, :stopped, st.id, :VK_ERROR_DEVICE_LOST})) end) end)
    answer = World.show(many, camera: @front)
    Task.shutdown(task)
    assert answer in [:ok, {:error, :new_card}]
    assert World.show(many, camera: @front) == :ok
    assert length(:sys.get_state(Vole).windows.main.scene.fun |> hd() |> Map.fetch!(:draws)) == 300
    assert World.show(many, camera: @front) == :ok
    close()
  end

  defp until(check), do: check.() || (Process.sleep(2); until(check))

  test "passes of a program beside the world" do
    red = glow("red", &Gltf.box/1, [1, 0, 0])
    {passes, live} = World.passes([{:model, red}], camera: @front)
    :ok = Vole.scene(passes, live: live)
    assert middle(Vole.read()) != @black
    {_, live} = World.passes([{:model, red, at: {9, 0, 0}}], camera: @front)
    :ok = Card.live(live)
    assert middle(Vole.read()) == @black
    close()
  end

  test "each mistake has a sentence" do
    red = glow("red", &Gltf.box/1, [1, 0, 0])
    for {things, opts, text} <- [
      {[{:sky, 1}], [], ~r/a world has \{:model, model\}.*\{:sun, direction\} now,.* and not \{:sky, 1\}/},
      {[{:model, red, clip: "Run"}], [], ~r/unknown keys \[:clip\], the allowed keys are: \[:at, :turn, :scale, :matrix, :play, :lights\]/},
      {[{:model, red, play: "Run"}], [], ~r/this model has no clip "Run". It has no clips/},
      {[{:sun, {0, -1, 0}, glow: true}], [], ~r/unknown keys \[:glow\].*\[:light, :color, :shadow\]/},
      {[{:model, "helmet.glb"}], [], ~r/Vole.Model.load/},
      {[{:sun, {0, 0, 0}}], [], ~r/has a length/},
      {[@side, @side], [], ~r/one sun/},
      {[{:model, red, matrix: {1, 0, 0, 5, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}}], [], ~r/column after column/},
      {[{:model, red, scale: 1.0e30, matrix: {1.0e30, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}}], [camera: %{from: {0, 0, 5}, to: {0, 0, 0}}], ~r/too large or too far away/},
      {[{:model, red, scale: 1.0e30, at: {1.0e30, 0, 0}}], [], ~r/more than 1.0e30 meters/},
      {[], [camera: %{from: {0, 0, 0}, to: {0, 0, 0}}], ~r/two places/},
      {[], [camera: %{from: {0, 0, 1}, to: {0, 0, 0}, flat: 1, angle: 1}], ~r/not both/},
      {[], [camera: %{from: {0, 0, 1}, to: {0, 0, 0}, far: 1}], ~r/has no :far/},
      # The same world as in the first call, so only the new values go out.
      {[], [tone: :neutrall], ~r/tone: is/},
      {[], [tone: :bright], ~r/tone: is/},
      {List.duplicate({:model, red}, 21_842), [], ~r/room for 21841 parts/}
    ] do
      assert_raise ArgumentError, text, fn -> World.show(things, opts) end
    end
    # The most that fits.
    {[{:render, draws, _}], live} = World.passes(List.duplicate({:model, red}, 21_841))
    assert [{:draw, _, _, opts}] = draws
    assert opts[:instances] == 21_841 and byte_size(live) <= 1_048_520
    close()
  end

  # Section 1 of the plan, with a model of this file.
  @program ~S"""
  alias Vole.{Model, Orbit, World}
  {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Viewer)
  {:ok, _} = Vole.open(supervisor: Viewer, title: "Helmet", size: {1280, 720})
  helmet = Model.load!("helmet.glb")
  Vole.show([{:text, 20, 40, 18, "ffffff", "Drag to turn", []}])

  loop = fn loop, orbit ->
    World.show([{:model, helmet}, {:sun, {-1, -2, -1}}], camera: orbit)
    receive do
      {:vole, :close} -> Vole.close()
      {:vole, :lost} -> :ok
      {:vole, event} -> loop.(loop, Orbit.event(orbit, event))
    end
  end
  loop.(loop, Orbit.around(helmet))
  """

  test "the program of 14 lines, a drag, another size, and its end" do
    Vole.close()
    TestSetup.no_demo()
    materials = [%{pbrMetallicRoughness: %{baseColorFactor: [0.9, 0.25, 0.1, 1], metallicFactor: 0, roughnessFactor: 0.6}}]
    path = Gltf.box(%{materials: materials, meshes: [%{primitives: [%{attributes: %{POSITION: 0, NORMAL: 1}, indices: 2, material: 0}]}]}) |> Gltf.write("world-helmet.glb")
    window = System.get_env("VOLE_SCREEN") != nil
    options = "#{unless window, do: "window: false, "}layer: #{System.get_env("VOLE_LAYER") == "1"}, size: {1280, 720}"
    program = @program |> String.replace("size: {1280, 720}", options) |> String.replace("\"helmet.glb\"", inspect(path)) |> String.replace("name: Viewer", "name: WorldTest.Viewer") |> String.replace("supervisor: Viewer", "supervisor: WorldTest.Viewer")
    task = Task.async(fn -> Code.eval_string(program) end)
    until(fn -> Process.whereis(Vole) && :sys.get_state(Vole).windows.main.scene end)
    first = Vole.read()
    assert {_, _, _} = first
    scene = :sys.get_state(Vole).windows.main.scene
    # As the window sends them. The camera of the program turns, and nothing new is made.
    for e <- [{:mouse, :down, :left, 600, 300}, {:mouse, :move, 700, 340}, {:mouse, :up, :left, 700, 340}], do: send(task.pid, {:vole, e})
    until(fn -> match?({_, 0}, Process.info(task.pid, :message_queue_len)) and Process.info(task.pid, :status) == {:status, :waiting} end)
    second = Vole.read()
    {w, h, _} = second
    assert Enum.count(for(x <- 0..(w - 1)//8, y <- 0..(h - 1)//8, at(first, x, y) != at(second, x, y), do: 1)) > 1000
    if window do
      # The system says the new size, and no call of the program is needed for the right shape.
      {:ok, _} = Vole.set(:main, size: {400, 400})
      until(fn -> match?({400, _, _}, Vole.read()) end)
      {_, _, _} = small = Vole.read()
      assert elem(at(small, 200, 200), 0) > 100
    end
    assert :sys.get_state(Vole).windows.main.scene.input == scene.input
    send(task.pid, {:vole, :close})
    Task.await(task)
    assert Process.whereis(Vole) == nil
    refute_received {:layer, _}
    try do Supervisor.stop(WorldTest.Viewer) catch :exit, _ -> :ok end
  end
end
