defmodule Vole.Shader.Read do
  @moduledoc false
  # What finished SPIR-V says about itself: its entry points, push constants, bindings and buffers. `Vole.Shader.new/1` tells what comes out.
  alias Vole.Spirv

  @stages %{Vertex: :vertex, TessellationControl: :tessellation_control, TessellationEvaluation: :tessellation_evaluation, Geometry: :geometry, Fragment: :fragment, GLCompute: :compute,
            TaskEXT: :task, MeshEXT: :mesh, RayGenerationKHR: :raygen, MissKHR: :miss, ClosestHitKHR: :closest_hit, AnyHitKHR: :any_hit, IntersectionKHR: :intersection, CallableKHR: :callable}
  @formats Map.new(Vole.Shader.Type.formats(), fn {name, {spirv, _}} -> {spirv, name} end)

  def read(code) do
    head = Spirv.head(code)
    s = Enum.reduce(head, %{ids: %{}, names: %{}, marks: %{}}, fn
      {:OpName, [id, name]}, s -> put_in(s.names[id], name)
      {:OpMemberName, [id, i, name]}, s -> put_in(s.names[{id, i}], name)
      {:OpDecorate, [id, mark | values]}, s -> put_in(s.marks[{id, mark}], List.first(values, true))
      {:OpMemberDecorate, [id, i, mark | values]}, s -> put_in(s.marks[{id, i, mark}], List.first(values, true))
      {id, op, operands}, s -> put_in(s.ids[id], {op, operands})
      _, s -> s
    end)
    entries = for {:OpEntryPoint, [model, id, name | _]} <- head, do: %{name: name, stage: @stages[model] || model, size: size(head, id, s)}
    entries != [] || raise ArgumentError, "this SPIR-V has no entry point"
    variables = for {id, :OpVariable, [pointer, storage | _]} <- head, {:OpTypePointer, [_, to]} <- [s.ids[pointer]], do: {id, storage, to}
    push = for({_, :PushConstant, to} <- variables, do: %{size: bytes(to, s), type: type(to, s)}) |> Enum.max_by(& &1.size, fn -> nil end)
    bindings = Enum.sort_by(for({id, storage, to} <- variables, n = s.marks[{id, :Binding}], do: binding(id, n, storage, to, s)), &{&1.set, &1.binding})
    targets = for {_, :OpTypePointer, [:PhysicalStorageBuffer, to]} <- head, into: %{}, do: {key(to, s), to}
    %{stage: hd(entries).stage, entries: entries, push: push, bindings: bindings, buffers: buffers([push && push.type | for(b <- bindings, do: b.type)], targets, s, %{}),
      capabilities: for({:OpCapability, [c]} <- head, do: c),
      constants: head |> constants(s) |> Enum.sort_by(&{&1.id, &1.name == ""}) |> Enum.uniq_by(& &1.id)}
  end

  # glslang writes the constant of a size two or three times, and only one has the name.
  defp constants(head, s) do
    for {id, op, [t | value]} <- head, op in [:OpSpecConstant, :OpSpecConstantTrue, :OpSpecConstantFalse], n = s.marks[{id, :SpecId}], do:
      %{id: n, name: name(id, s), type: type(t, s), default: value(op, type(t, s), value)}
  end

  # What the addresses in a type point to, and the addresses in there.
  defp buffers(types, targets, s, found) when is_list(types), do: Enum.reduce(types, found, &buffers(&1, targets, s, &2))
  defp buffers({:address, key}, _, _, found) when is_map_key(found, key), do: found
  defp buffers({:address, key}, targets, s, found), do: with(t = type(targets[key], s), do: buffers(t, targets, s, Map.put(found, key, t)))
  defp buffers({:struct, _, fields}, targets, s, found), do: buffers(for({_, _, t} <- fields, do: t), targets, s, found)
  defp buffers({:array, t, _, _}, targets, s, found), do: buffers(t, targets, s, found)
  defp buffers(_, _, _, found), do: found

  defp name(id, s), do: Map.get(s.names, id, "")
  # Two structs can have one name, and a struct can have none. Then its number is a part of the key.
  defp key(id, s) do
    name = name(id, s)
    first = for({i, ^name} <- s.names, {:OpTypeStruct, _} <- [s.ids[i]], do: i) |> Enum.min(fn -> nil end)
    if name != "" and first == id, do: name, else: "#{name}##{id}"
  end

  defp size(head, main, s) do
    # A constant that is marked as the size wins over the two other ways.
    marked = Enum.find_value(head, fn {id, _, [_ | parts]} -> s.marks[{id, :BuiltIn}] == :WorkgroupSize && List.to_tuple(for i <- parts, do: number(i, s)); _ -> nil end)
    marked || Enum.find_value(head, fn
      {:OpExecutionMode, [^main, :LocalSize | size]} -> List.to_tuple(size)
      {:OpExecutionModeId, [^main, :LocalSizeId | ids]} -> List.to_tuple(for i <- ids, do: number(i, s))
      _ -> nil
    end)
  end
  # A length or a size is a constant. One that comes from a calculation with specialization constants is not known here.
  defp number(id, s), do: with({op, [_, {:words, <<n::little-32, _::binary>>}]} when op in [:OpConstant, :OpSpecConstant] <- s.ids[id], do: n, else: (_ -> nil))

  defp value(:OpSpecConstantTrue, _, _), do: true
  defp value(:OpSpecConstantFalse, _, _), do: false
  # A small number has 32 bits here too, and the low ones count.
  defp value(_, t, [{:words, w}]) do
    n = Vole.Shader.Type.bits(t)
    Vole.Shader.Type.unpack(t, binary_part(w, 0, div(n, 8)))
  end

  defp binding(id, n, storage, to, s) do
    {of, count} = case s.ids[to] do
      {:OpTypeArray, [of, length]} -> {of, number(length, s)}
      {:OpTypeRuntimeArray, [of]} -> {of, nil}
      _ -> {to, 1}
    end
    %{set: Map.get(s.marks, {id, :DescriptorSet}, 0), binding: n, name: if(name(id, s) != "", do: name(id, s), else: name(of, s)), kind: kind(s.ids[of], storage, of, s), count: count, type: type(of, s)}
  end
  defp kind({:OpTypeSampler, _}, _, _, _), do: :VK_DESCRIPTOR_TYPE_SAMPLER
  defp kind({:OpTypeSampledImage, [image]}, _, _, s), do: if(match?({_, [_, :Buffer | _]}, s.ids[image]), do: :VK_DESCRIPTOR_TYPE_UNIFORM_TEXEL_BUFFER, else: :VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER)
  defp kind({:OpTypeImage, [_, dim, _, _, _, sampled | _]}, _, _, _) do
    case {dim, sampled} do
      {:SubpassData, _} -> :VK_DESCRIPTOR_TYPE_INPUT_ATTACHMENT
      {:Buffer, 2} -> :VK_DESCRIPTOR_TYPE_STORAGE_TEXEL_BUFFER
      {:Buffer, _} -> :VK_DESCRIPTOR_TYPE_UNIFORM_TEXEL_BUFFER
      {_, 2} -> :VK_DESCRIPTOR_TYPE_STORAGE_IMAGE
      _ -> :VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE
    end
  end
  defp kind({:OpTypeAccelerationStructureKHR, _}, _, _, _), do: :VK_DESCRIPTOR_TYPE_ACCELERATION_STRUCTURE_KHR
  # Before version 1.3 a storage buffer was a uniform buffer with a mark of its own.
  defp kind({:OpTypeStruct, _}, storage, of, s), do: if(storage == :StorageBuffer or s.marks[{of, :BufferBlock}], do: :VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, else: :VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER)
  defp kind(_, _, _, _), do: :other

  defp type(id, s) do
    case s.ids[id] do
      {:OpTypeBool, _} -> :bool
      {:OpTypeFloat, [n | _]} -> :"f#{n}"
      {:OpTypeInt, [n, signed]} -> if(signed == 1, do: :"i#{n}", else: :"u#{n}")
      {:OpTypeVector, [t, n]} -> {:vec, type(t, s), n}
      {:OpTypeMatrix, [v, n]} -> with({:vec, t, rows} <- type(v, s), do: {:mat, t, n, rows, nil})
      {:OpTypeArray, [t, n]} -> {:array, type(t, s), number(n, s), s.marks[{id, :ArrayStride}]}
      {:OpTypeRuntimeArray, [t]} -> {:array, type(t, s), nil, s.marks[{id, :ArrayStride}]}
      {:OpTypeStruct, fields} -> {:struct, name(id, s), for({t, i} <- Enum.with_index(fields), do: {Map.get(s.names, {id, i}, ""), s.marks[{id, i, :Offset}], step(type(t, s), s.marks[{id, i, :MatrixStride}])})}
      {:OpTypePointer, [_, to]} -> {:address, key(to, s)}
      {:OpTypeSampler, _} -> :sampler
      {:OpTypeSampledImage, [image]} -> type(image, s)
      {:OpTypeImage, [t, dim, _, layers, many, sampled, format | _]} -> image(type(t, s), {dim, layers, many}, sampled, format)
      {:OpTypeAccelerationStructureKHR, _} -> :scene
      _ -> :other
    end
  end
  # The step of a matrix belongs to the field that has it.
  defp step({:mat, t, c, r, _}, n), do: {:mat, t, c, r, n}
  defp step({:array, t, n, step}, m), do: {:array, step(t, m), n, step}
  defp step(t, _), do: t

  @shapes %{{:"1D", 0, 0} => :"1d", {:"2D", 0, 0} => :"2d", {:"3D", 0, 0} => :"3d", {:Cube, 0, 0} => :cube, {:"2D", 1, 0} => :"2d_array", {:Cube, 1, 0} => :cube_array, {:"2D", 0, 1} => :"2d_ms"}
  # A shape that this language does not have keeps its name from SPIR-V.
  defp image(t, {dim, _, _} = key, 2, format), do: {:image, @shapes[key] || dim, Map.get(@formats, format)} |> then(&if(elem(&1, 2), do: &1, else: put_elem(&1, 2, t)))
  defp image(t, {dim, _, _} = key, _, _), do: {:texture, @shapes[key] || dim, t}

  # The size of the push constants: up to the end of the last field, and a multiple of the largest number, as `Vole.Shader.size/1` has it.
  defp bytes(id, s) do
    {:struct, _, fields} = type(id, s)
    last = for({_, at, t} <- fields, do: at + size(t)) |> Enum.max(fn -> 0 end)
    step = for({_, _, t} <- fields, do: largest(t)) |> Enum.max(fn -> 4 end) |> max(4)
    div(last + step - 1, step) * step
  end
  defp size(t) when is_atom(t), do: Vole.Shader.Type.bits(t) |> div(8)
  defp size({:vec, t, n}), do: size(t) * n
  defp size({:mat, _, c, _, step}), do: c * step
  defp size({:array, _, n, step}), do: (n || 0) * step
  defp size({:struct, _, fields}), do: for({_, at, t} <- fields, do: at + size(t)) |> Enum.max(fn -> 0 end)
  defp size({:address, _}), do: 8
  defp largest({:array, t, _, _}), do: largest(t)
  defp largest({:struct, _, fields}), do: for({_, _, t} <- fields, do: largest(t)) |> Enum.max(fn -> 4 end)
  defp largest({:address, _}), do: 8
  defp largest({_, t, _}), do: size(t)
  defp largest({:mat, t, _, _, _}), do: size(t)
  defp largest(t), do: size(t)
end
