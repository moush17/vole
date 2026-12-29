defmodule Vole.Mesh do
  @moduledoc false
  # The parts of `Vole.Model.new/2`: checks the numbers of a program, and gives the same as `Vole.Gltf.read/3`. The checks that a file needs too are those of `Vole.Gltf`, and they throw `{:wrong, why}`.
  alias Vole.{Drawing, Gltf, Paints}

  @part %{places: nil, faces: nil, normals: nil, colors: nil, color: "ffffff", metallic: 0, roughness: 1, glow: "000000", both_sides: false}
  @keys [:places, :faces, :normals, :colors, :color, :metallic, :roughness, :glow, :both_sides]
  # As the box of a file. A face with such sides still is far from the end of a float.
  @far 1.0e28
  @here {1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0}
  # So many faces or corners go to one process at a time.
  @chunk 65_536

  def new([_ | _] = parts) do
    Vole.Options.proper!(parts, "the parts of a model are a list of maps")
    {parts, {bytes, _}} = parts |> Enum.with_index() |> Enum.map_reduce({[], 0}, fn {part, i}, {bytes, at} ->
      try do
        {part, blocks} = part(part)
        {firsts, at} = Enum.map_reduce(blocks, at, fn {key, b}, at -> {{key, b && at}, at + div(byte_size(b || ""), 4)} end)
        {Map.merge(part, Map.new(firsts)), {[bytes | for({_, b} <- blocks, b, do: b)], at}}
      catch
        {:wrong, why} -> raise ArgumentError, "the part #{i} of the model #{why}"
      end
    end)
    corners = parts |> Enum.map(& &1.count) |> Enum.sum()
    corners <= Gltf.corners() || raise ArgumentError, "the faces of a model have at most #{Gltf.corners()} corners together, and here are #{corners}"
    %{bytes: IO.iodata_to_binary(bytes), box: parts |> Enum.map(& &1.box) |> Enum.reduce(&Gltf.around/2), parts: parts, images: [], clips: %{}, move: nil}
  end
  def new(other), do: raise(ArgumentError, "a model has a list with one part or more, such as [%{places: [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}], faces: [{0, 1, 2}]}], and not #{show(other)}")

  defp wrong(why), do: throw({:wrong, why})
  defp show(v), do: inspect(v, limit: 5, printable_limit: 40)

  # The part without its first words, and its blocks in the order of the buffer.
  defp part(%{places: places, faces: faces} = part) do
    case Map.keys(part) -- @keys do
      [] -> part
      [key | _] -> wrong("has the unknown key #{show(key)}, and the keys are #{Enum.map_join(@keys, ", ", &"#{&1}:")}")
    end
    part = Map.merge(@part, part)
    places = threes(places, "places:")
    n = div(byte_size(places), 12)
    faces = faces(faces, n)
    faces == "" && wrong("has no face")
    box = Gltf.box(places)
    for corner <- Tuple.to_list(box), v <- Tuple.to_list(corner), do: abs(v) <= @far || wrong("has a place that is too far away, and the most is #{@far}")
    normals = if(part.normals == nil, do: means(places, faces, n), else: part.normals |> threes("normals:") |> as_many(12, n, "normals:") |> real())
    colors = if(part.colors != nil, do: colors(part.colors, n))
    {_, _, _, a} = color = color(part.color, "color:")
    {red, green, blue, _} = shown(part.glow, "glow:")
    is_boolean(part.both_sides) || wrong("has both_sides: #{show(part.both_sides)}, and it is true or false")
    material = %{alpha: if(a < 1 or (colors != nil and clear?(colors)), do: :blend, else: :opaque), cutoff: 0.5, unlit: false, color: color, metallic: share(part.metallic, "metallic:"), roughness: share(part.roughness, "roughness:"),
      emissive: {light(red), light(green), light(blue)}, double_sided: part.both_sides, textures: %{}, normal_scale: 1.0, occlusion_strength: 1.0}
    {%{count: div(byte_size(faces), 4), corners: n, node: nil, skin: nil, targets: nil, uv0: nil, uv1: nil, tangents: nil, moves: nil, matrix: @here, mirrored: false, box: box, material: material},
     [places: places, normals: normals, colors: colors, first: faces]}
  end
  defp part(other), do: wrong("needs to be a map with places: and faces:, and not #{show(other)}")

  # --- the forms ---

  defp threes(b, key) when is_binary(b), do: whole(b, 12, "#{key} with #{byte_size(b)} bytes, and a corner has 12, three floats of 32 bits")
  defp threes(all, key), do: for(one <- list(all, key, "{x, y, z}"), into: <<>>, do: three(one, key))
  defp three({x, y, z}, _) when is_number(x) and abs(x) <= @far and is_number(y) and abs(y) <= @far and is_number(z) and abs(z) <= @far, do: <<x::float-little-32, y::float-little-32, z::float-little-32>>
  defp three(other, key), do: wrong("has #{show(other)} in #{key}, and there each one is {x, y, z} with numbers up to #{@far}")
  defp real(b), do: if(real?(b), do: b, else: wrong("has a normal that is no number, or over #{@far}"))
  defp real?(<<x::float-little-32, y::float-little-32, z::float-little-32, rest::binary>>) when abs(x) <= @far and abs(y) <= @far and abs(z) <= @far, do: real?(rest)
  defp real?(rest), do: rest == ""

  defp faces(b, n) when is_binary(b), do: b |> whole(12, "faces: with #{byte_size(b)} bytes, and a face has 12, three whole numbers of 32 bits") |> Gltf.under(n)
  defp faces(all, n), do: for(one <- list(all, "faces:", "{a, b, c}"), into: <<>>, do: face(one, n))
  defp face({a, b, c}, n) when is_integer(a) and a >= 0 and a < n and is_integer(b) and b >= 0 and b < n and is_integer(c) and c >= 0 and c < n, do: <<a::little-32, b::little-32, c::little-32>>
  defp face(other, n), do: wrong("has the face #{show(other)}, and a face is {a, b, c}, the numbers of its corners counted from 0, and here are #{n} corners")

  defp colors(b, n) when is_binary(b) do
    b |> whole(16, "colors: with #{byte_size(b)} bytes, and a corner has 16, four floats of 32 bits") |> as_many(16, n, "colors:")
    Gltf.colors(%{type: 5126, kind: "VEC4", count: n, read: fn -> b end})
  end
  defp colors(all, n), do: for(one <- list(all, "colors:", "colors such as \"ff8800\""), v <- Tuple.to_list(color(one, "colors:")), into: <<>>, do: <<round(v * 65535)::little-16>>) |> as_many(8, n, "colors:")
  defp clear?(<<_::48, 65535::little-16, rest::binary>>), do: clear?(rest)
  defp clear?(rest), do: rest != ""

  defp whole(b, size, why), do: if(rem(byte_size(b), size) == 0, do: b, else: wrong("has #{why}"))
  defp as_many(b, size, n, key), do: if(byte_size(b) == size * n, do: b, else: wrong("has #{n} places and #{div(byte_size(b), size)} of #{key}, and it needs one for each place"))
  defp list(all, key, what), do: if(is_list(all) and not List.improper?(all), do: all, else: wrong("has #{key} #{show(all)}, and it is a list of #{what}, or a binary"))
  defp share(v, _) when is_number(v) and v >= 0 and v <= 1, do: v * 1.0
  defp share(v, key), do: wrong("has #{key} #{show(v)}, and it is a number from 0 to 1")

  # In linear light with the alpha beside it.
  defp color(color, key) do
    {r, g, b, a} = shown(color, key)
    if a > 0, do: {light(r / a), light(g / a), light(b / a), a}, else: {0.0, 0.0, 0.0, 0.0}
  end
  defp shown(color, key) do
    Drawing.color(color)
  rescue
    e in ArgumentError -> wrong("has something wrong in #{key} #{e.message}")
  end
  defp light(v), do: v |> Paints.light() |> max(0.0) |> min(1.0)

  # --- the normals ---

  # The mean of the faces around each corner. The cross product of two sides of a face is as long as the face is large, so their sum has the way of this mean.
  # The sums are whole numbers in `:atomics`, where many processes can add. All cross products together are 2^58, so no sum gets too large, and a small face among large ones still counts.
  # A corner that no face uses, or whose faces cancel out, gets the normal 0, and a program can give one too. The shader then takes the normal of the triangle, so the picture stays whole.
  defp means(places, faces, n) do
    sums = :atomics.new(3 * n, signed: true)
    all = split(div(byte_size(faces), 12), fn at, count -> with(faces = binary_part(faces, 12 * at, 12 * count), {b, long} = crosses(faces, places, <<>>, 0.0), do: {faces, b, long}) end)
    long = Enum.reduce(all, 0.0, fn {_, _, long}, sum -> sum + long end)
    if long > 0, do: each(all, fn {faces, b, _} -> add(faces, b, 0x400000000000000 / long, sums) end)
    n |> split(fn at, count -> ones(sums, 3 * at + 1, 3 * (at + count), <<>>) end) |> IO.iodata_to_binary()
  end
  defp split(n, fun), do: each(for(at <- 0..(n - 1)//@chunk, do: {at, min(@chunk, n - at)}), fn {at, count} -> fun.(at, count) end)
  defp each([one], fun), do: [fun.(one)]
  defp each(all, fun), do: all |> Task.async_stream(fun, timeout: :infinity) |> Enum.map(fn {:ok, one} -> one end)

  defp crosses(<<i::little-32, j::little-32, k::little-32, rest::binary>>, places, done, long) do
    <<a::float-little-32, b::float-little-32, c::float-little-32>> = binary_part(places, 12 * i, 12)
    <<d::float-little-32, e::float-little-32, f::float-little-32>> = binary_part(places, 12 * j, 12)
    <<g::float-little-32, h::float-little-32, l::float-little-32>> = binary_part(places, 12 * k, 12)
    {d, e, f, g, h, l} = {d - a, e - b, f - c, g - a, h - b, l - c}
    {x, y, z} = {e * l - f * h, f * g - d * l, d * h - e * g}
    crosses(rest, places, <<done::binary, x::float, y::float, z::float>>, long + abs(x) + abs(y) + abs(z))
  end
  defp crosses("", _, done, long), do: {done, long}
  defp add(<<i::little-32, j::little-32, k::little-32, faces::binary>>, <<x::float, y::float, z::float, rest::binary>>, share, sums) do
    {x, y, z} = {round(x * share), round(y * share), round(z * share)}
    add(sums, 3 * i + 1, x, y, z)
    add(sums, 3 * j + 1, x, y, z)
    add(sums, 3 * k + 1, x, y, z)
    add(faces, rest, share, sums)
  end
  defp add("", _, _, _), do: :ok
  defp add(sums, at, x, y, z) do
    :atomics.add(sums, at, x)
    :atomics.add(sums, at + 1, y)
    :atomics.add(sums, at + 2, z)
  end
  # The sums from `at` to `last` with the length 1.
  defp ones(sums, at, last, done) when at < last do
    {x, y, z} = {:atomics.get(sums, at) * 1.0, :atomics.get(sums, at + 1) * 1.0, :atomics.get(sums, at + 2) * 1.0}
    k = 1 / max(:math.sqrt(x * x + y * y + z * z), 1.0)
    ones(sums, at + 3, last, <<done::binary, x * k::float-little-32, y * k::float-little-32, z * k::float-little-32>>)
  end
  defp ones(_, _, _, done), do: done
end
