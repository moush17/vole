defmodule Vole.Card.Passes do
  @moduledoc false
  # A list of passes (see `Vole.Card`): the check of it in the calling process, which barriers it needs, and its calls for Vulkan.
  # `objects` is a function from a handle to what Vole knows about it, see `Vole.Card.Desk`.
  alias Vole.Card.{Buffer, Desk, Image, Sampler}
  alias Vole.Shader
  alias Vole.Shader.Type
  alias Vole.Vk

  @general :VK_IMAGE_LAYOUT_GENERAL
  @shaders [:VK_PIPELINE_STAGE_2_VERTEX_SHADER_BIT, :VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT]
  @compute [:VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT]
  @color {[:VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT], [:VK_ACCESS_2_COLOR_ATTACHMENT_READ_BIT, :VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT]}
  @depth {[:VK_PIPELINE_STAGE_2_EARLY_FRAGMENT_TESTS_BIT, :VK_PIPELINE_STAGE_2_LATE_FRAGMENT_TESTS_BIT],
          [:VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_READ_BIT, :VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT]}
  @copy {[:VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT], [:VK_ACCESS_2_TRANSFER_READ_BIT, :VK_ACCESS_2_TRANSFER_WRITE_BIT]}
  @read [:VK_ACCESS_2_SHADER_READ_BIT]
  @write [:VK_ACCESS_2_SHADER_READ_BIT, :VK_ACCESS_2_SHADER_WRITE_BIT]
  @index {[:VK_PIPELINE_STAGE_2_INDEX_INPUT_BIT], [:VK_ACCESS_2_INDEX_READ_BIT]}
  @counts {[:VK_PIPELINE_STAGE_2_DRAW_INDIRECT_BIT], [:VK_ACCESS_2_INDIRECT_COMMAND_READ_BIT]}

  @black {0.0, 0.0, 0.0, 1.0}
  @render [to: :screen, clear: @black, depth: nil, clear_depth: 1.0, samples: 1, reads: [], name: nil]
  @draw [count: nil, first: 0, instances: 1, indices: nil, counts: nil, push: [], blend: :none, cull: :none, depth: :less]
  @corners 268_435_456
  @compares %{less: :VK_COMPARE_OP_LESS, less_equal: :VK_COMPARE_OP_LESS_OR_EQUAL, equal: :VK_COMPARE_OP_EQUAL, always: :VK_COMPARE_OP_ALWAYS, greater: :VK_COMPARE_OP_GREATER}

  @doc "The passes as maps with all options. It raises for each mistake that shows without the card. `place` is `:scene` or `:run`."
  def check!(passes, place, objects) do
    is_list(passes) and passes != [] || bad("a list of passes has at least one pass, and not #{inspect(passes)}")
    passes = passes |> Vole.Options.proper!("the passes are a list") |> Enum.map(&pass(&1, place, objects))
    place == :run or Enum.any?(passes, &(&1[:to] && :screen in &1.to)) || bad("no pass draws to :screen. The last pass of a scene needs no to:")
    passes
  end

  @doc "A checked list again. It raises when one of its objects is gone since then, and nothing else of the list can be other now."
  def here!(passes, objects) do
    for h <- passes |> Enum.flat_map(&handles_of/1) |> Enum.uniq(), id(h) not in [nil, :screen], do: objects.(h)
    passes
  end
  defp handles_of(%{kind: :render, held: {indices, counts, pushed}} = p), do: p.to ++ [p.depth | p.reads] ++ indices ++ counts ++ pushed
  defp handles_of(%{kind: :compute} = p), do: p.writes ++ p.reads ++ inside([p.groups, p.push])
  defp handles_of(%{kind: :mipmaps} = p), do: [p.image]

  defp pass({:render, draws, opts}, place, objects) do
    o = options(opts, @render, "a render pass")
    name!(o.name)
    is_list(draws) and not List.improper?(draws) || bad("a render pass is {:render, draws, options} with a list of draws, and not #{inspect(draws, limit: 5)}")
    to = o.to |> List.wrap() |> Vole.Options.proper!("to: is an image, or a list of images")
    place == :scene or :screen not in to || bad("run/1 has no :screen. Give the pass an image as to:")
    o.samples in [1, 2, 4, 8] || bad("samples: is 1, 2, 4 or 8, and not #{inspect(o.samples)}")
    o.clear != :keep or o.samples == 1 || bad("clear: :keep does not go with samples:, because the samples are gone after each pass")
    color?(o.clear) or o.clear == :keep || bad("clear: is four numbers or :keep, and not #{inspect(o.clear)}")
    to == Enum.uniq(to) || bad("to: has the same image two times")
    to != [] or o.depth != nil || bad("a render pass needs to: or depth:")
    for t <- to, t != :screen do
      f = image!(t, objects, "to:").format
      f != :depth || bad(":depth is no color. Give #{name(t)} as depth:")
      Desk.blocks?(f) && bad("no pass can draw into #{name(t)}, because it has the format #{inspect(f)}, and only its file has the pixels")
    end
    o.depth in [nil, true] or image!(o.depth, objects, "depth:").format == :depth || bad("depth: takes true or an image of the format :depth, and not #{name(o.depth)}")
    is_number(o.clear_depth) and o.clear_depth >= 0 and o.clear_depth <= 1 || bad("clear_depth: is a number from 0.0 to 1.0, and not #{inspect(o.clear_depth)}")
    o.depth != nil or not Keyword.has_key?(opts, :clear_depth) || bad("this pass has clear_depth: and no depth:. Give it depth: true")
    {draws, _} = Enum.map_reduce(draws, [], &draw(&1, &2, o.depth, to, place, objects))
    reads = handles(o.reads, objects)
    indices = distinct(for d <- draws, d.indices, do: d.indices)
    counts = distinct(for %{counts: {b, _}} <- draws, do: b)
    pushed = distinct(for d <- draws, h <- inside(d.push), id(h), do: h)
    for h <- indices ++ pushed ++ if(draws == [], do: [], else: reads), h in [o.depth | to], do: bad("the pass #{inspect(o.name)} draws into #{name(h)} and reads it. Draw into a second image")
    Map.merge(o, %{kind: :render, place: place, draws: draws, to: to, reads: reads, held: {indices, counts, pushed}})
  end
  defp pass({:render, draws}, place, objects), do: pass({:render, draws, []}, place, objects)
  defp pass({:compute, code, opts}, place, objects) do
    o = options(opts, [groups: nil, push: [], writes: nil, reads: [], name: nil], "a compute pass")
    name!(o.name)
    shader!(code, 5, "{:compute, shader, _}")
    is_list(o.writes) and o.writes != [] and not List.improper?(o.writes) || bad("a compute pass needs writes: with the buffers and images that it changes")
    for %Image{} = i <- handles(o.writes, objects), do: objects.(i).written || bad("a shader can write #{name(i)} only when it is made with written: true")
    case o.groups do
      {:each, i, n} when is_integer(n) and n > 0 -> image!(i, objects, "groups:")
      {x, y, z} when x in 0..65_535 and y in 0..65_535 and z in 0..65_535 -> :ok
      other -> bad("groups: is {x, y, z} with at most 65,535 each, or {:each, image, pixels}, and not #{inspect(other)}")
    end
    place == :scene or :size not in inside(o.push) || bad("run/1 has no :size for a compute shader, because it has no screen. The shader takes the size of its image")
    fields!({code, nil, pushed!(o.push, place, objects)})
    Map.merge(o, %{kind: :compute, code: code, reads: handles(o.reads, objects)})
  end
  defp pass({:mipmaps, image}, _, objects) do
    o = image!(image, objects, "{:mipmaps, image}")
    o.mipmaps || bad("#{name(image)} has one level only. Make it with mipmaps: true")
    Desk.blocks?(o.format) && bad("the card cannot make the levels of #{name(image)}, because it has the format #{inspect(o.format)}. They come from its file")
    %{kind: :mipmaps, image: image, name: nil}
  end
  defp pass(other, _, _), do: bad("a pass is {:render, draws, options}, {:compute, shader, options} or {:mipmaps, image}, and not #{inspect(other, limit: 5)}")

  # `right` are the shaders of the draws before it in the pass, each two with the number of bytes that they got. Most draws of a pass have the same ones.
  defp draw({:draw, vertex, fragment, opts}, right, depth, to, place, objects) do
    o = options(opts, @draw, "a draw")
    known = Enum.any?(right, &match?({^vertex, ^fragment, _}, &1))
    known || shader!(vertex, 0, "{:draw, vertex, fragment, _}")
    # A pass with only a depth, as for shadows, needs no colors.
    if not known and (fragment != nil or to != []), do: shader!(fragment, 4, "{:draw, vertex, fragment, _}")
    if o.counts, do: counts!(o, opts, objects)
    o = if(o.counts, do: %{o | count: 0}, else: o)
    is_integer(o.count) and o.count >= 0 || bad("a draw needs count:, the number of its corners")
    is_integer(o.instances) and o.instances >= 0 || bad("instances: is a whole number, and not #{inspect(o.instances)}")
    is_integer(o.first) and o.first >= 0 and o.first + o.count <= 0xFFFFFFFF || bad("first: is the number of the first index or corner, from 0 on, and not #{inspect(o.first)}")
    # One such draw takes seconds, and then the system takes the card away from all programs.
    o.count * o.instances <= @corners || bad("count: times instances: is at most #{@corners} in one draw, and not #{o.count} x #{o.instances}. Take more draws, and more passes")
    o.blend in [:none, :alpha, :add, :screen] || bad("blend: is :none, :alpha, :add or :screen, and not #{inspect(o.blend)}")
    o.cull in [:none, :back] || bad("cull: is :none or :back, and not #{inspect(o.cull)}")
    depth != nil or not Keyword.has_key?(opts, :depth) || bad("this draw has depth:, and its pass has none. Give the pass depth: true")
    {compare, keep} = case o.depth do {c, :read} -> {c, false}; c -> {c, true} end
    is_map_key(@compares, compare) || bad("depth: of a draw is one of #{inspect(Map.keys(@compares))}, or {one, :read}, and not #{inspect(o.depth)}")
    if o.indices do
      match?(%Buffer{}, o.indices) || bad("indices: is a buffer, and not #{inspect(o.indices)}")
      (o.first + o.count) * 4 <= objects.(o.indices).size || bad("#{if o.first > 0, do: "first: and count: are #{o.first} and", else: "count: is"} #{o.count}, and #{name(o.indices)} has only #{div(objects.(o.indices).size, 4)} indices of 32 bits")
    end
    one = {vertex, fragment, pushed!(o.push, place, objects)}
    right = if(one in right, do: right, else: (fields!(one); [one | right]))
    {Map.merge(o, %{vertex: vertex, fragment: fragment, depth: depth && {compare, keep}}), right}
  end
  defp draw(other, _, _, _, _, _), do: bad("a draw is {:draw, vertex, fragment, options}, and not #{inspect(other, limit: 5)}")
  # A command is a VkDrawIndexedIndirectCommand with 20 bytes.
  defp counts!(%{counts: {%Buffer{} = b, n}} = o, opts, objects) when is_integer(n) and n >= 0 do
    for k <- [:count, :instances, :first], Keyword.has_key?(opts, k), do: bad("a draw with counts: has no #{k}:, because the command in the buffer says it")
    o.indices || bad("a draw with counts: needs indices:")
    size = objects.(b).size
    (n + 1) * 20 <= size || bad("counts: takes the command #{n}, counted from 0, and #{name(b)} has only #{div(size, 20)} commands of 20 bytes")
  end
  defp counts!(o, _, _), do: bad("counts: is {buffer, n} with the number of a command from 0 on, and not #{inspect(o.counts, limit: 5)}")

  defp options(given, known, what) do
    Keyword.keyword?(given) || bad("the options of #{what} are a keyword list, and not #{inspect(given)}")
    o = for {k, v} <- given, reduce: Map.new(known) do
      o -> is_map_key(o, k) || bad("#{what} has no option #{k}:. It has #{Enum.map_join(known, ", ", fn {k, _} -> "#{k}:" end)}"); %{o | k => v}
    end
    if is_list(o[:push]), do: Vole.Options.proper!(o.push, "push: is a list of values")
    if o[:push], do: %{o | push: plain(o.push)}, else: o
  end
  defp color?(c), do: is_tuple(c) and tuple_size(c) == 4 and Enum.all?(Tuple.to_list(c), &is_number/1)
  defp image!(%Image{} = i, objects, _), do: objects.(i)
  defp image!(other, _, what), do: bad("#{what} takes an image of Vole.Card.image/2, and not #{inspect(other, limit: 5)}")
  defp handles(list, objects) do
    is_list(list) and not List.improper?(list) || bad("reads: and writes: are lists of buffers and images, and not #{inspect(list, limit: 5)}")
    for h <- list, do: (is_struct(h, Buffer) or is_struct(h, Image) || bad("reads: and writes: hold buffers and images, and not #{inspect(h)}"); objects.(h); h)
  end
  # The number of bytes of `push:`.
  defp pushed!(values, place, objects) do
    is_list(values) || bad("push: is a list of values or a struct of defgpustruct, and not #{inspect(values)}")
    place == :scene or not Enum.any?(inside(values), &(&1 in [:time, :live])) || bad("run/1 has no :time and no :live, because it is no frame")
    size = byte_size(bytes(values, %{time: 0, size: {1, 1}, objects: objects}))
    size <= 256 || bad("push: has #{size} bytes, and there is room for 256. Put the rest into a buffer")
    size
  end
  # A shader reads each field, also one that nobody gave, and a wrong address can end the BEAM.
  defp fields!({one, two, size}) do
    for %Shader{push: %{type: {:struct, _, fields}}} = s <- [one, two], {field, at, _} <- fields, at >= size do
      bad("push: has only #{size} bytes, and the field #{field}: of #{shader_name(s)} begins at the byte #{at}")
    end
  end
  # The stage of the first entry point: 0 vertex, 4 fragment, 5 compute.
  @stages %{0 => "vertex", 4 => "fragment", 5 => "compute"}
  defp shader!(shader, stage, what) do
    case code(shader) do
      <<0x07230203::little-32, _::binary-16, rest::binary>> when rem(byte_size(rest), 4) == 0 ->
        found = entry(rest)
        found == stage || bad("#{what}: here stands a #{@stages[found] || "shader of another stage"} shader, and its place needs a #{@stages[stage]} shader")
      _ -> bad("#{what}: a shader is one of defshader, as in Triangle.corner(), or SPIR-V as a binary, and not #{inspect(shader, limit: 5)}")
    end
  end
  defp code(%Shader{code: code}), do: code
  defp code(code), do: code
  defp shader_name(%{from: {m, name}}), do: "#{inspect(m)}.#{name}()"
  defp shader_name(_), do: "the shader"

  @doc "The list with the shaders that their modules have now. It raises when one of them is gone or needs other values."
  def renew(passes), do: swapped(passes, &fresh/1)
  defp swapped(passes, shader) do
    for p <- passes do
      case p.kind do
        :compute -> %{p | code: shader.(p.code)}
        :render -> %{p | draws: for(d <- p.draws, do: %{d | vertex: shader.(d.vertex), fragment: shader.(d.fragment)})}
        _ -> p
      end
    end
  end
  @doc "A checked list for the table, as `{list, shaders}` with numbers in place of the shaders. A row has a copy of a term for each place where it stands, and a shader is large."
  def small(passes) do
    shaders = Enum.uniq(for(%{kind: :compute} = p <- passes, do: p.code) ++ for(%{kind: :render} = p <- passes, d <- Enum.dedup_by(p.draws, &way/1), s <- [d.vertex, d.fragment], do: s))
    {swapped(passes, fn s -> Enum.find_index(shaders, &(&1 == s)) end), shaders}
  end
  @doc "The list of `small/1`."
  def large({passes, shaders}), do: swapped(passes, &Enum.at(shaders, &1))
  defp fresh(%Shader{from: {m, name}} = old) do
    Code.ensure_loaded?(m) and function_exported?(m, :__shader__, 1) and name in m.__shader__(:shaders) || bad("the scene uses #{shader_name(old)}, and this shader is gone")
    new = m.__shader__({:shader, name})
    # The values of `push:` and the bytes in the buffers have the layout of the old one. A shader that uses no value fits all, and the scene keeps the layout for the one after it.
    new = if new.push, do: new, else: %{new | push: old.push, buffers: old.buffers}
    {new.stage, new.push, new.buffers} == {old.stage, old.push, old.buffers} || bad("#{shader_name(old)} has another stage now, or other types in push(...). Call Vole.scene/2 again, with values for it")
    if new.code == old.code, do: old, else: new
  end
  defp fresh(code), do: code
  defp entry(<<15::little-16, _::little-16, stage::little-32, _::binary>>), do: stage
  defp entry(<<_::little-16, n::little-16, rest::binary>>) when n > 0 and byte_size(rest) >= n * 4 - 4, do: rest |> binary_part(n * 4 - 4, byte_size(rest) - n * 4 + 4) |> entry()
  defp entry(_), do: nil

  @doc "`name:` goes to the validation layer as a text."
  def name!(name), do: name == nil or (is_binary(name) and String.valid?(name)) || bad("name: is a text, and not #{inspect(name)}")

  @doc "A handle in a text."
  def name(:screen), do: ":screen"
  def name(%{name: name} = h), do: "the #{if is_struct(h, Buffer), do: "buffer", else: "image"} #{if name, do: inspect(name), else: "number #{h.id}"}"
  def name(other), do: inspect(other)
  def bad(text), do: raise(ArgumentError, text)

  @doc "The bytes of `push:` and `live:`, each value at a multiple of its largest number, as in a struct of the shader."
  def bytes(values, frame), do: Enum.reduce(List.wrap(values), <<>>, &put(&1, &2, frame))
  @doc "The bytes of `live:`. `used` are the numbers of the objects that the scene holds. Another image can go while the scene reads it."
  def live(values, objects, used) do
    values = List.wrap(plain(values))
    for v <- inside(values), is_struct(v, Buffer) or v in [:time, :live, :size], do: bad("live: takes numbers, tuples, bytes, images and samplers, and not #{inspect(v)}. Put it into push:")
    for %Image{} = i <- inside(values), i.id not in used, do: bad("live: has #{name(i)}, and no pass of the scene names it. Put it into reads: of the pass that uses it")
    case bytes(values, %{objects: objects}) do
      b when byte_size(b) in 1..1_048_520 -> b
      b -> bad("live: has #{byte_size(b)} bytes, and there is room for 1 to 1,048,520. Put the rest into a buffer")
    end
  end
  defp put(v, acc, _) when is_float(v), do: <<acc::binary, v::float-little-32>>
  defp put(v, acc, _) when is_integer(v), do: <<acc::binary, v::little-32>>
  defp put(v, acc, _) when is_binary(v), do: acc <> v
  defp put(v, acc, frame) when is_tuple(v) or is_list(v), do: v |> then(&if(is_tuple(&1), do: Tuple.to_list(&1), else: &1)) |> Enum.reduce(acc, &put(&1, &2, frame))
  defp put(:size, acc, %{size: {w, h}}), do: <<acc::binary, w::float-little-32, h::float-little-32>>
  defp put(:time, acc, %{time: at}), do: long(acc, at)
  defp put(:live, acc, %{time: at}), do: long(acc, at + 64)
  defp put(%Buffer{} = b, acc, frame), do: long(acc, frame.objects.(b).address)
  defp put(%Image{} = i, acc, frame), do: (frame.objects.(i); <<acc::binary, i.slot::little-32>>)
  defp put(%Sampler{slot: n}, acc, _), do: <<acc::binary, n::little-32>>
  defp put(v, _, _), do: bad("push: and live: take numbers, tuples, bytes, buffers, images, samplers, :time, :live and :size, and not #{inspect(v)}")
  # A struct of `defgpustruct` as a list: its handles, and between them its bytes, so each handle comes to its place.
  defp plain(%m{} = v) when m not in [Buffer, Image, Sampler], do: if(Type.struct?(m), do: quick(v) || part({:struct, m}, v, nil), else: v)
  defp plain(v), do: v
  # The function of the struct makes all its bytes in one step, with a 0 in place of each handle. `part/3` takes field after field, for a handle in an array and for the text of a mistake.
  defp quick(%m{} = v) do
    with {v, slots} <- zeroed(v, 0, []) do
      {first, rest} = Enum.reduce(slots, {m.__shader__(:pack, v), []}, fn {at, size, handle}, {bytes, rest} ->
        <<before::binary-size(^at), _::binary-size(^size), next::binary>> = bytes
        {before, [handle | if(next == "", do: rest, else: [next | rest])]}
      end)
      if(first == "", do: rest, else: [first | rest])
    end
  rescue
    _ in [ArgumentError, MatchError] -> nil
  end
  # `{struct, [{place, size, handle}]}` with the last one first, or nil. The struct is at the byte `from`.
  defp zeroed(%m{} = v, from, slots) do
    with [_ | _] = all <- m.__shader__(:slots) do
      Enum.reduce(all, {v, slots}, fn {name, t, at}, {v, slots} ->
        case {t, Map.fetch!(v, name)} do
          {{:struct, m}, %m{} = inner} -> with({inner, slots} <- zeroed(inner, from + at, slots), do: {%{v | name => inner}, slots})
          {{:vec, _, _}, :size} -> {%{v | name => {0, 0}}, [{from + at, 8, :size} | slots]}
          {{:address, _, _}, h} when is_struct(h, Buffer) or h in [:time, :live] -> {%{v | name => 0}, [{from + at, 8, h} | slots]}
          {{kind, _, _}, %Image{} = h} when kind in [:texture, :image] -> {%{v | name => 0}, [{from + at, 4, h} | slots]}
          {:sampler, %Sampler{} = h} -> {%{v | name => 0}, [{from + at, 4, h} | slots]}
          _ -> {v, slots}
        end
      end)
    else
      [] -> {v, slots}
      nil -> nil
    end
  end
  # `where` is the field and its struct, for the text of a mistake. Most values are right, so only a wrong one makes this text.
  defp part({:struct, m} = t, %m{} = v, _) do
    fields = Type.fields(t)
    {places, size} = Type.offsets(fields)
    {parts, at} = Enum.zip(fields, places) |> Enum.flat_map_reduce(0, fn {{name, t, _}, place}, at ->
      {[<<0::size((place - at) * 8)>> | part(t, Map.get(v, name), {name, m})], place + Type.size(t)}
    end)
    parts ++ [<<0::size((size - at) * 8)>>]
  end
  defp part({:array, t, n}, v, where) when length(v) == n, do: Enum.flat_map(v, &part(t, &1, where))
  defp part({:address, _, _}, v, _) when is_struct(v, Buffer) or v in [:time, :live], do: [v]
  defp part({kind, _, _}, %Image{} = v, _) when kind in [:texture, :image], do: [v]
  defp part(:sampler, %Sampler{} = v, _), do: [v]
  defp part({:vec, :f32, 2}, :size, _), do: [:size]
  defp part(t, v, where) do
    [Type.pack(t, v)]
  rescue
    ArgumentError -> with({name, m} <- where, do: bad("#{name}: of %#{inspect(m)}{} is a #{Type.show(t)}, and not #{inspect(v)}"))
  end
  # The values, also those in tuples and lists.
  defp inside(v) when is_tuple(v), do: v |> Tuple.to_list() |> inside()
  defp inside(v) when is_list(v), do: Enum.flat_map(v, &inside/1)
  defp inside(v), do: [v]
  defp long(acc, v), do: <<acc::binary, 0::size(rem(8 - rem(byte_size(acc), 8), 8) * 8), v::little-64>>

  @doc "What each pass uses, as `{what, stages, accesses, writes}`. `what` is `:screen`, the id of an object, or the key of a target that Vole makes."
  def uses(passes, size), do: Enum.map(passes, &(&1 |> used(size) |> merged()))
  defp used(%{kind: :render} = p, size) do
    targets = for {t, i} <- Enum.with_index(p.to), {stages, access} = @color, id <- [id(t)] ++ if(p.samples > 1, do: [own(p, size, i)], else: []), do: {id, stages, access, true}
    # The result of the depth samples is written at the stage of the colors.
    depth = if p.depth, do: for(id <- if(p.samples > 1 or p.depth == true, do: [own(p, size, :depth)], else: []) ++ if(p.depth == true, do: [], else: [id(p.depth)]), {s, a} <- [@depth | if(p.samples > 1, do: [@color], else: [])], do: {id, s, a, true}), else: []
    {{index_stage, index_read}, {counts_stage, counts_read}} = {@index, @counts}
    {indices, counts, pushed} = p.held
    targets ++ depth ++ for(h <- p.reads ++ pushed, do: {id(h), @shaders, @read, false}) ++
      for(h <- indices, do: {id(h), index_stage, index_read, false}) ++ for(h <- counts, do: {id(h), counts_stage, counts_read, false})
  end
  # The image of `groups:` gives its size only, but the pass needs it.
  defp used(%{kind: :compute} = p, _), do: for(h <- p.writes, do: {id(h), @compute, @write, true}) ++ for(h <- inside([p.push, p.groups]) ++ p.reads, id = id(h), h not in p.writes, do: {id, @compute, @read, false})
  defp used(%{kind: :mipmaps} = p, _), do: with({s, a} <- @copy, do: [{id(p.image), s, a, true}])
  # The handles of a list, each one time. Next to each other they are often the same.
  defp distinct(handles), do: handles |> Enum.dedup() |> Enum.uniq()
  defp id(:screen), do: :screen
  defp id(%{id: id}), do: id
  defp id(_), do: nil
  defp merged(uses) do
    for {id, all} <- Enum.group_by(uses, &elem(&1, 0)), do: {id, all |> Enum.flat_map(&elem(&1, 1)) |> Enum.uniq(), all |> Enum.flat_map(&elem(&1, 2)) |> Enum.uniq(), Enum.any?(all, &elem(&1, 3))}
  end

  @doc """
  The barrier before each pass, `{stages, accesses, stages, accesses}` or nil. The list plays again and again, and two frames can overlap, so it begins with what the
  end of the list left behind. Only `:screen` is a new image in each frame.
  """
  def barriers(uses) do
    {_, last} = Enum.map_reduce(uses, %{}, &barrier/2)
    {barriers, _} = Enum.map_reduce(uses, Map.delete(last, :screen), &barrier/2)
    barriers
  end
  # For each thing: its last write, who has seen this write, and the stages that read since.
  defp barrier(uses, known) do
    {parts, known} = Enum.flat_map_reduce(uses, known, fn {id, stages, access, write}, known ->
      k = Map.get(known, id, %{write: nil, seen: [], readers: []})
      {from, made} = k.write || {[], []}
      cond do
        write ->
          part = if k.write || k.readers != [], do: [{from ++ k.readers, made, stages, access}], else: []
          {part, Map.put(known, id, %{write: {stages, access}, seen: [], readers: []})}
        k.write == nil or {stages, access} in k.seen -> {[], Map.put(known, id, %{k | readers: Enum.uniq(k.readers ++ stages)})}
        true -> {[{from, made, stages, access}], Map.put(known, id, %{k | seen: [{stages, access} | k.seen], readers: Enum.uniq(k.readers ++ stages)})}
      end
    end)
    all = fn i -> parts |> Enum.flat_map(&elem(&1, i)) |> Enum.uniq() end
    {if(parts != [], do: {all.(0), all.(1), all.(2), all.(3)}), known}
  end

  @doc "The numbers of the objects that a list uses."
  def ids(passes), do: passes |> how() |> Map.keys()
  @doc "The same numbers, each with `true` when the list writes the object."
  def how(passes), do: for({id, _, _, write} <- List.flatten(uses(passes, fn _ -> {1, 1} end)), is_integer(id), reduce: %{}, do: (all -> Map.update(all, id, write, &(&1 or write))))

  @doc """
  The targets that Vole makes itself: `{:own, place, size, format, samples, number}`. Passes of one size, format and number of samples share them, but not a scene with `run/1`,
  because these two run at the same time.
  """
  def own(passes, size) when is_list(passes), do: for(p <- passes, p.kind == :render, i <- owned(p), uniq: true, do: own(p, size, i))
  defp owned(p), do: if(p.samples > 1, do: Enum.to_list(0..(length(p.to) - 1)//1), else: []) ++ if(p.depth == true or (p.depth && p.samples > 1), do: [:depth], else: [])
  defp own(p, size, i), do: {:own, p.place, size_of(p, size), if(i == :depth, do: :depth, else: format(Enum.at(p.to, i))), p.samples, i}
  defp format(:screen), do: :screen
  defp format(%Image{format: f}), do: f
  @doc "The passes of a scene with this image in place of `:screen`. The image can be larger than the screen, whose size is `size`."
  def onto(passes, image, size), do: for(p <- passes, do: if(p.kind == :render and :screen in p.to, do: Map.merge(p, %{to: Enum.map(p.to, &if(&1 == :screen, do: image, else: &1)), whole: {image, size}}), else: p))
  # The size of the targets. `size` gives the one of `:screen` or of an image.
  defp size_of(%{whole: {image, all}} = p, size), do: size_of(Map.delete(p, :whole), &if(&1 == image, do: all, else: size.(&1)))
  defp size_of(p, size) do
    all = p.to ++ if(p.depth in [nil, true], do: [], else: [p.depth])
    [first | rest] = Enum.map(all, size)
    for {s, t} <- Enum.zip(rest, tl(all)), s != first, do: bad("all targets of a pass need one size, and #{name(hd(all))} has #{inspect(first)}, #{name(t)} #{inspect(s)}")
    first
  end
  @doc "Raises when the targets of a pass have two sizes."
  def sizes!(passes, size), do: for(%{kind: :render} = p <- passes, do: size_of(p, size))

  @doc "What decides a pipeline: the shaders and options of a draw, with the formats and samples of its pass."
  def pipelines(passes) do
    Enum.uniq(for(p <- passes, p.kind == :compute, do: {:compute, code(p.code)}) ++ for(p <- passes, p.kind == :render, key <- p.draws |> Enum.dedup_by(&way/1) |> Enum.map(&pipeline(p, &1)), do: key))
  end
  # What a draw says of its pipeline. The passes of one list have few of them, and to compare a shader with itself takes no time.
  defp way(d), do: {d.vertex, d.fragment, d.blend, d.cull, d.depth}
  defp pipeline(p, d), do: {:draw, code(d.vertex), code(d.fragment), d.blend, d.cull, d.depth, Enum.map(p.to, &format/1), p.samples}

  @doc "The names of the shaders in each pipeline of a list, for a graphics debugger."
  def pipeline_names(passes) do
    for p <- passes, {key, shaders} <- if(p.kind == :render, do: for(d <- p.draws, do: {pipeline(p, d), [d.vertex, d.fragment]}), else: if(p.kind == :compute, do: [{{:compute, code(p.code)}, [p.code]}], else: [])), into: %{},
      do: {key, for(s <- shaders, s != nil, do: shader_name(s)) |> Enum.join(", ")}
  end

  @doc "What a pipeline is for Vulkan."
  def pipeline_info({:compute, code}, layout, _), do: {:compute, %{stage: stage(:VK_SHADER_STAGE_COMPUTE_BIT, code), layout: layout}}
  def pipeline_info({:draw, vertex, fragment, blend, cull, depth, formats, samples}, layout, format) do
    # 8 bits cut the alpha at 1, and half floats do not. So `:add` mixes the alpha as `:alpha` does in a picture of Vole with them.
    rest = if(formats == [:wide] or (formats == [:screen] and format.(:screen) == format.(:wide)), do: :VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA, else: :VK_BLEND_FACTOR_ONE)
    mix = case blend do
      :none -> %{colorWriteMask: 15}
      # The color holds its alpha already (premultiplied), as in the pictures of Vole.
      :alpha -> %{blendEnable: true, colorWriteMask: 15, srcColorBlendFactor: :VK_BLEND_FACTOR_ONE, dstColorBlendFactor: :VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
                  srcAlphaBlendFactor: :VK_BLEND_FACTOR_ONE, dstAlphaBlendFactor: :VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA}
      :add -> %{blendEnable: true, colorWriteMask: 15, srcColorBlendFactor: :VK_BLEND_FACTOR_ONE, dstColorBlendFactor: :VK_BLEND_FACTOR_ONE,
                srcAlphaBlendFactor: :VK_BLEND_FACTOR_ONE, dstAlphaBlendFactor: rest}
      :screen -> %{blendEnable: true, colorWriteMask: 15, srcColorBlendFactor: :VK_BLEND_FACTOR_ONE, dstColorBlendFactor: :VK_BLEND_FACTOR_ONE_MINUS_SRC_COLOR,
                   srcAlphaBlendFactor: :VK_BLEND_FACTOR_ONE, dstAlphaBlendFactor: :VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA}
    end
    {compare, keep} = depth || {:always, false}
    {:draw, %{layout: layout,
      pNext: [VkPipelineRenderingCreateInfo: %{pColorAttachmentFormats: Enum.map(formats, format), depthAttachmentFormat: if(depth, do: format.(:depth), else: 0)}],
      pStages: [stage(:VK_SHADER_STAGE_VERTEX_BIT, vertex) | if(fragment, do: [stage(:VK_SHADER_STAGE_FRAGMENT_BIT, fragment)], else: [])],
      pVertexInputState: %{}, pInputAssemblyState: %{topology: :VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST}, pViewportState: %{viewportCount: 1, scissorCount: 1},
      pRasterizationState: %{cullMode: if(cull == :back, do: :VK_CULL_MODE_BACK_BIT, else: :VK_CULL_MODE_NONE), frontFace: :VK_FRONT_FACE_COUNTER_CLOCKWISE, lineWidth: 1.0},
      pMultisampleState: %{rasterizationSamples: samples},
      pDepthStencilState: %{depthTestEnable: depth != nil, depthWriteEnable: keep, depthCompareOp: @compares[compare]},
      pColorBlendState: %{pAttachments: Enum.map(formats, fn _ -> mix end)},
      pDynamicState: %{pDynamicStates: [:VK_DYNAMIC_STATE_VIEWPORT, :VK_DYNAMIC_STATE_SCISSOR]}}}
  end
  defp stage(bit, code), do: %{stage: bit, pName: "main", pNext: [VkShaderModuleCreateInfo: %{pCode: code}]}

  @doc """
  The calls of a list. `f` has `list`, `layout`, `set`, `pipes`, `objects`, `own` (the views of `own/2`), `size` (as in `own/2`), and for a scene `view`, `time`, `pool`, `timed` and `first`. The first `timed`
  passes write their times into the pool, from the place `first` on.
  A render pass of Vole itself can have `area: {x, y, w, h}`, the part of the target that it draws into, and `runs: [{head, draws}]` in place of draws, see `Vole.Vk.Call.play/2`. `head` is as `push:`.
  `check!/3` takes no such options, and `uses/2` sees of `runs` only what `reads:` names.
  With `{:each, _}` (`Vole.Vk.Pack`) as `list`, `view`, `time` and `first`, the calls are those of several lists.
  """
  def calls(passes, f) do
    l = f.list
    names = Vk.Call.address(:vkCmdBeginDebugUtilsLabelEXT)
    time = fn i, n -> if f[:pool] && i < f.timed, do: [{:vkCmdWriteTimestamp2, [l, :VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, f.pool, Vk.Pack.each(f.first, &(&1 + i * 2 + n))]}], else: [] end
    start = for point <- [:VK_PIPELINE_BIND_POINT_GRAPHICS, :VK_PIPELINE_BIND_POINT_COMPUTE], do: {:vkCmdBindDescriptorSets, [l, point, f.layout, 0, 1, [f.set], 0, []]}
    reset = if f[:pool], do: [{:vkCmdResetQueryPool, [l, f.pool, f.first, f.timed * 2]}], else: []
    body = for {{p, b}, i} <- passes |> Enum.zip(barriers(uses(passes, f.size))) |> Enum.with_index() do
      named = names && p.name
      [if(b, do: memory(l, b), else: []), time.(i, 0), if(named, do: [{:vkCmdBeginDebugUtilsLabelEXT, [l, %{pLabelName: to_string(p.name)}]}], else: []),
       pass_calls(p, f), if(named, do: [{:vkCmdEndDebugUtilsLabelEXT, [l]}], else: []), time.(i, 1)]
    end
    List.flatten([reset, start, body])
  end
  def memory(l, {from, made, to, access}), do: {:vkCmdPipelineBarrier2, [l, %{pMemoryBarriers: [%{srcStageMask: from, srcAccessMask: made, dstStageMask: to, dstAccessMask: access}]}]}

  defp pass_calls(%{kind: :compute} = p, f) do
    {x, y, z} = case p.groups do
      {:each, image, n} -> with({w, h} <- f.size.(image), do: {div(w + n - 1, n), div(h + n - 1, n), 1})
      groups -> groups
    end
    [{:vkCmdBindPipeline, [f.list, :VK_PIPELINE_BIND_POINT_COMPUTE, f.pipes[{:compute, code(p.code)}]]}, push(p.push, f, if(:size in inside(p.push), do: f.size.(:screen), else: {0, 0})), {:vkCmdDispatch, [f.list, x, y, z]}]
  end
  defp pass_calls(%{kind: :mipmaps, image: i}, f), do: mipmaps(f.list, f.objects.(i))
  defp pass_calls(%{kind: :render} = p, f) do
    {w, h} = size = size_of(p, f.size)
    area = with {x, y, w, h} <- p[:area] || {0, 0, w, h}, do: %{offset: %{x: x, y: y}, extent: %{width: w, height: h}}
    many = p.samples > 1
    op = if p.clear == :keep, do: :VK_ATTACHMENT_LOAD_OP_LOAD, else: :VK_ATTACHMENT_LOAD_OP_CLEAR
    {gone, store} = {:VK_ATTACHMENT_STORE_OP_DONT_CARE, :VK_ATTACHMENT_STORE_OP_STORE}
    color = if p.clear == :keep, do: [0.0, 0.0, 0.0, 0.0], else: Tuple.to_list(p.clear)
    colors = for {t, i} <- Enum.with_index(p.to) do
      {view, layout} = if t == :screen, do: {f.view, :VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL}, else: {f.objects.(t).level, @general}
      Map.merge(%{loadOp: op, clearValue: %{color: %{float32: color}}}, if(many,
        do: %{imageView: f.own[own(p, f.size, i)], imageLayout: @general, storeOp: gone, resolveMode: :VK_RESOLVE_MODE_AVERAGE_BIT, resolveImageView: view, resolveImageLayout: layout},
        else: %{imageView: view, imageLayout: layout, storeOp: store}))
    end
    given = if p.depth not in [nil, true], do: f.objects.(p.depth).level
    depth = p.depth && Map.merge(%{imageLayout: @general, clearValue: %{depthStencil: %{depth: p.clear_depth * 1.0}}}, cond do
      many and given != nil -> %{imageView: f.own[own(p, f.size, :depth)], loadOp: op, storeOp: gone, resolveMode: :VK_RESOLVE_MODE_SAMPLE_ZERO_BIT, resolveImageView: given, resolveImageLayout: @general}
      given != nil -> %{imageView: given, loadOp: op, storeOp: store}
      true -> %{imageView: f.own[own(p, f.size, :depth)], loadOp: :VK_ATTACHMENT_LOAD_OP_CLEAR, storeOp: gone}
    end)
    [{:vkCmdBeginRendering, [f.list, %{renderArea: area, layerCount: 1, pColorAttachments: colors, pDepthAttachment: depth || nil}]},
     {:vkCmdSetViewport, [f.list, 0, 1, [%{width: w, height: h, maxDepth: 1.0}]]}, {:vkCmdSetScissor, [f.list, 0, 1, [area]]},
     # A pipeline and a buffer of indices stay until the next one, so a draw with those of the one before it does not take them again.
     p.draws |> Enum.map_reduce({nil, nil}, fn d, {way, indices} ->
       now = way(d)
       {[if(now == way, do: [], else: {:vkCmdBindPipeline, [f.list, :VK_PIPELINE_BIND_POINT_GRAPHICS, f.pipes[pipeline(p, d)]]}), push(d.push, f, size),
         if(d.indices in [nil, indices], do: [], else: with(b <- f.objects.(d.indices), do: {:vkCmdBindIndexBuffer, [f.list, b.vk, b.at, :VK_INDEX_TYPE_UINT32]})),
         case d do
           %{indices: nil} -> {:vkCmdDraw, [f.list, d.count, d.instances, d.first, 0]}
           %{counts: nil} -> {:vkCmdDrawIndexed, [f.list, d.count, d.instances, d.first, 0, 0]}
           %{counts: {c, n}} -> with(c <- f.objects.(c), do: {:vkCmdDrawIndexedIndirect, [f.list, c.vk, c.at + 20 * n, 1, 20]})
         end], {now, d.indices || indices}}
     end) |> elem(0), for({head, draws} <- p[:runs] || [], do: {:draws, [f.list, f.layout, filled(head, f, size), draws]}), {:vkCmdEndRendering, [f.list]}]
  end
  defp push([], _, _), do: []
  defp push(values, f, size), do: with(b <- filled(values, f, size), do: {:vkCmdPushConstants, [f.list, f.layout, :VK_SHADER_STAGE_ALL, 0, with({:each, all} <- b, do: elem(all, 0)) |> byte_size(), b]})
  defp filled(values, f, size) do
    fill = &bytes(values, %{time: &1, size: size, objects: f.objects})
    with {:each, all} <- f[:time] do
      all = Tuple.to_list(all)
      if Enum.any?(inside(values), &(&1 in [:time, :live])), do: {:each, List.to_tuple(for(<<at::little-64>> <- all, do: fill.(at)))}, else: fill.(0)
    else
      at -> fill.(at)
    end
  end

  @doc "The calls that make each smaller level of an image from the one before."
  def mipmaps(_, %{levels: 1}), do: []
  def mipmaps(l, %{vk: vk, size: {w, h}, levels: levels}) do
    side = fn n -> with({a, b} <- {max(Bitwise.bsr(w, n), 1), max(Bitwise.bsr(h, n), 1)}, do: {%{aspectMask: :VK_IMAGE_ASPECT_COLOR_BIT, mipLevel: n, layerCount: 1}, [%{}, %{x: a, y: b, z: 1}]}) end
    {stages, access} = @copy
    for n <- 1..(levels - 1) do
      {{from, corners}, {to, smaller}} = {side.(n - 1), side.(n)}
      [if(n > 1, do: memory(l, {stages, access, stages, access}), else: []),
       {:vkCmdBlitImage, [l, vk, @general, vk, @general, 1, [%{srcSubresource: from, srcOffsets: corners, dstSubresource: to, dstOffsets: smaller}], :VK_FILTER_LINEAR]}]
    end
  end
end
