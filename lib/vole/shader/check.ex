defmodule Vole.Shader.Check.Mistake do
  @moduledoc false
  defexception [:at, :error]
  def message(e), do: Exception.message(e.error)
end

defmodule Vole.Shader.Check do
  @moduledoc false
  # Turns the Elixir code of a shader into a typed program. All errors of the language come from here, with file and line.
  #
  # A typed program is a tree of tuples `{kind, type, ...}`. `Vole.Shader.Emit` makes SPIR-V of it, and `Vole.Shader.Host` runs it in Elixir:
  # - `{:const, t, value}`, `{:var, t, id}`, `{:global, t, what}` (a parameter of a shader), `{:value, t, name}` (a value that the card gives), `{:special, t, id, default}`
  # - `{:field, t, of, i}` and `{:index, t, of, i}`: a path. It is a place in memory when it starts at an address or at a global
  # - `{:make, t, parts}`, `{:cast, t, x}`, `{:bitcast, t, x}`, `{:swizzle, t, of, parts}`, `{:update, t, of, steps, value}`
  # - `{:op, t, name, args}`: a function of the table `functions/0` or an operator
  # - `{:block, t, steps, last}` with the steps `{:bind, id, node}` and `{:do, node}`
  # - `{:if, t, c, a, b}`, `{:switch, t, x, [{numbers, node}], other}`, `{:call, t, key, args}`
  # - `{:loop, t, i, range, state, body, stop}` and `{:collect, t, i, range, body}`, with the range `{from, to, step, :to | :below}`
  # - `{:store, :none, place, value}`, `{:atomic, t, name, place, args}`, `{:sample, t, map}`, `{:trace, t, map}`, `{:query, t, map}`, `{:end, :none, name}`
  import Vole.Shader.Type, only: [is_number_type: 1, is_abstract: 1]
  alias Vole.Shader.Type
  alias Vole.Shader.Check.Mistake

  # Each function: how many arguments, and the rule for its types (`rule/4`).
  floats = for f <- ~w(radians degrees sin cos tan asin acos atan sinh cosh tanh asinh acosh atanh exp log exp2 log2 sqrt inverse_sqrt floor ceil trunc round fract saturate)a, do: {{f, 1}, :float}
  packs = for {n, p} <- [snorm4x8: 4, unorm4x8: 4, snorm2x16: 2, unorm2x16: 2, half2x16: 2], f <- [{{:"pack_#{n}", 1}, {:pack, p}}, {{:"unpack_#{n}", 1}, {:unpack, p}}], do: f
  slopes = for f <- ~w(ddx ddy fwidth)a, e <- ["", "_fine", "_coarse"], do: {{:"#{f}#{e}", 1}, :slope}
  groups = for f <- ~w(add mul min max)a, e <- ["", "inclusive_", "exclusive_"], do: {{:"subgroup_#{e}#{f}", 1}, :number}
  bits = for f <- ~w(and or xor)a, e <- ["", "inclusive_", "exclusive_"], do: {{:"subgroup_#{e}#{f}", 1}, :whole_or_bool}
  @functions Map.new(floats ++ packs ++ slopes ++ groups ++ bits ++ [
    {{:atan2, 2}, :float}, {{:pow, 2}, :float}, {{:step, 2}, :float}, {{:smoothstep, 3}, :float}, {{:mix, 3}, :float}, {{:fma, 3}, :float},
    {{:abs, 1}, :signed}, {{:sign, 1}, :signed}, {{:min, 2}, :number}, {{:max, 2}, :number}, {{:clamp, 3}, :number}, {{:mod, 2}, :number},
    {{:div, 2}, :whole}, {{:rem, 2}, :whole},
    {{:length, 1}, :to_part}, {{:distance, 2}, :to_part}, {{:dot, 2}, :to_part}, {{:cross, 2}, :vec3}, {{:normalize, 1}, :vector}, {{:face_forward, 3}, :vector},
    {{:reflect, 2}, :vector}, {{:refract, 3}, :refract}, {{:transpose, 1}, :transpose}, {{:determinant, 1}, :determinant}, {{:inverse, 1}, :inverse}, {{:outer_product, 2}, :outer},
    {{:any, 1}, :bools}, {{:all, 1}, :bools}, {{:equal, 2}, :equal}, {{:select, 3}, :select}, {{:nan?, 1}, :test}, {{:infinite?, 1}, :test},
    {{:bit_count, 1}, :whole}, {{:bit_reverse, 1}, :whole}, {{:find_lsb, 1}, :whole}, {{:find_msb, 1}, :whole}, {{:bit_extract, 3}, :bits}, {{:bit_insert, 4}, :bits},
    {{:modf, 1}, :modf}, {{:frexp, 1}, :frexp}, {{:ldexp, 2}, :ldexp}, {{:mul_wide, 2}, :wide}, {{:add_carry, 2}, :wide}, {{:sub_borrow, 2}, :wide},
    {{:discard, 0}, {:does, [:fragment]}}, {{:barrier, 0}, {:does, [:compute, :task, :mesh]}}, {{:memory_barrier, 0}, {:does, :all}}, {{:subgroup_barrier, 0}, {:does, :all}},
    {{:mesh_size, 2}, :mesh_size}, {{:report_hit, 3}, :report},
    {{:subgroup_all, 1}, :vote}, {{:subgroup_any, 1}, :vote}, {{:subgroup_equal, 1}, :vote_equal}, {{:subgroup_elect, 0}, :elect},
    {{:subgroup_broadcast, 2}, :pick}, {{:subgroup_first, 1}, :group}, {{:subgroup_shuffle, 2}, :pick}, {{:subgroup_shuffle_xor, 2}, :pick},
    {{:subgroup_shuffle_up, 2}, :pick}, {{:subgroup_shuffle_down, 2}, :pick}, {{:subgroup_ballot, 1}, :ballot}, {{:subgroup_ballot_count, 1}, :ballot_count},
    {{:quad_broadcast, 2}, :pick}, {{:quad_swap_x, 1}, :group}, {{:quad_swap_y, 1}, :group}, {{:quad_swap_diagonal, 1}, :group}
  ])
  # The functions that the card has only for some sizes of numbers.
  @sizes Map.new(
    for(f <- ~w(radians degrees sin cos tan asin acos atan sinh cosh tanh asinh acosh atanh exp log exp2 log2 atan2 pow)a, do: {f, [16, 32]}) ++
    for(f <- ~w(bit_count bit_reverse find_lsb find_msb bit_extract bit_insert)a ++ for({{f, 1}, :slope} <- slopes, do: f), do: {f, [32]}))
  @atomics %{atomic_load: 1, atomic_store: 2, atomic_add: 2, atomic_sub: 2, atomic_min: 2, atomic_max: 2, atomic_and: 2, atomic_or: 2, atomic_xor: 2, atomic_exchange: 2, atomic_compare: 3}
  # What needs code of its own in `call/4`.
  @others [pi: 0, bitcast: 2, address: 2, address: 3, store: 2, put_in: 2, sample: 3, sample: 4, gather: 3, gather: 4, load: 2, load: 3, size: 1, size: 2, levels: 1,
           trace: 2, trace: 3, call: 2, ray_query: 1, ray_query: 2, emit_mesh: 3, ignore_hit: 0, accept_hit: 0]
  @group [:compute, :task, :mesh]
  @hit [:closest_hit, :any_hit, :intersection]
  @ray @hit ++ [:miss]
  @rays @ray ++ [:raygen, :callable]
  @stages [:vertex, :fragment] ++ @group ++ @rays
  # A value that the card gives: its type, its name in SPIR-V and its stages.
  @values %{
    vertex_index: {:u32, :VertexIndex, [:vertex]}, instance_index: {:u32, :InstanceIndex, [:vertex]}, base_vertex: {:i32, :BaseVertex, [:vertex]},
    base_instance: {:u32, :BaseInstance, [:vertex]}, draw_index: {:u32, :DrawIndex, [:vertex, :task, :mesh]}, view_index: {:u32, :ViewIndex, [:vertex, :fragment, :mesh]},
    frag_coord: {{:vec, :f32, 4}, :FragCoord, [:fragment]}, front_facing: {:bool, :FrontFacing, [:fragment]}, point_coord: {{:vec, :f32, 2}, :PointCoord, [:fragment]},
    sample_index: {:u32, :SampleId, [:fragment]}, sample_position: {{:vec, :f32, 2}, :SamplePosition, [:fragment]}, barycentrics: {{:vec, :f32, 3}, :BaryCoordKHR, [:fragment]},
    primitive_index: {:u32, :PrimitiveId, [:fragment | @hit]},
    global_id: {{:vec, :u32, 3}, :GlobalInvocationId, @group}, local_id: {{:vec, :u32, 3}, :LocalInvocationId, @group}, group_id: {{:vec, :u32, 3}, :WorkgroupId, @group},
    group_count: {{:vec, :u32, 3}, :NumWorkgroups, @group}, local_index: {:u32, :LocalInvocationIndex, @group},
    subgroup_size: {:u32, :SubgroupSize, @stages}, subgroup_index: {:u32, :SubgroupLocalInvocationId, @stages}, subgroup_id: {:u32, :SubgroupId, @group}, subgroup_count: {:u32, :NumSubgroups, @group},
    launch_id: {{:vec, :u32, 3}, :LaunchIdKHR, @rays}, launch_size: {{:vec, :u32, 3}, :LaunchSizeKHR, @rays},
    world_ray_origin: {{:vec, :f32, 3}, :WorldRayOriginKHR, @ray}, world_ray_direction: {{:vec, :f32, 3}, :WorldRayDirectionKHR, @ray},
    object_ray_origin: {{:vec, :f32, 3}, :ObjectRayOriginKHR, @hit}, object_ray_direction: {{:vec, :f32, 3}, :ObjectRayDirectionKHR, @hit},
    ray_min: {:f32, :RayTminKHR, @ray}, ray_distance: {:f32, :RayTmaxKHR, @ray}, ray_flags: {:u32, :IncomingRayFlagsKHR, @ray},
    instance_custom_index: {:u32, :InstanceCustomIndexKHR, @hit}, instance_id: {:u32, :InstanceId, @hit}, geometry_index: {:u32, :RayGeometryIndexKHR, @hit},
    hit_kind: {:u32, :HitKindKHR, [:closest_hit, :any_hit]}, object_to_world: {{:mat, :f32, 4, 3}, :ObjectToWorldKHR, @hit}, world_to_object: {{:mat, :f32, 4, 3}, :WorldToObjectKHR, @hit}
  }
  # The fields that are no location: in the result of vertex and mesh shaders, in the input and in the result of a fragment shader, and for each primitive.
  @before %{position: {{:vec, :f32, 4}, :Position}, point_size: {:f32, :PointSize}, clip_distance: {:array, :ClipDistance}, cull_distance: {:array, :CullDistance}, layer: {:u32, :Layer}, viewport_index: {:u32, :ViewportIndex}}
  @each %{cull: {:bool, :CullPrimitiveEXT}, layer: {:u32, :Layer}, viewport_index: {:u32, :ViewportIndex}}
  @fields %{
    before: @before,
    inside: %{@before | position: {{:vec, :f32, 4}, :FragCoord}},
    after: %{depth: {:f32, :FragDepth}, sample_mask: {{:array, :u32, 1}, :SampleMask}},
    primitives: @each,
    primitive: @each,
    none: %{}
  }

  def functions, do: Enum.sort(Map.keys(@functions) ++ Map.to_list(@atomics) ++ @others ++ for({n, _} <- @values, do: {n, 0}))
  def values, do: @values
  def stages, do: @stages
  @doc "The value of the card behind a field with this name, or nil when the field has a location."
  def known(where, name), do: @fields[where][name]
  @doc "The text of the error for a field that both stages have and only the first one can use, or nil."
  def unreadable(where, name), do: if({where, name} in [primitive: :cull, inside: :point_size], do: "a fragment shader cannot read #{name}")
  @doc "How many locations a type takes."
  def locations({:mat, t, c, r}), do: c * locations({:vec, t, r})
  def locations({:array, t, n}), do: n * locations(t)
  def locations({:vec, t, n}) when t in [:f64, :u64, :i64] and n > 2, do: 2
  def locations(_), do: 1

  # --- before the types: names of other modules, attributes and macros ---

  @doc "Prepares the code of one definition where it stands, so that it means the same in each module that uses it."
  def prepare(ast, env) do
    Macro.prewalk(ast, fn
      {:__aliases__, _, _} = a -> Macro.expand(a, env)
      {:__MODULE__, _, c} when is_atom(c) -> env.module
      {:@, m, [{name, _, c}]} when is_atom(c) -> {:"$value", [{:value, Module.get_attribute(env.module, name)}, {:name, name} | m], []}
      {:|>, _, [_, _]} = a -> Macro.expand_once(a, env)
      {name, m, args} = a when is_atom(name) and is_list(args) ->
        case Macro.Env.expand_import(env, m, name, length(args), []) do
          {:macro, from, _} when from not in [Kernel, Vole.Shader, Bitwise] -> Macro.expand_once(a, env)
          {:function, from, name} when from != Kernel -> if shader?(from), do: {{:., m, [from, name]}, m, args}, else: a
          _ -> a
        end
      {{:., _, [{:__aliases__, _, _}, _]}, _, args} = a when is_list(args) -> Macro.expand_once(a, env)
      a -> a
    end)
  end
  def shader?(module), do: match?({:module, _}, Code.ensure_compiled(module)) and function_exported?(module, :__shader__, 1) and module.__shader__(:kind) == :module

  @doc "The other modules that the code uses: those with functions and those of structs."
  def uses(ast) do
    {_, found} = Macro.prewalk(ast, [], fn
      {{:., _, [m, _]}, _, _} = a, found when is_atom(m) -> {a, [m | found]}
      m, found when is_atom(m) and m not in [nil, true, false] -> {m, [m | found]}
      a, found -> {a, found}
    end)
    for m <- Enum.uniq(found), String.starts_with?(to_string(m), "Elixir."), Type.struct?(m) or shader?(m), do: m
  end

  # --- the start ---

  @doc """
  The typed program of one shader. `d` is its definition (`Vole.Shader`), and `own` are the functions of its module.
  """
  def shader(d, own), do: told(fn -> shader_program(d, own) end)
  defp shader_program(d, own) do
    env = env(d, own, d.stage)
    d.stage in @stages || fail(env, "there is no stage #{inspect(d.stage)}. The stages are #{Enum.map_join(@stages, ", ", &inspect/1)}")
    [{params, guard, body}] = d.clauses
    guard && final(at(env, guard), "a shader has no guard. Write an if in it")
    {params, {env, _}} = Enum.map_reduce(params, {env, 0}, fn p, {env, location} ->
      {pattern, type} = typed_pattern(p, env)
      type || fail(at(env, p), "a parameter of a shader needs a type: #{Macro.to_string(pattern)} :: push(...)")
      {node, count} = parameter(type, pattern, location, at(env, p))
      case bind_pattern(pattern, node, env) do
        {true, env} -> {node, {env, location + count}}
        _ -> fail(at(env, p), "a parameter of a shader takes each value, so it is a name or a struct with names")
      end
    end)
    match?([_, _ | _], for({:global, _, {:push}} = g <- params, do: g)) && fail(env, "a shader has one set of push constants")
    {body, env} = inside(body, env)
    body = if d.stage in [:vertex, :fragment, :miss, :closest_hit, :any_hit, :callable], do: result(concrete(body, env), d.stage, params, env), else: concrete(body, env)
    warn(body, env)
    options = options(d, params, env)
    %{name: d.name, stage: d.stage, params: params, body: body, options: options, functions: functions({params, body}, %{})}
  end

  @doc "The typed program of a function for arguments of these types. A type that the code gives wins."
  def function(d, own, types, warn \\ true) do
    env = env(d, own, nil)
    args = for {t, i} <- Enum.with_index(types), do: {:var, t, {:arg, i}}
    {call, functions} = told(fn ->
      {call, env} = invoke(d, args, env)
      warn && warn(call, env)
      {call, functions(call, %{})}
    end)
    %{call: call, functions: functions}
  end
  @doc "The types that a function names for its parameters, or nil when one has none."
  def named_types(d) do
    env = env(d, %{}, nil)
    types = for {ps, _, _} <- Enum.take(d.clauses, 1), p <- ps, do: named(p, env)
    if nil not in types, do: types
  end
  @doc "The type that each parameter names, or nil."
  def some_types(d) do
    env = env(d, %{}, nil)
    all = for {ps, _, _} <- d.clauses, do: for(p <- ps, do: named(p, env))
    Enum.zip_with(all, fn ts -> Enum.find(ts, & &1) end)
  end

  defp env(d, own, stage) do
    %{module: d.module, own: own, file: d.file, line: d.line, stage: stage, called: [], vars: %{}, open: [], bound: [], used: MapSet.new(), steps: 0, outer: [], part: 0, from: 0, tries: :counters.new(1, []), ids: :counters.new(1, [])}
  end

  # What a parameter of a shader is, and how many locations it takes.
  defp parameter(type, pattern, location, env) do
    allow = fn stages -> env.stage in stages || fail(at(env, type), "#{Macro.to_string(type)} is not for a #{env.stage} shader") end
    listed = fn t, n, what -> allow.([:mesh]); t = Type.parse(t, env); n = Type.whole(n, env); {{:global, {:array, t, n}, {what, location}}, if(what == :indices, do: 0, else: count(t, what, env))} end
    case type do
      {:push, _, [t]} -> {{:global, Type.parse(t, env), {:push}}, 0}
      {:constant, _, [t, id, default]} when is_integer(id) ->
        t = Type.parse(t, env)
        is_number_type(t) or t == :bool || fail(at(env, type), "a specialization constant is a number or a bool")
        {n, _} = expr(default, env)
        match?({:const, _, _}, n) || fail(at(env, default), "the default of a constant is a written number, not #{Macro.to_string(default)}")
        {:const, t, value} = fit(n, t, env)
        {{:special, t, id, value}, 0}
      {:shared, _, [t]} -> allow.(@group); {{:global, Type.parse(t, env), {:shared, pattern_name(pattern, env)}}, 0}
      {:payload, _, [t]} -> allow.([:task, :mesh, :miss, :closest_hit, :any_hit, :callable]); {{:global, Type.parse(t, env), {:payload}}, 0}
      {:attributes, _, [t]} -> allow.([:closest_hit, :any_hit]); {{:global, Type.parse(t, env), {:attributes}}, 0}
      {:primitive, _, [t]} -> allow.([:fragment]); t = Type.parse(t, env); {{:global, t, {:primitive, location}}, count(t, :primitive, env)}
      {:vertices, _, [t, n]} -> listed.(t, n, :vertices)
      {:primitives, _, [t, n]} -> listed.(t, n, :primitives)
      {:triangles, _, [n]} -> listed.({:uvec3, [], nil}, n, :indices)
      {:lines, _, [n]} -> listed.({:uvec2, [], nil}, n, :indices)
      {:points, _, [n]} -> listed.({:u32, [], nil}, n, :indices)
      _ ->
        env.stage in [:vertex, :fragment] || fail(at(env, type), "a #{env.stage} shader has no input of its own. Write push(#{Macro.to_string(type)}) for push constants")
        t = Type.parse(type, env)
        {{:global, t, {:in, location}}, count(t, if(env.stage == :fragment, do: :inside, else: :none), env)}
    end
  end
  defp pattern_name({name, _, c}, _) when is_atom(name) and is_atom(c), do: name
  defp pattern_name(p, env), do: fail(at(env, p), "shared memory takes a name")
  defp count({:struct, _} = t, where, env) do
    where = %{vertices: :before}[where] || where
    Enum.sum(for {name, t, _} <- Type.fields(t), known(where, name) == nil, do: count(t, "the field #{name}", env))
  end
  defp count(t, what, env) do
    stays?(t) && fail(env, "#{if is_binary(what), do: what, else: "this"} is #{Type.show(t)}, and that cannot go from one stage to the next")
    locations(t)
  end
  defp stays?({k, t, _}) when k in [:vec, :array], do: stays?(t)
  defp stays?({k, _}) when k in [:struct, :tuple], do: true
  defp stays?(t), do: t in [:bool, :u8, :i8]

  # The result has the type that the stage needs.
  defp result({_, :none, _} = n, _, _, _), do: n
  defp result(n, stage, params, env) do
    t = type(n)
    where = %{vertex: :before, fragment: :after}[stage]
    cond do
      t == :none -> n
      where ->
        for {name, t, _} <- if(match?({:struct, _}, t), do: Type.fields(t), else: []) do
          case known(where, name) do
            {:array, _} -> match?({:array, :f32, _}, t) || fail(env, "the field #{name} is an array of f32, not #{Type.show(t)}")
            {right, _} -> right == t || fail(env, "the field #{name} is #{Type.show(right)}, not #{Type.show(t)}")
            nil -> varying(t) || fail(env, "the field #{name} is #{Type.show(t)}, and that cannot go from one stage to the next")
          end
        end
        match?({:struct, _}, t) or (stage == :vertex and t == {:vec, :f32, 4}) or (stage == :fragment and varying(t)) ||
          fail(env, "a #{stage} shader cannot give #{Type.show(t)}#{if stage == :vertex, do: ". It gives a vec4 (the position) or a struct"}")
        n
      true ->
        case for({:global, t, {:payload}} <- params, do: t) do
          [^t] -> n
          # The value of the last line counts only when it is a payload.
          _ -> {:block, :none, [{:do, n}], {:make, :none, []}}
        end
    end
  end
  defp varying({k, t, _}) when k in [:vec, :array], do: varying(t)
  defp varying({:mat, _, _, _}), do: true
  defp varying(t), do: is_number_type(t) and not stays?(t)

  defp options(d, params, env) do
    known = [size: @group, early_tests: [:fragment]]
    for {k, _} <- d.options, do: d.stage in Keyword.get(known, k, []) || fail(env, "#{k}: is not an option of a #{d.stage} shader")
    size = d.options[:size]
    d.stage in @group and size == nil && fail(env, "a #{d.stage} shader needs the size of its group, for example `size: 64` or `size: {8, 8, 1}`")
    size = case size do
      nil -> nil
      {a, b} -> [a, b, 1]
      {:{}, _, [a, b, c]} -> [a, b, c]
      a -> [a, 1, 1]
    end
    names = for {{:special, _, _, _} = s, p} <- Enum.zip(params, elem(hd(d.clauses), 0)), {{name, _, _}, _} <- [typed_pattern(p, env)], into: %{}, do: {name, s}
    size = size && for x <- size do
      case x do
        n when is_integer(n) and n > 0 -> n
        {:"$value", [{:value, n} | _], _} when is_integer(n) and n > 0 -> n
        {name, _, c} when is_atom(c) and is_map_key(names, name) -> names[name]
        _ -> fail(env, "the size of a group has whole numbers or specialization constants, not #{Macro.to_string(x)}")
      end
    end
    early = case d.options[:early_tests] do {:"$value", [{:value, v} | _], _} -> v; v -> v end
    early in [nil, true, false] || final(env, "early_tests: is true or false, not #{Macro.to_string(early)}")
    %{size: size, early_tests: early == true}
  end

  # --- errors ---

  # A mistake that another type of the state of a loop can repair. `at` is its place in the order in which the code is read, so `reduce` sees which types come further.
  defp fail(env, text), do: raise(Mistake, at: env.outer ++ [env.steps, env.part], error: error(env, text))
  # A mistake that no type can repair.
  defp final(env, text), do: raise(error(env, text))
  defp error(env, text) do
    called = Enum.map_join(env.called, fn {types, file, line} -> " (called with (#{types}) at #{file}:#{line})" end)
    CompileError.exception(file: env.file, line: env.line, description: text <> called)
  end
  # The functions that are made stay when a try with another type starts, so the key in the process holds them and not `env`.
  @made {__MODULE__, :made}
  defp told(f) do
    Process.put(@made, %{})
    f.()
  rescue
    e in Mistake -> reraise(e.error, __STACKTRACE__)
  after
    Process.delete(@made)
  end
  # The functions that a node calls, and those that they call.
  defp functions({:const, _, _}, found), do: found
  defp functions({:call, _, key, args}, found) do
    found = if is_map_key(found, key), do: found, else: with(f <- Process.get(@made)[key], do: functions(f.body, Map.put(found, key, Map.delete(f, :unused))))
    functions(args, found)
  end
  defp functions(n, found) when is_tuple(n), do: n |> Tuple.to_list() |> functions(found)
  defp functions(n, found) when is_list(n), do: Enum.reduce(n, found, &functions/2)
  defp functions(n, found) when is_map(n) and not is_struct(n), do: n |> Map.values() |> functions(found)
  defp functions(_, found), do: found
  defp at(env, e), do: %{env | line: line_of(e) || env.line}
  # A list and a pair have no line, so they take the first one inside of them.
  defp line_of({_, m, _}) when is_list(m), do: m[:line]
  defp line_of({a, b}), do: line_of(a) || line_of(b)
  defp line_of([_ | _] = list), do: Enum.find_value(list, &line_of/1)
  defp line_of(_), do: nil
  defp unused(env), do: for({id, name, file, line} <- Enum.reverse(env.bound), id not in env.used, not String.starts_with?(to_string(name), "_"), do: {name, file, line})
  defp warn(node, env) do
    others = for {key, _} <- functions(node, %{}), one <- Process.get(@made)[key].unused, do: one
    for {name, file, line} <- Enum.sort_by(unused(env) ++ others, &elem(&1, 2)), file == env.file, uniq: true do
      IO.warn("variable \"#{name}\" is unused. A binding inside of an if, a case or a loop ends there. If this is right, write _#{name}", file: file, line: line)
    end
  end

  # --- expressions ---

  defp type(n), do: elem(n, 1)
  defp show(n), do: Type.show(type(n))
  # A new number for a name. A try that failed does not give its numbers back.
  defp next(env), do: with(:ok <- :counters.add(env.ids, 1, 1), do: {:counters.get(env.ids, 1), env})
  defp const(v) when is_boolean(v), do: {:const, :bool, v}
  defp const(v) when is_integer(v), do: {:const, :int, v}
  defp const(v) when is_float(v), do: {:const, :float, v}

  # The code to `{node, env}`. Names that it binds stay in `env`, and `inside/2` ends them. The line of `env` stays that of the outer code.
  defp expr(e, env) do
    {n, new} = node(e, at(%{env | steps: env.steps + 1}, e))
    {n, %{new | line: env.line}}
  end
  defp node(n, env) when is_number(n) or is_boolean(n), do: {const(n), env}
  defp node({:"$value", [{:value, v}, {:name, name} | _], _}, env) do
    # The word count of an instruction has 16 bits.
    is_list(v) and length(v) > 65_532 && final(env, "the attribute @#{name} has a list of #{length(v)} items, and a shader takes 65532. Put the list in memory")
    {attribute(v, env), env}
  end
  # Names of an item do not go to the next item, as in Elixir. After the whole line Elixir knows them, so a name that has a new value there is an error.
  defp node({name, _, [_ | _]} = e, env) when name in [:__block__, :if, :unless, :case] do
    {steps, n, new} = lines(e, env)
    with {name, _, _} <- Enum.find_value(env.vars, fn {k, {id, _}} -> elem(new.vars[k], 0) != id && k end), do: alone(name, env)
    {block(steps, n), %{new | vars: env.vars}}
  end
  defp node({:=, _, [p, _]}, env), do: alone(Macro.to_string(unmatch(p)), env)
  defp node({:"::", _, [{:=, _, [p, _]}, _]}, env), do: alone(Macro.to_string(unmatch(p)), env)
  defp node({:__block__, _, []}, env), do: {{:make, :none, []}, env}
  defp node({:"::", _, [e, t]}, env) do
    {n, env} = expr(e, env)
    {fit(n, Type.parse(t, env), env), env}
  end
  defp node(nil, env), do: fail(env, "nil is not a value of a shader")
  defp node(a, env) when is_atom(a), do: fail(env, "#{inspect(a)} is not a value of a shader")
  defp node({k, e}, env) when k in [:cont, :halt] do
    {n, env} = expr(e, env)
    {{:make, {:tuple, [:bool, type(n)]}, [const(k == :halt), n]}, env}
  end
  defp node({a, b}, env), do: tuple([a, b], env)
  defp node({:{}, _, list}, env), do: tuple(list, env)
  defp node([_ | _] = list, env) do
    {nodes, env} = Enum.map_reduce(list, env, &expr/2)
    nodes = same(nodes, env, "the items of an array")
    {make({:array, type(hd(nodes)), length(nodes)}, nodes), env}
  end

  defp node({name, _, c} = a, env) when is_atom(name) and is_atom(c) do
    case env.vars[key(a)] do
      {id, node} -> {node, %{env | used: MapSet.put(env.used, id)}}
      nil -> final(env, "there is no variable #{name}#{if is_map_key(@values, name), do: ". Write #{name}() for the value of the card"}")
    end
  end

  defp node({:%, _, [m, {:%{}, _, [{:|, _, [of, fields]}]}]}, env) do
    {of, env} = expr(of, env)
    update({:struct, m}, of, fields, env)
  end
  defp node({:%{}, _, [{:|, _, [of, fields]}]}, env) do
    {of, env} = expr(of, env)
    update(nil, of, fields, env)
  end
  defp node({:%, _, [m, {:%{}, _, given}]}, env) do
    Type.struct?(m) || final(env, "#{inspect(m)} is not a struct for the card. Make it with defgpustruct")
    fields = Type.fields({:struct, m})
    for {k, _} <- given, not List.keymember?(fields, k, 0), do: final(env, "%#{inspect(m)}{} has no field #{k}")
    {parts, env} = Enum.map_reduce(fields, env, fn {k, t, _}, env ->
      case List.keyfind(given, k, 0) do
        nil -> {{:const, t, Type.zero(t)}, env}
        {_, e} -> {n, env} = expr(e, env); {fit(n, t, at(env, e), "the field #{k}"), env}
      end
    end)
    {make({:struct, m}, parts), env}
  end
  defp node({:%{}, _, _}, env), do: final(env, "a map has no type. Use a struct of defgpustruct")

  # v.x, v.xyz, s.field, address.field
  defp node({{:., _, [of, name]}, _, []}, env) when is_atom(name) and not is_atom(of) do
    {of, env} = expr(of, env)
    {field(of, name, env), env}
  end
  defp node({{:., _, [Access, :get]}, _, [of, i]}, env) do
    {of, env} = expr(of, env)
    match?({:texture, :"2d_ms", _}, type(of)) && fail(env, "a texture2d_ms needs sample: load(texture, xy, sample: i)")
    {i, env} = expr(i, env)
    {index(of, i, env), env}
  end

  defp node({:cond, _, [[do: clauses]]}, env) when not is_list(clauses), do: final(env, "a cond needs clauses: condition -> value")
  defp node({:cond, _, [[do: clauses]]}, env) do
    {list, new} = Enum.map_reduce(clauses, env, fn {:->, _, [[c], body]} = b, env ->
      {c, env} = expr(c, at(env, b))
      {body, env} = inside(body, env)
      {{bool(c, env, "the condition of a cond"), body}, env}
    end)
    env = %{new | line: env.line}
    {chain(list, env, "cond needs `true ->` at its end, because the card cannot raise"), env}
  end
  defp node({:for, _, args}, env), do: comprehension(args, false, env)

  defp node({op, _, [a, b]}, env) when op in [:and, :&&, :or, :||] do
    {a, env} = expr(a, env)
    {b, env} = inside(b, env)
    [a, b] = for n <- [a, b], do: bool(n, env, "each side of `#{op}`")
    {if(op in [:and, :&&], do: branch(a, b, const(false), env), else: branch(a, const(true), b, env)), env}
  end
  defp node({op, _, [a]}, env) when op in [:not, :!] do
    {a, env} = expr(a, env)
    case a do
      {:const, :bool, v} -> {const(not v), env}
      _ -> Type.kind(type(a)) == :bool || fail(env, "#{op} does not take #{show(a)}"); {{:op, type(a), :not, [a]}, env}
    end
  end
  defp node({:in, _, [x, list]}, env) do
    test = case list do
      {:.., m, [a, b]} -> goes_up(elem(expr(a, env), 0), elem(expr(b, env), 0), "", env); fn x -> {:and, m, [{:>=, m, [x, a]}, {:<=, m, [x, b]}]} end
      [_ | _] -> fn x -> Enum.map(list, &{:==, [], [x, &1]}) |> Enum.reduce(&{:or, [], [&2, &1]}) end
      _ -> final(env, "`in` takes a list or a range")
    end
    {x, env} = expr(x, env)
    {steps, x, env} = hold(x, env)
    {id, env} = next(env)
    {n, new} = expr(test.({:x, [counter: :in], nil}), %{env | vars: Map.put(env.vars, {:x, :in, nil}, {id, x})})
    {block(steps, n), %{new | vars: env.vars}}
  end
  defp node({op, _, [a]}, env) when op in [:-, :+] do
    {a, env} = expr(a, env)
    case {op, a, Type.kind(type(a))} do
      {:+, _, _} -> {a, env}
      {_, {:const, t, v}, _} when is_abstract(t) -> {{:const, t, -v}, env}
      {_, _, k} when k in [:float, :signed, :unsigned] -> {{:op, type(a), :neg, [a]}, env}
      {_, _, :matrix} -> {operator(:*, a, const(-1.0), env), env}
      _ -> fail(env, "- does not take #{show(a)}")
    end
  end
  defp node({op, _, [a, b]}, env) when op in [:+, :-, :*, :/, :**, :<, :<=, :>, :>=, :==, :!=, :&&&, :|||, :"^^^", :<<<, :>>>] do
    {a, env} = expr(a, env)
    {b, env} = expr(b, env)
    {operator(op, a, b, env), env}
  end
  defp node({:bxor, m, [a, b]}, env), do: expr({:"^^^", m, [a, b]}, env)
  defp node({:"~~~", m, [a]}, env), do: expr({:bnot, m, [a]}, env)
  defp node({:bnot, _, [a]}, env) do
    {a, env} = expr(a, env)
    a = concrete(a, env)
    Type.kind(type(a)) in [:signed, :unsigned] || fail(env, "~~~ does not take #{show(a)}")
    {{:op, type(a), :bnot, [a]}, env}
  end

  defp node({{:., _, [Enum, name]}, _, args}, env) do
    case {name, args} do
      {:reduce_while, [over, start, {:fn, _, [{:->, _, [[x, state], body]}]}]} -> reduce([{:<-, [], [x, over]}], start, state, body, :reduce_while, env)
      {:reduce, [over, start, {:fn, _, [{:->, _, [[x, state], body]}]}]} -> reduce([{:<-, [], [x, over]}], start, state, body, :reduce, env)
      _ -> final(env, "a shader knows Enum.reduce/3 and Enum.reduce_while/3 with an `fn`, not Enum.#{name}/#{length(args)}")
    end
  end
  defp node({{:., _, [m, name]}, _, args}, env) when is_atom(m) and is_atom(name) do
    d = if m == env.module, do: env.own[{name, length(args)}], else: shader?(m) && m.__shader__(:functions)[{name, length(args)}]
    (d && not (d.private and m != env.module)) || final(env, "there is no function #{inspect(m)}.#{name}/#{length(args)} for shaders. Make it with defgpu")
    {args, env} = Enum.map_reduce(args, env, &expr/2)
    invoke(d, args, env)
  end
  defp node({name, _, args}, env) when is_atom(name) and is_list(args) do
    case env.own[{name, length(args)}] do
      nil -> call(name, args, env)
      d -> {args, env} = Enum.map_reduce(args, env, &expr/2); invoke(d, args, env)
    end
  end
  defp node(a, env), do: final(env, "a shader cannot have #{Macro.to_string(a)}")

  defp open_if(c, branches, env) do
    {yes, env} = inside(branches[:do], env)
    if Keyword.has_key?(branches, :else) do
      {no, env} = inside(branches[:else], env)
      {branch(c, yes, no, env), env}
    else
      {{:if, :none, c, concrete(yes, env), {:make, :none, []}}, env}
    end
  end
  defp key({name, m, c}), do: {name, m[:counter], c}
  # What is bound inside ends there.
  defp inside(e, env), do: with({steps, n, new} <- lines(e, env), do: {block(steps, n), %{new | vars: env.vars}})
  defp block([], n), do: n
  defp block(steps, n), do: {:block, type(n), steps, n}
  defp alone(name, env), do: final(env, "write #{name} = ... on a line of its own. A name inside of an expression is not known everywhere")
  defp tuple(list, env) do
    {nodes, env} = Enum.map_reduce(list, env, &expr/2)
    {{:make, {:tuple, Enum.map(nodes, &type/1)}, nodes}, env}
  end
  defp unmatch({:"::", _, [p, _]}), do: unmatch(p)
  defp unmatch(p), do: p

  # One or more lines, or a part that can stand there: `{steps, node, env}`. Only here can a `=` stand, and the steps give its names their values.
  defp lines(e, env) do
    e = typed(e)
    {steps, n, new} = line(e, at(%{env | steps: env.steps + 1}, e))
    {steps, n, %{new | line: env.line}}
  end
  defp line({:__block__, _, [_ | _] = list}, env) do
    {last, first} = List.pop_at(list, -1)
    {steps, env} = Enum.flat_map_reduce(first, env, &step/2)
    {more, last, env} = lines(last, env)
    {steps ++ more, last, env}
  end
  defp line({:=, _, [p, e]}, env) do
    {first, n, env} = lines(e, env)
    type(n) == :none && fail(env, "the right side of = has no value")
    {steps, n, env} = hold(n, env)
    case pattern(p, n, env) do
      {true, env} -> {first ++ steps, n, env}
      _ -> fail(env, "= needs a pattern that always matches, because the card cannot raise")
    end
  end
  defp line({:if, _, [c, branches]}, env) do
    Keyword.keyword?(branches) and Keyword.has_key?(branches, :do) and Keyword.keys(branches) -- [:do, :else] == [] || final(env, "if and unless need do:, and they can have else:")
    {steps, c, env} = lines(c, env)
    c = bool(c, env, "the condition of an if")
    # A branch that a known condition leaves out is not looked at, so a function can call itself with a smaller written number.
    known = match?({:const, _, _}, c) and Keyword.has_key?(branches, :else)
    {n, env} = if known, do: inside(branches[if(elem(c, 2), do: :do, else: :else)], env), else: open_if(c, branches, env)
    {steps, n, env}
  end
  defp line({:unless, m, [c, branches]}, env), do: line({:if, m, [{:not, m, [c]}, branches]}, env)
  defp line({:case, _, [_, [do: clauses]]}, env) when not is_list(clauses), do: final(env, "a case needs clauses: pattern -> value")
  defp line({:case, _, [e, [do: clauses]]}, env) do
    {first, e, env} = lines(e, env)
    {steps, e, env} = hold(e, env)
    {n, env} = clauses(e, clauses, env)
    {first ++ steps, n, env}
  end
  # `node/2` sends these three here, so they cannot go back to it.
  defp line({name, _, [_ | _]}, env) when name in [:if, :unless, :case], do: final(env, "#{name} needs do: after one value, for example `if a > b, do: a, else: b`")
  defp line(e, env), do: with({n, env} <- expr(e, env), do: {[], n, env})
  # `(x :: f32) = 1` and `x = 1 :: f32` are `x = (1 :: f32)`.
  defp typed({:=, m, [{:"::", _, [p, t]}, e]}), do: {:=, m, [p, {:"::", m, [e, t]}]}
  defp typed({:"::", m, [{:=, m2, [p, e]}, t]}), do: {:=, m2, [p, {:"::", m, [e, t]}]}
  defp typed(e), do: e

  # One line of a block that is not the last one.
  defp step({:for, _, args} = a, env), do: with({n, new} <- comprehension(args, true, at(env, a)), do: {[{:do, n}], %{new | line: env.line}})
  defp step(e, env) do
    {steps, n, env} = lines(e, env)
    {if(match?({:=, _, _}, typed(e)), do: steps, else: steps ++ [{:do, concrete(n, env)}]), env}
  end

  # A node that can stand in more than one place: a name, a written number, or what cannot change.
  defp hold({:const, _, _} = n, env), do: {[], n, env}
  defp hold({:var, _, _} = n, env), do: {[], n, env}
  defp hold({:special, _, _, _} = n, env), do: {[], n, env}
  defp hold({:global, _, g} = n, env) when elem(g, 0) in [:push, :in, :primitive, :attributes], do: {[], n, env}
  defp hold(n, env) do
    n = concrete(n, env)
    {id, env} = next(env)
    {[{:bind, id, n}], {:var, type(n), id}, env}
  end

  # A value of an attribute: the form that values have in Elixir.
  defp attribute(v, _) when is_number(v) or is_boolean(v), do: const(v)
  defp attribute(v, env) do
    t = Type.of(v) || fail(env, "the attribute has a value that a shader cannot have: #{inspect(v, limit: 5)}")
    fit_const(t, v, env)
  end
  defp fit_const(t, v, env) do
    {:const, t, Type.norm(t, v)}
  rescue
    e in ArgumentError -> fail(env, e.message)
  end

  # --- types that must fit ---

  # A written number takes the type that its place needs. All else must have it.
  defp fit(n, t, env, what \\ nil) do
    case {n, type(n)} do
      {_, ^t} -> n
      {{:const, a, v}, _} when is_abstract(a) and is_number_type(t) ->
        kind = Type.kind(t)
        cond do
          kind == :float -> fit_const(t, v, env)
          a == :float -> fail(env, "#{what || "this place"} needs #{Type.show(t)}, and #{v} is not a whole number")
          Type.norm(t, v) != v -> fail(env, "#{v} does not fit into #{Type.show(t)}")
          true -> {:const, t, v}
        end
      {{:make, {:tuple, _}, parts}, _} when elem(t, 0) == :tuple and length(parts) == length(elem(t, 1)) ->
        {:make, t, for({{n, t}, i} <- parts |> Enum.zip(elem(t, 1)) |> Enum.with_index(), do: fit(n, t, %{env | part: env.part + i}, what))}
      {{:if, _, c, a, b}, _} when t != :none -> {:if, t, c, fit(a, t, env, what), fit(b, t, env, what)}
      {{:op, a, :select, [c, x, y]}, _} when is_abstract(a) -> {:op, t, :select, [c, fit(x, t, env, what), fit(y, t, env, what)]}
      {{:switch, _, x, list, other}, _} -> {:switch, t, x, for({k, a} <- list, do: {k, fit(a, t, env, what)}), fit(other, t, env, what)}
      {{:block, _, steps, last}, _} -> {:block, t, steps, fit(last, t, env, what)}
      {_, have} ->
        equal = with {{:tuple, a}, {:tuple, b}} <- {have, t}, do: a |> Enum.zip(b) |> Enum.count(fn {a, b} -> a == b end), else: (_ -> 0)
        fail(%{env | part: env.part + equal}, "#{what || "this place"} needs #{Type.show(t)}, not #{Type.show(have)}#{hint(have, t)}")
    end
  end
  defp hint(have, want), do: if(is_number_type(Type.part(have)) and is_number_type(want) and is_number_type(have), do: ". Use #{want}(x)", else: "")

  @one_by_one "the list of vertices or primitives goes one by one: store(v[i], value)"
  # A type for a node that nothing decides.
  defp concrete(n, env) do
    outputs?(n) && fail(env, @one_by_one)
    fit(n, settle(type(n), n), env)
  end
  # The vertices and primitives of a mesh shader have a list for each field, so there is no value of all.
  defp outputs?({:make, _, parts}), do: Enum.any?(parts, &outputs?/1)
  defp outputs?({:global, _, {k, _}}), do: k in [:vertices, :primitives]
  defp outputs?(_), do: false
  defp settle(:int, {:const, _, v}) when v > 0x7FFFFFFF, do: :u32
  defp settle(:int, _), do: :i32
  defp settle(:float, _), do: :f32
  defp settle({:tuple, ts}, _), do: {:tuple, Enum.map(ts, &settle(&1, nil))}
  defp settle(t, _), do: t

  # One type for all of these, or nil.
  defp join(a, a), do: a
  defp join(:none, _), do: :none
  defp join(_, :none), do: :none
  defp join(:int, :float), do: :float
  defp join(:float, :int), do: :float
  defp join(:int, t) when is_number_type(t), do: t
  defp join(t, :int) when is_number_type(t), do: t
  defp join(:float, t) when t in [:f32, :f16, :f64], do: t
  defp join(t, :float) when t in [:f32, :f16, :f64], do: t
  defp join({:tuple, a}, {:tuple, b}) when length(a) == length(b) do
    ts = Enum.zip_with(a, b, &join/2)
    if nil not in ts, do: {:tuple, ts}
  end
  defp join(_, _), do: nil

  defp same(nodes, env, what) do
    t = nodes |> Enum.map(&type/1) |> Enum.reduce(fn t, all -> all && join(all, t) end)
    t || fail(env, "#{what} do not have one type: #{nodes |> Enum.map(&show/1) |> Enum.uniq() |> Enum.join(", ")}")
    t = if is_abstract(t) or match?({:tuple, _}, t), do: settle(t, nil), else: t
    Enum.map(nodes, &if(t == :none, do: concrete(&1, env), else: fit(&1, t, env)))
  end

  defp bool(n, env, what), do: if(type(n) == :bool, do: n, else: fail(env, "#{what} is a bool, not #{show(n)}#{if match?({:vec, :bool, _}, type(n)), do: ". Use any(x) or all(x)"}"))

  # An if with a known condition is its branch.
  defp branch({:const, :bool, true}, yes, _, _), do: yes
  defp branch({:const, :bool, false}, _, no, _), do: no
  defp branch(c, yes, no, env) do
    t = join(type(yes), type(no)) || fail(env, "the branches do not have one type: #{show(yes)} and #{show(no)}")
    # Two written numbers wait for their type.
    if t == :none, do: {:if, :none, c, concrete(yes, env), concrete(no, env)}, else: {:if, t, c, yes |> loose(t, env), no |> loose(t, env)}
  end
  defp loose(n, t, env), do: if(is_abstract(t) or type(n) == t or (match?({:tuple, _}, t) and abstract?(t)), do: n, else: fit(n, t, env))
  defp abstract?({:tuple, ts}), do: Enum.any?(ts, &abstract?/1)
  defp abstract?(t), do: is_abstract(t)

  defp chain([], env, text), do: fail(env, text)
  defp chain([{{:const, :bool, true}, body} | _], _, _), do: body
  defp chain([{{:const, :bool, false}, _} | rest], env, text), do: chain(rest, env, text)
  defp chain([{c, body} | rest], env, text), do: branch(c, body, chain(rest, env, text), env)

  # --- patterns ---

  # The condition under which the value has the form of the pattern (true, or a node), and the names.
  defp pattern(p, n, env), do: bind_pattern(p, n, from(env))
  # The names after this place are those of the new pattern.
  defp from(env), do: %{env | from: :counters.get(env.ids, 1)}
  defp bind_pattern(p, n, env) do
    case p do
      {:"::", _, [p, t]} -> bind_pattern(p, fit(n, Type.parse(t, env), env), env)
      {:_, _, c} when is_atom(c) -> {true, env}
      {name, _, c} when is_atom(name) and is_atom(c) ->
        n = case n do {:const, _, _} -> n; {:global, _, _} -> n; _ -> concrete(n, env) end
        case env.vars[key(p)] do
          # A name of this pattern: both values must be the same.
          {id, old} when id > env.from -> {test(old, n, env), %{env | used: MapSet.put(env.used, id)}}
          _ ->
            {id, env} = next(env)
            {true, %{env | vars: Map.put(env.vars, key(p), {id, n}), bound: [{id, name, env.file, at(env, p).line} | env.bound]}}
        end
      {:=, _, [a, b]} -> both([a, b], [n, n], env)
      {a, b} -> parts([a, b], n, env)
      {:{}, _, list} -> parts(list, n, env)
      {:%, _, [m, {:%{}, _, fields}]} ->
        type(n) == {:struct, m} || fail(at(env, p), "the pattern is a #{Type.show({:struct, m})}, and the value is #{show(n)}")
        both(Keyword.values(fields), for({k, _} <- fields, do: field(n, k, env)), env)
      _ when is_list(p) ->
        match?({:array, _, k} when k == length(p), type(n)) || fail(env, "the pattern is a list of #{length(p)}, and the value is #{show(n)}")
        both(p, for(i <- 0..(length(p) - 1), do: index(n, const(i), env)), env)
      _ ->
        {v, _} = expr(p, env)
        match?({:const, _, _}, v) || fail(at(env, p), "#{Macro.to_string(p)} is not a pattern for a shader")
        {test(n, v, env), env}
    end
  end
  defp test(a, b, env), do: with({:const, :bool, true} <- operator(:==, a, b, env), do: true)
  defp parts(list, n, env) do
    case type(n) do
      {:tuple, ts} when length(ts) == length(list) -> both(list, for({t, i} <- Enum.with_index(ts), do: {:field, t, n, i}), env)
      t -> fail(env, "the pattern is a tuple of #{length(list)}, and the value is #{Type.show(t)}")
    end
  end
  defp both(patterns, nodes, env) do
    patterns |> Enum.zip(nodes) |> Enum.reduce({true, env}, fn {p, n}, {c, env} ->
      {c2, env} = bind_pattern(p, n, env)
      {both_true(c, c2, env), env}
    end)
  end
  defp both_true(true, c, _), do: c
  defp both_true(c, true, _), do: c
  defp both_true(a, b, env), do: branch(a, b, const(false), env)

  # The clauses of a case. One value with written whole numbers becomes a jump, all else a chain of ifs.
  defp clauses(e, clauses, env) do
    numbers = for {:->, _, [[k], _]} when is_integer(k) <- clauses, do: k
    {others, last} = Enum.split(clauses, length(numbers))
    jump = length(numbers) > 2 and numbers == Enum.uniq(numbers) and type(e) in [:u32, :i32] and length(last) == 1 and Enum.all?(others, &match?({:->, _, [[k], _]} when is_integer(k), &1)) and match?([{:->, _, [[{n, _, c}], _]}] when is_atom(n) and is_atom(c), last)
    if jump do
      {bodies, new} = Enum.map_reduce(others ++ last, env, fn {:->, _, [[p], body]} = a, env ->
        outer = env.vars
        {_, env} = if is_integer(p), do: {fit(const(p), type(e), at(env, a)), env}, else: pattern(p, e, env)
        {n, env} = inside(body, env)
        {n, %{env | vars: outer}}
      end)
      env = %{new | line: env.line}
      t = bodies |> Enum.map(&type/1) |> Enum.reduce(&(&2 && join(&1, &2)))
      # Written numbers wait for their type, as in `branch/4`.
      bodies = if t && abstract?(t), do: bodies, else: same(bodies, env, "the branches of the case")
      {other, bodies} = List.pop_at(bodies, -1)
      {{:switch, t, e, Enum.zip_with(numbers, bodies, &{[&1], &2}), other}, env}
    else
      {list, new} = until_true(clauses, env, fn {:->, _, [[p], body]} = a, env -> clause([p], [e], body, at(env, a)) end)
      env = %{new | line: env.line}
      {chain(list, env, "the last branch of a case takes all: `_ ->`, because the card cannot raise"), env}
    end
  end
  # The clauses up to the first one that always matches.
  defp until_true([], env, _), do: {[], env}
  defp until_true([a | rest], env, f) do
    {{c, _} = one, env} = f.(a, env)
    if c == const(true), do: {[one], env}, else: with({list, env} <- until_true(rest, env, f), do: {[one | list], env})
  end
  # One clause: its condition and its body.
  defp clause(patterns, nodes, body, env) do
    {patterns, guard} = case patterns do
      [{:when, _, all}] -> Enum.split(all, -1)
      _ -> {patterns, []}
    end
    outer = env.vars
    {c, env} = both(patterns, nodes, from(env))
    {c, env} = case guard do
      [] -> {c, env}
      [g] -> {g, env} = expr(g, env); {both_true(c, bool(g, env, "what stands after when"), env), env}
    end
    c = if c == true, do: const(true), else: c
    {n, env} = if c == const(false), do: {{:make, :none, []}, env}, else: inside(body, env)
    {{c, n}, %{env | vars: outer}}
  end

  # --- functions of the user ---

  defp typed_pattern({:"::", _, [p, t]}, _), do: {p, t}
  defp typed_pattern({:%, _, [m, _]} = p, _), do: {p, m}
  defp typed_pattern(p, _), do: {p, nil}

  defp named(p, env) do
    {_, t} = typed_pattern(p, env)
    t && Type.parse(t, at(env, p))
  end

  # A function is made once for each set of types. A written number stays a number, so it takes the type that its place in the function needs.
  defp invoke(d, args, env) do
    types = some_types(d)
    name = "#{d.name}/#{length(args)}"
    args = for {n, t, i} <- Enum.zip([args, types, 1..length(args)//1]) do
      type(n) == :none && fail(env, "argument #{i} of #{name} has no value")
      cond do
        t -> fit(n, t, env, "argument #{i} of #{name}")
        match?({:const, a, _} when is_abstract(a), n) or match?({:global, _, _}, n) -> n
        true -> concrete(n, env)
      end
    end
    # What is not a value goes into the function as it is: written numbers and the parameters of the shader.
    whole = fn n -> match?({:const, a, _} when is_abstract(a), n) or (match?({:global, _, _}, n) and elem(elem(n, 2), 0) not in [:attributes]) end
    key = {d.module, d.name, for(n <- args, do: if(whole.(n), do: n, else: type(n)))}
    given = Enum.reject(args, whole)
    f = case Process.get(@made)[key] do
      nil ->
        key in env.open && final(env, "#{name} calls itself, and the card has no recursion. Use reduce: or Enum.reduce_while")
        shown = Enum.map_join(args, ", ", fn {:const, a, v} when is_abstract(a) -> inspect(v); n -> show(n) end)
        length(env.called) > 64 && final(%{env | called: Enum.take(env.called, 1)}, "#{name} calls itself, and the card has no recursion. Use reduce: or Enum.reduce_while")
        in_call(d, args, whole, key, shown, env)
      f -> f
    end
    {{:call, f.type, key, given}, env}
  end
  defp in_call(d, args, whole, key, shown, env) do
    {nodes, new} = Enum.map_reduce(args, env, fn n, env ->
      if whole.(n), do: {n, env}, else: with({id, env} <- next(env), do: {{:var, type(n), id}, env})
    end)
    new = %{new | module: d.module, own: if(d.module == env.module, do: env.own, else: d.module.__shader__(:functions)), file: d.file, line: d.line, vars: %{},
      steps: 0, outer: env.outer ++ [env.steps], bound: [],
      called: [{shown, Path.relative_to_cwd(env.file), env.line} | env.called], open: [key | env.open]}
    {list, new} = until_true(d.clauses, new, fn {patterns, guard, body}, env ->
      patterns = for p <- patterns, do: elem(typed_pattern(p, env), 0)
      patterns = if guard, do: [{:when, [], patterns ++ [guard]}], else: patterns
      clause(patterns, nodes, body, env)
    end)
    new = %{new | line: d.line}
    body = chain(list, new, "the last clause of #{d.name}/#{length(args)} takes all, because the card cannot raise") |> concrete(new)
    params = for {:var, t, id} <- nodes, do: {id, t}
    f = %{name: d.name, params: params, body: body, type: type(body), unused: unused(new)}
    Process.put(@made, Map.put(Process.get(@made), key, f))
    f
  end

  # --- loops ---

  defp comprehension(args, unused, env) do
    {options, args} = Enum.split_with(args, &Keyword.keyword?/1)
    case Enum.concat(options) do
      [reduce: start, do: [{:->, _, [[state], body]}]] -> reduce(args, start, state, body, :for, env)
      [{:do, body}] ->
        outer = env.vars
        case args do
          [{:<-, _, [p, over]}] when not unused ->
            {steps, item, range, env} = generator(over, env)
            {id, env} = next(env)
            {c, env} = pattern(p, item.(id, range), env)
            c == true || fail(env, "the pattern of a for takes each value")
            {body, env} = inside(body, env)
            n = if type(body) == :none do
              {:loop, :none, id, range, nil, body, false}
            else
              body = concrete(body, env)
              {:collect, {:array, type(body), known_length(range, env)}, id, range, body}
            end
            {if(steps == [], do: n, else: {:block, type(n), steps, n}), %{env | vars: outer}}
          _ ->
            {n, env} = loops(args, nil, fn _, env -> with({n, env} <- inside(body, env), do: {concrete(n, env), env}) end, env)
            {n, %{env | vars: outer}}
        end
      _ -> final(env, "a for in a shader has `do:` or `reduce:` with one clause, and no other options")
    end
  end
  defp known_length({{:const, _, a}, {:const, _, b}, step, :to}, _) when div(b - a, step) >= 0 and (b - a) * step >= 0, do: div(b - a, step) + 1
  defp known_length(_, env), do: fail(env, "the length of an array must be known when the shader compiles. Use reduce: for a range that changes")

  # The state gets the type of its start. A written number takes the first type with which the body works.
  # The item and the state of an `fn` are one pattern, so a name in both compares. The state of a `for` has a clause of its own.
  defp reduce(args, start, state, body, kind, env) do
    stop = kind == :reduce_while
    outer = env.vars
    {start, env} = expr(start, env)
    type(start) == :none && fail(env, "the start of reduce: has no value")
    try_type = fn t ->
      start = fit(start, t, env)
      loops(args, start, fn state_node, env ->
        {c, env} = if kind == :for, do: pattern(state, state_node, env), else: bind_pattern(state, state_node, env)
        c == true || fail(env, "the pattern of the state takes each value")
        {n, env} = inside(body, env)
        if stop do
          match?({:tuple, [:bool, _]}, type(n)) || fail(env, "the function of Enum.reduce_while gives {:cont, state} or {:halt, state}")
          {fit(n, {:tuple, [:bool, t]}, env, "the state of the loop"), env}
        else
          {fit(n, t, env, "the state of the loop"), env}
        end
      end, env, stop)
    end
    {n, env} = first_that_works(type(start), try_type, env)
    {n, %{env | vars: outer}}
  end
  defp choices(:int), do: [:i32, :u32, :f32, :u64, :i64, :f16, :f64]
  defp choices(:float), do: [:f32, :f16, :f64]
  defp choices(t), do: [t]
  # The numbers of a state one after the other, and the type with other numbers in the same places.
  defp flat({:tuple, ts}), do: Enum.flat_map(ts, &flat/1)
  defp flat(t), do: [t]
  defp unflat({:tuple, ts}, list) do
    {ts, rest} = Enum.map_reduce(ts, list, &unflat/2)
    {{:tuple, ts}, rest}
  end
  defp unflat(_, [t | rest]), do: {t, rest}

  # A state of ten numbers has too many types to try them all. So a change of a type stays when its mistake comes later in the code than the one before it.
  @tries 2000
  defp first_that_works(t, f, env) do
    choices = t |> flat() |> Enum.map(&choices/1)
    run = fn ts ->
      :counters.add(env.tries, 1, 1)
      try do {:ok, f.(elem(unflat(t, ts), 0))} rescue e in Mistake -> e end
    end
    first = Enum.map(choices, &hd/1)
    # After too many tries nothing is better, so the best mistake is told.
    improve(first, run.(first), choices, fn ts -> if :counters.get(env.tries, 1) < @tries, do: run.(ts), else: %Mistake{at: []} end)
  rescue
    e in Mistake ->
      tip = ". This code has too many loops in loops to try each type. Give the start its type, for example 0.0"
      tip = if :counters.get(env.tries, 1) < @tries or String.ends_with?(e.error.description, tip), do: "", else: tip
      reraise(%{e | error: %{e.error | description: e.error.description <> tip}}, __STACKTRACE__)
  end
  defp improve(_, {:ok, found}, _, _), do: found
  defp improve(ts, e, choices, run) do
    case one(ts, e, choices, run) || all(ts, e, choices, run) || more(ts, e, choices, run) do
      nil -> raise e
      {ts, e} -> improve(ts, e, choices, run)
    end
  end
  defp further?({:ok, _}, _), do: true
  defp further?(new, e), do: new.at > e.at
  defp try_types(ts, e, run), do: with(new <- run.(ts), do: further?(new, e) && {ts, new})
  defp places(ts, choices), do: for({{t, all}, i} <- ts |> Enum.zip(choices) |> Enum.with_index() |> Enum.reverse(), all = all -- [t], all != [], do: {i, all})

  # Another type for one number. When two types change nothing, the number has no part in the mistake.
  defp one(ts, e, choices, run) do
    Enum.find_value(places(ts, choices), fn {i, all} ->
      Enum.reduce_while(all, 0, fn t, equal ->
        ts = List.replace_at(ts, i, t)
        new = run.(ts)
        cond do
          further?(new, e) -> {:halt, {ts, new}}
          new.at == e.at and new.error == e.error -> if equal == 1, do: {:halt, nil}, else: {:cont, 1}
          true -> {:cont, equal}
        end
      end) |> then(&(is_tuple(&1) && &1))
    end)
  end
  # One type for all numbers.
  defp all(ts, e, choices, run) do
    Enum.find_value(choices |> Enum.concat() |> Enum.uniq(), fn t ->
      new = Enum.zip_with(ts, choices, &if(t in &2, do: t, else: &1))
      new != ts && try_types(new, e, run)
    end)
  end
  # The same type for one number after the other, as in `a + b + c` with a `u32` behind it.
  defp more(ts, e, choices, run) do
    Enum.find_value(places(ts, choices), fn {i, all} ->
      Enum.find_value(all, fn t ->
        ts = List.replace_at(ts, i, t)
        grow(ts, run.(ts), t, e, choices, run)
      end)
    end)
  end
  defp grow(ts, last, t, e, choices, run) do
    if further?(last, e) do
      {ts, last}
    else
      next = Enum.find_value(places(ts, choices), fn {i, all} -> t in all && try_types(List.replace_at(ts, i, t), last, run) end)
      with {ts, last} <- next, do: grow(ts, last, t, e, choices, run)
    end
  end

  # One loop in the other for each generator, and an if for each filter. `make` gives the body for a node of the state.
  defp loops(args, start, make, env, stop \\ false)
  defp loops([{:<-, _, [p, over]} | rest], start, make, env, stop) do
    {steps, item, range, env} = generator(over, env)
    {id, env} = next(env)
    {c, env} = pattern(p, item.(id, range), env)
    c == true || fail(env, "the pattern of a for takes each value")
    {state, env} = if start, do: with({s, env} <- next(env), do: {{s, start}, env}), else: {nil, env}
    t = if start, do: type(start), else: :none
    node = state && {:var, t, elem(state, 0)}
    {body, env} = if rest == [], do: make.(node, env), else: loops(rest, node, make, env)
    n = {:loop, t, id, range, state, body, stop}
    {if(steps == [], do: n, else: {:block, t, steps, n}), env}
  end
  defp loops([filter | rest], state, make, env, _) do
    {c, env} = expr(filter, env)
    c = bool(c, env, "a filter of a for")
    {body, env} = if rest == [], do: make.(state, env), else: loops(rest, state, make, env)
    {if(state, do: {:if, type(body), c, body, state}, else: {:if, :none, c, body, {:make, :none, []}}), env}
  end

  # Elixir runs `3..0` down, and a range with ends that change goes up on the card.
  defp goes_up({:const, _, a}, {:const, _, b}, tip, env) when a > b, do: fail(env, "#{a}..#{b} goes down. Write #{if tip == "", do: "#{b}..#{a}", else: "#{a}..#{b}#{tip}"}")
  defp goes_up(_, _, _, _), do: true
  # What a loop runs over: steps before it, the node of one item, and the range.
  defp generator({:.., m, [a, b]}, env) do
    {_, _, {from, to, _, _}, _} = all = generator({:"..//", m, [a, b, 1]}, env)
    # `0..(n - 1)` with a written 0 for n runs zero times.
    match?({:-, _, [_, 1]}, b) || goes_up(from, to, "//-1", at(env, {:.., m, []}))
    all
  end
  defp generator({:"..//", _, [a, b, step]} = e, env) do
    env = at(env, e)
    {a, env} = expr(a, env)
    # `0..(n - 1)` runs n times, also when n is 0 and has no sign.
    {b, how, env} = case b do
      {:-, _, [n, 1]} when step == 1 -> {n, env} = expr(n, env); if(match?({:const, _, _}, n), do: {operator(:-, n, const(1), env), :to, env}, else: {n, :below, env})
      _ -> {n, env} = expr(b, env); {n, :to, env}
    end
    {step, env} = expr(step, env)
    step = with {:const, :int, v} when v != 0 <- step, do: v, else: (_ -> fail(env, "the step of a range is a written whole number"))
    [a, b] = same([a, b], env, "the ends of the range")
    Type.kind(type(a)) in [:signed, :unsigned] and is_number_type(type(a)) || fail(env, "the ends of a range are whole numbers, not #{show(a)}")
    {steps, b, env} = hold(b, env)
    {steps, fn id, _ -> {:var, type(a), id} end, {a, b, step, how}, env}
  end
  defp generator(over, env) do
    {list, env} = expr(over, env)
    {steps, list, env} = hold(list, env)
    case type(list) do
      {:array, _, n} -> {steps, fn id, _ -> index(list, {:var, :u32, id}, env) end, {{:const, :u32, 0}, {:const, :u32, n - 1}, 1, :to}, env}
      t -> fail(env, "a loop runs over a range or an array, not #{Type.show(t)}")
    end
  end

  # --- paths ---

  @letters Map.new(Enum.with_index(~c"xyzw") ++ Enum.with_index(~c"rgba"))
  defp field(of, name, env) do
    case type(of) do
      {:struct, m} = t ->
        i = Enum.find_index(Type.fields(t), &(elem(&1, 0) == name)) || fail(env, "%#{inspect(m)}{} has no field #{name}")
        where = case of do {:global, _, {:primitive, _}} -> :primitive; {:global, _, {:in, _}} when env.stage == :fragment -> :inside; _ -> nil end
        text = unreadable(where, name)
        text && fail(env, text)
        {_, t, _} = Enum.at(Type.fields(t), i)
        take(of, t, i)
      {:vec, p, n} ->
        parts = for <<c <- to_string(name)>>, do: @letters[c]
        (nil in parts or length(parts) > 4 or Enum.max(parts) >= n) && fail(env, "a #{show(of)} has no part #{name}")
        case parts do
          [i] -> take(of, p, i)
          _ -> {:swizzle, {:vec, p, length(parts)}, of, parts}
        end
      {:address, t, _} when elem(t, 0) != :address -> field({:index, t, of, {:const, :u32, 0}}, name, env)
      t -> fail(env, "#{Type.show(t)} has no field #{name}")
    end
  end
  defp take({:const, {:vec, _, _}, v}, t, i), do: {:const, t, elem(v, i)}
  defp take(of, t, i), do: {:field, t, of, i}

  defp index(of, i, env) do
    whole = fn n -> n = concrete(n, env); Type.kind(type(n)) in [:signed, :unsigned] and is_number_type(type(n)) || fail(env, "an index is a whole number, not #{show(n)}"); n end
    inside = fn n, count -> match?({:const, _, v} when v < 0 or v >= count, n) && fail(env, "there is no item #{elem(n, 2)} in #{show(of)}"); n end
    case type(of) do
      {:array, t, n} -> {:index, t, of, inside.(whole.(i), n)}
      {:vec, t, n} -> {:index, t, of, inside.(whole.(i), n)}
      {:mat, t, c, r} -> {:index, {:vec, t, r}, of, inside.(whole.(i), c)}
      {:address, t, _} -> {:index, t, of, whole.(i)}
      {:texture, _, t} -> {:sample, {:vec, t, 4}, %{how: :fetch, texture: of, at: texel(of, i, env), level: {:const, :i32, 0}}}
      {:image, _, f} -> {:sample, {:vec, elem(Type.format(f), 1), 4}, %{how: :read, texture: of, at: texel(of, i, env)}}
      t -> fail(env, "#{Type.show(t)} has no items")
    end
  end

  # The place where a path starts, or nil when it is only a value.
  defp root({k, _, of, _}) when k in [:field, :index], do: if(match?({:address, _, _}, type(of)), do: :address, else: root(of))
  defp root({:global, _, g}), do: elem(g, 0)
  defp root(_), do: nil
  defp place(n, env) do
    case root(n) do
      r when r in [:address, :shared, :payload, :vertices, :primitives, :indices] -> n
      nil -> fail(env, "this is a value and not a place in memory. A place starts at an address, at shared memory, at a payload or at an output")
      _ -> fail(env, "the card can only read this place")
    end
  end

  defp update(t, of, fields, env) do
    # An address is the struct that it points to.
    of = with {:address, t, _} <- type(of), do: {:index, t, of, {:const, :u32, 0}}, else: (_ -> of)
    match?({:address, _, _}, type(of)) && fail(env, "the value before | is an address of an address. Write x[0] to go to the inner one")
    t = t || type(of)
    type(of) == t || fail(env, "the value before | is #{show(of)}, not #{Type.show(t)}")
    Enum.reduce(fields, {of, env}, fn {k, e}, {of, env} ->
      {v, env} = expr(e, env)
      step = field({:var, t, :any}, k, env)
      match?({:field, _, _, _}, step) || fail(env, "| changes one part of a vector at a time")
      {:field, ft, _, i} = step
      {{:update, t, of, [{:field, i}], fit(v, ft, env, "the field #{k}")}, env}
    end)
  end

  defp path({:field, _, of, i}, steps), do: path(of, [{:field, i} | steps])
  defp path({:index, _, of, i}, steps), do: path(of, [{:index, i} | steps])
  defp path(of, steps), do: {of, steps}

  # --- operators ---

  @bitwise [:&&&, :|||, :"^^^"]
  defp operator(op, {:const, a, x}, {:const, b, y}, env) when is_abstract(a) and is_abstract(b) do
    t = join(a, b)
    large = case op do :** -> is_integer(x) and is_integer(y) and abs(x) > 1 and (length(Integer.digits(x, 2)) - 1) * y > 1024; :<<< -> x != 0 and y > 1024; _ -> false end
    large && fail(env, "#{x} #{op} #{y} is too large")
    case op do
      op when op in [:+, :-, :*] -> {:const, t, apply(Kernel, op, [x, y])}
      :/ when y != 0 -> {:const, :float, x / y}
      :** -> v = x ** y; {:const, if(is_float(v), do: :float, else: :int), v}
      op when op in [:<, :<=, :>, :>=, :==, :!=] -> const(apply(Kernel, op, [x, y]))
      _ when t == :int and op != :/ and y >= 0 ->
        {:const, :int, apply(:erlang, %{&&&: :band, |||: :bor, "^^^": :bxor, <<<: :bsl, >>>: :bsr}[op], [x, y])}
      _ -> wrong(op, [{:const, a, x}, {:const, b, y}], env)
    end
  rescue
    ArithmeticError -> fail(env, "#{x} #{op} #{y} has no value")
  end
  defp operator(op, {:const, :bool, x}, {:const, :bool, y}, _) when op in [:==, :!=], do: const(apply(Kernel, op, [x, y]))
  # The card gives no value for the power of a number under 0, so a written whole power is a product.
  defp operator(:**, a, {:const, k, n} = b, env) when is_abstract(k) and trunc(n) == n do
    a = concrete(a, env)
    kind = Type.kind(type(a))
    if kind == :float or (k == :int and (n > 0 or (n == 0 and kind in [:signed, :unsigned]))) do
      {steps, a} = once(a, :power, env)
      {more, product} = product(a, abs(trunc(n)), env)
      block(steps ++ more, if(n < 0, do: operator(:/, const(1.0), product, env), else: product))
    else
      power(a, b, env)
    end
  end
  defp operator(:**, a, b, env), do: power(a, b, env)
  defp operator(:*, a, b, env) do
    case {type(a), type(b)} do
      {{:mat, t, k, r}, {:mat, t, c, k}} -> {:op, {:mat, t, c, r}, :mat_mat, [a, b]}
      {{:mat, t, c, r}, {:vec, t, c}} -> {:op, {:vec, t, r}, :mat_vec, [a, b]}
      {{:vec, t, r}, {:mat, t, c, r}} -> {:op, {:vec, t, c}, :vec_mat, [a, b]}
      {{:mat, t, _, _} = m, s} when is_number_type(s) or is_abstract(s) -> {:op, m, :mat_num, [a, fit(b, t, env)]}
      {s, {:mat, _, _, _}} when is_number_type(s) or is_abstract(s) -> operator(:*, b, a, env)
      _ -> arithmetic(:*, a, b, env)
    end
  end
  defp operator(op, a, b, env) when op in [:+, :-] do
    case {type(a), type(b)} do
      {{:mat, _, _, _} = m, m} -> {:op, m, op, [a, b]}
      _ -> arithmetic(op, a, b, env)
    end
  end
  defp operator(:/, a, b, env) do
    case {type(a), type(b)} do
      {{:mat, t, _, _}, _} -> operator(:*, a, {:op, t, :/, [{:const, t, 1.0}, fit(b, t, env)]}, env)
      _ ->
        [x, y] = balance([a, b], env, :/)
        Type.kind(type(x)) == :float || fail(env, "/ is for floats, not for #{show(x)}. Use div(a, b)")
        {:op, type(x), :/, [x, y]}
    end
  end
  defp operator(op, a, b, env) when op in [:<, :<=, :>, :>=] do
    [x, y] = balance([a, b], env, op)
    Type.kind(type(x)) in [:float, :signed, :unsigned] || wrong(op, [a, b], env)
    {:op, Type.with_part(type(x), :bool), op, [x, y]}
  end
  defp operator(op, a, b, env) when op in [:==, :!=] do
    [x, y] = balance([a, b], env, op)
    Type.kind(type(x)) in [:float, :signed, :unsigned, :bool] || wrong(op, [a, b], env)
    n = {:op, Type.with_part(type(x), :bool), op, [x, y]}
    if match?({:vec, _, _}, type(x)), do: {:op, :bool, if(op == :==, do: :all, else: :any), [n]}, else: n
  end
  defp operator(op, a, b, env) when op in @bitwise do
    [x, y] = balance([a, b], env, op)
    Type.kind(type(x)) in [:signed, :unsigned] || wrong(op, [a, b], env)
    {:op, type(x), op, [x, y]}
  end
  # The number of places can have another type. A written number is a `u32` when the number of places is one, as in `1 <<< level`.
  defp operator(op, a, b, env) when op in [:<<<, :>>>] do
    a = if match?({:const, :int, v} when v >= 0, a) and Type.part(type(b)) == :u32, do: fit(a, :u32, env), else: concrete(a, env)
    b = if is_abstract(type(b)), do: fit(b, Type.part(type(a)), env), else: b
    b = if match?({:vec, _, _}, type(a)) and is_number_type(type(b)), do: splat(b, elem(type(a), 2)), else: b
    whole = Type.kind(type(a)) in [:signed, :unsigned] and Type.kind(type(b)) in [:signed, :unsigned] and Type.with_part(type(a), :u32) == Type.with_part(type(b), :u32)
    whole || wrong(op, [a, b], env)
    with {:const, _, v} <- b, n = if(is_tuple(v), do: elem(v, 0), else: v), true <- n < 0 or n >= Type.bits(Type.part(type(a))) do
      fail(env, "#{op} by #{n} is too much for #{show(a)}")
    end
    {:op, type(a), op, [a, b]}
  end
  defp power(a, b, env) do
    [a, b] = balance([a, b], env, :**)
    Type.kind(type(a)) == :float || wrong(:**, [a, b], env)
    sized({:op, type(a), :pow, [a, b]}, env)
  end
  # A node that stands in more than one place runs one time: `{steps, node}`. A power needs a name, also for a written number.
  defp once({:const, _, _} = n, :matrix, _), do: {[], n}
  defp once({:var, _, _} = n, _, _), do: {[], n}
  defp once(n, _, env), do: with({id, _} <- next(env), do: {[{:bind, id, n}], {:var, type(n), id}})
  # The variable `a`, n times. A large n takes the square first: `{steps, node}`.
  defp product({_, t, _}, 0, env), do: {[], const(1) |> fit(Type.part(t), env) |> widen(t)}
  defp product(a, n, env) when n <= 16, do: {[], Enum.reduce(2..n//1, a, fn _, all -> operator(:*, all, a, env) end)}
  defp product({:var, _, id} = a, n, env) do
    square = operator(:*, a, a, env)
    {steps, half} = product({:var, type(square), {:power, id, 2}}, div(n, 2), env)
    {[{:bind, {:power, id, 2}, square} | steps], if(rem(n, 2) == 1, do: operator(:*, half, a, env), else: half)}
  end
  defp arithmetic(op, a, b, env) do
    [x, y] = balance([a, b], env, op)
    Type.kind(type(x)) in [:float, :signed, :unsigned] || wrong(op, [a, b], env)
    {:op, type(x), op, [x, y]}
  end

  defp wrong(name, nodes, env) do
    parts = nodes |> Enum.map(&Type.part(type(&1))) |> Enum.filter(&is_number_type/1) |> Enum.uniq()
    tip = if length(parts) > 1, do: ". Use #{Enum.map_join(parts, " or ", &"#{&1}(x)")}", else: ""
    fail(env, "#{name} does not take #{nodes |> Enum.map(&show/1) |> Enum.join(" and ")}#{tip}")
  end

  # Gives all arguments one type. A number beside a vector counts for each part.
  defp balance(args, env, name) do
    types = for n <- args, do: type(n)
    main = Enum.find(types, &match?({:vec, _, _}, &1)) || Enum.find(types, &(not is_abstract(&1))) || Enum.reduce(types, &join/2) |> settle(nil)
    part = Type.part(main)
    # A written number with a point beside whole numbers is an error of the operation, and not of a place.
    for n <- args do
      case type(n) do
        ^main -> n
        t when is_abstract(t) -> is_number_type(part) and (t == :int or Type.kind(part) == :float) || wrong(name, args, env); n |> fit(part, env) |> widen(main)
        ^part -> widen(n, main)
        _ -> wrong(name, args, env)
      end
    end
  end
  defp widen(n, {:vec, _, k}), do: splat(n, k)
  defp widen(n, _), do: n
  defp splat({:const, t, v}, k), do: {:const, {:vec, t, k}, Tuple.duplicate(v, k)}
  defp splat(n, k), do: {:op, {:vec, type(n), k}, :splat, [n]}

  # --- functions of the language ---

  defp call(name, args, env) do
    a = length(args)
    cond do
      is_map_key(@functions, {name, a}) ->
        {nodes, env} = Enum.map_reduce(args, env, &expr/2)
        for n <- nodes, type(n) == :none, do: fail(env, "an argument of #{name} has no value")
        {sized(rule(@functions[{name, a}], name, nodes, env), env), env}
      is_map_key(@values, name) and a == 0 ->
        {t, _, stages} = @values[name]
        env.stage in [nil | stages] || fail(env, "#{name}() is not in a #{env.stage} shader, only in: #{Enum.join(stages, ", ")}")
        {{:value, t, name}, env}
      @atomics[name] == a -> atomic(name, args, env)
      is_map_key(Type.casts(), name) ->
        {nodes, env} = Enum.map_reduce(args, env, &expr/2)
        {cast(Type.casts()[name], nodes, env), env}
      name in [:vec, :mat] ->
        # vec(f16, 3) alone is a type, so the values stand after it: vec(f16, 3).(x) is no Elixir that people write. `f16(v)` does it.
        fail(env, "write f16(vec3(...)) to make a vector of another number")
      {name, a} in @others -> other(name, args, env)
      true ->
        near = for({n, _} <- functions(), String.jaro_distance(to_string(n), to_string(name)) > 0.85, uniq: true, do: to_string(n))
        arity = for {^name, k} <- functions(), do: k
        final(env, "there is no function #{name}/#{a} for shaders#{cond do
          arity != [] -> ". #{name} takes #{Enum.join(arity, " or ")} arguments"
          near != [] -> ". Is it #{Enum.join(Enum.take(near, 3), " or ")}?"
          true -> ""
        end}")
    end
  end

  defp sized({:op, _, name, [x | _]} = n, env) when is_map_key(@sizes, name) do
    t = Type.part(type(x))
    Type.bits(t) in @sizes[name] || fail(env, "#{name} does not take #{show(x)}, only numbers of #{Enum.join(@sizes[name], " or ")} bits. Use #{%{float: :f32, signed: :i32, unsigned: :u32}[Type.kind(t)]}(x)")
    n
  end
  defp sized(n, _), do: n

  defp rule(kind, name, nodes, env) do
    wrong = fn -> wrong(name, nodes, env) end
    need = fn ok -> ok || wrong.() end
    kind_of = fn n -> Type.kind(type(n)) end
    vector? = fn n -> match?({:vec, _, _}, type(n)) end
    op = fn t, args -> {:op, t, name, args} end
    case kind do
      :float ->
        args = nodes |> Enum.map(fn {:const, :int, v} -> {:const, :float, elem(fit_const(:f64, v, env), 2)}; n -> n end) |> balance(env, name)
        need.(kind_of.(hd(args)) == :float)
        op.(type(hd(args)), args)
      :slope ->
        env.stage in [nil, :fragment] || fail(env, "#{name} is only in a fragment shader, because it compares pixels beside each other")
        rule(:float, name, nodes, env)
      k when k in [:number, :whole, :signed, :bits, :whole_or_bool] ->
        {base, rest} = if k == :bits, do: Enum.split(nodes, length(nodes) - 2), else: {nodes, []}
        args = balance(base, env, name)
        kinds = %{number: [:float, :signed, :unsigned], signed: [:float, :signed], whole_or_bool: [:signed, :unsigned, :bool]}
        need.(kind_of.(hd(args)) in Map.get(kinds, k, [:signed, :unsigned]))
        t = type(hd(args))
        op.(if(name in [:find_lsb, :find_msb], do: Type.with_part(t, :i32), else: t), args ++ for(n <- rest, do: fit(n, :u32, env, name)))
      :to_part ->
        case type(hd(nodes)) do
          {:array, _, n} when name == :length -> {:const, :int, n}
          _ -> args = balance(nodes, env, name); need.(kind_of.(hd(args)) == :float); need.(name != :dot or vector?.(hd(args))); op.(Type.part(type(hd(args))), args)
        end
      :vec3 -> args = balance(nodes, env, name); need.(match?({:vec, p, 3} when p in [:f32, :f16, :f64], type(hd(args)))); op.(type(hd(args)), args)
      :vector -> args = balance(nodes, env, name); need.(kind_of.(hd(args)) == :float); op.(type(hd(args)), args)
      :refract ->
        [a, b, ratio] = nodes
        args = balance([a, b], env, name)
        need.(kind_of.(hd(args)) == :float)
        op.(type(hd(args)), args ++ [fit(ratio, Type.part(type(hd(args))), env, name)])
      :transpose -> with({:mat, t, c, r} <- type(hd(nodes)), do: op.({:mat, t, r, c}, nodes), else: (_ -> wrong.()))
      :determinant -> need.(match?({:mat, _, n, n}, type(hd(nodes)))); op.(Type.part(type(hd(nodes))), nodes)
      :inverse -> need.(match?({:mat, _, n, n}, type(hd(nodes)))); op.(type(hd(nodes)), nodes)
      :outer -> [a, b] = nodes; need.(match?({{:vec, t, _}, {:vec, t, _}} when t in [:f32, :f16, :f64], {type(a), type(b)})); op.({:mat, Type.part(type(a)), elem(type(b), 2), elem(type(a), 2)}, nodes)
      :bools -> need.(match?({:vec, :bool, _}, type(hd(nodes)))); op.(:bool, nodes)
      :equal -> args = balance(nodes, env, name); need.(vector?.(hd(args))); {:op, Type.with_part(type(hd(args)), :bool), :==, args}
      :select ->
        [c, a, b] = nodes
        case type(c) do
          # Two written numbers wait for their type, as in an if.
          :bool -> t = join(type(a), type(b)); [a, b] = if(is_abstract(t), do: [a, b], else: same([a, b], env, "the values of select")); op.(if(is_abstract(t), do: t, else: type(a)), [c, a, b])
          {:vec, :bool, k} ->
            [a, b] = balance([a, b], env, name)
            [a, b] = if vector?.(a), do: [a, b], else: [splat(a, k), splat(b, k)]
            need.(match?({:vec, _, ^k}, type(a)))
            op.(type(a), [c, a, b])
          _ -> wrong.()
        end
      :test -> args = balance(nodes, env, name); need.(kind_of.(hd(args)) == :float); op.(Type.with_part(type(hd(args)), :bool), args)
      :modf -> args = balance(nodes, env, name); need.(kind_of.(hd(args)) == :float); t = type(hd(args)); op.({:tuple, [t, t]}, args)
      :frexp -> args = balance(nodes, env, name); need.(kind_of.(hd(args)) == :float); t = type(hd(args)); op.({:tuple, [t, Type.with_part(t, :i32)]}, args)
      :ldexp -> [a, b] = nodes; a = concrete(a, env); need.(kind_of.(a) == :float); t = Type.with_part(type(a), :i32); b = if(is_abstract(type(b)), do: b |> fit(:i32, env) |> widen(t), else: fit(b, t, env, name)); op.(type(a), [a, b])
      :wide -> [a, b] = balance(nodes, env, name); need.(kind_of.(a) == :unsigned); op.({:tuple, [type(a), type(a)]}, [a, b])
      {:pack, n} -> op.(:u32, [fit(hd(nodes), {:vec, :f32, n}, env, name)])
      {:unpack, n} -> op.({:vec, :f32, n}, [fit(hd(nodes), :u32, env, name)])
      {:does, stages} -> stages == :all or env.stage in [nil | stages] || fail(env, "#{name}() is not in a #{env.stage} shader"); op.(:none, [])
      :mesh_size -> env.stage in [nil, :mesh] || fail(env, "mesh_size is only in a mesh shader"); op.(:none, for(n <- nodes, do: fit(n, :u32, env, name)))
      :report -> env.stage in [nil, :intersection] || fail(env, "report_hit is only in an intersection shader"); [t, k, a] = nodes; op.(:bool, [fit(t, :f32, env, name), fit(k, :u32, env, name), concrete(a, env)])
      :vote -> op.(:bool, [bool(hd(nodes), env, "the argument of #{name}")])
      :vote_equal -> op.(:bool, [group(hd(nodes), wrong, env)])
      :elect -> op.(:bool, [])
      :group -> n = group(hd(nodes), wrong, env); op.(type(n), [n])
      :pick -> [n, i] = nodes; n = group(n, wrong, env); op.(type(n), [n, fit(i, :u32, env, name)])
      :ballot -> op.({:vec, :u32, 4}, [bool(hd(nodes), env, "the argument of #{name}")])
      :ballot_count -> op.(:u32, [fit(hd(nodes), {:vec, :u32, 4}, env, name)])
    end
  end
  defp group(n, wrong, env), do: with(n <- concrete(n, env), do: if(Type.kind(type(n)) in [:float, :signed, :unsigned, :bool], do: n, else: wrong.()))

  # f32(x), uvec2(v), vec4(v, 1.0), mat3(a, b, c)
  defp cast({:mat, p, c, r} = t, nodes, env) do
    types = Enum.map(nodes, &type/1)
    cond do
      length(nodes) == 1 and Type.kind(hd(types)) in [:float, :int] and not match?({:vec, _, _}, hd(types)) ->
        {steps, x} = once(convert(hd(nodes), p, env), :matrix, env)
        zero = {:const, p, 0.0}
        block(steps, make(t, for(i <- 0..(c - 1), do: make({:vec, p, r}, for(j <- 0..(r - 1), do: if(i == j, do: x, else: zero))))))
      match?([{:mat, _, c2, r2}] when c2 >= c and r2 >= r, types) ->
        {steps, m} = once(hd(nodes), :matrix, env)
        {:mat, q, _, r2} = hd(types)
        block(steps, make(t, for(i <- 0..(c - 1), do: cast({:vec, p, r}, [{:swizzle, {:vec, q, r}, {:index, {:vec, q, r2}, m, {:const, :u32, i}}, Enum.to_list(0..(r - 1))}], env))))
      types == List.duplicate({:vec, p, r}, c) -> make(t, nodes)
      length(nodes) == c * r -> make(t, nodes |> Enum.chunk_every(r) |> Enum.map(&cast({:vec, p, r}, &1, env)))
      true -> fail(env, "#{Type.show(t)} takes #{c} columns of #{Type.show({:vec, p, r})}, #{c * r} numbers, one number or a larger matrix, not #{Enum.map_join(nodes, ", ", &show/1)}")
    end
  end
  defp cast({:vec, p, n} = t, nodes, env) do
    counts = for x <- nodes, do: (case type(x) do {:vec, _, k} -> k; s when is_number_type(s) or is_abstract(s) or s == :bool -> 1; _ -> fail(env, "#{Type.show(t)} does not take #{show(x)}") end)
    cond do
      counts == [1] -> splat(convert(hd(nodes), p, env), n)
      counts == [n] -> convert(hd(nodes), t, env)
      Enum.sum(counts) == n -> make(t, for(x <- nodes, do: convert(x, Type.with_part(type(x), p), env)))
      true -> fail(env, "#{Type.show(t)} takes #{n} numbers, not #{Enum.sum(counts)} (#{Enum.map_join(nodes, ", ", &show/1)})")
    end
  end
  defp cast(t, [n], env) do
    case type(n) do
      {:vec, _, k} -> convert(n, {:vec, t, k}, env)
      s when is_number_type(s) or is_abstract(s) or s == :bool -> convert(n, t, env)
      {:address, _, _} when t == :u64 -> {:bitcast, t, n}
      s -> fail(env, "#{Type.show(t)} does not take #{Type.show(s)}")
    end
  end
  defp cast(t, nodes, env), do: fail(env, "#{Type.show(t)} takes one value, not #{length(nodes)}")
  defp convert(n, t, env) do
    case {n, type(n)} do
      {_, ^t} -> n
      {{:const, a, v}, _} when is_abstract(a) and is_number_type(t) -> if Type.kind(t) == :float, do: fit(n, t, env), else: {:const, t, Type.norm(t, trunc(v))}
      {_, a} when is_abstract(a) -> convert(concrete(n, env), t, env)
      _ -> Type.kind(t) == :bool && fail(env, "write x != 0 to make a bool"); {:cast, t, n}
    end
  end

  # A value of its parts, which is a constant when all parts are.
  defp make(t, parts) do
    if parts != [] and Enum.all?(parts, &match?({:const, a, _} when not is_abstract(a), &1)) do
      values = for {:const, _, v} <- parts, do: v
      {:const, t, case t do
        {:array, _, _} -> values
        {:struct, m} -> struct!(m, Enum.zip(for({k, _, _} <- Type.fields(t), do: k), values))
        {:vec, _, _} -> parts |> Enum.flat_map(fn {_, {:vec, _, _}, v} -> Tuple.to_list(v); {_, _, v} -> [v] end) |> List.to_tuple()
        _ -> List.to_tuple(values)
      end}
    else
      {:make, t, parts}
    end
  end

  # --- memory, images and rays ---

  defp atomic(name, [place | args], env) do
    {place, env} = expr(place, env)
    t = type(place)
    image = match?({:sample, _, %{how: :read}}, place)
    t = if image, do: Type.part(t), else: t
    with {:sample, _, %{how: :read, texture: of}} <- place, {:image, _, f} when f not in [:r32ui, :r32i, :r32f] <- type(of) do
      fail(env, "#{name} needs an image with the format r32ui, r32i or r32f, not #{show(of)}")
    end
    image or place(place, env)
    image or root(place) in [:address, :shared] || fail(env, "#{name} needs a place at an address or in shared memory")
    t in [:u32, :i32, :u64, :i64] or (t in [:f32, :f64] and name in [:atomic_load, :atomic_store, :atomic_exchange, :atomic_add]) || fail(env, "#{name} does not take #{Type.show(t)}")
    {args, env} = Enum.map_reduce(args, env, fn e, env -> with({n, env} <- expr(e, env), do: {fit(n, t, env, "the value of #{name}"), env}) end)
    {{:atomic, if(name == :atomic_store, do: :none, else: t), name, place, args}, env}
  end

  @shape %{"1d": 1, "2d": 2, "3d": 3, cube: 3, "2d_array": 3, cube_array: 4, "2d_ms": 2}
  @ray_options [from: {:vec, :f32, 3}, toward: {:vec, :f32, 3}, min: :f32, max: :f32, flags: :u32, mask: :u32]
  @trace_options [hit: :u32, stride: :u32, miss: :u32]
  defp other(:pi, [], env), do: {{:const, :float, :math.pi()}, env}
  defp other(:bitcast, [x, t], env) do
    {n, env} = expr(x, env)
    n = concrete(n, env)
    t = Type.parse(t, env)
    t = if match?({:vec, _, _}, type(n)) and is_number_type(t), do: Type.with_part(type(n), t), else: t
    number = fn t -> is_number_type(Type.part(t)) and not match?({:mat, _, _, _}, t) end
    number.(t) and number.(type(n)) and Type.size(t) == Type.size(type(n)) || fail(env, "bitcast cannot change #{show(n)} to #{Type.show(t)}")
    {if(type(n) == t, do: n, else: {:bitcast, t, n}), env}
  end
  defp other(:address, [t, x | mark], env) do
    {n, env} = expr(x, env)
    type(n) in [:u64, {:vec, :u32, 2}] || fail(env, "address(type, x) takes a u64 or a uvec2, not #{show(n)}")
    {{:bitcast, Type.parse({:address, [], [t | mark]}, env), n}, env}
  end
  defp other(:store, [place, value], env) do
    {p, env} = expr(place, env)
    outputs?(p) && fail(env, @one_by_one)
    {v, env} = expr(value, env)
    case p do
      {:sample, t, %{how: :read} = s} -> {{:sample, :none, %{s | how: :write} |> Map.put(:value, fit(v, t, env, "the image"))}, env}
      _ -> {{:store, :none, place(p, env), fit(v, type(p), env, "this place")}, env}
    end
  end
  defp other(:put_in, [place, value], env) do
    {p, env} = expr(place, env)
    {v, env} = expr(value, env)
    {of, steps} = path(p, [])
    (steps == [] or root(p) == :address) && fail(env, "put_in changes a value: put_in(list[i], x) or put_in(struct.field, x). For memory use store")
    {{:update, type(of), of, steps, fit(v, type(p), env, "this place")}, env}
  end

  defp other(how, args, env) when how in [:sample, :gather], do: other_sample(how, args, env)
  defp other(:load, [texture, at | rest], env) do
    {[t, at], env} = Enum.map_reduce([texture, at], env, &expr/2)
    {options, env} = given(List.first(rest, []), [:level, :sample], env)
    options = for {k, n} <- options, into: %{}, do: {k, fit(n, :i32, env, "#{k}:")}
    case index(t, at, env) do
      {:sample, type, %{how: :fetch} = s} ->
        many = elem(type(t), 1) == :"2d_ms"
        many == is_map_key(options, :sample) || fail(env, if(many, do: "a texture2d_ms needs sample:", else: "sample: is only for a texture2d_ms"))
        {{:sample, type, if(many, do: Map.delete(s, :level), else: s) |> Map.merge(options)}, env}
      {:sample, _, _} = n when options == %{} -> {n, env}
      _ -> fail(env, "load takes a texture or an image, not #{show(t)}")
    end
  end
  defp other(:size, [t | rest], env) do
    {t, env} = expr(t, env)
    match?({k, _, _} when k in [:texture, :image], type(t)) || fail(env, "size takes a texture or an image, not #{show(t)}")
    {level, env} = case rest do
      [] -> {{:const, :i32, 0}, env}
      [l] -> {l, env} = expr(l, env); {fit(l, :i32, env, "the level"), env}
    end
    n = %{@shape | cube: 2, cube_array: 3}[elem(type(t), 1)]
    {{:sample, if(n == 1, do: :u32, else: {:vec, :u32, n}), %{how: :size, texture: t, level: level}}, env}
  end
  defp other(:levels, [t], env) do
    {t, env} = expr(t, env)
    {{:sample, :u32, %{how: :levels, texture: texture(t, env)}}, env}
  end

  defp other(:trace, [scene, payload, options], env) do
    env.stage in [nil, :raygen, :closest_hit, :miss] || fail(env, "trace is not in a #{env.stage} shader. Each stage has ray_query")
    {scene, env} = scene(scene, env)
    {payload, env} = expr(payload, env)
    payload = concrete(payload, env)
    {ray, env} = ray(options, @ray_options ++ @trace_options, env)
    {{:trace, type(payload), Map.merge(ray, %{scene: scene, payload: payload})}, env}
  end
  defp other(:trace, _, env), do: fail(env, "trace takes a scene, the payload and the ray: trace(scene, payload, from: a, toward: b)")
  defp other(:call, [i, data], env) do
    env.stage in [nil, :raygen, :closest_hit, :miss, :callable] || fail(env, "call is not in a #{env.stage} shader")
    {[i, data], env} = Enum.map_reduce([i, data], env, &expr/2)
    data = concrete(data, env)
    {{:trace, type(data), %{call: fit(i, :u32, env, "the number of the shader"), payload: data}}, env}
  end
  defp other(:ray_query, [scene, options], env) do
    {scene, env} = scene(scene, env)
    options?(options, Keyword.keys(@ray_options) ++ [:accept], env)
    {accept, options} = Keyword.pop(options, :accept)
    {ray, env} = ray(options, @ray_options, env)
    hit = {:struct, Vole.Shader.Hit}
    {accept, env} = case accept do
      nil -> {nil, env}
      {:fn, _, [{:->, _, [[p], body]}]} ->
        {id, env} = next(env)
        outer = env.vars
        {c, env} = pattern(p, {:var, hit, id}, env)
        c == true || fail(env, "the pattern of accept: takes each value. Test it after the ->")
        {n, env} = inside(body, env)
        {{id, bool(n, env, "the result of accept:")}, %{env | vars: outer}}
      _ -> fail(env, "accept: is a function: fn hit -> hit.distance > 1.0 end")
    end
    {{:query, hit, Map.merge(ray, %{scene: scene, accept: accept})}, env}
  end
  defp other(:ray_query, _, env), do: fail(env, "ray_query takes a scene and the ray: ray_query(scene, from: a, toward: b)")
  defp other(:emit_mesh, args, env) do
    env.stage in [nil, :task] || fail(env, "emit_mesh is only in a task shader")
    {args, env} = Enum.map_reduce(args, env, fn e, env -> with({n, env} <- expr(e, env), do: {fit(n, :u32, env, "emit_mesh"), env}) end)
    {{:end, :none, {:emit_mesh, args}}, env}
  end
  defp other(name, [], env) when name in [:ignore_hit, :accept_hit], do: (env.stage in [nil, :any_hit] || fail(env, "#{name}() is only in an any_hit shader"); {{:end, :none, {name, []}}, env})

  defp texel(of, i, env) do
    n = @shape[elem(type(of), 1)]
    elem(type(of), 1) in [:cube, :cube_array] && fail(env, "a cube has no texels by place. Use sample")
    want = if n == 1, do: [:i32, :u32], else: [{:vec, :i32, n}, {:vec, :u32, n}]
    i = concrete(i, env)
    type(i) in want || fail(env, "the place in a #{show(of)} is #{Enum.map_join(want, " or ", &Type.show/1)}, not #{show(i)}")
    i
  end
  defp texture(n, env), do: if(match?({:texture, _, _}, type(n)), do: n, else: fail(env, "this needs a texture, not #{show(n)}"))
  defp options?(options, allowed, env), do: Keyword.keyword?(options) || final(env, "the last argument is a list of options: #{Enum.map_join(allowed, ", ", &"#{&1}:")}")
  defp given(options, allowed, env) do
    options?(options, allowed, env)
    Enum.map_reduce(options, env, fn {k, e}, env ->
      k in allowed || final(env, "there is no option #{k}: here, only #{Enum.map_join(allowed, ", ", &"#{&1}:")}")
      {n, env} = expr(e, env)
      {{k, n}, env}
    end)
  end

  defp other_sample(how, [texture, sampler, at | rest], env) do
    {[t, s, at], env} = Enum.map_reduce([texture, sampler, at], env, &expr/2)
    t = texture(t, env)
    type(s) == :sampler || fail(env, "the second argument is a sampler, not #{show(s)}")
    {:texture, shape, number} = type(t)
    shape == :"2d_ms" && fail(env, "a texture with samples has no filter. Use load(texture, xy, sample: i)")
    n = @shape[shape]
    flat = n - if(shape in [:"2d_array", :cube_array], do: 1, else: 0)
    vector = fn k, p -> if k == 1, do: p, else: {:vec, p, k} end
    at = fit(at, vector.(n, :f32), env, "the place in a #{show(t)}")
    allowed = if how == :sample, do: [:level, :bias, :grad, :offset, :compare], else: [:component, :offset, :compare]
    {options, env} = given(List.first(rest, []), allowed, env)
    options = Map.new(options, fn
      {k, n} when k in [:level, :bias, :compare] -> {k, fit(n, :f32, env, "#{k}:")}
      {:grad, n} -> v = vector.(flat, :f32); {:grad, fit(n, {:tuple, [v, v]}, env, "grad:")}
      {:offset, n} -> n = fit(n, vector.(flat, :i32), env, "offset:"); match?({:const, _, _}, n) || fail(env, "offset: is a written number"); {:offset, n}
      {:component, n} -> n = fit(n, :u32, env, "component:"); match?({:const, _, v} when v in 0..3, n) || fail(env, "component: is 0, 1, 2 or 3"); {:component, n}
    end)
    Enum.count([:level, :bias, :grad], &is_map_key(options, &1)) > 1 && fail(env, "level:, bias: and grad: do not go together")
    fragment = env.stage in [nil, :fragment]
    is_map_key(options, :bias) and not fragment && fail(env, "bias: is only in a fragment shader")
    # Outside of a fragment shader there are no pixels beside each other, so there is no level to find.
    options = if how == :sample and not fragment and not is_map_key(options, :grad), do: Map.put_new(options, :level, {:const, :f32, 0.0}), else: options
    result = if how == :sample and is_map_key(options, :compare), do: :f32, else: {:vec, number, 4}
    {{:sample, result, Map.merge(options, %{how: how, texture: t, sampler: s, at: at})}, env}
  end
  defp ray(options, types, env) do
    {given, env} = given(options, Keyword.keys(types), env)
    for k <- [:from, :toward], not Keyword.has_key?(given, k), do: fail(env, "a ray needs #{k}:")
    defaults = [min: {:const, :f32, 0.0}, max: {:const, :f32, Type.norm(:f32, 1.0e30)}, flags: {:const, :u32, 0}, mask: {:const, :u32, 0xFF}, hit: {:const, :u32, 0}, stride: {:const, :u32, 0}, miss: {:const, :u32, 0}]
    {Map.new(types, fn {k, t} -> {k, fit(given[k] || defaults[k], t, env, "#{k}:")} end), env}
  end
  defp scene(e, env) do
    {n, env} = expr(e, env)
    type(n) == :scene || fail(env, "the first argument is a scene, not #{show(n)}")
    {n, env}
  end
end
