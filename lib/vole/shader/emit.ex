defmodule Vole.Shader.Emit do
  @moduledoc false
  # Makes SPIR-V of a typed program (`Vole.Shader.Check`). It does not make the code faster, because the driver does that.
  #
  # An id is a term that says what it is. So types, constants and variables have no list: `visit/2` goes through the code and defines each id that it meets.
  # - `{:type, t}` is a type as a value has it, and `{:memory, t}` a struct or an array with the places of its parts in bytes
  # - `{:block, t}` is what an address points to: a struct with one array with no end. `{:push, t}` is the struct of the push constants
  # - `{:const, t, value}`, `{:special, t, number, value}`, `{:pointer, storage, id}`, `{:variable, storage, id, decorations, name}`, `{:table, t, value}` (a constant with an index that changes)
  # - `{:fun, key}` is a function, and a reference is a result or a label
  alias Vole.Shader.{Check, Type}
  alias Vole.Spirv

  @models %{vertex: :Vertex, fragment: :Fragment, compute: :GLCompute, task: :TaskEXT, mesh: :MeshEXT, raygen: :RayGenerationKHR, miss: :MissKHR,
            closest_hit: :ClosestHitKHR, any_hit: :AnyHitKHR, intersection: :IntersectionKHR, callable: :CallableKHR}

  @doc "The SPIR-V of a program."
  def build(p) do
    main = {:fun, :main}
    acc = %{program: p, moving: moving(p.functions, moving(p.body, MapSet.new())), seen: MapSet.new(), caps: [], names: [], marks: [], types: [], code: [], variables: [], inside: false, later: []}
    modes = modes(p, main)
    acc = visit([main | Enum.map(modes, &elem(&1, 1))], acc)
    pointers = :PhysicalStorageBufferAddresses in acc.caps
    head = [{:OpMemoryModel, if(pointers, do: [:PhysicalStorageBuffer64, :GLSL450], else: [:Logical, :GLSL450])},
            {:OpEntryPoint, [@models[p.stage], main, "main" | Enum.reverse(acc.variables)]} | modes]
    glsl = if {:glsl} in acc.seen, do: [{{:glsl}, :OpExtInstImport, ["GLSL.std.450"]}], else: []
    body = head ++ Enum.reverse(acc.names) ++ Enum.reverse(acc.marks) ++ Enum.reverse(acc.types) ++ acc.code
    {caps, extensions} = needs(acc.caps, body)
    Spirv.build(for(c <- caps, do: {:OpCapability, [c]}) ++ for(e <- extensions, do: {:OpExtension, [e]}) ++ glsl ++ body)
  end

  # Things that Vulkan does not have, or that need more than the other choice.
  @unwanted [:Kernel, :Geometry, :Tessellation, :MultiViewport, :SubgroupBallotKHR, :SubgroupVoteKHR, :Groups]
  defp needs(caps, code) do
    all = Enum.flat_map(code, &Spirv.needs/1) |> Enum.uniq()
    # First what has no choice, so that a choice sees it.
    {one, many} = for({c, _} <- all, c != [], do: c) |> Enum.split_with(&match?([_], &1))
    caps = Enum.reduce([[:Shader] | for(c <- caps, do: [c])] ++ one ++ many, [], fn choice, caps ->
      cond do
        Enum.any?(choice, &(&1 in brought(caps))) -> caps
        c = Enum.find(choice, &(&1 not in @unwanted and not String.ends_with?(to_string(&1), "NV"))) -> [c | caps]
        true -> [hd(choice) | caps]
      end
    end) |> Enum.reverse()
    # A name with a capability gets its extension from the capability.
    extensions = for {_, [_ | _] = e} <- for({[], e} <- all, do: {[], e}) ++ Enum.flat_map(caps, &tl(Spirv.needs({:OpCapability, [&1]}))), do: Enum.find(e, hd(e), &(not String.starts_with?(&1, "SPV_NV_")))
    {caps, Enum.uniq(extensions)}
  end
  # Some capabilities bring others with them.
  defp brought(caps) do
    more = for(c <- caps, {b, _} <- tl(Spirv.needs({:OpCapability, [c]})), x <- b, do: x) -- caps
    if more == [], do: caps, else: brought(Enum.uniq(more) ++ caps)
  end

  defp modes(p, main) do
    size = case p.options.size do
      nil -> []
      list -> if Enum.all?(list, &is_integer/1), do: [{:OpExecutionMode, [main, :LocalSize | list]}], else: [{:OpExecutionModeId, [main, :LocalSizeId | for(n <- list, do: if(is_integer(n), do: {:const, :u32, n}, else: n))]}]
    end
    fragment = if p.stage == :fragment do
      depth = match?({:struct, _}, type(p.body)) and List.keymember?(Type.fields(type(p.body)), :depth, 0)
      for {true, m} <- [{true, :OriginUpperLeft}, {p.options.early_tests, :EarlyFragmentTests}, {depth, :DepthReplacing}], do: {:OpExecutionMode, [main, m]}
    else
      []
    end
    mesh = for {:global, {:array, t, n}, {what, _}} <- p.params, m <- (case {what, t} do
      {:vertices, _} -> [[:OutputVertices, n]]
      {:indices, {:vec, _, 3}} -> [[:OutputPrimitivesEXT, n], [:OutputTrianglesEXT]]
      {:indices, {:vec, _, 2}} -> [[:OutputPrimitivesEXT, n], [:OutputLinesEXT]]
      {:indices, _} -> [[:OutputPrimitivesEXT, n], [:OutputPoints]]
      _ -> []
    end), do: {:OpExecutionMode, [main | m]}
    size ++ fragment ++ mesh
  end

  # --- types, constants and variables ---

  defp type(n), do: elem(n, 1)
  # The id of a type. An image is its number, and an acceleration structure its address in two numbers.
  defp value(t) do
    case t do
      {k, _, _} when k in [:texture, :image] -> {:type, :u32}
      :sampler -> {:type, :u32}
      :scene -> {:type, {:vec, :u32, 2}}
      {:address, t, _} -> {:pointer, :PhysicalStorageBuffer, {:block, t}}
      t -> {:type, t}
    end
  end
  defp memory(t), do: if(match?({k, _} when k == :struct, t) or match?({:array, _, _}, t), do: {:memory, t}, else: value(t))
  defp in_memory?(storage), do: storage == :PushConstant or match?({:PhysicalStorageBuffer, _}, storage)
  defp stored(storage, t), do: if(in_memory?(storage), do: memory(t), else: value(t))

  # Defines each id in the operands, and what it needs before it.
  defp visit(list, acc) when is_list(list), do: Enum.reduce(list, acc, &visit/2)
  defp visit({:words, _}, acc), do: acc
  defp visit({a, b}, acc) when not is_atom(a), do: visit(b, visit(a, acc))
  # A struct can hold the address of itself. The name of the pointer comes before the struct, and the pointer after it.
  defp visit({:pointer, :PhysicalStorageBuffer, {:block, _} = to} = id, acc) do
    if id in acc.seen do
      acc
    else
      acc = if {:forward, id} in acc.seen, do: acc, else: put(%{acc | seen: MapSet.put(acc.seen, {:forward, id}), caps: Enum.uniq([:PhysicalStorageBufferAddresses | acc.caps])}, {:OpTypeForwardPointer, [id, :PhysicalStorageBuffer]})
      if acc.inside do
        %{acc | later: [id | acc.later]}
      else
        acc = visit(to, %{acc | seen: MapSet.put(acc.seen, id)})
        put(small(acc, :PhysicalStorageBuffer, to), {id, :OpTypePointer, [:PhysicalStorageBuffer, to]})
      end
    end
  end
  defp visit(id, acc) when is_tuple(id) do
    if id in acc.seen do
      acc
    else
      acc = %{acc | seen: MapSet.put(acc.seen, id)}
      case id do
        {:glsl} -> acc
        {:fun, key} -> function(id, key, acc)
        _ ->
          {op, operands, marks, names, caps} = define(id)
          first = not acc.inside and op == :OpTypeStruct
          acc = visit(operands, %{acc | inside: acc.inside or first})
          acc = put(acc, {id, op, operands})
          acc = %{acc | marks: Enum.reverse(marks) ++ acc.marks, names: Enum.reverse(names) ++ acc.names, caps: caps ++ acc.caps}
          acc = case id do {:variable, _, _, _, _} -> %{acc | variables: [id | acc.variables]}; {:table, _, _} -> %{acc | variables: [id | acc.variables]}; {:pointer, storage, to} -> small(acc, storage, to); _ -> acc end
          if first, do: visit(Enum.reverse(acc.later), %{acc | inside: false, later: []}), else: acc
      end
    end
  end
  defp visit(_, acc), do: acc
  defp put(acc, i), do: %{acc | types: [i | acc.types]}

  # An id: its instruction, its decorations, its names and the capabilities that the list of Khronos does not tell.
  defp define(id) do
    plain = fn op, operands -> {op, operands, [], [], []} end
    case id do
      {:type, :none} -> plain.(:OpTypeVoid, [])
      {:type, :bool} -> plain.(:OpTypeBool, [])
      {:type, t} when is_atom(t) ->
        cap = case {Type.kind(t), Type.bits(t)} do {_, 32} -> []; {:float, n} -> [:"Float#{n}"]; {_, n} -> [:"Int#{n}"] end
        if Type.kind(t) == :float, do: {:OpTypeFloat, [Type.bits(t)], [], [], cap}, else: {:OpTypeInt, [Type.bits(t), if(Type.kind(t) == :signed, do: 1, else: 0)], [], [], cap}
      {:type, {:vec, t, n}} -> plain.(:OpTypeVector, [{:type, t}, n])
      {:type, {:mat, t, c, r}} -> plain.(:OpTypeMatrix, [{:type, {:vec, t, r}}, c])
      {:type, {:array, t, n}} -> plain.(:OpTypeArray, [value(t), {:const, :u32, n}])
      {:type, {:tuple, ts}} -> plain.(:OpTypeStruct, Enum.map(ts, &value/1))
      {:type, {:struct, _} = t} -> {:OpTypeStruct, for({_, t, _} <- Type.fields(t), do: value(t)), [], names(id, t), []}
      {:memory, {:array, t, n}} -> {:OpTypeArray, [memory(t), {:const, :u32, n}], [mark(id, [:ArrayStride, Type.size(t)])], [], []}
      {k, {:struct, _} = t} when k in [:memory, :push] ->
        fields = Type.fields(t)
        marks = for {{{_, t, _}, at}, i} <- fields |> Enum.zip(elem(Type.offsets(fields), 0)) |> Enum.with_index(), m <- member(id, i, t, at), do: m
        {:OpTypeStruct, for({_, t, _} <- fields, do: memory(t)), if(k == :push, do: [mark(id, [:Block]) | marks], else: marks), names(id, t), []}
      {:push, t} -> {:OpTypeStruct, [memory(t)], [mark(id, [:Block]) | member(id, 0, t, 0)], [], []}
      {:block, t} -> {:OpTypeStruct, [{:items, t}], [mark(id, [:Block]) | member(id, 0, t, 0)], [{:OpName, [id, String.replace(Type.show(t), ["%", "{}"], "") <> "[]"]}], []}
      {:items, t} -> {:OpTypeRuntimeArray, [memory(t)], [mark(id, [:ArrayStride, Type.size(t)])], [], []}
      {:pointer, storage, to} -> plain.(:OpTypePointer, [storage, to])
      {:function, result, params} -> plain.(:OpTypeFunction, [result | params])
      {:const, t, v} -> plain.(constant(t, v), constant_parts(t, v))
      {:special, :bool, n, v} -> {if(v, do: :OpSpecConstantTrue, else: :OpSpecConstantFalse), [{:type, :bool}], [mark(id, [:SpecId, n])], [], []}
      {:special, t, n, v} -> {:OpSpecConstant, constant_parts(t, v), [mark(id, [:SpecId, n])], [], []}
      {:variable, storage, to, marks, name} -> {:OpVariable, [{:pointer, storage, to}, storage], for(m <- marks, do: mark(id, m)), [{:OpName, [id, to_string(name)]}], []}
      {:table, t, v} -> plain.(:OpVariable, [{:pointer, :Private, value(t)}, :Private, {:const, t, v}])
      # Images
      {:all, of} -> {:OpTypeRuntimeArray, [of], [], [], [:RuntimeDescriptorArray]}
      {:sampler} -> plain.(:OpTypeSampler, [])
      {:sampled, image} -> plain.(:OpTypeSampledImage, [image])
      {:image, {kind, shape, of}} ->
        {format, number} = if kind == :texture, do: {:Unknown, of}, else: Type.format(of)
        {dim, layers, many} = %{"1d": {:"1D", 0, 0}, "2d": {:"2D", 0, 0}, "3d": {:"3D", 0, 0}, cube: {:Cube, 0, 0}, "2d_array": {:"2D", 1, 0}, cube_array: {:Cube, 1, 0}, "2d_ms": {:"2D", 0, 1}}[shape]
        caps = case {kind, shape} do {:texture, :cube_array} -> [:SampledCubeArray]; {:image, :"1d"} -> [:Image1D]; _ -> [] end
        {:OpTypeImage, [{:type, number}, dim, 0, layers, many, if(kind == :texture, do: 1, else: 2), format], [], [], caps}
      # Rays
      {:scene} -> plain.(:OpTypeAccelerationStructureKHR, [])
      {:query} -> plain.(:OpTypeRayQueryKHR, [])
    end
  end
  defp mark(id, m), do: {:OpDecorate, [id | m]}
  defp names(id, {:struct, m} = t) do
    [{:OpName, [id, m |> Module.split() |> List.last()]} | for({{name, _, _}, i} <- Enum.with_index(Type.fields(t)), do: {:OpMemberName, [id, i, to_string(name)]})]
  end
  defp member(id, i, t, at) do
    [{:OpMemberDecorate, [id, i, :Offset, at]} | case inner(t) do
      {:mat, p, _, r} -> [{:OpMemberDecorate, [id, i, :ColMajor]}, {:OpMemberDecorate, [id, i, :MatrixStride, Type.size(p) * r]}]
      _ -> []
    end]
  end
  defp inner({:array, t, _}), do: inner(t)
  defp inner(t), do: t

  defp constant(:bool, v), do: if(v, do: :OpConstantTrue, else: :OpConstantFalse)
  defp constant({k, _}, _) when k in [:struct, :tuple], do: :OpConstantComposite
  defp constant({k, _, _}, _) when k in [:vec, :array], do: :OpConstantComposite
  defp constant({:mat, _, _, _}, _), do: :OpConstantComposite
  defp constant(t, _) when t == :scene or elem(t, 0) == :address, do: :OpConstantNull
  defp constant(_, _), do: :OpConstant
  defp constant_parts(t, v) do
    [value(t) | case t do
      :bool -> []
      :scene -> []
      {:address, _, _} -> []
      {:struct, _} -> for {k, t, _} <- Type.fields(t), do: {:const, t, Map.fetch!(v, k)}
      {:tuple, ts} -> Enum.zip_with(ts, Tuple.to_list(v), &{:const, &1, &2})
      {:vec, t, _} -> for x <- Tuple.to_list(v), do: {:const, t, x}
      {:mat, t, _, r} -> for x <- Tuple.to_list(v), do: {:const, {:vec, t, r}, x}
      {:array, t, _} -> for x <- v, do: {:const, t, x}
      :f16 -> [{:words, <<v::float-little-16, 0::16>>}]
      t when t in [:f64, :u64, :i64] -> [{:words, Type.pack(t, v)}]
      _ -> [v]
    end]
  end

  # Numbers of 8 and 16 bits need a capability for each kind of memory.
  defp small(acc, storage, to) do
    t = case to do {k, t} when k in [:block, :push, :memory, :type] -> t; _ -> :none end
    caps = for n <- Enum.uniq(small(t)), c <- (case storage do
      :PhysicalStorageBuffer -> [:"StorageBuffer#{n}BitAccess"]
      :PushConstant -> [:"StoragePushConstant#{n}"]
      s when s in [:Input, :Output] -> [:"StorageInputOutput#{n}"]
      _ -> []
    end), do: c
    %{acc | caps: Enum.uniq(caps ++ acc.caps)}
  end
  defp small(t) do
    case t do
      {:array, t, _} -> small(t)
      {:struct, _} -> Enum.flat_map(Type.fields(t), &small(elem(&1, 1)))
      _ -> if Type.kind(Type.part(t)) in [:float, :signed, :unsigned] and Type.bits(Type.part(t)) < 32, do: [Type.bits(Type.part(t))], else: []
    end
  end

  # --- functions ---

  defp function(id, key, acc) do
    first = make_ref()
    payload = for {:global, t, {:payload}} <- acc.program.params, do: payload(acc.program.stage, t)
    s = %{stage: acc.program.stage, payload: payload, moving: acc.moving, code: [], locals: [], label: first, vals: %{}, same: MapSet.new(), marks: [], caps: []}
    {name, result, params, s} = if key == :main do
      {"main", :none, [], main(acc.program, s)}
    else
      f = acc.program.functions[key]
      {params, s} = Enum.map_reduce(f.params, s, fn {id, t}, s ->
        p = make_ref()
        {{t, p}, s |> hold(id, t, p) |> pointer_mark(t, p, :Aliased)}
      end)
      {v, s} = expr(f.body, s)
      {to_string(f.name), f.type, params, add(s, if(f.type == :none, do: {:OpReturn, []}, else: {:OpReturnValue, [v]}))}
    end
    code = [{id, :OpFunction, [value(result), [], {:function, value(result), for({t, _} <- params, do: value(t))}]}] ++ for({t, p} <- params, do: {p, :OpFunctionParameter, [value(t)]}) ++
           [{first, :OpLabel, []}] ++ Enum.reverse(s.locals) ++ Enum.reverse(s.code) ++ [{:OpFunctionEnd, []}]
    acc = %{acc | code: code ++ acc.code, marks: s.marks ++ acc.marks, caps: Enum.uniq(s.caps ++ acc.caps), names: [{:OpName, [id, name]} | acc.names]}
    Enum.reduce(code, acc, fn i, acc -> visit(elem(i, tuple_size(i) - 1), acc) end)
  end

  defp main(p, s) do
    {v, s} = expr(p.body, s)
    t = type(p.body)
    outputs = cond do
      t == :none -> []
      p.stage == :vertex and t == {:vec, :f32, 4} -> [{t, :position, [[:BuiltIn, :Position]]}]
      p.stage == :vertex -> slots(t, :before, 0)
      p.stage == :fragment -> slots(t, :after, 0)
      true -> []
    end
    s = outputs |> Enum.with_index() |> Enum.reduce(s, fn {{ft, name, marks}, i}, s ->
      {x, s} = if match?({:struct, _}, t), do: op(s, :OpCompositeExtract, ft, [v, i]), else: {v, s}
      add(s, {:OpStore, [{:variable, :Output, value(ft), marks, name}, x]})
    end)
    s = if t != :none and p.stage in [:miss, :closest_hit, :any_hit, :callable], do: add(s, {:OpStore, [payload(p.stage, t), v]}), else: s
    add(s, {:OpReturn, []})
  end

  defp payload(stage, t) do
    storage = case stage do s when s in [:task, :mesh] -> :TaskPayloadWorkgroupEXT; :callable -> :IncomingCallableDataKHR; _ -> :IncomingRayPayloadKHR end
    {:variable, storage, value(t), [], :payload}
  end

  # What goes from stage to stage: a variable for each field, as `{type, name, decorations}`.
  defp slots({:struct, _} = t, where, at) do
    {list, _} = Enum.map_reduce(Type.fields(t), at, fn {name, t, blend}, at ->
      case Check.known(where, name) do
        nil -> {{t, name, [[:Location, at] | blend(t, blend, where)]}, at + Check.locations(t)}
        # The name is that of SPIR-V, so that `frag_coord()` and the field `position` are one variable.
        {_, built} -> {{t, built, [[:BuiltIn, built] | if(where == :primitive, do: [[:Flat]], else: []) ++ blend(t, blend, where)]}, at}
      end
    end)
    list
  end
  defp slots(t, where, at), do: [{t, :value, [[:Location, at] | blend(t, [], where)]}]
  # The input of a vertex shader and the result of a fragment shader are not blended.
  defp blend(_, _, where) when where in [:none, :after], do: []
  defp blend(_, _, where) when where in [:primitive, :primitives], do: [[:PerPrimitiveEXT]]
  defp blend(t, blend, where) do
    whole = Type.part(inner(t)) not in [:f32, :f16, :bool]
    blend = if whole or :Flat in blend, do: [:Flat | blend -- [:Flat, :NoPerspective, :Centroid, :Sample]], else: blend
    for b <- blend, b != :Invariant or where == :before, do: [b]
  end

  # --- the code of a function ---

  defp add(s, i), do: %{s | code: [i | s.code]}
  # An instruction with a result. `t` is a type of the language or the id of a type.
  defp op(s, name, t, operands) do
    id = make_ref()
    {id, add(s, {id, name, [if(id?(t), do: t, else: value(t)) | operands]})}
  end
  defp id?(t), do: is_tuple(t) and elem(t, 0) in [:type, :memory, :pointer, :sampler, :sampled, :scene, :query] or match?({:image, {_, _, _}}, t)
  defp label(s, l), do: %{add(s, {l, :OpLabel, []}) | label: l}
  defp jump(s, l), do: add(s, {:OpBranch, [l]})
  defp caps(s, caps), do: %{s | caps: caps ++ s.caps}
  defp number(n), do: {:const, :u32, n}
  defp pointer_mark(s, t, id, mark), do: if(match?({:address, _, _}, inner(t)), do: %{s | marks: [{:OpDecorate, [id, mark]} | s.marks]}, else: s)

  # A variable of the function.
  defp local(s, t) do
    id = make_ref()
    s = %{s | locals: [{id, :OpVariable, [{:pointer, :Function, if(id?(t), do: t, else: value(t))}, :Function]} | s.locals]}
    {id, if(id?(t), do: s, else: pointer_mark(s, t, id, :AliasedPointer))}
  end
  defp local(s, t, value) do
    {id, s} = local(s, t)
    {id, add(s, {:OpStore, [id, value]})}
  end
  # Gives a name its value. An array with an index that changes is a variable.
  defp hold(s, name, t, id) do
    if name in s.moving do
      {v, s} = local(s, t, id)
      %{s | vals: Map.put(s.vals, name, {:local, v})}
    else
      %{s | vals: Map.put(s.vals, name, id)}
    end
  end

  # The names of arrays and matrices that have an index that changes.
  defp moving({:const, _, _}, found), do: found
  defp moving({:index, _, of, i}, found) do
    found = with false <- match?({:const, _, _}, i), false <- match?({:vec, _, _}, type(of)), {{:var, _, id}, _} <- start(of, []), do: MapSet.put(found, id), else: (_ -> found)
    moving(i, moving(of, found))
  end
  defp moving(n, found) when is_tuple(n), do: n |> Tuple.to_list() |> moving(found)
  defp moving(n, found) when is_list(n), do: Enum.reduce(n, found, &moving/2)
  defp moving(n, found) when is_map(n) and not is_struct(n), do: n |> Map.values() |> moving(found)
  defp moving(_, found), do: found

  # --- paths ---

  # Where a path starts, and its steps.
  defp start({:field, _, of, i}, steps), do: start(of, [{:field, i} | steps])
  defp start({:index, _, of, i}, steps), do: if(match?({:address, _, _}, type(of)), do: {{:at, of}, [{:field, 0}, {:index, i} | steps]}, else: start(of, [{:index, i} | steps]))
  defp start(of, steps), do: {of, steps}
  defp fixed?({:field, _}), do: true
  defp fixed?({:index, i}), do: match?({:const, _, _}, i)
  defp literal({:field, i}), do: i
  defp literal({:index, {:const, _, i}}), do: i
  # The type behind a step.
  defp behind({:struct, _} = t, {:field, i}), do: t |> Type.fields() |> Enum.at(i) |> elem(1)
  defp behind({:tuple, ts}, {:field, i}), do: Enum.at(ts, i)
  defp behind({:mat, t, _, r}, _), do: {:vec, t, r}
  defp behind({_, t, _}, _), do: t

  # The storage behind an address is `{:PhysicalStorageBuffer, align}`, with nil when the address has no `align:`.
  # Where a path leads: `{:at, storage, pointer}`, `{:parts, nodes}` for a struct whose fields are variables of their own, or `{:value, node, steps}`.
  defp place(n, s) do
    t = type(n)
    case start(n, []) do
      {{:at, of}, steps} ->
        {p, s} = expr(of, s)
        chain(s, {:PhysicalStorageBuffer, known(type(of), tl(steps))}, p, steps, t)
      {{:global, of, what}, steps} ->
        if match?({:struct, _}, t) and ((elem(what, 0) in [:push, :in, :primitive] and steps == []) or (elem(what, 0) in [:vertices, :primitives] and length(steps) == 1)) do
          # The index is computed once for all fields.
          {n, s} = case n do
            {:index, _, g, i} -> {i2, s} = expr(i, s); r = make_ref(); {{:index, t, g, {:var, type(i), r}}, %{s | vals: Map.put(s.vals, r, i2)}}
            _ -> {n, s}
          end
          {{:parts, for({{_, ft, _}, i} <- Enum.with_index(Type.fields(t)), do: {:field, ft, n, i})}, s}
        else
          {storage, base, steps} = global(what, of, steps, s.stage)
          chain(s, storage, base, steps, t)
        end
      {{:var, _, id} = of, steps} -> with {:local, p} <- s.vals[id], do: chain(s, :Function, p, steps, t), else: (_ -> {{:value, of, steps}, s})
      {{:const, of, v} = c, steps} -> if Enum.all?(steps, &fixed?/1) or match?({:vec, _, _}, of), do: {{:value, c, steps}, s}, else: chain(s, :Private, {:table, of, v}, steps, t)
      {of, steps} -> {{:value, of, steps}, s}
    end
  end
  # The alignment that the `align:` of an address gives a place behind it: the largest power of two that divides the mark and each step.
  defp known({:address, _, nil}, _), do: nil
  defp known({:address, t, align}, steps) do
    {_, align} = Enum.reduce(steps, {{:array, t, nil}, align}, fn step, {of, align} ->
      to = behind(of, step)
      at = cond do
        match?({:struct, _}, of) -> of |> Type.fields() |> Type.offsets() |> elem(0) |> Enum.at(literal(step))
        fixed?(step) -> literal(step) * Type.size(to)
        true -> Type.size(to)
      end
      {to, Integer.gcd(align, at)}
    end)
    align
  end
  defp chain(s, storage, base, [], _), do: {{:at, storage, base}, s}
  defp chain(s, storage, base, steps, t) do
    {ids, s} = Enum.map_reduce(steps, s, fn {:field, i}, s -> {number(i), s}; {:index, i}, s -> expr(i, s) end)
    {p, s} = op(s, :OpAccessChain, {:pointer, with({class, _} <- storage, do: class), stored(storage, t)}, [base | ids])
    {{:at, storage, p}, s}
  end

  # The variable of a parameter of a shader, and the steps that are left.
  defp global(what, t, steps, stage) do
    struct = match?({:struct, _}, t)
    case what do
      {:push} -> {:PushConstant, {:variable, :PushConstant, {:push, t}, [], :push}, if(struct, do: steps, else: [{:field, 0} | steps])}
      {:shared, name} -> {:Workgroup, {:variable, :Workgroup, value(t), [], name}, steps}
      {:payload} -> p = payload(stage, t); {elem(p, 1), p, steps}
      {:attributes} -> {:HitAttributeKHR, {:variable, :HitAttributeKHR, value(t), [], :attributes}, steps}
      {:indices, _} ->
        built = case t do {:array, {:vec, _, 3}, _} -> :PrimitiveTriangleIndicesEXT; {:array, {:vec, _, 2}, _} -> :PrimitiveLineIndicesEXT; _ -> :PrimitivePointIndicesEXT end
        {:Output, {:variable, :Output, value(t), [[:BuiltIn, built]], :indices}, steps}
      {k, at} when k in [:in, :primitive] ->
        where = cond do k == :primitive -> :primitive; stage == :fragment -> :inside; true -> :none end
        {i, steps} = if struct, do: {literal(hd(steps)), tl(steps)}, else: {0, steps}
        text = struct && Check.unreadable(where, t |> Type.fields() |> Enum.at(i) |> elem(0))
        text && raise(ArgumentError, text)
        {t, name, marks} = t |> slots(where, at) |> Enum.at(i)
        {:Input, {:variable, :Input, value(t), marks, name}, steps}
      {k, at} when k in [:vertices, :primitives] ->
        {:array, t, n} = t
        {[item | steps], i} = if match?({:struct, _}, t), do: {List.delete_at(steps, 1), literal(Enum.at(steps, 1))}, else: {steps, 0}
        {t, name, marks} = t |> slots(if(k == :vertices, do: :before, else: :primitives), at) |> Enum.at(i)
        {:Output, {:variable, :Output, value({:array, t, n}), marks, name}, [item | steps]}
    end
  end

  defp read(n, s) do
    case place(n, s) do
      {{:at, storage, p}, s} -> load(s, storage, p, type(n))
      {{:parts, nodes}, s} -> {ids, s} = Enum.map_reduce(nodes, s, &read/2); op(s, :OpCompositeConstruct, type(n), ids)
      {{:value, of, steps}, s} ->
        {id, s} = expr(of, s)
        {fixed, changing} = Enum.split_while(steps, &fixed?/1)
        t = Enum.reduce(fixed, type(of), &behind(&2, &1))
        {id, s} = if fixed == [], do: {id, s}, else: op(s, :OpCompositeExtract, t, [id | Enum.map(fixed, &literal/1)])
        case {changing, t} do
          {[], _} -> {id, s}
          {[{:index, i}], {:vec, p, _}} -> {i, s} = expr(i, s); op(s, :OpVectorExtractDynamic, p, [id, i])
          _ -> {v, s} = local(s, t, id); {{:at, _, p}, s} = chain(s, :Function, v, changing, type(n)); load(s, :Function, p, type(n))
        end
    end
  end
  defp aligned({:PhysicalStorageBuffer, align}, t), do: [[:Aligned], align || Type.align(t)]
  defp aligned(_, _), do: []
  defp load(s, storage, p, t) do
    {v, s} = op(s, :OpLoad, stored(storage, t), [p | aligned(storage, t)])
    if stored(storage, t) == value(t), do: {v, s}, else: op(s, :OpCopyLogical, t, [v])
  end
  defp store(s, storage, p, t, v) do
    {v, s} = if stored(storage, t) == value(t), do: {v, s}, else: op(s, :OpCopyLogical, memory(t), [v])
    add(s, {:OpStore, [p, v | aligned(storage, t)]})
  end

  # --- expressions ---

  defp expr({:make, :none, _}, s), do: {nil, s}
  defp expr({:const, _, _} = n, s), do: {n, s}
  defp expr({:special, _, _, _} = n, s), do: {n, s}
  defp expr({:value, t, name}, s) do
    {_, built, _} = Check.values()[name]
    # A whole number that comes into a fragment shader is flat.
    flat = if s.stage == :fragment and t == :u32, do: [[:Flat]], else: []
    s = if name == :primitive_index and s.stage == :fragment, do: caps(s, [:Geometry]), else: s
    op(s, :OpLoad, t, [{:variable, :Input, value(t), [[:BuiltIn, built] | flat], built}])
  end
  defp expr({k, _, _, _} = n, s) when k in [:field, :index], do: read(n, s)
  defp expr({k, _, _} = n, s) when k in [:var, :global], do: with({:var, _, id} <- n, v when v != nil and not (is_tuple(v) and elem(v, 0) == :local) <- s.vals[id], do: {v, s}, else: (_ -> read(n, s)))
  defp expr({:make, t, parts}, s), do: with({ids, s} <- all(parts, s), do: op(s, :OpCompositeConstruct, t, ids))
  defp expr({:swizzle, t, of, parts}, s), do: with({id, s} <- expr(of, s), do: op(s, :OpVectorShuffle, t, [id, id | parts]))
  defp expr({:update, t, of, steps, v}, s) do
    {of, s} = expr(of, s)
    if Enum.all?(steps, &fixed?/1) do
      {v, s} = expr(v, s)
      op(s, :OpCompositeInsert, t, [v, of | Enum.map(steps, &literal/1)])
    else
      # The index runs before the new value, as in Elixir.
      {all, s} = local(s, t, of)
      {{:at, _, p}, s} = chain(s, :Function, all, steps, type(v))
      {v, s} = expr(v, s)
      op(add(s, {:OpStore, [p, v]}), :OpLoad, t, [all])
    end
  end

  defp expr({:block, _, steps, last}, s) do
    s = Enum.reduce(steps, s, fn
      {:bind, id, n}, s ->
        {v, s} = expr(n, s)
        s = if same?(n, s), do: %{s | same: MapSet.put(s.same, id)}, else: s
        hold(s, id, type(n), v)
      {:do, n}, s -> elem(expr(n, s), 1)
    end)
    expr(last, s)
  end

  defp expr({:if, t, c, a, b}, s) do
    {c, s} = expr(c, s)
    if t != :none and cost(a) + cost(b) < 10 do
      {ids, s} = all([a, b], s)
      op(s, :OpSelect, t, [c | ids])
    else
      [yes, no, done] = labels(3)
      s = s |> add({:OpSelectionMerge, [done, []]}) |> add({:OpBranchConditional, [c, yes, no]})
      join([{yes, a}, {no, b}], done, t, s)
    end
  end
  defp expr({:switch, t, x, list, other}, s) do
    {x, s} = expr(x, s)
    [last, done] = labels(2)
    list = for {numbers, n} <- list, do: {numbers, make_ref(), n}
    s = s |> add({:OpSelectionMerge, [done, []]}) |> add({:OpSwitch, [x, last | for({numbers, l, _} <- list, k <- numbers, do: {k, l})]})
    join(for({_, l, n} <- list, do: {l, n}) ++ [{last, other}], done, t, s)
  end
  defp expr({:call, t, key, args}, s) do
    {ids, s} = all(args, s)
    {id, s} = op(s, :OpFunctionCall, t, [{:fun, key} | ids])
    {if(t != :none, do: id), s}
  end

  # The state of a loop is a variable, as other compilers make it. The driver turns it into values.
  defp expr({:loop, t, i, range, state, body, stop}, s) do
    {cell, s} = case state do
      nil -> {nil, s}
      {name, start} -> {v, s} = expr(start, s); {cell, s} = local(s, t, v); {cell, %{s | vals: Map.put(s.vals, name, {:local, cell})}}
    end
    s = loop(range, s, fn id, next, done, s ->
      {v, s} = expr(body, hold(s, i, type(elem(range, 0)), id))
      cond do
        cell == nil -> jump(s, next)
        stop ->
          {halt, s} = op(s, :OpCompositeExtract, :bool, [v, 0])
          {v, s} = op(s, :OpCompositeExtract, t, [v, 1])
          s |> add({:OpStore, [cell, v]}) |> add({:OpBranchConditional, [halt, done, next]})
        true -> s |> add({:OpStore, [cell, v]}) |> jump(next)
      end
    end)
    if cell, do: op(s, :OpLoad, t, [cell]), else: {nil, s}
  end
  defp expr({:collect, {:array, item, _} = t, i, {from, _, step, _} = range, body}, s) do
    {cell, s} = local(s, t)
    s = loop(range, s, fn id, next, _, s ->
      # The place in the array: how far the number is from the start.
      number = type(from)
      {at, s} = op(s, :OpISub, number, if(step > 0, do: [id, from], else: [from, id]))
      {at, s} = op(s, if(Type.kind(number) == :signed, do: :OpSDiv, else: :OpUDiv), number, [at, {:const, number, abs(step)}])
      {v, s} = expr(body, hold(s, i, number, id))
      {p, s} = op(s, :OpAccessChain, {:pointer, :Function, value(item)}, [cell, at])
      s |> add({:OpStore, [p, v]}) |> jump(next)
    end)
    op(s, :OpLoad, t, [cell])
  end

  defp expr({:store, :none, place, v}, s) do
    {place, s} = place(place, s)
    {id, s} = expr(v, s)
    case place do
      {:at, storage, p} -> {nil, store(s, storage, p, type(v), id)}
      {:parts, nodes} ->
        {nil, nodes |> Enum.with_index() |> Enum.reduce(s, fn {n, i}, s ->
          {{:at, storage, p}, s} = place(n, s)
          {x, s} = op(s, :OpCompositeExtract, type(n), [id, i])
          store(s, storage, p, type(n), x)
        end)}
    end
  end

  defp expr({:bitcast, t, x}, s) do
    {id, s} = expr(x, s)
    op(s, case {t, type(x)} do {{:address, _, _}, :u64} -> :OpConvertUToPtr; {:u64, {:address, _, _}} -> :OpConvertPtrToU; _ -> :OpBitcast end, t, [id])
  end
  defp expr({:cast, t, x}, s) do
    {id, s} = expr(x, s)
    {a, b} = {Type.part(type(x)), Type.part(t)}
    # Two whole numbers of one size differ only in their name.
    case {Type.kind(a), Type.kind(b)} do
      {:bool, k} -> one = if(k == :float, do: {1.0, 0.0}, else: {1, 0}); op(s, :OpSelect, t, [id, each(t, elem(one, 0)), each(t, elem(one, 1))])
      {:float, :float} -> op(s, :OpFConvert, t, [id])
      {:float, :signed} -> op(s, :OpConvertFToS, t, [id])
      {:float, :unsigned} -> op(s, :OpConvertFToU, t, [id])
      {:signed, :float} -> op(s, :OpConvertSToF, t, [id])
      {:unsigned, :float} -> op(s, :OpConvertUToF, t, [id])
      {from, to} ->
        cond do
          Type.bits(a) == Type.bits(b) -> op(s, :OpBitcast, t, [id])
          from == :signed -> op(s, :OpSConvert, t, [id])
          to == :unsigned -> op(s, :OpUConvert, t, [id])
          # OpUConvert only makes numbers with no sign.
          true -> {id, s} = op(s, :OpUConvert, Type.with_part(t, :"u#{Type.bits(b)}"), [id]); op(s, :OpBitcast, t, [id])
        end
    end
  end

  # --- operators and functions ---

  # The instruction for floats, for numbers with a sign, for numbers without, and for bools. A number is a function of GLSL.std.450.
  @ops %{
    +: {:OpFAdd, :OpIAdd, :OpIAdd}, -: {:OpFSub, :OpISub, :OpISub}, *: {:OpFMul, :OpIMul, :OpIMul}, /: :OpFDiv, div: {nil, :OpSDiv, :OpUDiv}, rem: :OpUMod, mod: {:OpFMod, nil, :OpUMod},
    neg: {:OpFNegate, :OpSNegate, :OpSNegate}, not: :OpLogicalNot, bnot: :OpNot, &&&: :OpBitwiseAnd, |||: :OpBitwiseOr, "^^^": :OpBitwiseXor, <<<: :OpShiftLeftLogical, >>>: {nil, :OpShiftRightArithmetic, :OpShiftRightLogical},
    ==: {:OpFOrdEqual, :OpIEqual, :OpIEqual, :OpLogicalEqual}, !=: {:OpFUnordNotEqual, :OpINotEqual, :OpINotEqual, :OpLogicalNotEqual},
    <: {:OpFOrdLessThan, :OpSLessThan, :OpULessThan}, <=: {:OpFOrdLessThanEqual, :OpSLessThanEqual, :OpULessThanEqual}, >: {:OpFOrdGreaterThan, :OpSGreaterThan, :OpUGreaterThan}, >=: {:OpFOrdGreaterThanEqual, :OpSGreaterThanEqual, :OpUGreaterThanEqual},
    any: :OpAny, all: :OpAll, select: :OpSelect, nan?: :OpIsNan, infinite?: :OpIsInf, dot: :OpDot, transpose: :OpTranspose, outer_product: :OpOuterProduct,
    mat_mat: :OpMatrixTimesMatrix, mat_vec: :OpMatrixTimesVector, vec_mat: :OpVectorTimesMatrix, mat_num: :OpMatrixTimesScalar,
    bit_count: :OpBitCount, bit_reverse: :OpBitReverse, bit_extract: {nil, :OpBitFieldSExtract, :OpBitFieldUExtract}, bit_insert: :OpBitFieldInsert,
    mul_wide: :OpUMulExtended, add_carry: :OpIAddCarry, sub_borrow: :OpISubBorrow, discard: :OpDemoteToHelperInvocation, mesh_size: :OpSetMeshOutputsEXT,
    ddx: :OpDPdx, ddy: :OpDPdy, fwidth: :OpFwidth, ddx_fine: :OpDPdxFine, ddy_fine: :OpDPdyFine, fwidth_fine: :OpFwidthFine, ddx_coarse: :OpDPdxCoarse, ddy_coarse: :OpDPdyCoarse, fwidth_coarse: :OpFwidthCoarse,
    # `round` takes the even number in the middle of two, on each card.
    round: 2, trunc: 3, abs: {4, 5, 5}, sign: {6, 7, 7}, floor: 8, ceil: 9, fract: 10, radians: 11, degrees: 12, sin: 13, cos: 14, tan: 15, asin: 16, acos: 17, atan: 18, sinh: 19, cosh: 20, tanh: 21,
    asinh: 22, acosh: 23, atanh: 24, atan2: 25, pow: 26, exp: 27, log: 28, exp2: 29, log2: 30, sqrt: 31, inverse_sqrt: 32, determinant: 33, inverse: 34, modf: 36, min: {37, 39, 38}, max: {40, 42, 41},
    clamp: {43, 45, 44}, saturate: 43, mix: 46, step: 48, smoothstep: 49, fma: 50, frexp: 52, ldexp: 53, pack_snorm4x8: 54, pack_unorm4x8: 55, pack_snorm2x16: 56, pack_unorm2x16: 57, pack_half2x16: 58,
    unpack_snorm2x16: 60, unpack_unorm2x16: 61, unpack_half2x16: 62, unpack_snorm4x8: 63, unpack_unorm4x8: 64, length: 66, distance: 67, cross: 68, normalize: 69, face_forward: 70, reflect: 71, refract: 72,
    find_lsb: 73, find_msb: {nil, 74, 75}
  }
  @signed for t <- [:i8, :i16, :i32, :i64], k <- 1..4, do: if(k == 1, do: t, else: {:vec, t, k})
  # The functions of a subgroup: the instruction, and what stands before and after the value.
  @reduce %{add: {:OpGroupNonUniformFAdd, :OpGroupNonUniformIAdd, :OpGroupNonUniformIAdd}, mul: {:OpGroupNonUniformFMul, :OpGroupNonUniformIMul, :OpGroupNonUniformIMul},
            min: {:OpGroupNonUniformFMin, :OpGroupNonUniformSMin, :OpGroupNonUniformUMin}, max: {:OpGroupNonUniformFMax, :OpGroupNonUniformSMax, :OpGroupNonUniformUMax},
            and: {nil, :OpGroupNonUniformBitwiseAnd, :OpGroupNonUniformBitwiseAnd, :OpGroupNonUniformLogicalAnd}, or: {nil, :OpGroupNonUniformBitwiseOr, :OpGroupNonUniformBitwiseOr, :OpGroupNonUniformLogicalOr},
            xor: {nil, :OpGroupNonUniformBitwiseXor, :OpGroupNonUniformBitwiseXor, :OpGroupNonUniformLogicalXor}}
  @groups Map.merge(
    %{subgroup_all: {:OpGroupNonUniformAll, [], []}, subgroup_any: {:OpGroupNonUniformAny, [], []}, subgroup_equal: {:OpGroupNonUniformAllEqual, [], []}, subgroup_elect: {:OpGroupNonUniformElect, [], []},
      subgroup_broadcast: {:OpGroupNonUniformBroadcast, [], []}, subgroup_first: {:OpGroupNonUniformBroadcastFirst, [], []}, subgroup_shuffle: {:OpGroupNonUniformShuffle, [], []}, subgroup_shuffle_xor: {:OpGroupNonUniformShuffleXor, [], []},
      subgroup_shuffle_up: {:OpGroupNonUniformShuffleUp, [], []}, subgroup_shuffle_down: {:OpGroupNonUniformShuffleDown, [], []}, subgroup_ballot: {:OpGroupNonUniformBallot, [], []},
      subgroup_ballot_count: {:OpGroupNonUniformBallotBitCount, [:Reduce], []}, quad_broadcast: {:OpGroupNonUniformQuadBroadcast, [], []},
      quad_swap_x: {:OpGroupNonUniformQuadSwap, [], [{:const, :u32, 0}]}, quad_swap_y: {:OpGroupNonUniformQuadSwap, [], [{:const, :u32, 1}]}, quad_swap_diagonal: {:OpGroupNonUniformQuadSwap, [], [{:const, :u32, 2}]}},
    for({n, ops} <- @reduce, {p, how} <- [{"", :Reduce}, {"inclusive_", :InclusiveScan}, {"exclusive_", :ExclusiveScan}], into: %{}, do: {:"subgroup_#{p}#{n}", {ops, [how], []}}))

  defp expr({:op, {:vec, _, n} = t, :splat, [x]}, s), do: with({id, s} <- expr(x, s), do: op(s, :OpCompositeConstruct, t, List.duplicate(id, n)))
  # A sum of matrices goes column by column.
  defp expr({:op, {:mat, p, c, r} = t, name, [a, b]}, s) when name in [:+, :-] do
    {[a, b], s} = all([a, b], s)
    {columns, s} = Enum.map_reduce(0..(c - 1), s, fn i, s ->
      {x, s} = op(s, :OpCompositeExtract, {:vec, p, r}, [a, i])
      {y, s} = op(s, :OpCompositeExtract, {:vec, p, r}, [b, i])
      op(s, if(name == :+, do: :OpFAdd, else: :OpFSub), {:vec, p, r}, [x, y])
    end)
    op(s, :OpCompositeConstruct, t, columns)
  end
  defp expr({:op, _, :barrier, []}, s), do: {nil, add(s, {:OpControlBarrier, [number(2), number(2), number(0x108)]})}
  # All kinds of memory: buffers 0x40, the group 0x100, images 0x800, and 8 for both directions.
  defp expr({:op, _, :memory_barrier, []}, s), do: {nil, add(s, {:OpMemoryBarrier, [number(1), number(0x948)]})}
  defp expr({:op, _, :subgroup_barrier, []}, s), do: {nil, s |> caps([:GroupNonUniform]) |> add({:OpControlBarrier, [number(3), number(3), number(0x948)]})}
  defp expr({:op, _, :report_hit, [t, kind, a]}, s) do
    {[t, kind, v], s} = all([t, kind, a], s)
    s |> add({:OpStore, [{:variable, :HitAttributeKHR, value(type(a)), [], :attributes}, v]}) |> op(:OpReportIntersectionKHR, :bool, [t, kind])
  end
  defp expr({:op, t, name, args}, s) when is_map_key(@groups, name) do
    {ids, s} = all(args, s)
    {ops, first, last} = @groups[name]
    op(s, by_kind(ops, args), t, [number(3)] ++ first ++ ids ++ last)
  end
  # Vulkan does not define the instructions for the rest when a number is under 0, so the division makes it.
  defp expr({:op, t, name, args}, s) when name in [:rem, :mod] and t in @signed do
    {[a, b], s} = all(args, s)
    {n, s} = op(s, :OpSDiv, t, [a, b])
    {n, s} = op(s, :OpIMul, t, [n, b])
    {rest, s} = op(s, :OpISub, t, [a, n])
    if name == :rem do
      {rest, s}
    else
      # `mod` has the sign of b: a rest with the other sign gets one b more.
      zero = each(t, 0)
      bools = Type.with_part(t, :bool)
      {sign, s} = op(s, :OpBitwiseXor, t, [rest, b])
      {other, s} = op(s, :OpSLessThan, bools, [sign, zero])
      {some, s} = op(s, :OpINotEqual, bools, [rest, zero])
      {c, s} = op(s, :OpLogicalAnd, bools, [other, some])
      {sum, s} = op(s, :OpIAdd, t, [rest, b])
      op(s, :OpSelect, t, [c, sum, rest])
    end
  end
  defp expr({:op, t, name, args}, s) do
    {ids, s} = all(args, s)
    ids = if name == :saturate, do: ids ++ [each(t, 0.0), each(t, 1.0)], else: ids
    case by_kind(@ops[name], args) do
      n when is_integer(n) -> op(s, :OpExtInst, t, [{:glsl}, n | ids])
      o -> if t == :none, do: {nil, add(s, {o, ids})}, else: op(s, o, t, ids)
    end
  end

  # --- images ---

  defp expr({:sample, t, %{how: how} = m}, s) when how in [:sample, :gather] do
    {at, s} = expr(m.at, s)
    {image, id, a, s} = image(m.texture, s)
    {sampler, _, b, s} = image(m.sampler, s)
    {both, s} = op(s, :OpSampledImage, {:sampled, id}, [image, sampler])
    s = differs(s, both, a and b)
    {compare, s} = if m[:compare], do: all([m.compare], s), else: {[], s}
    {extras, s} = extras(m, s)
    level = if m[:level] || m[:grad], do: "Explicit", else: "Implicit"
    case {how, compare} do
      {:sample, []} -> op(s, :"OpImageSample#{level}Lod", t, [both, at | extras])
      {:sample, _} -> op(s, :"OpImageSampleDref#{level}Lod", t, [both, at] ++ compare ++ extras)
      {:gather, []} -> op(s, :OpImageGather, t, [both, at, elem(Map.get(m, :component, number(0)), 2) |> number() | extras])
      {:gather, _} -> op(s, :OpImageDrefGather, t, [both, at] ++ compare ++ extras)
    end
  end
  defp expr({:sample, t, %{how: how, texture: n} = m}, s) do
    {image, _, _, s} = image(n, s)
    {_, shape, format} = type(n)
    # An image with no written format needs more of the card.
    free = &if(format == nil, do: caps(&1, [&2]), else: &1)
    case how do
      :levels -> op(caps(s, [:ImageQuery]), :OpImageQueryLevels, t, [image])
      :size ->
        s = caps(s, [:ImageQuery])
        if elem(type(n), 0) == :image or shape == :"2d_ms", do: op(s, :OpImageQuerySize, t, [image]), else: with({l, s} <- expr(m.level, s), do: op(s, :OpImageQuerySizeLod, t, [image, l]))
      :fetch -> {at, s} = expr(m.at, s); {extras, s} = extras(m, s); op(s, :OpImageFetch, t, [image, at | extras])
      :read -> {at, s} = expr(m.at, s); op(free.(s, :StorageImageReadWithoutFormat), :OpImageRead, t, [image, at])
      :write -> {[at, v], s} = all([m.at, m.value], s); {nil, add(free.(s, :StorageImageWriteWithoutFormat), {:OpImageWrite, [image, at, v]})}
    end
  end

  # --- atomics ---

  @atomics %{atomic_load: :OpAtomicLoad, atomic_store: :OpAtomicStore, atomic_add: {:OpAtomicFAddEXT, :OpAtomicIAdd, :OpAtomicIAdd}, atomic_sub: :OpAtomicISub, atomic_min: {nil, :OpAtomicSMin, :OpAtomicUMin},
             atomic_max: {nil, :OpAtomicSMax, :OpAtomicUMax}, atomic_and: :OpAtomicAnd, atomic_or: :OpAtomicOr, atomic_xor: :OpAtomicXor, atomic_exchange: :OpAtomicExchange, atomic_compare: :OpAtomicCompareExchange}
  defp expr({:atomic, _, name, place, args}, s) do
    t = Type.part(type(place))
    {p, scope, s} = case place do
      {:sample, _, m} ->
        {p, _, same, s} = entry(m.texture, s)
        {at, s} = expr(m.at, s)
        {p, s} = op(s, :OpImageTexelPointer, {:pointer, :Image, value(t)}, [p, at, number(0)])
        {p, 1, differs(s, p, same)}
      _ -> {{:at, storage, p}, s} = place(place, s); {p, if(storage == :Workgroup, do: 2, else: 1), s}
    end
    {values, s} = all(args, s)
    s = if Type.bits(t) == 64 and Type.kind(t) != :float, do: caps(s, [:Int64Atomics]), else: s
    s = if name == :atomic_add and Type.kind(t) == :float, do: caps(s, [:"AtomicFloat#{Type.bits(t)}AddEXT"]), else: s
    # No order for other memory. `memory_barrier` gives it.
    head = [p, number(scope), number(0)]
    case name do
      :atomic_store -> {nil, add(s, {:OpAtomicStore, head ++ values})}
      # `atomic_compare(place, old, new)` writes the new value when the place has the old one.
      :atomic_compare -> [old, new] = values; op(s, :OpAtomicCompareExchange, t, head ++ [number(0), new, old])
      _ -> op(s, by_kind(@atomics[name], [{:var, t, nil}]), t, head ++ values)
    end
  end

  # --- rays, and the end of a shader ---

  defp expr({:trace, t, %{call: i, payload: data}}, s) do
    {[i, v], s} = all([i, data], s)
    cell = {:variable, :CallableDataKHR, value(t), [], :data}
    s |> add({:OpStore, [cell, v]}) |> add({:OpExecuteCallableKHR, [i, cell]}) |> op(:OpLoad, t, [cell])
  end
  defp expr({:trace, t, m}, s) do
    {scene, s} = scene(m.scene, s)
    {[v | ray], s} = all([m.payload, m.flags, m.mask, m.hit, m.stride, m.miss, m.from, m.min, m.toward, m.max], s)
    cell = {:variable, :RayPayloadKHR, value(t), [], :payload}
    s |> add({:OpStore, [cell, v]}) |> add({:OpTraceRayKHR, [scene | ray] ++ [cell]}) |> op(:OpLoad, t, [cell])
  end

  defp expr({:query, t, m}, s) do
    {scene, s} = scene(m.scene, s)
    # With no code that decides, each triangle counts (1 is the flag Opaque).
    flags = if m.accept, do: m.flags, else: {:op, :u32, :|||, [m.flags, number(1)]}
    {ray, s} = all([flags, m.mask, m.from, m.min, m.toward, m.max], s)
    {q, s} = local(s, {:query})
    [head, test, inside, next, done] = labels(5)
    {more, s} = s |> add({:OpRayQueryInitializeKHR, [q, scene | ray]}) |> jump(head) |> label(head) |> add({:OpLoopMerge, [done, next, []]}) |> jump(test) |> label(test) |> op(:OpRayQueryProceedKHR, :bool, [q])
    s = s |> add({:OpBranchConditional, [more, inside, done]}) |> label(inside)
    s = case m.accept do
      nil -> jump(s, next)
      {id, n} ->
        [triangle, yes, no, over] = labels(4)
        # 0 is a triangle that nobody decided on yet.
        {kind, s} = op(s, :OpRayQueryGetIntersectionTypeKHR, :u32, [q, number(0)])
        {c, s} = op(s, :OpIEqual, :bool, [kind, number(0)])
        s = s |> add({:OpSelectionMerge, [over, []]}) |> add({:OpBranchConditional, [c, triangle, over]}) |> label(triangle)
        {hit, s} = hit(s, t, q, number(1), 0)
        {c, s} = expr(n, hold(s, id, t, hit))
        s |> add({:OpSelectionMerge, [no, []]}) |> add({:OpBranchConditional, [c, yes, no]}) |> label(yes) |> add({:OpRayQueryConfirmIntersectionKHR, [q]}) |> jump(no) |> label(no) |> jump(over) |> label(over) |> jump(next)
    end
    s = s |> label(next) |> jump(head) |> label(done)
    # Only a hit has a distance and the rest.
    {kind, s} = op(s, :OpRayQueryGetIntersectionTypeKHR, :u32, [q, number(1)])
    {c, s} = op(s, :OpINotEqual, :bool, [kind, number(0)])
    [yes, over] = labels(2)
    before = s.label
    s = s |> add({:OpSelectionMerge, [over, []]}) |> add({:OpBranchConditional, [c, yes, over]}) |> label(yes)
    {hit, s} = hit(s, t, q, kind, 1)
    s |> jump(over) |> label(over) |> op(:OpPhi, t, [{hit, yes}, {{:const, t, Type.zero(t)}, before}])
  end

  # These end the block, so what follows is a block that nobody reaches.
  defp expr({:end, :none, {name, args}}, s) do
    {ids, s} = all(args, s)
    # The task shader gives its payload, when a parameter names it.
    i = case name do
      :emit_mesh -> {:OpEmitMeshTasksEXT, ids ++ s.payload}
      :ignore_hit -> {:OpIgnoreIntersectionKHR, []}
      :accept_hit -> {:OpTerminateRayKHR, []}
    end
    {nil, s |> add(i) |> label(make_ref())}
  end

  # --- what the expressions use ---

  defp by_kind(ops, args) when is_tuple(ops), do: elem(ops, %{float: 0, signed: 1, unsigned: 2, bool: 3}[Type.kind(type(hd(args)))])
  defp by_kind(op, _), do: op
  # A constant with this number in each part.
  defp each({:vec, t, n}, v), do: {:const, {:vec, t, n}, Tuple.duplicate(v, n)}
  defp each(t, v), do: {:const, t, v}
  defp all(nodes, s), do: Enum.map_reduce(nodes, s, &expr/2)
  defp labels(n), do: for(_ <- 1..n, do: make_ref())

  # The branches with their labels, and the value of the one that ran.
  defp join(branches, done, t, s) do
    {from, s} = Enum.map_reduce(branches, s, fn {l, n}, s ->
      {v, s} = expr(n, label(s, l))
      {{v, s.label}, jump(s, done)}
    end)
    s = label(s, done)
    if t == :none, do: {nil, s}, else: op(s, :OpPhi, t, from)
  end

  # Runs `body.(number, next, done, s)` for each number of a range. The body ends with a jump to `next`, or to `done`.
  defp loop({from, to, step, how}, s, body) do
    t = type(from)
    {[a, b], s} = all([from, to], s)
    [head, inside, next, done] = labels(4)
    {before, i, following} = {s.label, make_ref(), make_ref()}
    test = by_kind(@ops[case how do :below -> :<; :to when step > 0 -> :<=; :to -> :>= end], [from])
    {c, s} = s |> jump(head) |> label(head) |> add({i, :OpPhi, [value(t), {a, before}, {following, next}]}) |> op(test, :bool, [i, b])
    s = s |> add({:OpLoopMerge, [done, next, []]}) |> add({:OpBranchConditional, [c, inside, done]}) |> label(inside)
    s = body.(i, next, done, s) |> label(next) |> add({following, :OpIAdd, [value(t), i, {:const, t, Type.norm(t, step)}]})
    # The number wraps when the range ends at the last number that the type has. Then the loop is over.
    ends = how == :below or match?({:const, _, v} when is_integer(v), to) and Type.norm(t, elem(to, 2) + step) == elem(to, 2) + step
    s = if ends do
      jump(s, head)
    else
      {c, s} = op(s, by_kind(@ops[if(step > 0, do: :>, else: :<)], [from]), :bool, [following, i])
      add(s, {:OpBranchConditional, [c, head, done]})
    end
    label(s, done)
  end

  # How much work a branch is when both run. What reads memory, can go wrong or takes long is too much.
  @cheap [:+, :-, :*, :neg, :not, :bnot, :&&&, :|||, :"^^^", :<<<, :>>>, :==, :!=, :<, :<=, :>, :>=, :any, :all, :select, :splat, :min, :max, :abs, :sign, :floor, :ceil, :fract, :clamp, :saturate, :mix, :step, :dot]
  defp cost(n) do
    case n do
      {k, _, _} when k in [:const, :var] -> 0
      {:special, _, _, _} -> 0
      {:value, _, _} -> 1
      {:global, _, what} -> if elem(what, 0) in [:push, :in, :primitive], do: 1, else: 100
      # Behind an address there can be nothing, and only the condition tells.
      {:field, _, of, _} -> if match?({:address, _, _}, type(of)), do: 100, else: 1 + cost(of)
      {:index, _, of, {:const, _, _}} -> if match?({:address, _, _}, type(of)), do: 100, else: 1 + cost(of)
      {:make, _, parts} -> costs(parts)
      {k, _, x} when k in [:cast, :bitcast] -> 1 + cost(x)
      {:swizzle, _, of, _} -> 1 + cost(of)
      {:op, _, name, args} when name in @cheap -> costs(args)
      {:if, t, c, a, b} when t != :none -> costs([c, a, b])
      {:block, _, steps, last} -> if Enum.all?(steps, &match?({:bind, _, _}, &1)), do: costs([last | for({_, _, n} <- steps, do: n)]), else: 100
      _ -> 100
    end
  end
  defp costs(nodes), do: 1 + Enum.sum(Enum.map(nodes, &cost/1))

  # One table for all: sampled images, samplers, and images that a shader writes. `@bindings` in `Vole.Card.Desk` has the same numbers.
  @bindings %{texture: 0, sampler: 1, image: 2}
  # Where an image or a sampler stands in its table: its pointer, the id of its type, and if the number is the same for all.
  defp entry(n, s) do
    {i, s} = expr(n, s)
    {kind, id} = case type(n) do :sampler -> {:sampler, {:sampler}}; t -> {elem(t, 0), {:image, t}} end
    same = same?(n, s)
    {p, s} = op(s, :OpAccessChain, {:pointer, :UniformConstant, id}, [{:variable, :UniformConstant, {:all, id}, [[:DescriptorSet, 0], [:Binding, @bindings[kind]]], :"#{kind}s"}, i])
    list = if kind == :image, do: "StorageImageArray", else: "SampledImageArray"
    s = if match?({:const, _, _}, n), do: s, else: caps(s, [:"#{list}DynamicIndexing"])
    s = if same, do: s, else: s |> caps([:ShaderNonUniform, :"#{list}NonUniformIndexing"]) |> differs(p, same)
    {p, id, same, s}
  end
  defp image(n, s) do
    {p, id, same, s} = entry(n, s)
    {v, s} = op(s, :OpLoad, id, [p])
    {v, id, same, differs(s, v, same)}
  end
  defp differs(s, _, true), do: s
  defp differs(s, id, false), do: %{s | marks: [{:OpDecorate, [id, :NonUniform]} | s.marks]}
  # A number is the same for all when it is written, or a field of the push constants itself.
  defp same?(n, s) do
    case n do
      {:const, _, _} -> true
      {:special, _, _, _} -> true
      {:global, _, {:push}} -> true
      {:field, _, {:global, _, {:push}}, _} -> true
      {:var, _, id} -> id in s.same
      _ -> false
    end
  end

  # What stands after the place in an image: the names first, and then the values in the order of the names.
  defp extras(m, s) do
    {list, s} = Enum.flat_map_reduce([bias: :Bias, level: :Lod, grad: :Grad, offset: :ConstOffset, sample: :Sample], s, fn {k, name}, s ->
      case m do
        %{^k => n} ->
          {id, s} = expr(n, s)
          if k == :grad do
            {:tuple, [t, t]} = type(n)
            {x, s} = op(s, :OpCompositeExtract, t, [id, 0])
            {y, s} = op(s, :OpCompositeExtract, t, [id, 1])
            {[{name, [x, y]}], s}
          else
            {[{name, [id]}], s}
          end
        _ -> {[], s}
      end
    end)
    {if(list == [], do: [], else: [Keyword.keys(list) | Enum.concat(Keyword.values(list))]), s}
  end

  defp scene(n, s), do: with({v, s} <- expr(n, s), do: op(s, :OpConvertUToAccelerationStructureKHR, {:scene}, [v]))
  defp hit(s, t, q, kind, which) do
    {ids, s} = Enum.map_reduce([OpRayQueryGetIntersectionTKHR: :f32, OpRayQueryGetIntersectionInstanceIdKHR: :u32, OpRayQueryGetIntersectionPrimitiveIndexKHR: :u32, OpRayQueryGetIntersectionGeometryIndexKHR: :u32,
      OpRayQueryGetIntersectionBarycentricsKHR: {:vec, :f32, 2}, OpRayQueryGetIntersectionFrontFaceKHR: :bool], s, fn {name, t}, s -> op(s, name, t, [q, number(which)]) end)
    op(s, :OpCompositeConstruct, t, [kind | ids])
  end
end
