# This file also runs without mix. `Vole.Model.new/2`: models from the numbers of a program, against the same ones from a file.
Process.whereis(ExUnit.Server) || ExUnit.start()
for file <- ["setup", "gltf"], do: Code.require_file("support/#{file}.ex", __DIR__)
Code.require_file("../demo/demo.ex", __DIR__)

defmodule ModelNewTest do
  use ExUnit.Case
  alias Vole.{Card, Model, Paints, TestSetup, World}
  alias Vole.Test.Gltf
  @moduletag skip: TestSetup.skip()

  # From the front: a meter is 16 pixels, and {0, 0} is the pixel {64, 32}.
  @front %{from: {0, 0, 5}, to: {0, 0, 0}, flat: 4}
  @sun {:sun, {-1, -2, -1.5}}
  @triangle %{places: [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}], faces: [{0, 1, 2}]}

  setup do
    test = self()
    :ok = :logger.add_handler(:model_new_test, __MODULE__, %{config: %{to: test}})
    TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: {128, 64}, layer: System.get_env("VOLE_LAYER") == "1")
    on_exit(fn -> :logger.remove_handler(:model_new_test); TestSetup.no_demo() end)
  end
  def log(%{msg: {:string, text}}, %{config: %{to: test}}), do: with(text = IO.chardata_to_string(text), true <- text =~ "Vulkan's test layer", do: send(test, {:layer, text}))
  def log(_, _), do: :ok
  defp close do
    Vole.close()
    refute_received {:layer, _}
  end

  defp picture(things, opts \\ []), do: (assert(World.show(things, Keyword.merge([camera: @front, tone: :none], opts)) == :ok); Vole.read())
  defp at({w, _, pixels}, x, y), do: with(<<r, g, b, _>> <- binary_part(pixels, 4 * (y * w + x), 4), do: {r, g, b})
  defp floats(all), do: for(v <- all, into: <<>>, do: <<v::float-little-32>>)
  defp threes(b), do: for(<<x::float-little-32, y::float-little-32, z::float-little-32 <- b>>, do: {x, y, z})
  # What a list of `Vole.Test.Gltf` has, as binaries for `new/1`.
  defp solid({json, bytes}) do
    [places, normals, indices] = for view <- json.bufferViews, do: binary_part(bytes, view.byteOffset, view.byteLength)
    indices = if(hd(Enum.drop(json.accessors, 2)).componentType == 5123, do: for(<<i::little-16 <- indices>>, into: <<>>, do: <<i::little-32>>), else: indices)
    %{places: places, normals: normals, faces: indices}
  end
  defp sheet(z, half, more \\ %{}), do: Map.merge(%{places: for({x, y} <- [{-1, -1}, {1, -1}, {1, 1}, {-1, 1}], do: {x * half, y * half, z}), faces: [{0, 1, 2}, {0, 2, 3}]}, more)
  # The normals of a part on the card.
  defp normals(model, i \\ 0), do: with(part <- Enum.at(model.parts, i), do: model.buffer |> Card.read() |> binary_part(4 * part.normals, 12 * part.corners) |> threes())

  test "a box has the same numbers and the same picture as from a file, also with lists and without normals" do
    [r, g, b] = for v <- [0x5A, 0x8F, 0x3C], do: Paints.light(v / 255)
    json = %{materials: [%{pbrMetallicRoughness: %{baseColorFactor: [r, g, b, 1], metallicFactor: 0.25, roughnessFactor: 0.5}, emissiveFactor: [0, 0, 1]}], meshes: [%{primitives: [%{attributes: %{POSITION: 0, NORMAL: 1}, indices: 2, material: 0}]}]}
    file = json |> Gltf.box() |> Gltf.write("new-box.glb") |> Model.load!()
    part = Map.merge(solid(Gltf.box()), %{color: "5a8f3c", metallic: 0.25, roughness: 0.5, glow: "0000ff"})
    lists = %{part | places: threes(part.places), normals: threes(part.normals), faces: for(<<a::little-32, b::little-32, c::little-32 <- part.faces>>, do: {a, b, c})}
    turned = [turn: {{1, 1, 0}, 0.6}]
    picture = picture([{:model, file, turned}, @sun])
    assert at(picture, 64, 32) != {0, 0, 0}
    for part <- [part, lists, Map.delete(part, :normals), Map.delete(lists, :normals)] do
      model = Model.new([part])
      assert {model.box, Card.read(model.buffer)} == {file.box, Card.read(file.buffer)}
      assert Enum.map(model.parts, &Map.delete(&1, :material)) == Enum.map(file.parts, &Map.delete(&1, :material))
      assert Map.keys(hd(model.parts).material) == Map.keys(hd(file.parts).material)
      assert picture([{:model, model, turned}, @sun]) == picture
      :ok = Model.free(model)
    end
    close()
  end

  test "without normals a ball is smooth, a large face counts more, and many faces go to many processes" do
    # Each ring ends at the corner where it starts, with corners of its own, so only the corners between have all their faces.
    part = Gltf.ball(32) |> solid() |> Map.delete(:normals)
    for {{{a, b, c}, {x, y, z}}, i} <- part.places |> threes() |> Enum.zip(normals(Model.new([part]))) |> Enum.with_index(), rem(i, 65) not in [0, 64], abs(b) < 0.99, do: assert(a * x + b * y + c * z > 0.999)
    # Two faces with a right angle between them, one four times as large: {0, 0, 4} + {-1, 0, 0}.
    [{x, y, z} | _] = normals(Model.new([%{places: [{0, 0, 0}, {4, 0, 0}, {0, 1, 0}, {0, 0, 1}], faces: [{0, 1, 2}, {0, 2, 3}]}]))
    assert_in_delta x / z, 0.25, 1.0e-6
    assert y == 0
    # The smallest and the largest shapes, and a small face in a part with a very large one.
    for k <- [1.0e-18, 1.0e28], do: assert(normals(Model.new([%{@triangle | places: [{0, 0, 0}, {k, 0, 0}, {0, k, 0}]}])) == List.duplicate({0.0, 0.0, 1.0}, 3))
    small = Model.new([%{places: @triangle.places ++ [{0, 0, 9}, {0, 1.0e5, 9}, {1.0e5, 0, 9}], faces: [{0, 1, 2}, {3, 4, 5}]}])
    assert hd(normals(small)) == {0.0, 0.0, 1.0}
    n = 300
    places = for z <- 1..n, x <- 1..n, into: <<>>, do: floats([x, x, z])
    faces = for z <- 0..(n - 2), x <- 0..(n - 2), a = z * n + x, i <- [a, a + n, a + 1, a + 1, a + n, a + n + 1], into: <<>>, do: <<i::little-32>>
    assert [{x, y, z}] = %{places: places, faces: faces} |> List.wrap() |> Model.new() |> normals() |> Enum.uniq()
    assert_in_delta x, -:math.sqrt(0.5), 1.0e-6
    assert_in_delta y, :math.sqrt(0.5), 1.0e-6
    assert z == 0
    close()
  end

  test "a corner with no face, faces that cancel out and a normal with the length 0 look as a flat sheet" do
    flat = picture([{:model, Model.new([sheet(0, 1)])}, @sun])
    assert elem(at(flat, 64, 32), 0) > 100
    zero = sheet(0, 1, %{normals: List.duplicate({0, 0, 0}, 4)})
    lost = sheet(0, 1) |> Map.update!(:places, &(&1 ++ [{0, 0, 0}]))
    # The sheet and its back share their corners.
    both = sheet(0, 1) |> Map.update!(:faces, &(&1 ++ [{2, 1, 0}, {3, 2, 0}]))
    assert List.last(normals(Model.new([lost]))) == {0.0, 0.0, 0.0}
    assert normals(Model.new([both])) == List.duplicate({0.0, 0.0, 0.0}, 4)
    for part <- [zero, lost, both], do: assert(picture([{:model, Model.new([part])}, @sun]) == flat)
    close()
  end

  test "colors for each corner, as text and as floats in linear light" do
    glow = fn colors, more -> [{:model, Model.new([sheet(0, 1, Map.merge(%{colors: colors, normals: List.duplicate({0, 0, 1}, 4)}, more))])}, {:sun, {0, 0, -1}}] end
    text = picture(glow.(["ff0000", "#0000ff", "0000ff", "ff0000"], %{}))
    assert picture(glow.(floats([1, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 1, 1, 0, 0, 1]), %{})) == text
    {{r, _, b}, {r2, _, b2}} = {at(text, 50, 32), at(text, 78, 32)}
    assert r > 200 and r2 < 100 and b < 100 and b2 > 200
    # The color of the part goes over them.
    assert picture(glow.(List.duplicate("ffffff", 4), %{color: "804020"})) == picture(glow.(List.duplicate("804020", 4), %{color: "ffffff"}))
    kinds = for more <- [%{}, %{color: "ffffffff"}, %{color: "ffffff80"}, %{colors: ["ffffff", "ffffff", "ffffff", "fffffffe"]}, %{colors: floats(List.duplicate(1, 15) ++ [0.5])}], do: hd(Model.new([sheet(0, 1, more)]).parts).material.alpha
    assert kinds == [:opaque, :opaque, :blend, :blend, :blend]
    # The back of a sheet is there with both_sides: alone.
    back = %{@front | from: {0, 0, -5}}
    assert at(picture([{:model, Model.new([sheet(0, 1)])}], camera: back), 64, 32) == {0, 0, 0}
    assert at(picture([{:model, Model.new([sheet(0, 1, %{both_sides: true})])}], camera: back), 64, 32) != {0, 0, 0}
    close()
  end

  # A red sheet, and a clear blue one before its middle.
  defp two, do: Model.new([sheet(-0.5, 1.5, %{color: "ff0000"}), sheet(0.5, 0.75, %{color: "0000ff80"})])

  test "two parts, one of them clear, as :model and as :many, with shadows" do
    model = two()
    assert model.box == {{-1.5, -1.5, -0.5}, {1.5, 1.5, 0.5}}
    # Two things far away, so both worlds have the same images for the shadows.
    far = for k <- [-1, 1], do: {:model, model, at: {1000 * k, 20 * k, 1000 * k}}
    one = picture([{:model, model}, @sun | far])
    many = picture([{:many, model, [{0, 0, 0}]}, @sun | far])
    assert many == one
    {red, _, none} = at(one, 45, 32)
    {less, _, blue} = at(one, 64, 32)
    assert red > less and less > 60 and blue > none + 60
    # What the sun throws: a small sheet over a large one.
    over = Model.new([sheet(-0.5, 1.5), sheet(0.5, 0.25)])
    for thing <- [{:model, over}, {:many, over, [{0, 0, 0}]}] do
      [shadow, bare] = for shadow <- [true, false], do: picture([thing, {:sun, {-1, 0, -1}, shadow: shadow}])
      # A meter behind it, so a meter to the left.
      assert elem(at(shadow, 48, 32), 0) < elem(at(bare, 48, 32), 0) - 50
      assert at(shadow, 80, 32) == at(bare, 80, 32)
    end
    close()
  end

  defp until(check), do: check.() || (Process.sleep(2); until(check))
  test "a lost card brings the model back, and it goes with its owner" do
    model = two()
    before = picture([{:model, model}, @sun])
    bytes = Card.read(model.buffer)
    device = :sys.get_state(Vole).screen.id
    send(Vole, {:frame, :stopped, :sys.get_state(Vole).id, :VK_ERROR_DEVICE_LOST})
    until(fn -> with(st <- :sys.get_state(Vole), do: st.card != nil and st.card.making == 0 and st.screen.id != device) end)
    assert Card.read(model.buffer) == bytes
    assert Vole.read() == before
    refute_received {:vole, {:reset, _}}
    :ok = Model.free(model)
    owner = spawn(fn -> Process.sleep(:infinity) end)
    count = Card.stats().buffers
    Model.new([@triangle], owner: owner)
    assert Card.stats().buffers == count + 1
    Process.exit(owner, :kill)
    until(fn -> Card.stats().buffers == count end)
    close()
  end

  test "each wrong value has its sentence" do
    nan = <<0, 0, 0xC0, 0x7F>>
    colors = List.duplicate("ffffff", 3)
    wrong = [
      {%{places: [{0, 0, 0}, {1, 0}, {0, 1, 0}]}, "has {1, 0} in places:, and there each one is {x, y, z}"}, {%{places: [{0, 0, 0}, {1, 0, 1.0e29}, {0, 1, 0}]}, "with numbers up to 1.0e28"},
      {%{places: [{0, 0, 0}, {1, 0, 1.0e300}, {0, 1, 0}]}, "with numbers up to 1.0e28"}, {%{places: <<0::80>>}, "has places: with 10 bytes, and a corner has 12"}, {%{places: <<0::256, nan::binary>>}, "has a place that is no number"},
      {%{places: floats([0, 0, 0, 1, 0, 0, 0, 1.0e29, 0])}, "has a place that is too far away"}, {%{places: nil}, "has places: nil, and it is a list"}, {%{places: [{0, 0, 0} | 1]}, "and it is a list of {x, y, z}, or a binary"},
      {%{faces: []}, "has no face"}, {%{faces: ""}, "has no face"}, {%{faces: [{0, 1, 3}]}, "has the face {0, 1, 3}, and a face is {a, b, c}"}, {%{faces: [{0, 1, -1}]}, "here are 3 corners"}, {%{faces: [{0, 1.0, 2}]}, "has the face"},
      {%{faces: <<0::64, 3::little-32>>}, "has an index that is over the last of 3 corners"}, {%{faces: <<0::64>>}, "has faces: with 8 bytes, and a face has 12"}, {%{faces: 1..3}, "has faces: 1..3, and it is a list of {a, b, c}"},
      {%{normals: [{0, 0, 1}]}, "has 3 places and 1 of normals:"}, {%{normals: <<0::256, nan::binary>>}, "has a normal that is no number"}, {%{normals: [{0, 0, 1}, {0, 0, "1"}, {0, 0, 1}]}, "in normals:"},
      {%{colors: false}, "colors:"}, {%{colors: ["ffffff"]}, "has 3 places and 1 of colors:"}, {%{colors: ["ffffff", "ffffff", "red"]}, "has something wrong in colors: not a color: \"red\""}, {%{colors: "ffffff"}, "has colors: with 6 bytes, and a corner has 16"},
      {%{colors: floats(List.duplicate(1, 8))}, "has 3 places and 2 of colors:"}, {%{colors: floats(List.duplicate(1, 11)) <> nan}, "has a color that is no number"}, {%{colors: colors, color: nil}, "has something wrong in color: not a color: nil"},
      {%{glow: 5}, "has something wrong in glow: not a color: 5"}, {%{metallic: 2}, "has metallic: 2, and it is a number from 0 to 1"}, {%{roughness: -0.5}, "has roughness: -0.5"}, {%{both_sides: nil}, "has both_sides: nil, and it is true or false"},
      {%{colour: "ffffff"}, "has the unknown key :colour, and the keys are places:, faces:, normals:"}
    ]
    for {change, text} <- wrong do
      e = assert_raise(ArgumentError, fn -> Model.new([@triangle, Map.merge(@triangle, change)]) end)
      assert e.message =~ "the part 1 of the model " and e.message =~ text, "#{inspect(change)}: #{e.message}"
    end
    for {parts, text} <- [{[], "one part or more"}, {@triangle, "one part or more"}, {[nil], "the part 0 of the model needs to be a map with places: and faces:, and not nil"}, {[Map.delete(@triangle, :faces)], "needs to be a map"}, {[@triangle | 1], "a list of maps"}] do
      assert_raise ArgumentError, ~r/#{Regex.escape(text)}/, fn -> Model.new(parts) end
    end
    assert_raise ArgumentError, ~r/unknown keys \[:max_bytes\]/, fn -> Model.new([@triangle], max_bytes: 5) end
    close()
  end
end
