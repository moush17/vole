defmodule Vole.Gltf do
  @moduledoc false
  # Reads the triangles, the images and the movement of a glTF 2.0 file, `.glb` or `.gltf`, for `Vole.Model`.
  #
  # A file can come from a stranger. So the first half checks all of the JSON that the scene uses, and counts the bytes, before it reads one corner. It gives a list of blocks,
  # each one with a function that reads it. The second half plays these functions and puts the blocks one after the other. No name from the file becomes an atom.
  # What the scene does not use is not read, also when it is wrong.

  alias Vole.{Jpeg, Ktx2, Png, Webp}
  alias Vole.Card.Desk

  # The process that reads has as many words of memory for the JSON as a part of `max_bytes:`, between 32 MB and 1 GB.
  @words {4 * 1024 * 1024, 128 * 1024 * 1024}
  @most 0xFFFFFFFFFFFF
  @types %{5120 => 1, 5121 => 1, 5122 => 2, 5123 => 2, 5125 => 4, 5126 => 4}
  @kinds %{"SCALAR" => 1, "VEC2" => 2, "VEC3" => 3, "VEC4" => 4, "MAT4" => 16}
  @extensions ~w(KHR_materials_unlit KHR_materials_emissive_strength KHR_texture_transform KHR_mesh_quantization KHR_texture_basisu EXT_texture_webp KHR_lights_punctual)
  # In this order the numbers of `moves` stand in the buffer, and `Vole.World.Shaders` reads them so.
  @textures [:color, :metallic_roughness, :normal, :occlusion, :emissive]
  # As the most corners of one draw in `Vole.Card.Passes`, but for a whole model: a small file can show one mesh many times.
  @corners 268_435_456
  # One place of a compute shader finds the whole pose, so its nodes, joints and weights have a limit together. The other one is for all corners that move, each one with its targets.
  @pose 65_536
  @moves 67_108_864
  @none 0xFFFFFFFF
  # Over each float of 32 bits.
  @far 1.0e39
  @here {1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0}

  def corners, do: @corners
  @doc false
  def moves, do: @moves

  @doc """
  Gives `{:ok, %{bytes: bytes, box: box, parts: parts, images: images, clips: clips, move: move, lights: lights}}` or `{:error, text}`, see `Vole.Model`. `max` is the most bytes of the file and the model together.
  A texture of a part has the `key` of its image here, and the options of its sampler. With `images: false` the images are not looked at.
  """
  def read(path, max, opts \\ []) do
    {least, most} = @words
    words = max |> div(32) |> max(least) |> min(most)
    # The process ends with the model as its reason, as in `Vole.Font`. Its end also closes the files.
    {pid, ref} = :erlang.spawn_opt(fn -> exit({:model, made(path, max, opts[:images] != false)}) end, [:monitor, max_heap_size: %{size: words, kill: true, error_logger: false}])
    receive do
      {:DOWN, ^ref, _, ^pid, {:model, answer}} -> answer
      {:DOWN, ^ref, _, _, :killed} -> {:error, "the model #{path} needs too much memory"}
      {:DOWN, ^ref, _, _, _} -> {:error, "the model #{path} stopped the reader, and the log says why"}
    end
  end

  defp made(path, max, images) do
    st = %{path: path, left: max, max: max, json: %{}, bin: nil, buffers: %{}, meshes: %{}, seen: %{}, known: %{}, order: [], blocks: [], at: 0, parts: [], lights: [], images: %{}, extensions: []}
    {json, st} = json(st)
    named = list(json, "extensionsUsed") ++ list(json, "extensionsRequired")
    st = %{st | extensions: Enum.filter(@extensions, &(&1 in named))}
    st = %{st | json: Map.new(~w(accessors buffers bufferViews images materials meshes nodes samplers scenes skins textures), &{&1, List.to_tuple(list(json, &1))})}
    st = put_in(st.json["lights"], List.to_tuple(right(fn -> list(extension(st, json, "KHR_lights_punctual") || %{}, "lights") end) || []))
    st = walk(st, roots(st, json), nil, @here)
    st.parts == [] && wrong("has no triangles in its scene")
    corners = st.parts |> Enum.map(& &1.count) |> Enum.sum()
    corners <= @corners || wrong("has #{corners} corners of triangles in its scene, and the most is #{@corners}")
    {clips, skins, move, st} = move(st, json)
    {images, st} = if(images, do: Enum.map_reduce(st.images, st, &image/2), else: {[], st})
    {bytes, boxes} = st.blocks |> Enum.reverse() |> Enum.map_reduce(%{}, fn {at, read}, boxes ->
      case read.() do
        {bytes, box} -> {bytes, Map.put(boxes, at, box)}
        bytes -> {bytes, boxes}
      end
    end)
    skins = Map.new(skins, fn {i, skin} -> {i, reach(skin, boxes[skin.bind])} end)
    parts = for part <- Enum.reverse(st.parts), do: part |> boxed(boxes, skins) |> Map.delete(:from)
    box = parts |> Enum.map(& &1.box) |> Enum.reduce(&around/2)
    for corner <- Tuple.to_list(box), v <- Tuple.to_list(corner), do: abs(v) <= 1.0e28 || wrong("is too large")
    {:ok, %{bytes: IO.iodata_to_binary(bytes), box: box, parts: parts, lights: Enum.reverse(st.lights), images: images, move: move, clips: Map.new(clips, fn {name, clocks} -> {name, clocks |> Enum.map(&boxes[&1]) |> Enum.max(fn -> 0.0 end)} end)}}
  catch
    {:wrong, why} -> {:error, "the model #{path} #{why}"}
  end
  defp wrong(why), do: throw({:wrong, why})

  # --- the file ---

  defp json(%{path: path} = st) do
    size = size(path, "")
    {at, n, bin} = case bytes(path, 0, min(size, 20)) do
      <<"glTF", 2::little-32, all::little-32, n::little-32, "JSON">> when all <= size and 20 + n <= all -> {20, n, bin(path, 20 + n, all)}
      <<"glTF", 2::little-32, _::binary>> -> wrong("is cut off, or its first part is no JSON")
      <<"glTF", _::binary>> -> wrong("has another version than 2")
      _ -> {0, size, nil}
    end
    # A text with a backslash in it stands in the memory a second time.
    st = spend(%{st | bin: bin}, 2 * n)
    # A number with a million digits takes minutes.
    whole = fn digits -> if(byte_size(digits) > 400, do: wrong("has a number that is too long"), else: String.to_integer(digits)) end
    json = case JSON.decode(bytes(path, at, n), nil, integer: whole) do
      {%{} = json, _, ""} -> json
      _ -> wrong("is no glTF file, because its JSON is wrong")
    end
    case json["asset"] do
      %{"version" => "2." <> _} = asset -> asset["minVersion"] in [nil, "2.0"] || wrong("needs a newer version of glTF than 2.0")
      _ -> wrong("has no asset with version 2")
    end
    case list(json, "extensionsRequired") -- @extensions do
      [] -> {json, st}
      [name | _] -> wrong("needs the extension #{show(name)}, which Vole does not have")
    end
  end
  # The second part of a `.glb` has the bytes, and others mean nothing here.
  defp bin(path, at, all) do
    case at + 8 <= all && bytes(path, at, 8) do
      <<n::little-32, "BIN", 0>> when at + 8 + n <= all -> {path, at + 8, n}
      <<_::32, "BIN", 0>> -> wrong("is cut off")
      _ -> nil
    end
  end

  # Only a plain file has a size that holds, and a pipe would wait with no end.
  defp size(path, name) do
    case File.stat(path) do
      {:ok, %{type: :regular, size: size}} -> size
      {:ok, _} -> wrong(name <> "is not a plain file")
      {:error, why} -> wrong(name <> "can not be read: #{:file.format_error(why)}")
    end
  end
  defp bytes(_, _, 0), do: ""
  defp bytes({:bytes, b}, at, n), do: binary_part(b, at, n)
  defp bytes(path, at, n) do
    with {:ok, f} <- :file.open(path, [:raw, :binary, :read]), read = :file.pread(f, at, n), _ = :file.close(f), {:ok, b} when byte_size(b) == n <- read do
      b
    else
      {:error, why} -> wrong("can not be read: #{:file.format_error(why)}")
      _ -> wrong("became shorter while Vole read it")
    end
  end

  # Before something takes memory, its bytes go off from `max_bytes:`.
  defp spend(st, n) when n <= st.left, do: %{st | left: st.left - n}
  defp spend(st, _), do: wrong("needs more than #{st.max} bytes, the max_bytes: of Vole.Model.load/2")

  # `{from, at, size}` of a buffer, one time for each.
  defp buffer(%{buffers: known} = st, i) when is_map_key(known, i), do: {known[i], st}
  defp buffer(st, i) do
    b = item(st, "buffers", i)
    n = whole(b, "byteLength", nil, 1, @most)
    {{_, _, has} = found, st} = case b["uri"] do
      nil when i == 0 and st.bin != nil -> {st.bin, st}
      "data:" <> data -> inside(st, data, "buffers[#{i}]")
      uri when is_binary(uri) -> {beside(st, uri), st}
      _ -> wrong("has no bytes for buffers[#{i}]")
    end
    n <= has || wrong("has #{has} bytes for buffers[#{i}], and it needs #{n}")
    found = put_elem(found, 2, n)
    {found, %{st | buffers: Map.put(st.buffers, i, found)}}
  end
  defp inside(st, data, name) do
    with [_, text] <- :binary.split(data, ";base64,"), st = spend(st, div(byte_size(text) * 3, 4)), {:ok, b} <- Base.decode64(text, padding: false) do
      {{{:bytes, b}, 0, byte_size(b)}, st}
    else
      _ -> wrong("has a wrong data: address in #{name}")
    end
  end
  # Only a file below the folder of the model. `Path.safe_relative/2` also looks where links go.
  defp beside(st, uri) do
    folder = Path.dirname(st.path)
    # `safe_relative` takes seconds for a path with hundreds of folders.
    with true <- byte_size(uri) <= 3000, false <- uri =~ ~r/%(?![0-9A-Fa-f]{2})/, name = URI.decode(uri), true <- String.valid?(name), false <- String.contains?(name, [":", "\\", "\0"]), true <- length(Path.split(name)) <= 32, {:ok, name} <- Path.safe_relative(name, folder) do
      path = Path.join(folder, name)
      {path, 0, size(path, "names #{show(uri)}, which ")}
    else
      _ -> wrong("names #{show(uri)}, and Vole reads only files below the folder of the model")
    end
  end

  # --- the JSON ---

  defp show(v), do: inspect(v, limit: 3, printable_limit: 60)
  defp list(map, key) do
    case map[key] do
      nil -> []
      all when is_list(all) -> all
      _ -> wrong("has something else than a list in #{key}")
    end
  end
  defp item(st, key, i) do
    all = st.json[key]
    if is_integer(i) and i >= 0 and i < tuple_size(all), do: map(elem(all, i), "#{key}[#{i}]"), else: wrong("has no #{key}[#{show(i)}]")
  end
  defp map(%{} = map, _), do: map
  defp map(_, name), do: wrong("has something else than an object in #{name}")
  # What an object has for an extension that the file names, or nil.
  defp extension(st, map, name) do
    more = if(name in st.extensions, do: map(map["extensions"] || %{}, "extensions"), else: %{})
    more[name] && map(more[name], name)
  end
  # The number types of a corner, with those of `KHR_mesh_quantization` when the file names it.
  defp small_types(st, types, more), do: if("KHR_mesh_quantization" in st.extensions, do: more ++ types, else: types)
  defp whole(map, key, default, least, most) do
    case map[key] do
      nil when default != nil -> default
      v when is_integer(v) and v >= least and v <= most -> v
      v -> wrong("has a #{key} of #{show(v)}")
    end
  end
  # As many numbers as in `default`.
  defp numbers(map, key, default) do
    case map[key] do
      nil -> default
      all when is_list(all) and length(all) == length(default) -> Enum.map(all, &number(&1, key))
      v -> wrong("has a #{key} of #{show(v)}")
    end
  end
  # Elixir raises when a product gets too large for a float, so each number has a limit here, and each product in `small/1`.
  defp number(v, _) when is_number(v) and abs(v) <= 1.0e12, do: v * 1.0
  defp number(v, key), do: wrong("has a #{key} with #{show(v)}")
  defp small(v), do: if(abs(v) <= 1.0e30, do: v, else: wrong("has places that are too far away"))

  # --- the nodes ---

  # With no scene, the nodes that are in no other one.
  defp roots(%{json: %{"scenes" => {}, "nodes" => nodes}}, _) do
    inner = for node <- Tuple.to_list(nodes), i <- list(map(node, "nodes"), "children"), into: %{}, do: {i, true}
    for i <- 0..(tuple_size(nodes) - 1)//1, not is_map_key(inner, i), do: i
  end
  defp roots(st, json), do: st |> item("scenes", json["scene"] || 0) |> list("nodes")

  # A node has one place in the tree, so this also ends when a node is inside of itself.
  defp walk(st, nodes, parent, matrix) do
    Enum.reduce(nodes, st, fn i, st ->
      node = item(st, "nodes", i)
      is_map_key(st.seen, i) && wrong("has nodes[#{i}] at two places of its tree")
      matrix = times(matrix, matrix(node))
      st = %{st | seen: Map.put(st.seen, i, parent), order: [i | st.order]}
      st = if node["mesh"] == nil, do: st, else: mesh(st, i, node, matrix)
      st = light(st, right(fn -> light(st, node, matrix) end))
      walk(st, list(node, "children"), i, matrix)
    end)
  end

  # A light that is wrong is left out, because the model is there without it. So this gives nil in place of an error.
  defp right(read), do: (try do read.() catch {:wrong, _} -> nil end)
  defp light(st, nil), do: st
  # Many nodes can have the same light.
  defp light(st, light), do: %{spend(st, 500) | lights: [light | st.lights]}
  # A light goes along -Z of its node, and the scale of the node changes nothing of it. The file has candela and lux. A white sheet needs pi of them to be white, and that is `light: 1.0` of a world.
  defp light(st, node, {_, _, c, x, _, _, f, y, _, _, k, z}) do
    more = extension(st, node, "KHR_lights_punctual")
    light = more && item(st, "lights", more["light"])
    light && light(light, {x, y, z}, {c, f, k})
  end
  defp light(light, {x, y, z}, {c, f, k}) do
    one = fn map, key, default -> if(map[key] == nil, do: default, else: max(number(map[key], key), 0.0)) end
    [r, g, b] = for v <- numbers(light, "color", [1.0, 1.0, 1.0]), do: v |> max(0.0) |> min(1.0)
    opts = [light: one.(light, "intensity", 1.0) / :math.pi(), color: {:linear, r, g, b, 1.0}]
    # Some files have the largest float for a light with no end.
    range = light["range"]
    lamp = if(is_number(range) and range >= 1.0e-10 and range <= 1.0e12, do: opts ++ [reach: range * 1.0], else: opts)
    long = :math.sqrt(c * c + f * f + k * k)
    # A node with the scale 0 has no direction, and then its light goes along that of the file.
    toward = if(long > 1.0e-15, do: {-c / long, -f / long, -k / long}, else: {0.0, 0.0, -1.0})
    case light["type"] do
      "directional" -> {:sun, toward, opts}
      "point" -> {:lamp, {x, y, z}, lamp}
      "spot" ->
        half = (light["spot"] || %{}) |> map("spot") |> one.("outerConeAngle", :math.pi() / 4)
        {:lamp, {x, y, z}, lamp ++ [toward: toward, angle: 2 * (half |> max(0.0005) |> min(:math.pi() / 2))]}
      other -> wrong("has a light of the type #{show(other)}")
    end
  end

  # Three rows with four numbers. The file has columns, and its last row is always 0, 0, 0, 1.
  defp matrix(%{"matrix" => m} = node) when m != nil do
    [a, b, c, _, d, e, f, _, g, h, i, _, x, y, z, _] = numbers(node, "matrix", List.duplicate(0.0, 16))
    {a, d, g, x, b, e, h, y, c, f, i, z}
  end
  defp matrix(node) do
    [x, y, z, a, b, c, d, p, q, r] = rest(node)
    {(1 - 2 * (b * b + c * c)) * p, 2 * (a * b - c * d) * q, 2 * (a * c + b * d) * r, x,
     2 * (a * b + c * d) * p, (1 - 2 * (a * a + c * c)) * q, 2 * (b * c - a * d) * r, y,
     2 * (a * c - b * d) * p, 2 * (b * c + a * d) * q, (1 - 2 * (a * a + b * b)) * r, z}
  end
  # Its place, its turn with the length 1, and its scale.
  defp rest(node), do: numbers(node, "translation", [0.0, 0.0, 0.0]) ++ (node |> numbers("rotation", [0.0, 0.0, 0.0, 1.0]) |> turn()) ++ numbers(node, "scale", [1.0, 1.0, 1.0])
  defp turn([a, b, c, d]) do
    long = a * a + b * b + c * c + d * d
    long > 1.0e-6 || wrong("has a rotation with no direction")
    k = 1 / :math.sqrt(long)
    [a * k, b * k, c * k, d * k]
  end
  defp times({a, b, c, x, d, e, f, y, g, h, i, z}, {k, l, m, u, n, o, p, v, q, r, s, w}) do
    {small(a * k + b * n + c * q), small(a * l + b * o + c * r), small(a * m + b * p + c * s), small(a * u + b * v + c * w + x),
     small(d * k + e * n + f * q), small(d * l + e * o + f * r), small(d * m + e * p + f * s), small(d * u + e * v + f * w + y),
     small(g * k + h * n + i * q), small(g * l + h * o + i * r), small(g * m + h * p + i * s), small(g * u + h * v + i * w + z)}
  end
  defp mirrored?({a, b, c, _, d, e, f, _, g, h, i, _}), do: a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g) < 0

  # The box around a box that a matrix moved.
  defp moved({{x0, y0, z0}, {x1, y1, z1}}, {a, b, c, x, d, e, f, y, g, h, i, z}) do
    side = fn a, b, c, at, first, last -> at + first.(a * x0, a * x1) + first.(b * y0, b * y1) + last.(c * z0, c * z1) end
    {{side.(a, b, c, x, &min/2, &min/2), side.(d, e, f, y, &min/2, &min/2), side.(g, h, i, z, &min/2, &min/2)},
     {side.(a, b, c, x, &max/2, &max/2), side.(d, e, f, y, &max/2, &max/2), side.(g, h, i, z, &max/2, &max/2)}}
  end
  @doc false
  # The box around two boxes.
  def around({a, b}, {c, d}), do: {both(a, c, &min/2), both(b, d, &max/2)}
  defp both({a, b, c}, {d, e, f}, which), do: {which.(a, d), which.(b, e), which.(c, f)}

  # --- the parts ---

  # Many nodes can show one mesh, and its blocks are there one time. `from` is the node with its skin, and what `move/2` and `boxed/3` need of the part.
  defp mesh(st, node, %{"mesh" => i} = json, matrix) do
    {parts, st} = case st.meshes do
      %{^i => parts} -> {parts, st}
      _ ->
        {parts, st} = st |> item("meshes", i) |> list("primitives") |> Enum.flat_map_reduce(st, &part(&2, map(&1, "meshes[#{i}]")))
        match?([_, _ | _], Enum.uniq_by(parts, &(&1.targets && &1.targets.count))) && wrong("has parts with different numbers of targets in meshes[#{i}]")
        {parts, %{st | meshes: Map.put(st.meshes, i, parts)}}
    end
    mirrored = mirrored?(matrix)
    # A part takes about 2.5 KB in the memory of the program, also when its mesh is there one time.
    st = spend(st, 2500 * length(parts))
    %{st | parts: Enum.reduce(parts, st.parts, fn part, all ->
      # A skin without joints in the corners means nothing.
      skin = if(part.from.attributes["JOINTS_0"], do: json["skin"])
      [Map.merge(part, %{matrix: if(skin, do: @here, else: matrix), mirrored: mirrored, from: Map.merge(part.from, %{node: node, skin: skin})}) | all]
    end)}
  end

  # Points and lines, and corners with no place, give nothing.
  defp part(st, prim) do
    attributes = map(prim["attributes"], "attributes")
    mode = whole(prim, "mode", 4, 0, 6)
    if mode < 4 or attributes["POSITION"] == nil do
      {[], st}
    else
      {material, moves, st} = material(st, prim["material"])
      {places, st} = accessor(st, attributes["POSITION"], ["VEC3"], small_types(st, [5126], [5120, 5121, 5122, 5123]))
      n = places.count
      {indices, st} = if prim["indices"] == nil, do: {%{type: nil, count: n, cost: 0, read: fn -> "" end}, st}, else: accessor(st, prim["indices"], ["SCALAR"], [5121, 5123, 5125])
      count = 3 * if(mode == 4, do: div(indices.count, 3), else: max(indices.count - 2, 0))
      if count == 0 do
        {[], st}
      else
        {at, st} = block(st, {"POSITION", attributes["POSITION"]}, 12 * n, places.cost, fn -> places(places) end)
        {normals, st} = corners(st, attributes, "NORMAL", n, 12, ["VEC3"], small_types(st, [5126], [5120, 5122]), &floats(&1, false))
        {colors, st} = corners(st, attributes, "COLOR_0", n, 8, ["VEC3", "VEC4"], [5121, 5123, 5126], &colors/1)
        # Only what a texture reads. glTF gives tangents a meaning only beside normals.
        # A whole number is always a part of 1 there, but with the extension only when `normalized` says so.
        types = small_types(st, [5121, 5123, 5126], [5120, 5122])
        uvs = fn set, st -> if(Enum.any?(material.textures, fn {_, t} -> t.set == set end), do: corners(st, attributes, "TEXCOORD_#{set}", n, 8, ["VEC2"], types, &uvs(&1, &1.whole and 5120 in types)), else: {nil, st}) end
        {uv0, st} = uvs.(0, st)
        {uv1, st} = uvs.(1, st)
        {tangents, st} = if(normals && material.textures[:normal], do: corners(st, attributes, "TANGENT", n, 16, ["VEC4"], small_types(st, [5126], [5120, 5122]), &floats(&1, false)), else: {nil, st})
        {moves, st} = if(moves, do: block(st, {:moves, prim["material"]}, byte_size(moves), 0, fn -> moves end), else: {nil, st})
        {first, st} = block(st, {:indices, prim["indices"], mode, n}, 4 * count, indices.cost + 4 * indices.count, fn -> indices.read.() |> wide(indices.type, n) |> triangles(mode, count) end)
        {targets, shifts, st} = targets(st, list(prim, "targets"), n, normals, tangents)
        {[%{first: first, count: count, corners: n, node: nil, skin: nil, targets: targets, from: %{attributes: attributes, shifts: shifts}, places: at, normals: normals, colors: colors, uv0: uv0, uv1: uv1, tangents: tangents, moves: moves, material: material}], st}
      end
    end
  end
  defp corners(st, attributes, name, n, size, kinds, types, read) do
    if attributes[name] == nil do
      {nil, st}
    else
      {a, st} = accessor(st, attributes[name], kinds, types)
      a.count == n || wrong("has #{n} places and #{a.count} of #{name}")
      block(st, {name, attributes[name]}, size * n, a.cost, fn -> read.(a) end)
    end
  end
  defp places(a), do: with(b <- floats(a, a.whole), do: {b, box(b)})
  # A table with three first words for each morph target: what it adds to the places, the normals and the tangents. It has only what the part has too. `shifts` are the first words of the places.
  defp targets(st, [], _, _, _), do: {nil, [], st}
  defp targets(st, targets, n, normals, tangents) do
    {all, st} = Enum.map_reduce(targets, st, fn target, st ->
      target = map(target, "a target")
      {places, st} = corners(st, target, "POSITION", n, 12, ["VEC3"], small_types(st, [5126], [5120, 5121, 5122, 5123]), &places/1)
      {normals, st} = if(normals, do: corners(st, target, "NORMAL", n, 12, ["VEC3"], small_types(st, [5126], [5120, 5122]), &floats(&1, false)), else: {nil, st})
      {tangents, st} = if(tangents, do: corners(st, target, "TANGENT", n, 12, ["VEC3"], small_types(st, [5126], [5120, 5122]), &floats(&1, false)), else: {nil, st})
      {[places, normals, tangents], st}
    end)
    # No other block begins at this word, so the key is new.
    {first, st} = block(st, {:targets, st.at}, 12 * length(all), 0, fn -> for(one <- all, at <- one, do: <<at || @none::little-32>>) end)
    {%{first: first, count: length(all)}, Enum.map(all, &hd/1), st}
  end
  # The number of the first word of a block. Each one ends at a whole word.
  defp block(%{known: known} = st, key, _, _, _) when is_map_key(known, key), do: {known[key], st}
  defp block(st, key, size, cost, read) do
    st = spend(st, size + cost)
    {st.at, %{st | at: st.at + div(size, 4), known: Map.put(st.known, key, st.at), blocks: [{st.at, read} | st.blocks]}}
  end

  defp material(st, i) do
    m = if(i == nil, do: %{}, else: item(st, "materials", i))
    base = map(m["pbrMetallicRoughness"] || %{}, "pbrMetallicRoughness")
    one = fn map, key -> if(map[key] == nil, do: 1.0, else: number(map[key], key)) end
    alpha = case m["alphaMode"] do nil -> :opaque; "OPAQUE" -> :opaque; "MASK" -> :mask; "BLEND" -> :blend; other -> wrong("has an alphaMode of #{show(other)}") end
    cutoff = if(m["alphaCutoff"] == nil, do: 0.5, else: max(number(m["alphaCutoff"], "alphaCutoff"), 0.0))
    # With no light only the color counts.
    unlit = extension(st, m, "KHR_materials_unlit") != nil
    glow = max(one.(extension(st, m, "KHR_materials_emissive_strength") || %{}, "emissiveStrength"), 0.0)
    infos = [base["baseColorTexture"], base["metallicRoughnessTexture"], m["normalTexture"], m["occlusionTexture"], m["emissiveTexture"]]
    infos = for {kind, info} <- Enum.zip(@textures, infos), info != nil, info = map(info, "a texture of materials[#{i}]"), kind == :color or not unlit, do: {kind, info}
    {textures, st} = Enum.reduce(infos, {%{}, st}, fn {kind, info}, {all, st} ->
      case texture(st, info, kind) do
        {texture, st} -> {Map.put(all, kind, texture), st}
        nil -> {all, st}
      end
    end)
    # Two rows with three numbers for each texture, or nil when none has a transform.
    moves = for {kind, info} <- infos, more = extension(st, info, "KHR_texture_transform"), into: %{}, do: {kind, move(more)}
    moves = if(moves != %{}, do: for(kind <- @textures, v <- moves[kind] || [1.0, 0.0, 0.0, 0.0, 1.0, 0.0], into: <<>>, do: <<v::float-little-32>>))
    {%{alpha: alpha, cutoff: cutoff, unlit: unlit, color: base |> numbers("baseColorFactor", [1.0, 1.0, 1.0, 1.0]) |> Enum.map(&unit/1) |> List.to_tuple(), metallic: unit(one.(base, "metallicFactor")), roughness: unit(one.(base, "roughnessFactor")),
      emissive: m |> numbers("emissiveFactor", [0.0, 0.0, 0.0]) |> Enum.map(&(unit(&1) * glow)) |> List.to_tuple(), double_sided: m["doubleSided"] == true,
      textures: textures, normal_scale: one.(m["normalTexture"] || %{}, "scale"), occlusion_strength: unit(one.(m["occlusionTexture"] || %{}, "strength"))}, moves, st}
  end
  # The turn is counterclockwise as a person sees the image, where v goes down. The formula in the text of the extension turns the other way, but the viewer of Khronos and three.js do this.
  defp move(more) do
    [x, y] = numbers(more, "offset", [0.0, 0.0])
    [p, q] = numbers(more, "scale", [1.0, 1.0])
    [angle] = numbers(%{"rotation" => more["rotation"] && [more["rotation"]]}, "rotation", [0.0])
    {s, c} = {:math.sin(angle), :math.cos(angle)}
    [c * p, s * q, x, -s * p, c * q, y]
  end

  # One with no source needs an extension that Vole does not have or that the file does not name, so it is left out.
  defp texture(st, info, kind) do
    t = item(st, "textures", info["index"])
    from = &(extension(st, t, &1) || %{})["source"]
    # Erlang/OTP 27 cannot unpack Zstandard, which many files of KHR_texture_basisu have. There another source of the same texture goes first.
    source = if(Code.ensure_loaded?(:zstd), do: from.("KHR_texture_basisu")) || from.("EXT_texture_webp") || t["source"] || from.("KHR_texture_basisu")
    # The transform can name another set of places.
    more = extension(st, info, "KHR_texture_transform") || %{}
    info = if(more["texCoord"] == nil, do: info, else: more)
    if source != nil do
      s = if(t["sampler"] == nil, do: %{}, else: item(st, "samplers", t["sampler"]))
      one = fn key, default, all -> v = s[key] || default; if(is_map_key(all, v), do: all[v], else: wrong("has a #{key} of #{show(v)}")) end
      {near, mipmaps} = one.("minFilter", 9987, %{9728 => {true, false}, 9729 => {false, false}, 9984 => {true, true}, 9985 => {false, true}, 9986 => {true, true}, 9987 => {false, true}})
      # shortcut: a sampler of Vole has one filter for near and far, and that is the one for near.
      near = one.("magFilter", if(near, do: 9728, else: 9729), %{9728 => true, 9729 => false})
      [x, y] = for key <- ["wrapS", "wrapT"], do: one.(key, 10497, %{10497 => :repeat, 33071 => :clamp, 33648 => :mirror})
      # A color is light in the curve of sRGB, and the others are plain numbers. So an image that is both is there two times.
      key = {source, kind in [:color, :emissive]}
      sampler = if(near, do: [filter: :nearest, wrap: {x, y}], else: [wrap: {x, y}, anisotropy: 8])
      {%{key: key, sampler: sampler, set: whole(info, "texCoord", 0, 0, 1)}, %{st | images: Map.update(st.images, key, mipmaps, &(&1 or mipmaps))}}
    end
  end

  # What `pixels/1` needs. The bytes of the file and of the pixels go off here, and nothing is unpacked before.
  defp image({{i, light} = key, mipmaps}, st) do
    {item, name} = {item(st, "images", i), "images[#{i}]"}
    {{from, at, n}, st} = case item do
      %{"uri" => "data:" <> data} -> inside(st, data, name)
      %{"uri" => uri} when is_binary(uri) -> {beside(st, uri), st}
      %{"bufferView" => i} when i != nil -> with({found, _, st} <- view(st, i), do: {found, st})
      _ -> wrong("has no bytes for #{name}")
    end
    st = spend(st, n)
    file = bytes(from, at, n)
    {w, h} = case file do
      <<137, "PNG\r\n", 26, 10, _::32, "IHDR", w::32, h::32, _::binary>> -> {w, h}
      # With no size in it, the reader says what is wrong.
      <<255, 0xD8, _::binary>> -> Jpeg.size(file) || {0, 0}
      <<"RIFF", _::32, "WEBP", _::binary>> -> Webp.size(file) || {0, 0}
      <<0xAB, "KTX 20", _::binary>> -> Ktx2.size(file) || {0, 0}
      _ -> wrong("has something else than a PNG, JPEG, WebP or KTX2 file in #{name}")
    end
    # A KTX2 file has its smaller copies in it, and they are always used. A new card gets the format of this one.
    {ktx2, blocks} = {Ktx2.ktx2?(file), Desk.blocks?()}
    room = Desk.bytes(if(ktx2 and blocks, do: :bc7, else: :rgba8), w, h)
    st = spend(st, if(mipmaps or ktx2, do: div(4 * room, 3), else: room))
    # The bytes of a file stay in the file, and those of a `data:` address stay in the memory, without the rest of their buffer.
    from = if(is_binary(from), do: {from, at, n}, else: {{:bytes, :binary.copy(file)}, 0, n})
    {%{key: key, name: "#{name} of the model #{st.path}", from: from, format: if(light, do: :srgba8, else: :rgba8), mipmaps: mipmaps, blocks: blocks}, st}
  end

  @doc "The pixels of one of the `images` of `read/3`, as `{width, height, bytes}` with the alpha beside the color. A KTX2 file gives a `Vole.Ktx2`, which has its own format: BC7, or pixels on a card without BC. A broken one raises an `ArgumentError` with its name. glTF says that a color profile does not count."
  def pixels(%{name: name, from: {from, at, n}} = one) do
    case bytes(from, at, n) do
      <<255, _::binary>> = file -> Jpeg.read(name, file, profile: false)
      <<"RIFF", _::binary>> = file -> Webp.read(name, file, profile: false)
      <<0xAB, _::binary>> = file -> Ktx2.read(name, file, one.blocks, one.format == :srgba8)
      file -> Png.read(name, file, profile: false)
    end
  catch
    {:wrong, why} -> raise ArgumentError, "#{name} #{why}"
  end
  defp unit(v), do: v |> max(0.0) |> min(1.0)

  # --- the movement ---

  # Gives `{clips, skins, move, st}`. `clips` has the name of each clip with the first words of its times. `Vole.Model` says what `move` has, and what `node`, `skin` and `targets` of a part are.
  defp move(st, json) do
    clips = json |> list("animations") |> Enum.with_index() |> Enum.map(fn {clip, i} -> channels(st, map(clip, "animations[#{i}]"), "animations[#{i}]") end)
    if clips == [] and not Enum.any?(st.parts, &(&1.targets || &1.from.skin)), do: {[], %{}, nil, st}, else: move(st, list(json, "animations"), clips)
  end
  defp move(st, names, clips) do
    # What a clip moves, also with a node above it.
    own = for clip <- clips, {i, way, _} <- clip, way < 3, into: %{}, do: {i, true}
    moving = st.order |> Enum.reverse() |> Enum.reduce(own, fn i, all -> if(is_map_key(all, st.seen[i]), do: Map.put(all, i, true), else: all) end)
    {skins, {bones, st}} = st.parts |> Enum.map(& &1.from.skin) |> Enum.uniq() |> Enum.reject(&is_nil/1) |> Enum.map_reduce({0, st}, &skin/2)
    shapes = for %{targets: %{count: n}, from: %{node: i}} <- st.parts, into: %{}, do: {i, n}
    # Only the nodes that lead to something that moves, with all that are above them.
    needed = for %{from: %{node: i, skin: nil}} <- st.parts, is_map_key(moving, i), into: Map.new(shapes, fn {i, _} -> {i, true} end), do: {i, true}
    needed = for {_, skin} <- skins, i <- skin.joints, into: needed, do: {i, true}
    needed = Enum.reduce(st.order, needed, fn i, all -> if(is_map_key(all, i), do: Map.put(all, st.seen[i], true), else: all) end)
    order = for i <- Enum.reverse(st.order), is_map_key(needed, i), do: i
    numbers = order |> Enum.with_index() |> Map.new()
    weights = shapes |> Map.values() |> Enum.sum()
    all = map_size(numbers) + bones + weights
    all <= @pose || wrong("moves #{all} nodes, joints and weights, and the most is #{@pose}")

    {nodes, {_, firsts}} = Enum.map_reduce(order, {0, %{}}, fn i, {at, firsts} ->
      node = item(st, "nodes", i)
      is_map_key(own, i) and node["matrix"] != nil && wrong("has a matrix in nodes[#{i}], and a clip that moves it")
      n = shapes[i] || 0
      {kind, rest} = if(node["matrix"] == nil, do: {0, rest(node) ++ [0.0, 0.0]}, else: {1, Tuple.to_list(matrix(node))})
      {[<<numbers[st.seen[i]] || @none::little-32, kind::little-32, at::little-32, n::little-32>> | reals(rest)], {at + n, Map.put(firsts, i, at)}}
    end)
    still = for i <- order, n = shapes[i], node = item(st, "nodes", i), do: %{"weights" => node["weights"] || item(st, "meshes", node["mesh"])["weights"]} |> numbers("weights", List.duplicate(0.0, n))
    {nodes, st} = block(st, :nodes, 64 * map_size(numbers), 0, fn -> nodes end)
    {rest, st} = block(st, :weights, 4 * weights, 0, fn -> Enum.map(still, &reals/1) end)
    {joints, st} = block(st, :joints, 8 * bones, 0, fn -> for({_, skin} <- skins, {i, k} <- Enum.with_index(skin.joints), do: <<numbers[i]::little-32, skin.bind + 12 * k::little-32>>) end)

    # The matrix of each node at rest, for the boxes.
    matrices = if(skins == [], do: %{}, else: Enum.reduce(order, %{nil => @here}, &Map.put(&2, &1, times(&2[st.seen[&1]], matrix(item(st, "nodes", &1))))))
    skins = Map.new(skins, fn {i, skin} -> {i, Map.put(skin, :matrices, Enum.map(skin.joints, &matrices[&1]))} end)
    still = shapes |> Map.keys() |> Enum.sort_by(&firsts[&1]) |> Enum.zip(still) |> Map.new()
    {parts, {_, st}} = Enum.map_reduce(st.parts, {0, st}, fn part, {done, st} ->
      %{node: i, skin: skin} = part.from
      {skin, st} = if(skin == nil, do: {nil, st}, else: bones(st, part, skins[skin]))
      targets = part.targets && Map.put(part.targets, :weights, firsts[i])
      moves = skin != nil or targets != nil
      done = done + if(moves, do: part.corners * (1 + (shapes[i] || 0)), else: 0)
      done <= @moves || wrong("moves too many corners with their targets, and the most is #{@moves}")
      # The moved corners of one such model: a place, a normal and a tangent.
      st = if(moves, do: spend(st, 40 * part.corners), else: st)
      {%{part | node: if(skin == nil, do: numbers[i]), skin: skin, targets: targets, from: Map.put(part.from, :weights, still[i] || [])}, {done, st}}
    end)

    {clips, st} = Enum.map_reduce(clips, %{st | parts: parts}, fn clip, st ->
      {all, st} = Enum.map_reduce(clip, st, fn {i, way, sampler}, st -> sampler(st, sampler, numbers[i], way, if(way == 3, do: shapes[i], else: Enum.at([3, 4, 3], way))) end)
      table = for({_, row} <- all, row != nil, do: row) |> Enum.sort()
      # One word more, because a driver can load the first word after the last row before it knows that no row is there.
      {first, st} = block(st, {:clip, st.at, table == []}, 32 * length(table) + 4, 0, fn -> [for(row <- table, v <- row, do: <<v::little-32>>), <<0::32>>] end)
      {{all |> Enum.map(&elem(&1, 0)) |> Enum.uniq(), {first, length(table)}}, st}
    end)
    names = names(names)
    move = %{nodes: {nodes, map_size(numbers)}, joints: {joints, bones}, weights: {rest, weights}, clips: names |> Enum.zip(Enum.map(clips, &elem(&1, 1))) |> Map.new()}
    {Enum.zip(names, Enum.map(clips, &elem(&1, 0))), skins, if(order != [], do: move), st}
  end
  defp reals(all), do: for(v <- all, do: <<v::float-little-32>>)

  # The first clip with a name has it. Each other one has its number, and with more signs when a clip before it is named so.
  defp names(clips) do
    {names, _} = clips |> Enum.with_index() |> Enum.map_reduce(%{}, fn {clip, i}, taken ->
      name = if(is_binary(clip["name"]) and not is_map_key(taken, clip["name"]), do: :binary.copy(clip["name"]), else: free(taken, Integer.to_string(i)))
      {name, Map.put(taken, name, true)}
    end)
    names
  end
  defp free(taken, name), do: if(is_map_key(taken, name), do: free(taken, name <> "_"), else: name)

  # `{node, way, sampler}` for each channel, with 0 to 3 for the place, the turn, the scale and the weights. One with no node belongs to an extension.
  defp channels(st, clip, name) do
    samplers = clip |> list("samplers") |> List.to_tuple()
    all = for channel <- list(clip, "channels"), channel = map(channel, "a channel of #{name}"), target = map(channel["target"], "a channel of #{name}"), target["node"] != nil do
      item(st, "nodes", target["node"])
      way = Enum.find_index(~w(translation rotation scale weights), &(&1 == target["path"])) || wrong("has a channel for #{show(target["path"])} in #{name}")
      i = channel["sampler"]
      is_integer(i) and i >= 0 and i < tuple_size(samplers) || wrong("has no sampler #{show(i)} in #{name}")
      {target["node"], way, map(elem(samplers, i), "a sampler of #{name}")}
    end
    length(Enum.uniq_by(all, fn {i, way, _} -> {i, way} end)) == length(all) || wrong("has two channels for one thing in #{name}")
    all
  end

  # `{first word of the times, row}`. What moves nothing in the scene has no row, but its times count for the length of the clip.
  defp sampler(st, s, node, way, size) do
    {times, st} = accessor(st, s["input"], ["SCALAR"], [5126])
    {clock, st} = block(st, {:times, s["input"]}, 4 * times.count, times.cost, fn -> with(b <- times.read.(), do: {b, clock(b, nil)}) end)
    if node == nil or size == nil do
      {{clock, nil}, st}
    else
      kind = case s["interpolation"] do nil -> 0; "LINEAR" -> 0; "STEP" -> 1; "CUBICSPLINE" -> 2; other -> wrong("has an interpolation of #{show(other)}") end
      small = if(way in [1, 3], do: [5120, 5121, 5122, 5123], else: [])
      {values, st} = accessor(st, s["output"], [Enum.at(["VEC3", "VEC4", "VEC3", "SCALAR"], way)], [5126 | small])
      n = times.count * if(kind == 2, do: 3, else: 1) * if(way == 3, do: size, else: 1)
      values.count == n || wrong("has #{values.count} values for the times of a clip, and it needs #{n}")
      {first, st} = block(st, {:values, s["output"], way == 1 && kind == 2}, 4 * n * @kinds[values.kind], values.cost, fn ->
        b = floats(values, false)
        real?(b) || wrong("has a value of a clip that is no number, or too large")
        if(way == 1, do: turns(b, kind), else: b)
      end)
      {{clock, [node, way, kind, times.count, clock, first, size, 0]}, st}
    end
  end
  # The last time. Each one is after the one before it, by more than what a card takes as 0.
  defp clock(<<t::float-little-32, rest::binary>>, last) when t >= 0 and t <= 1.0e9 and (last == nil or t - last > 1.0e-30), do: clock(rest, t)
  defp clock("", last), do: last
  defp clock(_, _), do: wrong("has times in a clip that do not rise from 0 or more")
  # Turns with the length 1. Those of a spline stay as they are, because their tangents belong to them, but none has the length 0.
  defp turns(b, 2) do
    for <<_::128, a::float-little-32, b::float-little-32, c::float-little-32, d::float-little-32, _::128 <- b>>, do: turn([a, b, c, d])
    b
  end
  defp turns(b, _), do: for(<<a::float-little-32, b::float-little-32, c::float-little-32, d::float-little-32 <- b>>, v <- turn([a, b, c, d]), into: <<>>, do: <<v::float-little-32>>)

  # The joints of a skin with the number of the first one among all joints, and the first word of its matrices at rest, three rows with four floats each.
  defp skin(i, {at, st}) do
    skin = item(st, "skins", i)
    joints = list(skin, "joints")
    joints == [] && wrong("has no joints in skins[#{i}]")
    for joint <- joints, do: is_map_key(st.seen, joint) || wrong("has the joint #{show(joint)} in skins[#{i}], which is no node of its scene")
    n = length(joints)
    {bind, st} = if skin["inverseBindMatrices"] == nil do
      block(st, {:bind, n}, 48 * n, 0, fn -> with(b <- :binary.copy(IO.iodata_to_binary(reals(Tuple.to_list(@here))), n), do: {b, b}) end)
    else
      {a, st} = accessor(st, skin["inverseBindMatrices"], ["MAT4"], [5126])
      a.count >= n || wrong("has #{n} joints and #{a.count} matrices in skins[#{i}]")
      block(st, {"MAT4", skin["inverseBindMatrices"]}, 48 * a.count, a.cost, fn ->
        b = a.read.()
        real?(b) || wrong("has a matrix of a joint that is no number, or too large")
        b = for <<a::binary-4, b::binary-4, c::binary-4, _::32, d::binary-4, e::binary-4, f::binary-4, _::32, g::binary-4, h::binary-4, i::binary-4, _::32, x::binary-4, y::binary-4, z::binary-4, _::32 <- b>>, into: <<>>, do: <<a::binary, d::binary, g::binary, x::binary, b::binary, e::binary, h::binary, y::binary, c::binary, f::binary, i::binary, z::binary>>
        {b, b}
      end)
    end
    {{i, %{joints: joints, count: n, first: at, bind: bind}}, {at + n, st}}
  end

  # The joints and weights of each corner: four joints with 16 bits, then four floats, and the same again with a second set.
  # shortcut: more than eight joints for one corner are left out, and no program that people use writes them.
  defp bones(st, %{corners: n, from: %{attributes: attributes}}, skin) do
    sets = if(attributes["JOINTS_1"], do: 2, else: 1)
    {all, st} = Enum.map_reduce(0..(sets - 1), st, fn set, st ->
      {joints, st} = accessor(st, attributes["JOINTS_#{set}"], ["VEC4"], [5121, 5123])
      {weights, st} = accessor(st, attributes["WEIGHTS_#{set}"], ["VEC4"], [5121, 5123, 5126])
      joints.count == n and weights.count == n || wrong("has #{n} places, #{joints.count} of JOINTS_#{set} and #{weights.count} of WEIGHTS_#{set}")
      {{joints, weights}, st}
    end)
    key = {:bones, for(name <- ~w(JOINTS_0 WEIGHTS_0 JOINTS_1 WEIGHTS_1), do: attributes[name]), skin.count}
    {first, st} = block(st, key, 24 * sets * n, for({a, b} <- all, do: a.cost + b.cost) |> Enum.sum(), fn ->
      [{j, w} | more] = for {joints, weights} <- all, do: {if(joints.type == 5121, do: for(<<v <- joints.read.()>>, into: <<>>, do: <<v::little-16>>), else: joints.read.()), floats(weights, false)}
      {k, v} = List.first(more, {nil, nil})
      bones(j, w, k, v, skin.count, <<>>)
    end)
    {%{joints: skin.first, count: skin.count, first: first, sets: sets}, st}
  end
  defp bones("", _, _, _, _, done), do: done
  defp bones(<<j::binary-8, js::binary>>, <<w::binary-16, ws::binary>>, nil, nil, most, done), do: bones(js, ws, nil, nil, most, <<done::binary, four(j, w, sum(w), most)::binary>>)
  defp bones(<<j::binary-8, js::binary>>, <<w::binary-16, ws::binary>>, <<k::binary-8, ks::binary>>, <<v::binary-16, vs::binary>>, most, done) do
    sum = sum(w) + sum(v)
    bones(js, ws, ks, vs, most, <<done::binary, four(j, w, sum, most)::binary, four(k, v, if(sum == 0, do: 1.0, else: sum), most)::binary>>)
  end
  defp sum(<<a::float-little-32, b::float-little-32, c::float-little-32, d::float-little-32>>) when a >= 0 and b >= 0 and c >= 0 and d >= 0, do: a + b + c + d
  defp sum(_), do: wrong("has a weight of a joint that is under 0 or no number")
  # The weights add up to 1. A corner with none goes with its first joint.
  defp four(<<i::little-16, _::binary>>, _, sum, most) when sum == 0, do: <<if(i < most, do: i, else: 0)::little-16, 0::48, 1.0::float-little-32, 0::96>>
  defp four(<<i::little-16, j::little-16, k::little-16, l::little-16>>, <<a::float-little-32, b::float-little-32, c::float-little-32, d::float-little-32>>, sum, most) do
    <<joint(i, a, most)::little-16, joint(j, b, most)::little-16, joint(k, c, most)::little-16, joint(l, d, most)::little-16, a / sum::float-little-32, b / sum::float-little-32, c / sum::float-little-32, d / sum::float-little-32>>
  end
  defp joint(i, _, most) when i < most, do: i
  defp joint(_, w, _) when w == 0, do: 0
  defp joint(i, _, most), do: wrong("has a corner at the joint #{i} of #{most}")

  # The box of a part at rest, and if a skin has its front on the other side.
  defp boxed(part, boxes, skins) do
    %{skin: skin, shifts: shifts, weights: weights} = Map.merge(%{weights: []}, part.from)
    box = Enum.zip_reduce(shifts, weights, boxes[part.places], fn at, w, {a, b} = box ->
      if at == nil or w == 0 do
        box
      else
        {c, d} = moved(boxes[at], {w, 0.0, 0.0, 0.0, 0.0, w, 0.0, 0.0, 0.0, 0.0, w, 0.0})
        {both(a, c, &+/2), both(b, d, &+/2)}
      end
    end)
    if skin == nil, do: Map.put(part, :box, moved(box, part.matrix)), else: Map.merge(part, %{box: reached(box, skins[skin]), mirrored: skins[skin].mirrored})
  end
  # A place stands between the places that its joints give it. So the least and the most of each number in all their matrices hold it, and each part takes the same time with many joints.
  # shortcut: the box is right when the file stands as its skin was made, and too large when not. A smaller one needs the joints of each corner.
  defp reach(skin, bind) do
    all = for {matrix, k} <- Enum.with_index(skin.matrices), do: times(matrix, List.to_tuple(for(<<v::float-little-32 <- binary_part(bind, 48 * k, 48)>>, do: v)))
    {least, most} = Enum.reduce(all, {Tuple.to_list(hd(all)), Tuple.to_list(hd(all))}, fn m, {a, b} -> with(m <- Tuple.to_list(m), do: {Enum.zip_with(a, m, &min/2), Enum.zip_with(b, m, &max/2)}) end)
    %{rows: least |> Enum.zip(most) |> Enum.chunk_every(4), mirrored: mirrored?(hd(all))}
  end
  defp reached({{x0, y0, z0}, {x1, y1, z1}}, %{rows: rows}) do
    sides = for [a, b, c, {least, most}] <- rows do
      {lows, highs} = [{a, x0, x1}, {b, y0, y1}, {c, z0, z1}] |> Enum.map(fn {{p, q}, u, v} -> Enum.min_max([p * u, p * v, q * u, q * v]) end) |> Enum.unzip()
      {least + Enum.sum(lows), most + Enum.sum(highs)}
    end
    {least, most} = Enum.unzip(sides)
    {List.to_tuple(least), List.to_tuple(most)}
  end

  # --- the numbers of the corners ---

  # A list of numbers in the file. `whole` says that whole numbers in it mean themselves, and not a part of 1. `cost` has the bytes that `read` takes, and `read` gives the elements with no space between them.
  defp accessor(st, i, kinds, types) do
    a = item(st, "accessors", i)
    {type, kind} = {a["componentType"], a["type"]}
    type in types and kind in kinds || wrong("has numbers of the type #{show(type)} #{show(kind)} in accessors[#{i}], where glTF allows #{Enum.join(kinds, " or ")} of #{Enum.join(types, ", ")}")
    count = whole(a, "count", nil, 1, 0xFFFFFFFF)
    size = @types[type] * @kinds[kind]
    {read, cost, st} = if a["bufferView"] == nil, do: {fn -> :binary.copy(<<0>>, count * size) end, count * size, st}, else: elements(st, a, count, size)
    {read, cost, st} = if a["sparse"] == nil, do: {read, cost, st}, else: sparse(st, map(a["sparse"], "sparse"), count, size, read, cost)
    {%{type: type, kind: kind, count: count, whole: a["normalized"] != true, cost: cost, read: read}, st}
  end
  defp elements(st, a, count, size) do
    {{from, start, room}, view, st} = view(st, a["bufferView"])
    stride = whole(view, "byteStride", size, size, 252)
    at = whole(a, "byteOffset", 0, 0, @most)
    long = stride * (count - 1) + size
    at + long <= room || wrong("has numbers behind the end of bufferViews[#{a["bufferView"]}]")
    {fn -> tight(bytes(from, start + at, long), size, stride - size) end, long, st}
  end
  # `{from, at, size}` of a part of a buffer, as `buffer/2` has it.
  defp view(st, i) do
    view = item(st, "bufferViews", i)
    {at, n} = {whole(view, "byteOffset", 0, 0, @most), whole(view, "byteLength", nil, 1, @most)}
    {{from, start, has}, st} = buffer(st, view["buffer"])
    at + n <= has || wrong("has bufferViews[#{i}] behind the end of its buffer")
    {{from, start + at, n}, view, st}
  end
  defp tight(b, _, 0), do: b
  defp tight(b, size, space) do
    all = for <<one::binary-size(^size), _::binary-size(^space) <- b>>, into: <<>>, do: one
    # The last element has no space behind it.
    <<all::binary, binary_part(b, byte_size(b) - size, size)::binary>>
  end

  # Some elements in place of those at the same numbers.
  defp sparse(st, s, count, size, read, cost) do
    n = whole(s, "count", nil, 1, count)
    {places, values} = {map(s["indices"], "sparse.indices"), map(s["values"], "sparse.values")}
    type = places["componentType"]
    type in [5121, 5123, 5125] || wrong("has the type #{show(type)} for the indices of a sparse list")
    {places, a, st} = elements(st, places, n, @types[type])
    {values, b, st} = elements(st, values, n, size)
    {fn -> places.() |> wide(type, count) |> laid(values.(), read.(), size, 0, []) end, cost + a + b + 4 * n + count * size, st}
  end
  # `next` is the first element of `old` that is not in `done`.
  defp laid(<<i::little-32, places::binary>>, values, old, size, next, done) when i >= next do
    <<value::binary-size(^size), values::binary>> = values
    laid(places, values, old, size, i + 1, [done, binary_part(old, next * size, (i - next) * size), value])
  end
  defp laid("", _, old, size, next, done), do: IO.iodata_to_binary([done, binary_part(old, next * size, byte_size(old) - next * size)])
  defp laid(_, _, _, _, _, _), do: wrong("has a sparse list whose indices do not rise")

  @doc false
  # The least and the most of all places. A number that is none, or endless, does not match.
  def box(b), do: box(b, @far, @far, @far, -@far, -@far, -@far)
  defp box(<<x::float-little-32, y::float-little-32, z::float-little-32, rest::binary>>, a, b, c, d, e, f), do: box(rest, min(a, x), min(b, y), min(c, z), max(d, x), max(e, y), max(f, z))
  defp box("", a, b, c, d, e, f), do: {{a, b, c}, {d, e, f}}
  defp box(_, _, _, _, _, _, _), do: wrong("has a place that is no number")

  # Indices with 32 bits, each one under `n`. A wrong one would let the card read other memory.
  defp wide(_, nil, n), do: for(i <- 0..(n - 1), into: <<>>, do: <<i::little-32>>)
  defp wide(b, 5121, n), do: under(for(<<i <- b>>, into: <<>>, do: <<i::little-32>>), n)
  defp wide(b, 5123, n), do: under(for(<<i::little-16 <- b>>, into: <<>>, do: <<i::little-32>>), n)
  defp wide(b, 5125, n), do: under(b, n)
  @doc false
  def under(b, n), do: if(under?(b, n), do: b, else: wrong("has an index that is over the last of #{n} corners"))
  defp under?(<<i::little-32, rest::binary>>, n) when i < n, do: under?(rest, n)
  defp under?(rest, _), do: rest == ""

  # A list with three indices for each triangle, from a list, a strip or a fan.
  defp triangles(b, 4, count), do: binary_part(b, 0, 4 * count)
  defp triangles(b, 5, _), do: strip(b, 0, <<>>)
  defp triangles(<<first::binary-4, rest::binary>>, 6, _), do: fan(rest, first, <<>>)
  # Each second triangle of a strip goes the other way around.
  defp strip(<<a::binary-4, b::binary-4, c::binary-4, _::binary>> = all, odd, done) do
    <<_::32, rest::binary>> = all
    if odd == 0, do: strip(rest, 1, <<done::binary, a::binary, b::binary, c::binary>>), else: strip(rest, 0, <<done::binary, a::binary, c::binary, b::binary>>)
  end
  defp strip(_, _, done), do: done
  defp fan(<<a::binary-4, b::binary-4, rest::binary>>, first, done), do: fan(<<b::binary, rest::binary>>, first, <<done::binary, a::binary, b::binary, first::binary>>)
  defp fan(_, _, done), do: done

  @doc false
  # Four numbers with 16 bits, where 65535 is 1.0. With no alpha it is 1.
  def colors(%{type: type, kind: kind, count: count} = a) do
    b = a.read.()
    b = case type do
      5121 -> for <<v <- b>>, into: <<>>, do: <<v * 257::little-16>>
      5123 -> b
      5126 -> for <<v::float-little-32 <- b>>, into: <<>>, do: <<round(unit(v) * 65535)::little-16>>
    end
    # A float that is no number gives nothing above.
    byte_size(b) == 2 * count * @kinds[kind] || wrong("has a color that is no number")
    if kind == "VEC4", do: b, else: for(<<c::binary-6 <- b>>, into: <<>>, do: <<c::binary, 65535::16>>)
  end

  # Two floats for each corner. What a card reads at a place that is no number is open, and no real texture has one over the limit.
  defp uvs(a, whole) do
    b = floats(a, whole)
    if(real?(b), do: b, else: wrong("has a place in a texture that is no number"))
  end
  # Floats from numbers of each type. Without `whole`, the largest one of a type is 1.0, and with a sign the least one is -1.0.
  defp floats(%{type: 5126} = a, _), do: a.read.()
  defp floats(%{type: type} = a, whole) do
    b = a.read.()
    {k, least} = if(whole, do: {1, -32768}, else: with(k <- %{5120 => 127, 5121 => 255, 5122 => 32767, 5123 => 65535}[type], do: {k, -k}))
    case type do
      5120 -> for <<v::signed <- b>>, into: <<>>, do: <<max(v, least) / k::float-little-32>>
      5121 -> for <<v <- b>>, into: <<>>, do: <<v / k::float-little-32>>
      5122 -> for <<v::little-signed-16 <- b>>, into: <<>>, do: <<max(v, least) / k::float-little-32>>
      5123 -> for <<v::little-16 <- b>>, into: <<>>, do: <<v / k::float-little-32>>
    end
  end
  defp real?(<<v::float-little-32, rest::binary>>) when abs(v) <= 1.0e12, do: real?(rest)
  defp real?(rest), do: rest == ""
end
