defmodule Vole.Gltf do
  @moduledoc false
  # Reads the triangles and the images of a glTF 2.0 file, `.glb` or `.gltf`, for `Vole.Model`.
  #
  # A file can come from a stranger. So the first half checks all of the JSON that the scene uses, and counts the bytes, before it reads one corner. It gives a list of blocks,
  # each one with a function that reads it. The second half plays these functions and puts the blocks one after the other. No name from the file becomes an atom.
  # What the scene does not use is not read, also when it is wrong.

  alias Vole.{Jpeg, Png, Webp}

  # The process that reads has as many words of memory for the JSON as a part of `max_bytes:`, between 32 MB and 1 GB.
  @words {4 * 1024 * 1024, 128 * 1024 * 1024}
  @most 0xFFFFFFFFFFFF
  @types %{5120 => 1, 5121 => 1, 5122 => 2, 5123 => 2, 5125 => 4, 5126 => 4}
  @kinds %{"SCALAR" => 1, "VEC2" => 2, "VEC3" => 3, "VEC4" => 4}
  @extensions ~w(KHR_materials_unlit KHR_materials_emissive_strength KHR_texture_transform KHR_mesh_quantization EXT_texture_webp)
  # In this order the numbers of `moves` stand in the buffer, and `Vole.World.Shaders` reads them so.
  @textures [:color, :metallic_roughness, :normal, :occlusion, :emissive]
  # As the most corners of one draw in `Vole.Card.Passes`, but for a whole model: a small file can show one mesh many times.
  @corners 268_435_456
  # Over each float of 32 bits.
  @far 1.0e39
  @here {1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0}

  def corners, do: @corners

  @doc """
  Gives `{:ok, %{bytes: bytes, box: box, parts: parts, images: images}}` or `{:error, text}`, see `Vole.Model`. `max` is the most bytes of the file and the model together.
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
    st = %{path: path, left: max, max: max, json: %{}, bin: nil, buffers: %{}, meshes: %{}, seen: %{}, known: %{}, blocks: [], at: 0, parts: [], images: %{}, extensions: []}
    {json, st} = json(st)
    named = list(json, "extensionsUsed") ++ list(json, "extensionsRequired")
    st = %{st | extensions: Enum.filter(@extensions, &(&1 in named))}
    st = %{st | json: Map.new(~w(accessors buffers bufferViews images materials meshes nodes samplers scenes textures), &{&1, List.to_tuple(list(json, &1))})}
    st = walk(st, roots(st, json), @here)
    st.parts == [] && wrong("has no triangles in its scene")
    corners = st.parts |> Enum.map(& &1.count) |> Enum.sum()
    corners <= @corners || wrong("has #{corners} corners of triangles in its scene, and the most is #{@corners}")
    {images, st} = if(images, do: Enum.map_reduce(st.images, st, &image/2), else: {[], st})
    {bytes, boxes} = st.blocks |> Enum.reverse() |> Enum.map_reduce(%{}, fn {at, read}, boxes ->
      case read.() do
        {bytes, box} -> {bytes, Map.put(boxes, at, box)}
        bytes -> {bytes, boxes}
      end
    end)
    parts = for part <- Enum.reverse(st.parts), do: Map.put(part, :box, moved(boxes[part.places], part.matrix))
    box = parts |> Enum.map(& &1.box) |> Enum.reduce(fn {a, b}, {c, d} -> {both(a, c, &min/2), both(b, d, &max/2)} end)
    for corner <- Tuple.to_list(box), v <- Tuple.to_list(corner), do: abs(v) <= 1.0e28 || wrong("is too large")
    {:ok, %{bytes: IO.iodata_to_binary(bytes), box: box, parts: parts, images: images}}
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
  defp walk(st, nodes, matrix) do
    Enum.reduce(nodes, st, fn i, st ->
      node = item(st, "nodes", i)
      is_map_key(st.seen, i) && wrong("has nodes[#{i}] at two places of its tree")
      matrix = times(matrix, matrix(node))
      st = %{st | seen: Map.put(st.seen, i, true)}
      st = if node["mesh"] == nil, do: st, else: mesh(st, node["mesh"], matrix)
      walk(st, list(node, "children"), matrix)
    end)
  end

  # Three rows with four numbers. The file has columns, and its last row is always 0, 0, 0, 1.
  defp matrix(%{"matrix" => m} = node) when m != nil do
    [a, b, c, _, d, e, f, _, g, h, i, _, x, y, z, _] = numbers(node, "matrix", List.duplicate(0.0, 16))
    {a, d, g, x, b, e, h, y, c, f, i, z}
  end
  defp matrix(node) do
    [x, y, z] = numbers(node, "translation", [0.0, 0.0, 0.0])
    [a, b, c, d] = numbers(node, "rotation", [0.0, 0.0, 0.0, 1.0])
    [p, q, r] = numbers(node, "scale", [1.0, 1.0, 1.0])
    long = a * a + b * b + c * c + d * d
    long > 1.0e-6 || wrong("has a rotation with no direction")
    s = 2 / long
    {(1 - s * (b * b + c * c)) * p, s * (a * b - c * d) * q, s * (a * c + b * d) * r, x,
     s * (a * b + c * d) * p, (1 - s * (a * a + c * c)) * q, s * (b * c - a * d) * r, y,
     s * (a * c - b * d) * p, s * (b * c + a * d) * q, (1 - s * (a * a + b * b)) * r, z}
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
  defp both({a, b, c}, {d, e, f}, which), do: {which.(a, d), which.(b, e), which.(c, f)}

  # --- the parts ---

  # Many nodes can show one mesh, and its blocks are there one time.
  defp mesh(st, i, matrix) do
    {parts, st} = case st.meshes do
      %{^i => parts} -> {parts, st}
      _ ->
        {parts, st} = st |> item("meshes", i) |> list("primitives") |> Enum.flat_map_reduce(st, &part(&2, map(&1, "meshes[#{i}]")))
        {parts, %{st | meshes: Map.put(st.meshes, i, parts)}}
    end
    mirrored = mirrored?(matrix)
    # A part takes about 2.5 KB in the memory of the program, also when its mesh is there one time.
    st = spend(st, 2500 * length(parts))
    %{st | parts: Enum.reduce(parts, st.parts, &[Map.merge(&1, %{matrix: matrix, mirrored: mirrored}) | &2])}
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
        {at, st} = block(st, {:places, attributes["POSITION"]}, 12 * n, places.cost, fn -> b = floats(places, places.whole); {b, box(b)} end)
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
        {[%{first: first, count: count, places: at, normals: normals, colors: colors, uv0: uv0, uv1: uv1, tangents: tangents, moves: moves, material: material}], st}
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
    source = (extension(st, t, "EXT_texture_webp") || %{})["source"] || t["source"]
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
      _ -> wrong("has something else than a PNG, JPEG or WebP file in #{name}")
    end
    st = spend(st, if(mipmaps, do: div(16 * w * h, 3), else: 4 * w * h))
    # The bytes of a file stay in the file, and those of a `data:` address stay in the memory, without the rest of their buffer.
    from = if(is_binary(from), do: {from, at, n}, else: {{:bytes, :binary.copy(file)}, 0, n})
    {%{key: key, name: "#{name} of the model #{st.path}", from: from, format: if(light, do: :srgba8, else: :rgba8), mipmaps: mipmaps}, st}
  end

  @doc "The pixels of one of the `images` of `read/3`, as `{width, height, bytes}` with the alpha beside the color. A broken one raises an `ArgumentError` with its name. glTF says that a color profile does not count."
  def pixels(%{name: name, from: {from, at, n}}) do
    case bytes(from, at, n) do
      <<255, _::binary>> = file -> Jpeg.read(name, file, profile: false)
      <<"RIFF", _::binary>> = file -> Webp.read(name, file, profile: false)
      file -> Png.read(name, file, profile: false)
    end
  catch
    {:wrong, why} -> raise ArgumentError, "#{name} #{why}"
  end
  defp unit(v), do: v |> max(0.0) |> min(1.0)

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

  # The least and the most of all places. A number that is none, or endless, does not match.
  defp box(b), do: box(b, @far, @far, @far, -@far, -@far, -@far)
  defp box(<<x::float-little-32, y::float-little-32, z::float-little-32, rest::binary>>, a, b, c, d, e, f), do: box(rest, min(a, x), min(b, y), min(c, z), max(d, x), max(e, y), max(f, z))
  defp box("", a, b, c, d, e, f), do: {{a, b, c}, {d, e, f}}
  defp box(_, _, _, _, _, _, _), do: wrong("has a place that is no number")

  # Indices with 32 bits, each one under `n`. A wrong one would let the card read other memory.
  defp wide(_, nil, n), do: for(i <- 0..(n - 1), into: <<>>, do: <<i::little-32>>)
  defp wide(b, 5121, n), do: under(for(<<i <- b>>, into: <<>>, do: <<i::little-32>>), n)
  defp wide(b, 5123, n), do: under(for(<<i::little-16 <- b>>, into: <<>>, do: <<i::little-32>>), n)
  defp wide(b, 5125, n), do: under(b, n)
  defp under(b, n), do: if(under?(b, n), do: b, else: wrong("has an index that is over the last of #{n} corners"))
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

  # Four numbers with 16 bits, where 65535 is 1.0. With no alpha it is 1.
  defp colors(%{type: type, kind: kind, count: count} = a) do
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
