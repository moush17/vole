# This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
for file <- ["setup", "gltf", "pose"], do: Code.require_file("support/#{file}.ex", __DIR__)

# The movement in a glTF file: its tables in the buffer, and how a model stands with them. The numbers that the tests expect are worked out by hand from glTF 2.0.
defmodule MoveTest do
  use ExUnit.Case
  alias Vole.{Card, Gltf, Model, TestSetup, World}
  alias Vole.Test.Gltf, as: File3d
  alias Vole.Test.Pose

  @gb 1024 * 1024 * 1024
  @none 0xFFFFFFFF
  @h :math.sqrt(0.5)

  defp reals(kind, all), do: {5126, kind, for(v <- List.flatten(all), into: <<>>, do: <<v::float-little-32>>)}
  defp bytes(kind, all), do: {5121, kind, for(v <- List.flatten(all), into: <<>>, do: <<v>>), %{normalized: true}}
  defp shorts(kind, all), do: {5122, kind, for(v <- List.flatten(all), into: <<>>, do: <<v::little-signed-16>>), %{normalized: true}}
  # A matrix that only moves up, column after column.
  defp up(y), do: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, y, 0, 1]

  # An arm of three joints that goes up from 0, with a joint at 0, 1 and 2. Its corners stand at these heights: 0.5, 1.5 and 2.5 with one joint each, then 1 with two of them, and 3 with all.
  # Nodes: 0 to 2 the joints, 3 the arm, 4 a triangle that a clip moves, 5 one that stands still, 6 one with two targets, and 7 is over them all.
  @arm [:places, :joints, :weights, :joints1, :weights1, :bind, :triangle, :shift, :flat, :two, :bend, :step, :jump, :spline, :zero, :shorts, :shown, :three]
  defp arm(lists \\ %{}, json \\ %{}) do
    zero = [0, 0, 0]
    all = Map.merge(%{
      places: File3d.points(for y <- [0.5, 1.5, 2.5, 1, 3], do: {0, y, 0}),
      joints: {5121, "VEC4", <<0, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 0, 1, 99, 0, 0, 1, 0, 0>>},
      # The second one adds up to 4, and the fourth one to 1 with whole numbers in the other list.
      weights: reals("VEC4", [[1, 0, 0, 0], [4, 0, 0, 0], [1, 0, 0, 0], [0.5, 0.5, 0, 0], [0.25, 0.25, 0, 0]]),
      joints1: {5123, "VEC4", for(v <- [List.duplicate(0, 16), 2, 0, 0, 0] |> List.flatten(), into: <<>>, do: <<v::little-16>>)},
      weights1: reals("VEC4", [List.duplicate(0, 16), 0.5, 0, 0, 0]),
      bind: reals("MAT4", [up(0), up(-1), up(-2)]),
      triangle: File3d.points([{0, 0, 0}, {1, 0, 0}, {0, 2, 0}]),
      # Only corner 1 has numbers here.
      shift: {5126, "VEC3", <<1::little-16>>, %{bufferView: nil, count: 3, sparse: %{count: 1, indices: %{bufferView: 7, componentType: 5123}, values: %{bufferView: 8}}}},
      flat: File3d.points([{0, 0, 2}]),
      two: reals("SCALAR", [0, 2]),
      # A quarter around z. The minus says the same turn, and the short way goes there.
      bend: reals("VEC4", [[0, 0, 0, 1], [0, 0, -3 * @h, -3 * @h]]),
      step: reals("VEC3", [zero, [5, 0, 0]]),
      jump: reals("SCALAR", [0, 1]),
      spline: reals("VEC3", [zero, zero, [1, 0, 0], zero, [1, 0, 0], zero]),
      zero: reals("VEC4", [[0, 0, 0, 0], [0, 0, 0, 1], [0, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, -1], [0, 0, 0, 0]]),
      shorts: shorts("VEC4", [[0, 0, 0, 32767], [0, 0, 23170, 23170], [0, 0, 32767, -32768]]),
      shown: bytes("SCALAR", [0, 255, 255, 0, 51, 51]),
      three: reals("SCALAR", [0.5, 1, 4])
    }, lists)
    i = @arm |> Enum.with_index() |> Map.new()
    channel = fn sampler, node, path -> %{sampler: sampler, target: %{node: node, path: path}} end
    File3d.new(Enum.map(@arm, &all[&1]), Map.merge(%{
      nodes: [%{children: [1]}, %{children: [2], translation: [0, 1, 0]}, %{translation: [0, 1, 0]}, %{mesh: 0, skin: 0, translation: [100, 0, 0]}, %{mesh: 1, scale: [2, 2, 2]}, %{mesh: 1, translation: [0, 0, 7]}, %{mesh: 2, weights: [0.5, 0]},
        %{children: [0, 3, 4, 5, 6]}],
      scenes: [%{nodes: [7]}],
      meshes: [%{primitives: [%{attributes: %{POSITION: i.places, JOINTS_0: i.joints, WEIGHTS_0: i.weights, JOINTS_1: i.joints1, WEIGHTS_1: i.weights1}}]}, %{primitives: [%{attributes: %{POSITION: i.triangle}}]},
        %{primitives: [%{attributes: %{POSITION: i.triangle}, targets: [%{POSITION: i.shift}, %{POSITION: i.triangle}]}], weights: [0.25, 0.25]}],
      skins: [%{joints: [0, 1, 2], inverseBindMatrices: i.bind}],
      animations: [
        %{name: "Bend", samplers: [%{input: i.two, output: i.bend}], channels: [channel.(0, 1, "rotation")]},
        %{name: "Step", samplers: [%{input: i.jump, output: i.step, interpolation: "STEP"}], channels: [channel.(0, 0, "translation")]},
        %{samplers: [%{input: i.two, output: i.spline, interpolation: "CUBICSPLINE"}, %{input: i.two, output: i.zero, interpolation: "CUBICSPLINE"}], channels: [channel.(1, 4, "rotation"), channel.(0, 4, "translation")]},
        %{name: "Bend", samplers: [%{input: i.three, output: i.shorts, interpolation: "LINEAR"}, %{input: i.three, output: i.shown}], channels: [channel.(0, 2, "rotation"), channel.(1, 6, "weights"), %{sampler: 0, target: %{path: "pointer"}}]}
      ]}, json))
  end
  defp read(model), do: Gltf.read(File3d.write(model, "move.glb"), @gb)
  defp read!(model), do: with({:ok, model} <- read(model), do: model)
  defp error(lists, json \\ %{}), do: with({:error, text} <- read(arm(lists, json)), do: text)
  defp near(a, b), do: for({x, y} <- Enum.zip(Tuple.to_list(a), Tuple.to_list(b)), do: assert_in_delta(x, y, 1.0e-6))

  test "the tables in the buffer, word by word" do
    %{bytes: b, move: move, clips: clips, parts: [arm, moved, still, shaped]} = read!(arm())
    assert clips == %{"Bend" => 2.0, "Step" => 1.0, "2" => 2.0, "3" => 4.0}
    # Node 7 is the first one, and 3 and 5 are not there.
    assert {nodes, 6} = move.nodes
    assert for(i <- 0..5, do: Pose.words(b, nodes + 16 * i, 4)) == [[@none, 0, 0, 0], [0, 0, 0, 0], [1, 0, 0, 0], [2, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 2]]
    assert Pose.floats(b, nodes + 16 * 2 + 4, 12) == [0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 1.0, 1.0, 1.0, 0.0, 0.0]
    assert Pose.floats(b, nodes + 16 * 4 + 4, 12) == [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 2.0, 2.0, 2.0, 0.0, 0.0]
    assert {weights, 2} = move.weights
    assert Pose.floats(b, weights, 2) == [0.5, 0.0]
    assert {joints, 3} = move.joints
    assert [1, bind, 2, bind1, 3, bind2] = Pose.words(b, joints, 6)
    assert {bind1, bind2} == {bind + 12, bind + 24}
    assert Pose.floats(b, bind1, 12) == [1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, -1.0, 0.0, 0.0, 1.0, 0.0]

    row = fn name, i -> with({first, _} = move.clips[name], do: Pose.words(b, first + 8 * i, 8)) end
    assert %{"Bend" => {_, 1}, "Step" => {_, 1}, "2" => {_, 2}, "3" => {_, 2}} = move.clips
    assert [2, 1, 0, 2, times, values, 4, 0] = row.("Bend", 0)
    assert Pose.floats(b, times, 2) == [0.0, 2.0]
    for {a, b} <- Enum.zip(Pose.floats(b, values, 8), [0, 0, 0, 1, 0, 0, -@h, -@h]), do: assert_in_delta(a, b, 1.0e-6)
    assert [1, 0, 1, 2, _, values, 3, 0] = row.("Step", 0)
    assert Pose.floats(b, values, 6) == [0.0, 0.0, 0.0, 5.0, 0.0, 0.0]
    # The place of a node stands before its turn. Two channels share their times.
    assert [4, 0, 2, 2, ^times, values, 3, 0] = row.("2", 0)
    assert Pose.floats(b, values, 18) == [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0]
    assert [4, 1, 2, 2, ^times, _, 4, 0] = row.("2", 1)
    # Whole numbers: a part of 32767, and the least one is -1. All get the length 1.
    assert [3, 1, 0, 3, times, values, 4, 0] = row.("3", 0)
    for {a, b} <- Enum.zip(Pose.floats(b, values, 12), [0, 0, 0, 1, 0, 0, @h, @h, 0, 0, @h, -@h]), do: assert_in_delta(a, b, 1.0e-6)
    assert [5, 3, 0, 3, ^times, values, 2, 0] = row.("3", 1)
    for {a, b} <- Enum.zip(Pose.floats(b, values, 6), [0, 1, 1, 0, 0.2, 0.2]), do: assert_in_delta(a, b, 1.0e-6)

    # The joint 99 has no weight, so it is 0.
    assert %{node: nil, corners: 5, targets: nil, mirrored: false, skin: %{joints: 0, count: 3, first: first, sets: 2}} = arm
    assert for(i <- 0..9, do: {Pose.halves(b, first + 6 * i), Pose.floats(b, first + 6 * i + 2, 4)}) == [
      {[0, 0, 0, 0], [1.0, 0.0, 0.0, 0.0]}, {[0, 0, 0, 0], [0.0, 0.0, 0.0, 0.0]}, {[1, 0, 0, 0], [1.0, 0.0, 0.0, 0.0]}, {[0, 0, 0, 0], [0.0, 0.0, 0.0, 0.0]}, {[2, 0, 0, 0], [1.0, 0.0, 0.0, 0.0]}, {[0, 0, 0, 0], [0.0, 0.0, 0.0, 0.0]},
      {[0, 1, 0, 0], [0.5, 0.5, 0.0, 0.0]}, {[0, 0, 0, 0], [0.0, 0.0, 0.0, 0.0]}, {[0, 1, 0, 0], [0.25, 0.25, 0.0, 0.0]}, {[2, 0, 0, 0], [0.5, 0.0, 0.0, 0.0]}]
    assert arm.matrix == {1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0}
    assert arm.box == {{0.0, 0.5, 0.0}, {0.0, 3.0, 0.0}}
    assert {moved.node, still.node, shaped.node, moved.skin, still.targets} == {4, nil, 5, nil, nil}
    assert %{first: first, count: 2, weights: 0} = shaped.targets
    places = shaped.places
    assert [shift, @none, @none, ^places, @none, @none] = Pose.words(b, first, 6)
    assert Pose.floats(b, shift, 9) == [0.0, 0.0, 0.0, 0.0, 0.0, 2.0, 0.0, 0.0, 0.0]
    # Half of the first target, whose box is 2 deep.
    assert shaped.box == {{0.0, 0.0, 0.0}, {1.0, 2.0, 1.0}}
  end

  test "how the arm stands: a turn, a step, a spline, a mix, and targets" do
    %{parts: [arm, moved, still, shaped]} = m = read!(arm())
    corners = fn part, clips -> with(pose <- Pose.at(m, clips), do: for(i <- 0..(part.corners - 1), do: Pose.corner(m, part, pose, i))) end
    same = fn part, clips, places -> for({a, b} <- Enum.zip(corners.(part, clips), places), do: near(a, b)) end
    # At rest the arm goes up, and its own node does not count.
    same.(arm, [], [{0, 0.5, 0}, {0, 1.5, 0}, {0, 2.5, 0}, {0, 1, 0}, {0, 3, 0}])
    # All above the elbow goes to the left. The last corner stands between 3 up (a quarter) and 2 left (three quarters).
    left = [{0, 0.5, 0}, {-0.5, 1, 0}, {-1.5, 1, 0}, {0, 1, 0}, {-1.5, 1.5, 0}]
    same.(arm, [{"Bend", 2.0, 1}], left)
    same.(arm, [{"Bend", 9.0, 0.2}], left)
    # A quarter of the time is a quarter of the angle, so 22.5 degrees. A straight way between the numbers has 21.6.
    {s, c} = {:math.sin(:math.pi() / 8), :math.cos(:math.pi() / 8)}
    same.(arm, [{"Bend", 0.5, 1}], [{0, 0.5, 0}, {-0.5 * s, 1 + 0.5 * c, 0}, {-1.5 * s, 1 + 1.5 * c, 0}])
    same.(arm, [{"Step", 0.999, 1}], [{0, 0.5, 0}])
    same.(arm, [{"Step", 1.0, 1}], for({x, y, z} <- [{0, 0.5, 0}, {0, 1.5, 0}, {0, 2.5, 0}, {0, 1, 0}, {0, 3, 0}], do: {x + 5, y, z}))
    # Halfway: half of 1, and 2 seconds times an eighth of the tangent 1. The turn goes through 0 there and stays that of its key.
    same.(moved, [{"2", 1.0, 1}], [{0.75, 0, 0}, {2.75, 0, 0}, {0.75, 4, 0}])
    # A quarter: 5/32 of 1, and 2 times 9/64.
    same.(moved, [{"2", 0.5, 1}], [{0.4375, 0, 0}])
    same.(still, [{"2", 1.0, 1}], [{0, 0, 7}, {1, 0, 7}, {0, 2, 7}])
    # Before the first time it stands as at the first one.
    same.(shaped, [], [{0, 0, 0}, {1, 0, 1}, {0, 2, 0}])
    same.(shaped, [{"3", 0.0, 1}], [{0, 0, 0}, {2, 0, 0}, {0, 4, 0}])
    same.(shaped, [{"3", 0.75, 1}], [{0, 0, 0}, {1.5, 0, 1}, {0, 3, 0}])
    same.(shaped, [{"3", 4.0, 1}], [{0, 0, 0}, {1.2, 0, 0.4}, {0, 2.4, 0}])
    # A mix of a quarter of the step and three quarters of the bend. What one clip does not move is at rest in it. The turn is one part of 0 and three parts of 90 degrees.
    {s, c} = with(half <- :math.atan2(3 * @h, 1 + 3 * @h), do: {:math.sin(2 * half), :math.cos(2 * half)})
    same.(arm, [{"Step", 1.0, 0.5}, {"Bend", 2.0, 1.5}], [{1.25, 0.5, 0}, {1.25 - 0.5 * s, 1 + 0.5 * c, 0}, {1.25 - 1.5 * s, 1 + 1.5 * c, 0}])
  end

  test "normals and tangents of targets, a skin with no matrices, and a node with a matrix" do
    m = read!(File3d.new([File3d.points([{0, 0, 0}, {1, 0, 0}, {0, 2, 0}]), {5121, "VEC4", <<0::96>>}, reals("VEC4", List.duplicate(0, 12)), File3d.points([{0, 0, 1}, {0, 0, 1}, {0, 0, 1}])], %{
      nodes: [%{mesh: 0, skin: 0}, %{matrix: [-1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 3, 4, 5, 1]}], scenes: [%{nodes: [0, 1]}], skins: [%{joints: [1]}],
      meshes: [%{primitives: [%{attributes: %{POSITION: 0, NORMAL: 3, JOINTS_0: 1, WEIGHTS_0: 2}, targets: [%{NORMAL: 0, TANGENT: 0}]}]}]}))
    assert %{parts: [%{skin: %{joints: 0, count: 1, sets: 1}, targets: %{first: first}, normals: normals, mirrored: true} = part], clips: clips, move: %{nodes: {nodes, 2}}} = m
    # A part without tangents needs none of a target.
    assert [@none, shift, @none] = Pose.words(m.bytes, first, 3)
    assert Pose.floats(m.bytes, shift, 9) == [0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 2.0, 0.0]
    assert Pose.floats(m.bytes, normals, 3) == [0.0, 0.0, 1.0]
    assert clips == %{}
    assert [@none, 1, 1, 0] = Pose.words(m.bytes, nodes + 16, 4)
    # No weight at all is the whole weight for the first joint.
    pose = Pose.at(m, [])
    assert for(i <- 0..2, do: Pose.corner(m, part, pose, i)) == [{3.0, 4.0, 5.0}, {2.0, 4.0, 5.0}, {3.0, 6.0, 5.0}]
    assert part.box == {{2.0, 4.0, 5.0}, {3.0, 6.0, 5.0}}
  end

  test "names of clips, one that moves nothing here, and a model with no movement" do
    clip = &%{name: &1, samplers: [%{input: 13, output: 0}], channels: []}
    clips = [clip.("2"), clip.(5), clip.("a"), clip.("a"), %{}, clip.("4"), %{samplers: [%{input: 9, output: 0}], channels: [%{sampler: 0, target: %{node: 0, path: "translation"}}]}]
    still = File3d.triangle()
    assert %{clips: clips} = read!(arm(%{}, %{nodes: [%{}, %{mesh: 1}], scenes: [%{nodes: [1]}], animations: clips}))
    assert clips == %{"2" => 0.0, "1" => 0.0, "a" => 0.0, "3" => 0.0, "4" => 0.0, "5" => 0.0, "6" => 2.0}
    clip = %{channels: [], name: "1"}
    assert %{clips: clips, move: nil} = read!(arm(%{}, %{nodes: [%{mesh: 1}], scenes: [%{nodes: [0]}], animations: [clip, %{}]}))
    assert clips == %{"1" => 0.0, "1_" => 0.0}
    assert %{clips: none, move: nil, bytes: <<_::binary-48>>, parts: [%{node: nil, skin: nil, targets: nil}]} = read!(still)
    assert none == %{}
  end

  test "wrong clips, skins and targets give an error that says what is wrong" do
    assert error(%{two: reals("SCALAR", [2, 2])}) =~ "do not rise"
    assert error(%{two: reals("SCALAR", [-1, 2])}) =~ "do not rise"
    assert error(%{two: reals("SCALAR", [0, 1.0e-45])}) =~ "do not rise"
    for wrong <- [<<0::32, 0x7FC00000::little-32>>, <<0::32, 0x7F800000::little-32>>], do: assert(error(%{two: {5126, "SCALAR", wrong}}) =~ "do not rise")
    assert error(%{two: reals("SCALAR", [0, 1, 2])}) =~ "2 values for the times of a clip, and it needs 3"
    assert error(%{shown: bytes("SCALAR", [0, 1, 2])}) =~ "3 values for the times of a clip, and it needs 6"
    assert error(%{bend: reals("VEC4", List.duplicate(0, 8))}) =~ "no direction"
    assert error(%{zero: reals("VEC4", List.duplicate(0, 24))}) =~ "no direction"
    assert error(%{step: {5126, "VEC3", :binary.copy(<<0x7FC00000::little-32>>, 6)}}) =~ "no number"
    assert error(%{step: shorts("VEC3", List.duplicate(0, 6))}) =~ "type 5122"
    assert error(%{joints: {5121, "VEC4", <<3, 0::152>>}}) =~ "the joint 3 of 3"
    assert error(%{weights: reals("VEC4", [-1 | List.duplicate(0, 19)])}) =~ "weight"
    assert error(%{weights: reals("VEC4", List.duplicate(0, 16))}) =~ "4 of WEIGHTS_0"
    assert error(%{bind: reals("MAT4", [up(0), up(1)])}) =~ "3 joints and 2 matrices"
    assert error(%{bind: {5126, "MAT4", :binary.copy(<<0x7FC00000::little-32>>, 48)}}) =~ "matrix of a joint"
    assert error(%{shift: File3d.points([{0, 0, 0}])}) =~ "3 places and 1 of POSITION"

    {json, _} = arm()
    skin = fn joints -> error(%{}, %{skins: [%{joints: joints}]}) end
    assert skin.([]) =~ "no joints"
    for joint <- [8, -1, "a", nil], do: assert(skin.([0, joint]) =~ "which is no node of its scene")
    node = fn i, change -> error(%{}, %{nodes: List.update_at(json.nodes, i, change)}) end
    assert node.(3, &%{&1 | skin: 1}) =~ "no skins[1]"
    assert node.(2, &Map.put(&1, :children, [0])) =~ "nodes[0] at two places"
    assert node.(2, &Map.put(&1, :children, [2])) =~ "nodes[2] at two places"
    assert node.(5, &Map.put(&1, :children, [1])) =~ "at two places"
    assert node.(1, fn _ -> %{children: [2], matrix: up(1)} end) =~ "matrix in nodes[1]"
    assert node.(6, &%{&1 | weights: [1]}) =~ "a weights of [1]"
    clip = fn channels, sampler -> error(%{}, %{animations: [%{samplers: [sampler], channels: channels}]}) end
    [good] = hd(json.animations).channels
    sampler = hd(hd(json.animations).samplers)
    assert clip.([good, good], sampler) =~ "two channels for one thing"
    assert clip.([%{good | sampler: 1}], sampler) =~ "no sampler 1"
    assert clip.([put_in(good.target.node, 8)], sampler) =~ "no nodes[8]"
    assert clip.([put_in(good.target.path, "color")], sampler) =~ ~s(channel for "color")
    assert clip.([good], Map.put(sampler, :interpolation, "CUBIC")) =~ "interpolation"
    assert error(%{}, %{animations: 5}) =~ "list in animations"
    [_, _, %{primitives: [shaped]}] = json.meshes
    assert error(%{}, %{meshes: List.replace_at(json.meshes, 2, %{primitives: [shaped, %{shaped | targets: [%{}]}]})}) =~ "different numbers of targets"
  end

  test "a small file can not make much work" do
    nodes = fn n, node -> %{nodes: List.duplicate(node, n), scenes: [%{nodes: Enum.to_list(0..(n - 1))}], animations: []} end
    shape = fn targets -> %{meshes: [%{primitives: [%{attributes: %{POSITION: 6}, targets: List.duplicate(%{POSITION: 6}, targets)}]}]} end
    assert error(%{}, Map.merge(nodes.(100, %{mesh: 0}), shape.(1000))) =~ "100100 nodes, joints and weights"
    # A list of places with no bytes, one triangle, and 1,000 targets.
    many = %{triangle: {5126, "VEC3", <<0::96>>, %{bufferView: nil, count: 100_000}}}
    assert error(many, Map.merge(nodes.(1, %{mesh: 0}), shape.(1000))) =~ "too many corners"
    path = File3d.write(arm(many, Map.merge(nodes.(100, %{mesh: 0}), shape.(1))), "move-many.glb")
    assert {:error, text} = Gltf.read(path, 64 * 1024 * 1024)
    assert text =~ "max_bytes"
    # Many skins and clips read the same long lists, and each list is there one time.
    skins = for _ <- 1..2000, do: %{joints: [0], inverseBindMatrices: 5}
    clips = for _ <- 1..5000, do: %{samplers: [%{input: 9, output: 11}], channels: [%{sampler: 0, target: %{node: 0, path: "translation"}}]}
    long = 20_000
    lists = %{joints: {5121, "VEC4", <<0::160>>}, bind: {5126, "MAT4", "", %{bufferView: nil, count: long}}, two: {5126, "SCALAR", for(i <- 1..long, into: <<>>, do: <<i::float-little-32>>)}, step: {5126, "VEC3", "", %{bufferView: nil, count: long}}}
    model = arm(lists, %{skins: skins, animations: clips, scenes: [%{nodes: Enum.to_list(0..2000)}], nodes: [%{} | for(i <- 0..1999, do: %{mesh: 0, skin: i})],
      meshes: [%{primitives: [%{attributes: %{POSITION: 0, JOINTS_0: 1, WEIGHTS_0: 2}}]}]})
    path = File3d.write(model, "move-many.glb")
    {time, answer} = :timer.tc(fn -> Gltf.read(path, @gb) end)
    assert {:ok, %{parts: parts, clips: clips}} = answer
    assert {length(parts), map_size(clips)} == {2000, 5000}
    assert time < 2_000_000
  end

  @tag skip: TestSetup.skip()
  test "the movement is on the card, and it comes back after a lost card when the file has the same tables" do
    open()
    path = File3d.write(arm(), "move-card.glb")
    {:ok, read} = Gltf.read(path, @gb)
    assert {:ok, %Model{} = m} = Model.load(path)
    assert {m.clips, m.move, m.parts, Card.read(m.buffer)} == {read.clips, read.move, read.parts, read.bytes}
    lose()
    assert Card.read(m.buffer) == read.bytes
    # The clip has another length now.
    File3d.write(arm(%{jump: reals("SCALAR", [0, 1.5])}), "move-card.glb")
    lose()
    buffer = m.buffer
    assert_receive {:vole, {:reset, [^buffer]}}, 5000
    assert Card.read(m.buffer) == <<0::size(bit_size(read.bytes))>>
    Vole.close()
  end

  @tag skip: TestSetup.skip()
  test "1,000 files with random wrong bytes in the clips, skins and targets give a model or an error" do
    open()
    :rand.seed(:exsss, {27, 18, 28})
    {json, bytes} = arm()
    text = File3d.json(json)
    # Only the digits of these lists, of the numbers in accessors, and of the nodes.
    digits = for key <- ~w(animations skins meshes accessors nodes), {from, long} = span(text, key), {at, _} <- List.flatten(Regex.scan(~r/\d/, binary_part(text, from, long), return: :index)), do: from + at
    path = TestSetup.out("move-random.glb")
    answers = for i <- 1..1000 do
      File.write!(path, case rem(i, 3) do
        0 -> glb(TestSetup.changed(text), bytes)
        1 -> glb(text, TestSetup.changed(bytes))
        2 -> glb(Enum.reduce(1..:rand.uniform(4), text, fn _, text -> with(at <- Enum.random(digits), <<a::binary-size(^at), _, b::binary>> = text, do: <<a::binary, Enum.random(~c"0123456789")::8, b::binary>>) end), bytes)
      end)
      {time, answer} = :timer.tc(fn -> Model.load(path) end)
      assert time < 1_000_000
      case answer do
        {:ok, model} -> if(model.move, do: (inside(path); shown(model))); :ok = Model.free(model); {rem(i, 3), :ok}
        {:error, text} when is_binary(text) -> refute text =~ "stopped the reader"; {rem(i, 3), :error}
      end
    end
    counts = Enum.frequencies(answers)
    assert map_size(counts) >= 5 and Enum.all?([1, 2], &(counts[{&1, :ok}] > 20 and counts[{&1, :error}] > 20))
    Vole.close()
  end
  # Each word that a shader follows stays in the buffer, so Elixir can work out all poses and places. It raises at a number behind the end.
  defp inside(path) do
    {:ok, m} = Gltf.read(path, @gb)
    for {name, long} <- m.clips, pose = Pose.at(m, [{name, long / 3, 1}]), part <- m.parts, i <- 0..(part.corners - 1), do: Pose.corner(m, part, pose, i)
  end
  # The card moves it, each clip alone and all in a mix. After the clock, the buffer has only numbers.
  defp shown(m) do
    clips = for {name, long} <- m.clips, do: {name, 1, at: long / 3}
    for play <- Enum.map(clips, &[&1]) ++ [Enum.take(clips, 4), nil] do
      assert World.show([{:model, m, play: play, turn: 0.5}], camera: %{from: {0, 1, 9}, to: {0, 0, 0}}) == :ok
      {_, _, _} = Vole.read()
      if Process.get({World, {:room, :main}}) do
        {_, room} = Process.get({World, {:room, :main}})
        <<_::binary-16, bytes::binary>> = Card.read(room)
        # All bits of the exponent say that a number is endless or none.
        assert for(<<_::16, 1::1, _::7, _::1, 127::7 <- bytes>>, do: 1) == [], "not a number, with #{inspect(play)}"
      end
    end
  end
  # Where the list of a key at the top stands in the text.
  defp span(text, key) do
    [{from, long}] = Regex.run(~r/"#{key}":(\[(?:[^\[\]]|(?1))*\])/, text, capture: :first, return: :index)
    {from, long}
  end
  defp glb(json, bytes), do: <<"glTF", 2::little-32, 28 + byte_size(json) + byte_size(bytes)::little-32, byte_size(json)::little-32, "JSON", json::binary, byte_size(bytes)::little-32, "BIN", 0, bytes::binary>>
  # --- on the card ---

  defp open do
    TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: {64, 64}, layer: System.get_env("VOLE_LAYER") == "1")
    on_exit(fn -> try do Supervisor.stop(Demo) catch :exit, _ -> :ok end end)
  end
  defp until(check), do: check.() || (Process.sleep(2); until(check))
  defp lose do
    device = :sys.get_state(Vole).screen.id
    send(Vole, {:frame, :stopped, :sys.get_state(Vole).id, :VK_ERROR_DEVICE_LOST})
    until(fn -> with(st <- :sys.get_state(Vole), do: st.card != nil and st.card.making == 0 and st.screen.id != device) end)
  end

end
