defmodule Vole.ItemShaders do
  @moduledoc """
  The two shaders that draw all items (`Vole.Items`). Each record is one rectangle, and `kind` says what the fragment shader makes in it.
  `@record` is the layout of a record, and `@push` the one of the push constants.

  The code of a shader is an Elixir expression that `expr/2` turns into instructions. It knows only what these two shaders use:
  numbers (1.0 is f32, 1 is u32), `+ - * / > >>> &&&`, `v.xy`, `if`, `case` on a number, and the functions below.
  """
  alias Vole.Spirv

  @push [records: :to_records, time: :to_time, size: :vec2]
  @record [rect: :vec4, color: :vec4, a: :vec4, from: :vec2, start: :u32, length: :u32, kind: :u32, image: :u32, pad: :f32, b: :f32]
  @sizes %{f32: 4, u32: 4, vec2: 8, vec4: 16, to_records: 8, to_time: 8}
  @images 16

  @doc "How many images the fragment shader can reach."
  def images, do: @images
  @doc "The bytes of one record."
  def record_size, do: 80

  def vertex do
    module(:Vertex, [index: {:u32, [:BuiltIn, :VertexIndex]}, n: {:u32, [:BuiltIn, :InstanceIndex]}],
      [position: {:vec4, [:BuiltIn, :Position]}, p: {:vec2, [:Location, 0]}, item: {:u32, [:Location, 1]}], quote do
        # The corners of two triangles: one bit for each of the 6 vertices.
        corner = vec2(float(0b110010 >>> index &&& 1), float(0b101100 >>> index &&& 1))
        place = corner * (rect.zw + pad * 2.0) - pad
        # shortcut: the time wraps, so a motion that ended 35 minutes ago starts again. `Items.build` leaves out a motion that ended.
        left = 1.0 - clamp(max(float(signed(now - start)), 0.0) / max(float(length), 1.0), 0.0, 1.0)
        at = (rect.xy + place + from * (left * left * left)) / size * 2.0 - 1.0
        store(position, vec4(at, 0.0, 1.0))
        store(p, place)
        store(item, n)
      end)
  end

  def fragment do
    module(:Fragment, [p: {:vec2, [:Location, 0]}, n: {:u32, [:Location, 1]}], [out: {:vec4, [:Location, 0]}], quote do
      store(out, case kind do
        # A box: a = radius, width of the soft edge, 1 for paper. The distance is negative inside.
        0 ->
          half = rect.zw * 0.5
          q = abs(p - half) - half + a.x
          d = len(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - a.x
          t = clamp(0.5 - d / a.y, 0.0, 1.0)
          hair = texture(image, p / 512.0) * a.z
          (color * (1.0 - hair.w) + hair * color.w) * if(a.y > 1.0, do: t * t * (3.0 - 2.0 * t), else: t)
        # A letter or a picture: a = its corners in the image, from 0 to 1. b = 1, or the weight of a letter.
        1 ->
          color * pow(texture(image, mix(a.xy, a.zw, p / rect.zw)), b)
        # A line with round ends: a = both ends, b = half its width.
        2 ->
          to = a.zw - a.xy
          c = p - a.xy
          color * clamp(b + 0.5 - len(c - to * clamp(dot(c, to) / max(dot(to, to), 0.001), 0.0, 1.0)), 0.0, 1.0)
        # A wave: a = height, 2 pi / length of one wave, b = half its width. All its motions repeat after 2^23 us (8.4 s),
        # which also fits in the 2^32 us of the clock, so the wave never jumps.
        _ ->
          turn = float(now &&& 0x7FFFFF) * unquote(2 * :math.pi() / 0x800000)
          x = p.x * a.y
          tall = a.x * (0.55 + 0.45 * sin(x * 0.25 + turn))
          y = tall * sin(x + turn * 6.0)
          slope = a.y * (a.x * 0.1125 * cos(x * 0.25 + turn) * sin(x + turn * 6.0) + tall * cos(x + turn * 6.0))
          color * (clamp(b + 0.5 - abs(p.y - y) / sqrt(1.0 + slope * slope), 0.0, 1.0) * clamp(min(p.x, rect.z - p.x) + 0.5, 0.0, 1.0))
      end)
    end)
  end

  # One module: its types, the values that the code can use by name, then the code.
  defp module(stage, ins, outs, body) do
    vars = for {k, {t, d}} <- ins, do: {{:in, k}, t, d, :Input}
    vars = vars ++ for {k, {t, d}} <- outs, do: {{:out, k}, t, d, :Output}
    st = %{code: [], n: 0, block: :start, constants: MapSet.new(), names: Map.new(outs, fn {k, {t, _}} -> {{:out, k}, t} end)}
    st = Enum.reduce(ins, st, fn {k, {t, _}}, st -> load(st, k, t, {:in, k}, []) end)
    st = @push |> Enum.with_index() |> Enum.reduce(st, fn {{k, t}, i}, st -> chain(st, k, t, :PushConstant, :push, [i], []) end)
    st = chain(st, :now, :u32, :PhysicalStorageBuffer, elem(st.names.time, 0), [0], [:Aligned, 4])
    n = elem(st.names.n, 0)
    st = @record |> Enum.with_index() |> Enum.reduce(st, fn {{k, t}, i}, st ->
      chain(st, k, t, :PhysicalStorageBuffer, elem(st.names.records, 0), [0, {:id, n}, i], [:Aligned, @sizes[t]])
    end)
    {_, st} = expr(body, st)
    code = Enum.reverse(st.code)
    pointers = for {_, :OpAccessChain, [{:to, s, t} | _]} <- code, uniq: true, do: {s, t}
    pointers = Enum.uniq(pointers ++ for {_, t, _, s} <- vars, do: {s, t})
    fragment = stage == :Fragment

    Spirv.build([
      {:OpCapability, [:Shader]},
      {:OpCapability, [:PhysicalStorageBufferAddresses]},
      if(fragment, do: [{:OpCapability, [:ShaderNonUniform]}, {:OpCapability, [:SampledImageArrayNonUniformIndexing]}], else: []),
      {:glsl, :OpExtInstImport, ["GLSL.std.450"]},
      {:OpMemoryModel, [:PhysicalStorageBuffer64, :GLSL450]},
      {:OpEntryPoint, [stage, :main, "main", :push] ++ if(fragment, do: [:images], else: []) ++ for({id, _, _, _} <- vars, do: id)},
      if(fragment, do: [{:OpExecutionMode, [:main, :OriginUpperLeft]}, {:OpDecorate, [:images, :DescriptorSet, 0]}, {:OpDecorate, [:images, :Binding, 0]}], else: []),
      for({id, _, d, _} <- vars, do: {:OpDecorate, [id | d]}),
      # A whole number has no value between two corners.
      for({id, :u32, [:Location, _], _} <- vars, do: {:OpDecorate, [id, :Flat]}),
      for({:nonuniform, id} <- Enum.uniq(code), do: {:OpDecorate, [id, :NonUniform]}),
      members(:push_t, @push),
      members(:record, @record),
      members(:time_t, now: :u32),
      {:OpDecorate, [:push_t, :Block]},
      {:OpDecorate, [:time_t, :Block]},
      {:OpDecorate, [:records_t, :Block]},
      {:OpMemberDecorate, [:records_t, 0, :Offset, 0]},
      {:OpDecorate, [:list, :ArrayStride, record_size()]},
      {:void, :OpTypeVoid, []},
      {:fun, :OpTypeFunction, [:void]},
      {:bool, :OpTypeBool, []},
      {:u32, :OpTypeInt, [32, 0]},
      {:i32, :OpTypeInt, [32, 1]},
      {:f32, :OpTypeFloat, [32]},
      {:vec2, :OpTypeVector, [:f32, 2]},
      {:vec4, :OpTypeVector, [:f32, 4]},
      for(c <- st.constants, do: {{:id, c}, :OpConstant, [if(is_float(c), do: :f32, else: :u32), c]}),
      {:record, :OpTypeStruct, Keyword.values(@record)},
      {:list, :OpTypeRuntimeArray, [:record]},
      {:records_t, :OpTypeStruct, [:list]},
      {:time_t, :OpTypeStruct, [:u32]},
      {:to_records, :OpTypePointer, [:PhysicalStorageBuffer, :records_t]},
      {:to_time, :OpTypePointer, [:PhysicalStorageBuffer, :time_t]},
      {:push_t, :OpTypeStruct, Keyword.values(@push)},
      {:to_push, :OpTypePointer, [:PushConstant, :push_t]},
      {:push, :OpVariable, [:to_push, :PushConstant]},
      if(fragment, do: [
        {:image_t, :OpTypeImage, [:f32, :"2D", 0, 0, 0, 1, :Unknown]},
        {:sampled, :OpTypeSampledImage, [:image_t]},
        {:images_n, :OpConstant, [:u32, @images]},
        {:images_t, :OpTypeArray, [:sampled, :images_n]},
        {:to_images, :OpTypePointer, [:UniformConstant, :images_t]},
        {:images, :OpVariable, [:to_images, :UniformConstant]}], else: []),
      for({s, t} <- pointers, do: {{:to, s, t}, :OpTypePointer, [s, t]}),
      for({id, t, _, s} <- vars, do: {id, :OpVariable, [{:to, s, t}, s]}),
      {:main, :OpFunction, [:void, [], :fun]},
      {:start, :OpLabel, []},
      for(i <- code, elem(i, 0) != :nonuniform, do: i),
      {:OpReturn, []},
      {:OpFunctionEnd, []}
    ] |> List.flatten())
  end
  defp members(struct, fields) do
    {list, _} = fields |> Enum.with_index() |> Enum.map_reduce(0, fn {{_, t}, i}, at -> {{:OpMemberDecorate, [struct, i, :Offset, at]}, at + @sizes[t]} end)
    list
  end

  # Reads one member through a pointer, and gives it a name.
  defp chain(st, name, type, storage, from, path, access) do
    {path, st} = Enum.map_reduce(path, st, fn {:id, id}, st -> {id, st}; i, st -> {{id, _}, st} = expr(i, st); {id, st} end)
    {{at, _}, st} = emit(st, :pointer, :OpAccessChain, [{:to, storage, type}, from | path])
    load(st, name, type, at, access)
  end
  defp load(st, name, type, from, access) do
    {v, st} = emit(st, type, :OpLoad, [type, from | access])
    put_in(st.names[name], v)
  end
  defp emit(st, type, op, operands) do
    id = {:v, st.n}
    {{id, type}, %{st | n: st.n + 1, code: [{id, op, operands} | st.code]}}
  end
  defp add(st, instruction), do: %{st | code: [instruction | st.code]}

  @glsl %{abs: 4, sin: 13, cos: 14, pow: 26, sqrt: 31, min: 37, max: 40, clamp: 43, mix: 46}
  @math %{+: :OpFAdd, -: :OpFSub, *: :OpFMul, /: :OpFDiv, >: :OpFOrdGreaterThan}
  @whole %{-: :OpISub, >>>: :OpShiftRightLogical, &&&: :OpBitwiseAnd}

  # An expression to `{{id, type}, st}`.
  defp expr(n, st) when is_number(n), do: {{{:id, n}, if(is_float(n), do: :f32, else: :u32)}, update_in(st.constants, &MapSet.put(&1, n))}
  defp expr({:__block__, _, list}, st), do: Enum.reduce(list, {nil, st}, fn e, {_, st} -> expr(e, st) end)
  defp expr({:=, _, [{name, _, _}, e]}, st) do
    {v, st} = expr(e, st)
    {v, put_in(st.names[name], v)}
  end
  defp expr({:store, _, [{name, _, _}, e]}, st) do
    {{id, type}, st} = expr(e, st)
    ^type = st.names[{:out, name}]
    {nil, add(st, {:OpStore, [{:out, name}, id]})}
  end
  # Both sides of an `if` are made, and one is taken.
  defp expr({:if, _, [c, [do: a, else: b]]}, st) do
    {[{c, _}, {a, type}, {b, type}], st} = Enum.map_reduce([c, a, b], st, &expr/2)
    emit(st, type, :OpSelect, [type, c, a, b])
  end
  # A `case` runs one branch only.
  defp expr({:case, _, [e, [do: branches]]}, st) do
    {{e, _}, st} = expr(e, st)
    at = st.n
    cases = for {{:->, _, [[k], _]}, i} <- Enum.with_index(branches), is_integer(k), do: {k, {:branch, at, i}}
    st = st |> add({:OpSelectionMerge, [{:merge, at}, []]}) |> add({:OpSwitch, [e, {:branch, at, length(branches) - 1} | cases]})
    names = st.names
    {ends, st} = branches |> Enum.with_index() |> Enum.map_reduce(st, fn {{:->, _, [_, body]}, i}, st ->
      {{v, type}, st} = expr(body, %{add(st, {{:branch, at, i}, :OpLabel, []}) | block: {:branch, at, i}, names: names})
      {{v, type, st.block}, add(st, {:OpBranch, [{:merge, at}]})}
    end)
    [type] = Enum.uniq(for {_, t, _} <- ends, do: t)
    st = %{add(st, {{:merge, at}, :OpLabel, []}) | block: {:merge, at}, names: names}
    emit(st, type, :OpPhi, [type | for({v, _, from} <- ends, do: {v, from})])
  end
  defp expr({{:., _, [v, part]}, _, []}, st) do
    {{v, _}, st} = expr(v, st)
    case for(<<c <- to_string(part)>>, do: Enum.find_index(~c"xyzw", &(&1 == c))) do
      [i] -> emit(st, :f32, :OpCompositeExtract, [:f32, v, i])
      [_, _] = two -> emit(st, :vec2, :OpVectorShuffle, [:vec2, v, v | two])
    end
  end
  defp expr({name, _, args}, st) when is_list(args) do
    {args, st} = Enum.map_reduce(args, st, &expr/2)
    call(name, args, st)
  end
  defp expr({name, _, _}, st), do: {Map.fetch!(st.names, name), st}

  defp call(op, [{a, :u32}, {b, :u32}], st) when is_map_key(@whole, op), do: emit(st, :u32, @whole[op], [:u32, a, b])
  defp call(:>, [{a, :f32}, {b, :f32}], st), do: emit(st, :bool, @math[:>], [:bool, a, b])
  defp call(op, args, st) when is_map_key(@math, op) or is_map_key(@glsl, op) do
    {ids, type, st} = same(args, st)
    if n = @glsl[op], do: emit(st, type, :OpExtInst, [type, :glsl, n | ids]), else: emit(st, type, @math[op], [type | ids])
  end
  defp call(:len, [{v, _}], st), do: emit(st, :f32, :OpExtInst, [:f32, :glsl, 66, v])
  defp call(:dot, [{a, t}, {b, t}], st), do: emit(st, :f32, :OpDot, [:f32, a, b])
  defp call(:signed, [{v, :u32}], st), do: emit(st, :i32, :OpBitcast, [:i32, v])
  defp call(:float, [{v, :u32}], st), do: emit(st, :f32, :OpConvertUToF, [:f32, v])
  defp call(:float, [{v, :i32}], st), do: emit(st, :f32, :OpConvertSToF, [:f32, v])
  defp call(type, args, st) when type in [:vec2, :vec4], do: emit(st, type, :OpCompositeConstruct, [type | for({v, _} <- args, do: v)])
  # Items beside each other can use different images in one draw, so the card must know that the number is not the same for all.
  defp call(:texture, [{n, :u32}, {uv, :vec2}], st) do
    {{at, _}, st} = emit(st, :pointer, :OpAccessChain, [{:to, :UniformConstant, :sampled}, :images, n])
    {{image, _}, st} = emit(st, :sampled, :OpLoad, [:sampled, at])
    st = Enum.reduce([n, at, image], st, &add(&2, {:nonuniform, &1}))
    {{zero, _}, st} = expr(0.0, st)
    emit(st, :vec4, :OpImageSampleExplicitLod, [:vec4, image, uv, :Lod, zero])
  end

  # A number beside a vector counts for each part of it.
  defp same(args, st) do
    type = Enum.find_value(args, :f32, fn {_, t} -> t != :f32 && t end)
    {ids, st} = Enum.map_reduce(args, st, fn
      {v, ^type}, st -> {v, st}
      {v, :f32}, st -> {{id, _}, st} = emit(st, type, :OpCompositeConstruct, [type | List.duplicate(v, %{vec2: 2, vec4: 4}[type])]); {id, st}
    end)
    {ids, type, st}
  end
end
