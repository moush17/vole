# Files of glTF that the tests make. Each file that needs it loads it by itself, because a file can also run without mix.
#
#     Gltf.write(Gltf.ball(16), "ball.glb")
#
# A model is `{json, bytes}`. `new/2` makes one from lists of numbers: list `i` is `accessors[i]` in `bufferViews[i]`.
defmodule Vole.Test.Gltf do
  alias Vole.TestSetup

  @doc "`lists` are `{type, kind, bytes}`, or with a map of more fields for the accessor at the end. `json` goes over the rest. With no nodes in it, one node shows `meshes[0]`."
  def new(lists, json) do
    lists = for list <- lists, do: if(tuple_size(list) == 3, do: Tuple.insert_at(list, 3, %{}), else: list)
    {views, {_, bytes}} = Enum.map_reduce(lists, {0, []}, fn {_, _, b, _}, {at, all} ->
      {%{buffer: 0, byteOffset: at, byteLength: byte_size(b)}, {at + byte_size(b) + rem(4 - rem(byte_size(b), 4), 4), [all, b, <<0::size(rem(4 - rem(byte_size(b), 4), 4))-unit(8)>>]}}
    end)
    bytes = IO.iodata_to_binary(bytes)
    accessors = for {{type, kind, b, more}, i} <- Enum.with_index(lists), do: Map.merge(%{bufferView: i, componentType: type, type: kind, count: div(byte_size(b), size(type, kind))}, more)
    {Map.merge(%{asset: %{version: "2.0"}, scene: 0, scenes: [%{nodes: [0]}], nodes: [%{mesh: 0}], accessors: accessors, bufferViews: views, buffers: [%{byteLength: byte_size(bytes)}]}, json), bytes}
  end
  defp size(type, kind), do: %{5120 => 1, 5121 => 1, 5122 => 2, 5123 => 2, 5125 => 4, 5126 => 4}[type] * %{"SCALAR" => 1, "VEC2" => 2, "VEC3" => 3, "VEC4" => 4, "MAT4" => 16}[kind]

  @doc "Lists of numbers for `new/2`."
  def points(all), do: {5126, "VEC3", for({x, y, z} <- all, into: <<>>, do: <<x::float-little-32, y::float-little-32, z::float-little-32>>)}
  def indices(all, bits \\ 16), do: {%{8 => 5121, 16 => 5123, 32 => 5125}[bits], "SCALAR", for(i <- all, into: <<>>, do: <<i::little-size(bits)>>)}

  @doc "One triangle, with its places only. `json` can have other nodes or materials."
  def triangle(json \\ %{}), do: new([points([{0, 0, 0}, {1, 0, 0}, {0, 2, 0}])], Map.merge(%{meshes: [%{primitives: [%{attributes: %{POSITION: 0}}]}]}, json))

  @doc "A box from -1 to 1 with 24 corners: right, left, up, down, front (z = 1) and back."
  def box(json \\ %{}) do
    sides = for {a, b, c} = n <- [{1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}, {0, 0, 1}, {0, 0, -1}] do
      # Two ways along the side, with `u` x `v` = `n`.
      {ux, uy, uz} = {b, c, a}
      {vx, vy, vz} = {b * uz - c * uy, c * ux - a * uz, a * uy - b * ux}
      {n, for({s, t} <- [{-1, -1}, {1, -1}, {1, 1}, {-1, 1}], do: {a + s * ux + t * vx, b + s * uy + t * vy, c + s * uz + t * vz})}
    end
    new([points(Enum.flat_map(sides, &elem(&1, 1))), points(Enum.flat_map(sides, &List.duplicate(elem(&1, 0), 4))), indices(for(i <- 0..5, j <- [0, 1, 2, 0, 2, 3], do: 4 * i + j))], solid(json))
  end

  @doc "A ball with the radius 1 and `n` rings: 2n + 1 corners on each of n + 1 circles, and 12 n n indices with 32 bits. The first circle is the top."
  def ball(n, json \\ %{}) do
    places = for i <- 0..n, j <- 0..(2 * n) do
      {up, around} = {:math.pi() * i / n, :math.pi() * j / n}
      {:math.sin(up) * :math.sin(around), :math.cos(up), :math.sin(up) * :math.cos(around)}
    end
    row = 2 * n + 1
    turns = for i <- 0..(n - 1), j <- 0..(2 * n - 1), a = i * row + j, k <- [a, a + row, a + row + 1, a, a + row + 1, a + 1], do: k
    new([points(places), points(places), indices(turns, 32)], solid(json))
  end
  defp solid(json), do: Map.merge(%{meshes: [%{primitives: [%{attributes: %{POSITION: 0, NORMAL: 1}, indices: 2}]}]}, json)

  @doc "The bytes of a `.glb`."
  def glb({json, bytes}) do
    json = json(json)
    json = json <> String.duplicate(" ", rem(4 - rem(byte_size(json), 4), 4))
    <<"glTF", 2::little-32, 28 + byte_size(json) + byte_size(bytes)::little-32, byte_size(json)::little-32, "JSON", json::binary, byte_size(bytes)::little-32, "BIN", 0, bytes::binary>>
  end
  def json(json), do: IO.iodata_to_binary(JSON.encode_to_iodata!(json))

  @doc """
  Writes a model and gives its path. A `.gltf` has its bytes in a file beside it with the same name and `.bin`, or in itself with `:data`.
  Each other text is an address for its bytes, and then no file for them is written.
  """
  def write({json, bytes} = model, name, uri \\ nil) do
    path = TestSetup.out(name)
    if Path.extname(name) == ".glb" do
      File.write!(path, glb(model))
    else
      beside = Path.basename(name, ".gltf") <> ".bin"
      if uri == nil, do: File.write!(TestSetup.out(beside), bytes)
      uri = case uri do nil -> beside; :data -> "data:application/octet-stream;base64," <> Base.encode64(bytes); uri -> uri end
      File.write!(path, json(%{json | buffers: [%{byteLength: byte_size(bytes), uri: uri}]}))
    end
    path
  end
end
