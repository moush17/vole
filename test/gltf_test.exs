# This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
for file <- ["setup", "gltf"], do: Code.require_file("support/#{file}.ex", __DIR__)

# The reader alone needs no card. The numbers that the tests expect are worked out by hand from the lists of test/support/gltf.ex.
defmodule GltfTest do
  use ExUnit.Case
  alias Vole.{Card, Gltf, Model, TestSetup}
  alias Vole.Test.Gltf, as: File3d

  @gb 1024 * 1024 * 1024
  @here {1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0}

  defp read(model, name, uri), do: Gltf.read(File3d.write(model, name, uri), @gb)
  defp read!(model, name \\ "gltf.glb", uri \\ nil), do: with({:ok, model} <- read(model, name, uri), do: model)
  defp error(model, name \\ "gltf.glb", uri \\ nil), do: with({:error, text} <- read(model, name, uri), do: text)
  defp words(bytes, first, count), do: for(<<i::little-32 <- binary_part(bytes, 4 * first, 4 * count)>>, do: i)
  defp points(bytes, first, count), do: for(<<x::float-little-32, y::float-little-32, z::float-little-32 <- binary_part(bytes, 4 * first, 12 * count)>>, do: {x, y, z})
  defp color(bytes, first, count), do: for(<<r::little-16, g::little-16, b::little-16, a::little-16 <- binary_part(bytes, 4 * first, 8 * count)>>, do: {r, g, b, a})
  defp shape(more, attributes \\ %{POSITION: 0}), do: %{meshes: [%{primitives: [Map.merge(%{attributes: attributes}, more)]}]}
  defp near(a, b), do: for({x, y} <- Enum.zip(Tuple.to_list(a), Tuple.to_list(b)), do: assert_in_delta(x, y, 1.0e-6))

  test "one mesh that many nodes show counts each time, and a model ends before it is too large to draw" do
    many = fn count, nodes -> File3d.new([File3d.points([{0, 0, 0}, {1, 0, 0}, {0, 2, 0}]), {5125, "SCALAR", "", %{count: count}}], %{
      accessors: [%{bufferView: 0, componentType: 5126, type: "VEC3", count: 3}, %{componentType: 5125, type: "SCALAR", count: count}],
      meshes: [%{primitives: [%{attributes: %{POSITION: 0}, indices: 1}]}], scenes: [%{nodes: Enum.to_list(0..(nodes - 1))}], nodes: List.duplicate(%{mesh: 0}, nodes)}) end
    read = fn model, max -> Gltf.read(File3d.write(model, "gltf-many.glb"), max) end
    assert {:error, text} = read.(many.(3_000_000, 100), 64 * 1024 * 1024)
    assert text =~ "300000000 corners"
    assert {:error, text} = read.(many.(3, 1000), 1_000_000)
    assert text =~ "max_bytes:"
    far = fn last -> File3d.triangle(%{scenes: [%{nodes: [0]}], nodes: [%{children: [1], scale: List.duplicate(1.0e12, 3)}, %{children: [2], scale: List.duplicate(1.0e12, 3)}, %{mesh: 0, scale: List.duplicate(last, 3)}]}) end
    assert {:ok, _} = read.(far.(1.0e3), 1_000_000)
    assert {:error, text} = read.(far.(1.0e5), 1_000_000)
    assert text =~ "too large"
  end

  test "a triangle with its places only" do
    m = read!(File3d.triangle())
    white = %{color: {1.0, 1.0, 1.0, 1.0}, metallic: 1.0, roughness: 1.0, emissive: {0.0, 0.0, 0.0}, double_sided: false, textures: %{}, normal_scale: 1.0, occlusion_strength: 1.0, alpha: :opaque, cutoff: 0.5, unlit: false}
    assert m.parts == [%{box: {{0.0, 0.0, 0.0}, {1.0, 2.0, 0.0}}, moves: nil, first: 9, count: 3, places: 0, normals: nil, colors: nil, uv0: nil, uv1: nil, tangents: nil, material: white, matrix: @here, mirrored: false, corners: 3, node: nil, skin: nil, targets: nil}]
    assert m.box == {{0.0, 0.0, 0.0}, {1.0, 2.0, 0.0}}
    assert byte_size(m.bytes) == 48
    assert points(m.bytes, 0, 3) == [{0.0, 0.0, 0.0}, {1.0, 0.0, 0.0}, {0.0, 2.0, 0.0}]
    assert words(m.bytes, 9, 3) == [0, 1, 2]
  end

  test "a box and a ball: places, normals and indices, and each front goes counterclockwise" do
    m = read!(File3d.box(%{materials: [%{}, %{pbrMetallicRoughness: %{baseColorFactor: [0.5, 0.25, 1, 0.5], metallicFactor: 0, roughnessFactor: 0.75}, emissiveFactor: [0, 0.5, 0], doubleSided: true}],
      meshes: [%{primitives: [%{attributes: %{POSITION: 0, NORMAL: 1}, indices: 2, material: 1}]}]}))
    [part] = m.parts
    assert part.material == %{color: {0.5, 0.25, 1.0, 0.5}, metallic: 0.0, roughness: 0.75, emissive: {0.0, 0.5, 0.0}, double_sided: true, textures: %{}, normal_scale: 1.0, occlusion_strength: 1.0, alpha: :opaque, cutoff: 0.5, unlit: false}
    assert {part.places, part.normals, part.first, part.count} == {0, 72, 144, 36}
    assert m.box == {{-1.0, -1.0, -1.0}, {1.0, 1.0, 1.0}}
    assert points(m.bytes, 0, 4) == [{1.0, 1.0, -1.0}, {1.0, 1.0, 1.0}, {1.0, -1.0, 1.0}, {1.0, -1.0, -1.0}]
    assert points(m.bytes, 72, 24) == Enum.flat_map([{1.0, 0.0, 0.0}, {-1.0, 0.0, 0.0}, {0.0, 1.0, 0.0}, {0.0, -1.0, 0.0}, {0.0, 0.0, 1.0}, {0.0, 0.0, -1.0}], &List.duplicate(&1, 4))
    assert words(m.bytes, 144, 12) == [0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7]
    out(m, 24)
    ball = read!(File3d.ball(8))
    assert [%{count: 768, places: 0, normals: 459, first: 918}] = ball.parts
    assert hd(points(ball.bytes, 0, 1)) == {0.0, 1.0, 0.0}
    near(elem(ball.box, 0), {-1, -1, -1})
    near(elem(ball.box, 1), {1, 1, 1})
    out(ball, 153)
  end
  defp out(%{bytes: bytes, parts: [part]}, n) do
    {places, normals} = {List.to_tuple(points(bytes, part.places, n)), List.to_tuple(points(bytes, part.normals, n))}
    for [i, j, k] <- Enum.chunk_every(words(bytes, part.first, part.count), 3) do
      [{a, b, c}, {d, e, f}, {g, h, l}] = for v <- [i, j, k], do: elem(places, v)
      {p, q, r, s, t, u} = {d - a, e - b, f - c, g - a, h - b, l - c}
      {x, y, z} = elem(normals, i)
      # The triangles at the ends of the ball have no area.
      assert (q * u - r * t) * x + (r * s - p * u) * y + (p * t - q * s) * z > -1.0e-9
    end
  end

  test "nodes: a tree with places, turns, scales and matrices, and one mesh at some places" do
    half = :math.sqrt(0.5)
    mirror = [-1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 5, 6, 7, 1]
    nodes = [%{translation: [10, 0, 0], children: [1]}, %{rotation: [0, 0, half, half], scale: [2, 2, 2], mesh: 0}, %{matrix: mirror, mesh: 0, children: [3]}, %{scale: [1, -3, 1], mesh: 0}, %{mesh: 0}]
    m = read!(File3d.triangle(%{nodes: nodes, scenes: [%{}, %{nodes: [0, 2]}], scene: 1}))
    assert [a, b, c] = m.parts
    near(a.matrix, {0, -2, 0, 10, 2, 0, 0, 0, 0, 0, 2, 0})
    assert b.matrix == {-1.0, 0.0, 0.0, 5.0, 0.0, 1.0, 0.0, 6.0, 0.0, 0.0, 1.0, 7.0}
    assert c.matrix == {-1.0, 0.0, 0.0, 5.0, 0.0, -3.0, 0.0, 6.0, 0.0, 0.0, 1.0, 7.0}
    assert Enum.map(m.parts, & &1.mirrored) == [false, true, false]
    # The corners go to (10, 0, 0), (10, 2, 0), (6, 0, 0), then (5, 6, 7), (4, 6, 7), (5, 8, 7), and then (5, 6, 7), (4, 6, 7), (5, 0, 7).
    near(elem(m.box, 0), {4, 0, 0})
    near(elem(m.box, 1), {10, 8, 7})
    assert byte_size(m.bytes) == 48
    # A turn around each axis: x goes to y, y to z, and z to x.
    [part] = read!(File3d.triangle(%{nodes: [%{mesh: 0, rotation: [0.5, 0.5, 0.5, 0.5]}]})).parts
    near(part.matrix, {0, 0, 1, 0, 1, 0, 0, 0, 0, 1, 0, 0})
    # With no scene, all roots.
    assert length(read!(File3d.triangle(%{nodes: nodes, scenes: [], scene: nil})).parts) == 4
  end

  test "strips, fans, and indices with 8 and 32 bits" do
    square = File3d.points([{0, 0, 0}, {1, 0, 0}, {0, 1, 0}, {1, 1, 0}, {0, 2, 0}])
    for {mode, list, bits, expected} <- [
      {5, [0, 1, 2, 3, 4], 16, [0, 1, 2, 1, 3, 2, 2, 3, 4]},
      {5, [4, 3, 2, 1], 8, [4, 3, 2, 3, 1, 2]},
      {6, [0, 1, 3, 2], 32, [1, 3, 0, 3, 2, 0]},
      # The rest of a list that is too short for a triangle goes away.
      {4, [0, 1, 2, 2, 1, 3, 4], 8, [0, 1, 2, 2, 1, 3]}
    ] do
      m = read!(File3d.new([square, File3d.indices(list, bits)], shape(%{mode: mode, indices: 1})))
      assert [%{first: 15, count: n}] = m.parts
      assert words(m.bytes, 15, n) == expected
    end
    m = read!(File3d.new([square], shape(%{mode: 5})))
    assert words(m.bytes, 15, 9) == [0, 1, 2, 1, 3, 2, 2, 3, 4]
    # Points and lines give nothing, and the same lists in two parts are there one time.
    prims = for mode <- [0, 1, 2, 3, 4, 4, 5], do: %{attributes: %{POSITION: 0}, mode: mode}
    assert [%{first: 15, count: 3}, %{first: 15, count: 3}, %{first: 18, count: 9}] = read!(File3d.new([square], %{meshes: [%{primitives: prims}]})).parts
    assert error(File3d.new([square], shape(%{mode: 1}))) =~ "has no triangles"
  end

  test "a sparse list, corners that share one view, and colors" do
    {type, kind, places} = File3d.points([{0, 0, 0}, {1, 0, 0}, {0, 1, 0}, {1, 1, 0}])
    sparse = %{sparse: %{count: 2, indices: %{bufferView: 1, componentType: 5121}, values: %{bufferView: 2}}}
    lists = &[{type, kind, places, &1}, File3d.indices([1, 3], 8), File3d.points([{7, 8, 9}, {4, 5, 6}])]
    m = read!(File3d.new(lists.(sparse), shape(%{mode: 5})))
    assert points(m.bytes, 0, 4) == [{0.0, 0.0, 0.0}, {7.0, 8.0, 9.0}, {0.0, 1.0, 0.0}, {4.0, 5.0, 6.0}]
    assert m.box == {{0.0, 0.0, 0.0}, {7.0, 8.0, 9.0}}
    # With no view, the rest is 0.
    m = read!(File3d.new(lists.(Map.put(sparse, :bufferView, nil)), shape(%{mode: 5})))
    assert points(m.bytes, 0, 4) == [{0.0, 0.0, 0.0}, {7.0, 8.0, 9.0}, {0.0, 0.0, 0.0}, {4.0, 5.0, 6.0}]

    # A place, a normal and a color of 4 bytes for each corner, one after the other.
    mixed = for {x, y} <- [{0, 0}, {1, 0}, {0, 1}], into: <<>>, do: <<x::float-little-32, y::float-little-32, 0::32, 0::32, 0::32, 1.0::float-little-32, 255, 128, 0, 51>>
    {json, bytes} = File3d.new([{5121, "SCALAR", mixed}], shape(%{}, %{POSITION: 0, NORMAL: 1, COLOR_0: 2}))
    accessor = fn at, type, kind -> %{bufferView: 0, byteOffset: at, componentType: type, type: kind, count: 3} end
    json = %{json | bufferViews: [%{buffer: 0, byteLength: 84, byteStride: 28}], accessors: [accessor.(0, 5126, "VEC3"), accessor.(12, 5126, "VEC3"), accessor.(24, 5121, "VEC4")]}
    m = read!({json, bytes})
    assert [%{places: 0, normals: 9, colors: 18, first: 24, count: 3}] = m.parts
    assert points(m.bytes, 0, 6) == [{0.0, 0.0, 0.0}, {1.0, 0.0, 0.0}, {0.0, 1.0, 0.0}] ++ List.duplicate({0.0, 0.0, 1.0}, 3)
    assert color(m.bytes, 18, 3) == List.duplicate({65535, 32896, 0, 13107}, 3)
    assert error({put_in(json.bufferViews, [%{buffer: 0, byteLength: 83, byteStride: 28}]), bytes}) =~ "behind the end of bufferViews[0]"
    # Floats are cut at 0 and 1, and a color of three numbers is not clear.
    list = {5126, "VEC3", for(v <- [0.5, 2.0, -1.0, 0.0, 1.0, 0.25, 0.0, 0.0, 0.0], into: <<>>, do: <<v::float-little-32>>)}
    json = shape(%{}, %{POSITION: 0, COLOR_0: 1})
    m = read!(File3d.new([File3d.points([{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]), list], json))
    assert color(m.bytes, 9, 3) == [{32768, 65535, 0, 65535}, {0, 65535, 16384, 65535}, {0, 0, 0, 65535}]
    m = read!(File3d.new([File3d.points([{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]), {5123, "VEC4", <<1, 2, 3, 4, 5, 6, 7, 8>> <> <<0::128>>}], json))
    assert hd(color(m.bytes, 9, 1)) == {0x0201, 0x0403, 0x0605, 0x0807}
  end

  test "a .gltf with its bytes in a file and in itself, and no file that is not below its folder" do
    box = File3d.box()
    same = read!(box)
    assert read!(box, "gltf.gltf") == same
    assert read!(box, "gltf.gltf", :data) == same
    folder = TestSetup.out("gltf files/sub")
    File.mkdir_p!(folder)
    File.write!(Path.join(folder, "a b.bin"), elem(box, 1))
    assert read!(box, "gltf.gltf", "gltf%20files/sub/a%20b.bin") == same
    refused = fn uri, why -> assert(error(box, "gltf files/gltf.gltf", uri) =~ why, uri) end
    File.write!(TestSetup.out("x.bin"), elem(box, 1))
    for uri <- ["../x.bin", "sub/../../x.bin", "%2e%2e/x.bin", "/etc/hostname", TestSetup.out("x.bin"), "http://127.0.0.1/x.bin", "file:///etc/hostname", "C:x.bin", "..\\x.bin", "a%00b", "a%ffb", "%zz", "data:,abc", "data:x;base64,?"], do: refused.(uri, ~r/only files below|wrong data/)
    # Thousands of folders took minutes.
    refused.(String.duplicate("a/", 1400) <> "x.bin", ~r/only files below/)
    refused.(String.duplicate("a/", 40) <> "x.bin", ~r/only files below/)
    refused.("no.bin", "no such file")
    refused.("sub", "not a plain file")
    refused.("data:x;base64,QUJD", "3 bytes")
    if match?({:unix, _}, :os.type()) do
      [link, to, pipe] = for name <- ["link.bin", "link", "pipe"], do: TestSetup.out("gltf files/#{name}")
      for file <- [link, to, pipe], do: File.rm(file)
      File.ln_s!(TestSetup.out("x.bin"), link)
      File.ln_s!("..", to)
      {_, 0} = System.cmd("mkfifo", [pipe])
      for uri <- ["link.bin", "link/x.bin"], do: refused.(uri, "only files below")
      refused.("pipe", "not a plain file")
      assert {:error, text} = Gltf.read(pipe, @gb)
      assert text =~ "not a plain file"
    end
  end

  test "KHR_mesh_quantization: each type of number, as it is and as a part of 1" do
    three = [File3d.points([{0, 0, 0}, {1, 0, 0}, {0, 1, 0}])]
    named = &Map.merge(&1, %{extensionsUsed: ["KHR_mesh_quantization"]})
    # The three numbers of the first corner, and what they are. With a sign the least number is -1, as its neighbor is.
    for {type, code, [a, b, _] = plain, parts} <- [
      {5120, &<<&1::signed>>, [-128, 127, 64], [-1.0, 1.0, 64 / 127]}, {5121, &<<&1>>, [0, 255, 51], [0.0, 1.0, 0.2]},
      {5122, &<<&1::little-signed-16>>, [-32768, 32767, -16384], [-1.0, 1.0, -16384 / 32767]}, {5123, &<<&1::little-16>>, [0, 65535, 13107], [0.0, 1.0, 0.2]}
    ] do
      nine = for v <- plain ++ [1, 0, 0, 0, 1, 0], into: <<>>, do: code.(v)
      for {more, [x, y, z]} <- [{%{}, plain}, {%{normalized: false}, plain}, {%{normalized: true}, parts}] do
        m = read!(File3d.new([{type, "VEC3", nine, more}], named.(shape(%{}))))
        near(hd(points(m.bytes, 0, 1)), {x, y, z})
        assert elem(elem(m.box, 1), 1) >= y - 1.0e-6
        # Only a texture reads its places.
        two = for v <- [a, b, 0, 0, 0, 0], into: <<>>, do: code.(v)
        json = Map.merge(shape(%{material: 0}, %{POSITION: 0, TEXCOORD_0: 1}), %{materials: [%{normalTexture: %{index: 0}}], textures: [%{source: 0}], images: [%{bufferView: 0}]})
        assert {:ok, m} = File3d.new(three ++ [{type, "VEC2", two, more}], named.(json)) |> File3d.write("gltf.glb") |> Gltf.read(@gb, images: false)
        <<u::float-little-32, v::float-little-32>> = binary_part(m.bytes, 4 * hd(m.parts).uv0, 8)
        near({u, v}, {x, y})
      end
      normal = File3d.new(three ++ [{type, "VEC3", nine, %{normalized: true}}], named.(shape(%{}, %{POSITION: 0, NORMAL: 1})))
      if type in [5120, 5122], do: with(m <- read!(normal), do: near(hd(points(m.bytes, hd(m.parts).normals, 1)), List.to_tuple(parts))), else: assert(error(normal) =~ "numbers of the type #{type}")
      # Without the name of the extension, the file is wrong.
      assert error(File3d.new([{type, "VEC3", nine}], shape(%{}))) =~ "numbers of the type #{type}"
      # A file that needs it is as good as one that uses it.
      assert %{parts: [_]} = read!(File3d.new([{type, "VEC3", nine}], Map.put(shape(%{}), :extensionsRequired, ["KHR_mesh_quantization"])))
    end
  end

  test "wrong files give an error that says what is wrong" do
    for {json, why} <- [
      {%{asset: %{version: "1.0"}}, "version 2"}, {%{asset: 3}, "version 2"}, {%{asset: %{version: "2.1", minVersion: "2.1"}}, "newer version"},
      {%{extensionsRequired: ["KHR_draco_mesh_compression"]}, "KHR_draco_mesh_compression"}, {%{extensionsRequired: ["KHR_materials_unlit", "KHR_materials_clearcoat"]}, "KHR_materials_clearcoat"}, {%{extensionsUsed: 3}, "extensionsUsed"},
      {%{nodes: [%{mesh: 0, children: [0]}]}, "two places"}, {%{nodes: [%{children: [1, 1]}, %{mesh: 0}]}, "two places"}, {%{nodes: [%{mesh: 1}]}, "no meshes[1]"},
      {%{nodes: [%{mesh: -1}]}, "no meshes[-1]"}, {%{nodes: [%{mesh: 0.5}]}, "no meshes[0.5]"}, {%{nodes: [3]}, "nodes[0]"}, {%{nodes: %{}}, "nodes"}, {%{scene: 1}, "no scenes[1]"},
      {%{nodes: [%{mesh: 0, matrix: [1]}]}, "matrix"}, {%{nodes: [%{mesh: 0, scale: [1, 1, 1.0e13]}]}, "scale"}, {%{nodes: [%{mesh: 0, translation: [1, "2", 3]}]}, "translation"},
      {%{nodes: [%{mesh: 0, rotation: [0, 0, 0, 0]}]}, "rotation"}, {%{nodes: for(i <- 1..40, do: %{scale: [1.0e9, 1, 1], children: [i]}) ++ [%{mesh: 0}]}, "too far away"},
      {%{accessors: [%{bufferView: 0, componentType: 5126, type: "VEC3", count: 4}]}, "behind the end"}, {%{accessors: [%{bufferView: 0, componentType: 5126, type: "VEC3", count: 3, byteOffset: 4}]}, "behind the end"},
      {%{accessors: [%{bufferView: 0, componentType: 5123, type: "VEC3", count: 3}]}, "5123"}, {%{accessors: [%{bufferView: 0, componentType: 5126, type: "VEC3", count: 0}]}, "count of 0"},
      {%{accessors: [%{componentType: 5126, type: "VEC3", count: 4_000_000_000}]}, "max_bytes"},
      {%{bufferViews: [%{buffer: 0, byteLength: 37}]}, "bufferViews[0] behind"}, {%{bufferViews: [%{buffer: 0, byteOffset: -4, byteLength: 36}]}, "byteOffset of -4"}, {%{bufferViews: [%{buffer: 0, byteLength: 36, byteStride: 8}]}, "byteStride of 8"},
      {%{bufferViews: [%{buffer: 1, byteLength: 36}]}, "no buffers[1]"}, {%{buffers: [%{byteLength: 40}]}, "it needs 40"}, {shape(%{mode: 7}), "mode of 7"}, {shape(%{indices: 1}), "no accessors[1]"},
      {shape(%{indices: 0}), "SCALAR"}, {shape(%{material: 0}), "no materials[0]"}, {%{meshes: [%{primitives: [1]}]}, "meshes[0]"}, {%{meshes: []}, "no meshes[0]"}, {%{nodes: [%{}]}, "no triangles"}
    ], do: assert(error(File3d.triangle(json)) =~ why, inspect(json))

    three = File3d.points([{0, 0, 0}, {1, 0, 0}, {0, 1, 0}])
    for bits <- [8, 16, 32], do: assert(error(File3d.new([three, File3d.indices([0, 1, 3], bits)], shape(%{indices: 1}))) =~ "over the last of 3 corners")
    assert error(File3d.new([three, File3d.points([{0, 0, 1}])], shape(%{}, %{POSITION: 0, NORMAL: 1}))) =~ "3 places and 1 of NORMAL"
    for bad <- [<<0, 0, 0xC0, 0x7F>>, <<0, 0, 0x80, 0x7F>>] do
      list = {5126, "VEC3", bad <> <<0::256>>}
      assert error(File3d.new([list], shape(%{}))) =~ "a place that is no number"
      assert error(File3d.new([three, list], shape(%{}, %{POSITION: 0, COLOR_0: 1}))) =~ "a color that is no number"
    end
    {type, kind, places} = three
    for {places3, why} <- [{[1, 1], "do not rise"}, {[2, 0], "do not rise"}, {[1, 3], "over the last"}] do
      sparse = %{sparse: %{count: 2, indices: %{bufferView: 1, componentType: 5121}, values: %{bufferView: 2}}}
      assert error(File3d.new([{type, kind, places, sparse}, File3d.indices(places3, 8), three], shape(%{}))) =~ why
    end

    path = TestSetup.out("gltf-wrong.glb")
    glb = File3d.glb(File3d.triangle())
    long = "[" <> String.duplicate("9", 1000) <> "]"
    for {bytes, why} <- [{"", "JSON"}, {"glTF", "version"}, {binary_part(glb, 0, 19), "cut off"}, {binary_part(glb, 0, byte_size(glb) - 1), "cut off"}, {"glTF" <> <<1::little-32>> <> binary_part(glb, 8, 40), "version"}, {"[1]", "JSON"}, {"{} {}", "JSON"},
      {"{\"a\": #{long}}", "too long"}, {"{\"a\": [1e999]}", "JSON"}, {String.duplicate("[", 5_000_000), "memory"}] do
      File.write!(path, bytes)
      assert {:error, text} = Gltf.read(path, 64 * 1024 * 1024)
      assert text =~ why
    end
    assert {:error, text} = Gltf.read(TestSetup.out("no.glb"), @gb)
    assert text =~ "no such file"
    # The JSON two times, the places in the file, the places and indices of the model, and its part.
    <<_::binary-12, json::little-32, _::binary>> = glb
    File.write!(path, glb)
    assert {:ok, _} = Gltf.read(path, 2 * json + 36 + 48 + 12 + 2500)
    assert {:error, text} = Gltf.read(path, 2 * json + 36 + 48 + 11 + 2500)
    assert text =~ "max_bytes"
  end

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

  @tag skip: TestSetup.skip()
  test "a model is on the card, and it comes back after a lost card" do
    open()
    path = File3d.write(File3d.box(), "gltf-card.glb")
    {:ok, %{bytes: bytes, box: box, parts: parts}} = Gltf.read(path, @gb)
    assert {:ok, %Model{box: ^box, parts: ^parts} = m} = Model.load(path)
    assert Card.read(m.buffer) == bytes
    # Nobody keeps the bytes in the memory of Elixir.
    refute Enum.any?(Process.get(), &match?({_, ^bytes}, &1))
    lose()
    assert Card.read(m.buffer) == bytes
    # Another file with as many bytes and other parts leaves the buffer empty, and its owner hears it.
    {json, more} = File3d.box()
    File3d.write({put_in(json.meshes, [%{primitives: [%{attributes: %{POSITION: 0}, indices: 2}, %{attributes: %{POSITION: 1}, indices: 2}]}]), more}, "gltf-card.glb")
    lose()
    buffer = m.buffer
    assert_receive {:vole, {:reset, [^buffer]}}, 5000
    assert Card.read(m.buffer) == <<0::size(bit_size(bytes))>>
    :ok = Model.free(m)
    assert {:error, text} = Model.load(path, max_bytes: 100)
    assert text =~ "max_bytes"
    assert_raise ArgumentError, ~r/no such file/, fn -> Model.load!(TestSetup.out("no.glb")) end
    Vole.close()
  end

  @tag skip: TestSetup.skip()
  test "1,000 files with random wrong bytes give a model or an error, and Vole lives" do
    open()
    :rand.seed(:exsss, {3, 14, 15})
    {json, bytes} = File3d.new([Tuple.insert_at(File3d.points(for(i <- 0..7, do: {rem(i, 2), i, 0})), 3, %{sparse: %{count: 2, indices: %{bufferView: 1, componentType: 5123}, values: %{bufferView: 2}}}),
      File3d.indices([1, 6]), File3d.points([{1, 2, 3}, {4, 5, 6}]), File3d.indices([0, 1, 2, 3, 4, 5, 6, 7], 8), {5121, "VEC4", :binary.copy(<<9>>, 32)}],
      %{meshes: [%{primitives: [%{attributes: %{POSITION: 0, COLOR_0: 4}, indices: 3, mode: 5, material: 0}, %{attributes: %{POSITION: 0}, indices: 3}]}], materials: [%{pbrMetallicRoughness: %{metallicFactor: 0.5}}],
        nodes: [%{children: [1, 2], translation: [1, 2, 3]}, %{mesh: 0, rotation: [0, 0, 0, 1]}, %{mesh: 0, matrix: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]}]})
    text = File3d.json(json)
    digits = for {at, _} <- List.flatten(Regex.scan(~r/\d/, text, return: :index)), do: at
    path = TestSetup.out("gltf-random.glb")
    vole = Process.whereis(Vole)
    answers = for i <- 1..1000 do
      File.write!(path, case rem(i, 4) do
        # Any bytes of the file with its heads, of the JSON, and of the numbers. Then other digits in the JSON, which leave it good JSON.
        0 -> TestSetup.changed(File3d.glb({json, bytes}))
        1 -> with(changed <- TestSetup.changed(text), do: glb(changed, bytes))
        2 -> glb(text, TestSetup.changed(bytes))
        3 -> glb(Enum.reduce(1..:rand.uniform(4), text, fn _, text -> with(at <- Enum.random(digits), <<a::binary-size(^at), _, b::binary>> = text, do: <<a::binary, Enum.random(~c"0123456789")::8, b::binary>>) end), bytes)
      end)
      {time, answer} = :timer.tc(fn -> Model.load(path) end)
      assert time < 1_000_000
      case answer do
        {:ok, %Model{} = model} -> :ok = Model.free(model); {rem(i, 4), :ok}
        {:error, text} when is_binary(text) -> refute text =~ "stopped the reader"; {rem(i, 4), :error}
      end
    end
    # Each kind gives both answers.
    assert map_size(Enum.frequencies(answers)) >= 7
    assert Process.whereis(Vole) == vole
    :ok = Vole.show([{:rect, 0, 0, 64, 64, fill: "ff0000"}])
    assert {64, 64, <<255, 0, 0, 255, _::binary>>} = Vole.read()
    Vole.close()
  end
  defp glb(json, bytes), do: <<"glTF", 2::little-32, 28 + byte_size(json) + byte_size(bytes)::little-32, byte_size(json)::little-32, "JSON", json::binary, byte_size(bytes)::little-32, "BIN", 0, bytes::binary>>
end
