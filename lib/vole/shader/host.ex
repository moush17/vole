defmodule Vole.Shader.Host do
  @moduledoc false
  # Runs a typed program (`Vole.Shader.Check`) in Elixir. It is for tests, and it does not try to be fast.
  #
  # - Each operation rounds to the bits of its type, and whole numbers wrap, as on the card. `sin` and its sisters are nearer to the true value than a card must be.
  # - What Vulkan does not define raises here: a division by 0, a shift by too many places, an index outside of an array, a float that does not fit in a whole number.
  #   The BEAM has no infinity and no NaN, so an operation that gives one raises too.
  # - One run is one invocation, alone in its group and in its subgroup. `barrier()` raises when the group has more members.
  # - Images, slopes, rays and the stages mesh, task and rays need the card.
  #
  # Memory is a set of binaries in the process. The upper 32 bits of an address say which one, and the lower 32 bits are the place in it.
  import Bitwise
  alias Vole.Shader.{Check, Type}

  @doc "Runs a function of `defgpu` with values of Elixir."
  def call(module, name, args) do
    own = module.__shader__(:functions)
    d = own[{name, length(args)}]
    {types, args} = [Check.some_types(d), args] |> Enum.zip_with(fn [t, v] ->
      t = t || Type.of(v) || raise(ArgumentError, "a shader cannot have the value #{inspect(v, limit: 5)}")
      {t, Type.norm(t, v)}
    end) |> Enum.unzip()
    p = Check.function(d, own, types, false)
    vars = for {v, i} <- Enum.with_index(args), into: %{}, do: {{:arg, i}, v}
    start(p.call, %{functions: p.functions, vars: vars, globals: %{}, values: %{}, size: 1})
  end

  @doc "Runs one invocation of a shader. See `Vole.Shader.run/4`."
  def run(p, args, values) do
    p.stage in [:vertex, :fragment, :compute] || raise(ArgumentError, "Elixir runs vertex, fragment and compute shaders. A #{p.stage} shader needs the card")
    Vole.Options.proper!(args, "the arguments of a shader are a list")
    length(args) == length(p.params) || raise(ArgumentError, "#{p.name} has #{length(p.params)} parameters, not #{length(args)}")
    globals = for {n, v} <- Enum.zip(p.params, args), into: %{} do
      case n do
        {:special, t, id, first} -> {{:special, id}, if(v == nil, do: first, else: Type.norm(t, v))}
        {:global, t, {:shared, _} = what} -> Process.put({__MODULE__, what}, if(v == nil, do: Type.zero(t), else: Type.norm(t, v))); {what, :cell}
        {:global, t, what} -> {what, Type.norm(t, v)}
      end
    end
    size = for x <- p.options.size || [1], do: (case x do {:special, _, id, _} -> globals[{:special, id}]; n -> n end)
    start(p.body, %{functions: p.functions, vars: %{}, globals: globals, values: values |> Vole.Options.list!(:vertex_index) |> Map.new() |> group(size), size: Enum.product(size)})
  end
  # The place in the group follows from the place in the whole.
  defp group(%{global_id: id} = values, [_, _, _] = size) do
    [x, y, z] = local = Enum.zip_with(Tuple.to_list(id), size, &rem/2)
    [w, h, _] = size
    Map.merge(%{local_id: List.to_tuple(local), group_id: Tuple.to_list(id) |> Enum.zip_with(size, &div/2) |> List.to_tuple(), local_index: x + w * (y + h * z)}, values)
  end
  defp group(values, _), do: values
  defp start(n, e) do
    ev(n, e)
  catch
    :discard -> :discard
  end

  # --- memory ---

  @doc "Puts bytes in the memory of this process and gives their address."
  def memory(bytes) when is_binary(bytes) do
    id = Process.get({__MODULE__, :last}, 0) + 1
    Process.put({__MODULE__, :last}, id)
    Process.put({__MODULE__, id}, bytes)
    id <<< 32
  end
  @doc "The bytes at an address."
  def memory(address, size), do: address |> bytes(size) |> binary_part(address &&& 0xFFFFFFFF, size)
  defp bytes(address, size) do
    all = Process.get({__MODULE__, address >>> 32}) || raise(ArgumentError, "there is no memory at the address #{address}. Vole.Shader.memory(bytes) gives one")
    (address &&& 0xFFFFFFFF) + size <= byte_size(all) || raise(ArgumentError, "a shader goes past the end of a buffer: #{size} bytes at #{address &&& 0xFFFFFFFF} of #{byte_size(all)}")
    all
  end
  defp load(address, t) do
    bytes = memory(address, Type.size(t))
    try do Type.unpack(t, bytes) rescue MatchError -> none("the #{Type.show(t)} in memory") end
  end
  # shortcut: each write copies the whole buffer, so a test with a large buffer and many writes needs small parts here.
  defp write(address, t, v) do
    new = Type.pack(t, v)
    {at, size} = {address &&& 0xFFFFFFFF, byte_size(new)}
    <<before::binary-size(^at), _::binary-size(^size), rest::binary>> = bytes(address, size)
    Process.put({__MODULE__, address >>> 32}, <<before::binary, new::binary, rest::binary>>)
    nil
  end

  # Where a path leads: `{:address, a}`, `{:cell, what, steps}` in memory of the group, or `{:is, value}`.
  defp place({:field, _, of, i}, e) do
    case place(of, e) do
      {:address, a} -> {:address, a + part_at(type(of), i)}
      {:cell, what, steps} -> {:cell, what, steps ++ [i]}
      {:is, v} -> {:is, get(v, i)}
    end
  end
  defp place({:index, t, of, i}, e) do
    if match?({:address, _, _}, type(of)) do
      {:address, ev(of, e) + ev(i, e) * Type.size(t)}
    else
      at = place(of, e)
      i = ev(i, e)
      case at do
        {:address, a} -> {:address, a + inside(i, count(type(of)), Type.show(type(of))) * Type.size(t)}
        {:cell, what, steps} -> {:cell, what, steps ++ [i]}
        {:is, v} -> {:is, get(v, i)}
      end
    end
  end
  defp place({:global, _, what}, e), do: with(:cell <- e.globals[what], do: {:cell, what, []}, else: (v -> {:is, v}))
  defp place(n, e), do: {:is, ev(n, e)}
  defp part_at({:struct, _} = t, i), do: t |> Type.fields() |> Type.offsets() |> elem(0) |> Enum.at(i)
  defp part_at({:vec, t, _}, i), do: i * Type.size(t)
  defp read({:address, a}, t), do: load(a, t)
  defp read({:cell, what, steps}, _), do: Enum.reduce(steps, Process.get({__MODULE__, what}), &get(&2, &1))
  defp read({:is, v}, _), do: v
  defp store({:address, a}, t, v), do: write(a, t, v)
  defp store({:cell, what, steps}, _, v), do: (Process.put({__MODULE__, what}, put(Process.get({__MODULE__, what}), steps, v)); nil)

  # The parts of a value by number.
  defp get(%m{} = v, i), do: Map.fetch!(v, name(m, i))
  defp get(v, i) when is_tuple(v), do: elem(v, inside(i, tuple_size(v), v))
  defp get(v, i), do: Enum.at(v, inside(i, length(v), v))
  defp inside(i, n, of), do: if(i in 0..(n - 1), do: i, else: raise(ArgumentError, "there is no item #{inspect(i, limit: 5)} in #{if(is_binary(of), do: of, else: inspect(of, limit: 5))}"))
  defp count({:array, _, n}), do: n
  defp count({:vec, _, n}), do: n
  defp count({:mat, _, c, _}), do: c
  defp put(_, [], new), do: new
  defp put(v, [i | rest], new) do
    x = put(get(v, i), rest, new)
    case v do
      %m{} -> Map.put(v, name(m, i), x)
      _ when is_tuple(v) -> put_elem(v, i, x)
      _ -> List.replace_at(v, i, x)
    end
  end
  defp name(m, i), do: {:struct, m} |> Type.fields() |> Enum.at(i) |> elem(0)

  # --- expressions ---

  defp type(n), do: elem(n, 1)
  defp all(nodes, e), do: Enum.map(nodes, &ev(&1, e))
  defp hold(e, id, v), do: %{e | vars: Map.put(e.vars, id, v)}

  defp ev({:const, _, v}, _), do: v
  defp ev({:var, _, id}, e), do: Map.fetch!(e.vars, id)
  defp ev({:special, _, id, _}, e), do: Map.fetch!(e.globals, {:special, id})
  defp ev({:value, _, name}, e) do
    with :error <- Map.fetch(e.values, name), :error <- Map.fetch(%{subgroup_size: 1, subgroup_index: 0}, name) do
      raise ArgumentError, "Elixir does not know #{name}(). Give it to Vole.Shader.run/4, for example #{name}: #{inspect(Type.zero(elem(Check.values()[name], 0)))}"
    else
      {:ok, v} -> v
    end
  end
  defp ev({k, t, _, _} = n, e) when k in [:field, :index], do: n |> place(e) |> read(t)
  defp ev({:global, t, _} = n, e), do: n |> place(e) |> read(t)
  defp ev({:make, :none, _}, _), do: nil
  defp ev({:make, t, parts}, e) do
    values = all(parts, e)
    case t do
      {:array, _, _} -> values
      {:struct, m} -> struct!(m, Enum.zip(for({k, _, _} <- Type.fields(t), do: k), values))
      # A vector can have vectors as parts.
      {:vec, _, _} -> values |> Enum.flat_map(&if(is_tuple(&1), do: Tuple.to_list(&1), else: [&1])) |> List.to_tuple()
      _ -> List.to_tuple(values)
    end
  end
  defp ev({:swizzle, _, of, parts}, e), do: with(v <- ev(of, e), do: parts |> Enum.map(&elem(v, &1)) |> List.to_tuple())
  defp ev({:update, _, of, steps, v}, e) do
    whole = ev(of, e)
    put(whole, for({k, i} <- steps, do: if(k == :field, do: i, else: ev(i, e))), ev(v, e))
  end
  defp ev({:block, _, steps, last}, e) do
    ev(last, Enum.reduce(steps, e, fn {:bind, id, n}, e -> hold(e, id, ev(n, e)); {:do, n}, e -> ev(n, e); e end))
  end
  defp ev({:if, _, c, a, b}, e), do: if(ev(c, e), do: ev(a, e), else: ev(b, e))
  defp ev({:switch, _, x, list, other}, e) do
    x = ev(x, e)
    ev(Enum.find_value(list, other, fn {numbers, n} -> x in numbers && n end), e)
  end
  defp ev({:call, _, key, args}, e) do
    f = e.functions[key]
    ev(f.body, %{e | vars: Map.new(Enum.zip_with(f.params, all(args, e), fn {id, _}, v -> {id, v} end))})
  end
  defp ev({:loop, _, i, range, state, body, stop}, e) do
    {id, first} = with {id, n} <- state, do: {id, ev(n, e)}, else: (nil -> {nil, nil})
    Enum.reduce_while(range(range, e), first, fn n, now ->
      e = hold(e, i, n)
      case ev(body, if(id == nil, do: e, else: hold(e, id, now))) do
        {true, v} when stop -> {:halt, v}
        {false, v} when stop -> {:cont, v}
        v -> {:cont, if(id == nil, do: nil, else: v)}
      end
    end)
  end
  defp ev({:collect, _, i, range, body}, e), do: for(n <- range(range, e), do: ev(body, hold(e, i, n)))
  defp ev({:store, _, place, v}, e), do: with(at <- place(place, e), do: store(at, type(v), ev(v, e)))
  defp ev({:bitcast, t, x}, e) do
    v = ev(x, e)
    try do Type.unpack(t, Type.pack(type(x), v)) rescue MatchError -> none("bitcast(#{inspect(v)}, #{Type.show(t)})") end
  end
  defp ev({:cast, t, x}, e), do: with(v <- ev(x, e), do: each([v], &cast(Type.part(t), &1)))
  defp ev({:atomic, t, name, place, args}, e) do
    match?({:sample, _, _}, place) && card(name)
    at = place(place, e)
    t = if t == :none, do: type(place), else: t
    args = all(args, e)
    old = read(at, t)
    new = case {name, args} do
      {:atomic_load, []} -> old
      {n, [v]} when n in [:atomic_store, :atomic_exchange] -> v
      {:atomic_compare, [right, v]} -> if old == right, do: v, else: old
      {n, [v]} -> op(%{atomic_add: :+, atomic_sub: :-, atomic_min: :min, atomic_max: :max, atomic_and: :&&&, atomic_or: :|||, atomic_xor: :"^^^"}[n], t, t, [old, v])
    end
    store(at, t, new)
    if name != :atomic_store, do: old
  end
  defp ev({:op, _, :discard, []}, _), do: throw(:discard)
  defp ev({:op, _, :barrier, []}, e), do: if(e.size > 1, do: raise(ArgumentError, "barrier() waits for the other members of the group, and Elixir runs only one. Use size: 1, or the card"))
  defp ev({:op, _, name, []}, _) when name in [:memory_barrier, :subgroup_barrier], do: nil
  defp ev({:op, _, :subgroup_elect, []}, _), do: true
  defp ev({:op, t, name, args}, e) do
    values = all(args, e)
    try do
      op(name, t, type(hd(args)), values)
    rescue
      ArithmeticError -> none("#{name}(#{Enum.map_join(values, ", ", &inspect/1)})")
    end
  end
  defp ev({:sample, _, %{how: how}}, _), do: card("#{how} of an image")
  defp ev({:trace, _, _}, _), do: card("trace")
  defp ev({:query, _, _}, _), do: card("ray_query")
  defp ev({:end, _, {name, _}}, _), do: card(name)

  defp card(name), do: raise(ArgumentError, "#{name} needs the card. Elixir cannot run it")
  defp none(what), do: raise(ArithmeticError, "no value: #{what}. Vulkan does not define it, or it is infinity or NaN, which the BEAM does not have")

  defp range({from, to, step, how}, e), do: with([a, b] <- all([from, to], e), do: a..if(how == :below, do: b - 1, else: b)//step)

  # Runs `f` for each part of vectors, or for the numbers.
  defp each([v | _] = list, f) when is_tuple(v), do: list |> Enum.map(&Tuple.to_list/1) |> Enum.zip_with(&one(f, &1)) |> List.to_tuple()
  defp each(list, f), do: one(f, list)
  defp one(f, [a]), do: f.(a)
  defp one(f, [a, b]), do: f.(a, b)
  defp one(f, [a, b, c]), do: f.(a, b, c)

  defp cast(t, v) when is_boolean(v), do: if(Type.kind(t) == :float, do: if(v, do: 1.0, else: 0.0), else: if(v, do: 1, else: 0))
  defp cast(t, v) when is_float(v) do
    if Type.kind(t) == :float do
      norm(t, v)
    else
      n = trunc(v)
      if Type.norm(t, n) == n, do: n, else: none("#{t}(#{v})")
    end
  end
  defp cast(t, v), do: norm(t, v)

  # The largest numbers that do not become infinity: half a step past the last one.
  @most %{f16: 65520.0, f32: 3.4028235677973366e38}
  defp norm(t, v) do
    is_float(v) and is_map_key(@most, t) and abs(v) >= @most[t] && raise(ArithmeticError)
    Type.norm(t, v)
  end

  # --- operators and functions: the name, the type of the result, the type of the first argument, and the values ---

  @floats %{sin: :sin, cos: :cos, tan: :tan, asin: :asin, acos: :acos, atan: :atan, sinh: :sinh, cosh: :cosh, tanh: :tanh, asinh: :asinh, acosh: :acosh, atanh: :atanh, exp: :exp, log: :log, log2: :log2, sqrt: :sqrt, floor: :floor, ceil: :ceil, atan2: :atan2}
  @wide [:mul_wide, :add_carry, :sub_borrow]
  defp op(name, t, of, values) do
    p = Type.part(of)
    # The result of one operation on numbers, rounded or wrapped.
    n = fn f -> each(values, case length(values) do 1 -> &norm(p, f.(&1)); 2 -> &norm(p, f.(&1, &2)); 3 -> &norm(p, f.(&1, &2, &3)) end) end
    case {name, values} do
      {:splat, [v]} -> Tuple.duplicate(v, elem(t, 2))
      # Matrices
      {k, [a, b]} when k in [:+, :-] and elem(of, 0) == :mat -> Enum.zip_with(Tuple.to_list(a), Tuple.to_list(b), &op(k, nil, p, [&1, &2])) |> List.to_tuple()
      {:mat_num, [m, x]} -> columns(m, &scale(p, &1, x))
      {:mat_vec, [m, v]} -> mat_vec(p, m, v)
      {:mat_mat, [a, b]} -> columns(b, &mat_vec(p, a, &1))
      {:vec_mat, [v, m]} -> columns(m, &dot(p, v, &1))
      {:transpose, [m]} -> transpose(m)
      {:outer_product, [a, b]} -> columns(b, &scale(p, a, &1))
      {:determinant, [m]} -> norm(p, determinant(rows(m)))
      {:inverse, [m]} -> inverse(p, m)
      # Operators
      {:+, _} -> n.(&+/2)
      {:-, _} -> n.(&-/2)
      {:*, _} -> n.(&*/2)
      {:/, _} -> n.(&//2)
      {:neg, _} -> n.(&-/1)
      {:div, _} -> n.(&div/2)
      {:rem, _} -> n.(&rem/2)
      {:mod, _} -> if Type.kind(p) == :float, do: n.(fn a, b -> a - b * :math.floor(norm(p, a / b)) end), else: n.(&Integer.mod/2)
      {:not, _} -> each(values, &not/1)
      {:bnot, _} -> n.(&bnot/1)
      {:&&&, _} -> n.(&band/2)
      {:|||, _} -> n.(&bor/2)
      {:"^^^", _} -> n.(&bxor/2)
      {k, _} when k in [:<<<, :>>>] ->
        n.(fn a, b -> b in 0..(Type.bits(p) - 1) || raise(ArithmeticError); if(k == :<<<, do: a <<< b, else: a >>> b) end)
      {:==, _} -> each(values, &==/2)
      {:!=, _} -> each(values, &!=/2)
      {:<, _} -> each(values, &</2)
      {:<=, _} -> each(values, &<=/2)
      {:>, _} -> each(values, &>/2)
      {:>=, _} -> each(values, &>=/2)
      {:any, [v]} -> true in Tuple.to_list(v)
      {:all, [v]} -> false not in Tuple.to_list(v)
      {:select, [c, a, b]} -> if is_tuple(c), do: each([c, a, b], &if(&1, do: &2, else: &3)), else: if(c, do: a, else: b)
      {k, _} when k in [:nan?, :infinite?] -> each(values, fn _ -> false end)
      # Numbers
      {k, _} when is_map_key(@floats, k) -> n.(Function.capture(:math, @floats[k], length(values)))
      {:pow, _} -> n.(fn a, b -> (a < 0 or (a == 0 and b <= 0)) and raise(ArithmeticError); :math.pow(a, b) end)
      {:exp2, _} -> n.(&:math.pow(2.0, &1))
      {:inverse_sqrt, _} -> n.(&(1 / :math.sqrt(&1)))
      {:radians, _} -> n.(&(&1 * :math.pi() / 180))
      {:degrees, _} -> n.(&(&1 * 180 / :math.pi()))
      {:trunc, _} -> n.(&trunc/1)
      {:round, _} -> n.(&even/1)
      {:fract, _} -> n.(&(&1 - :math.floor(&1)))
      {:abs, _} -> n.(&abs/1)
      {:sign, _} -> n.(&sign/1)
      {:min, _} -> n.(&min/2)
      {:max, _} -> n.(&max/2)
      {:clamp, _} -> n.(&(&1 |> max(&2) |> min(&3)))
      {:saturate, _} -> n.(&(&1 |> max(0.0) |> min(1.0)))
      {:step, _} -> n.(fn edge, x -> if x < edge, do: 0.0, else: 1.0 end)
      {:mix, _} -> n.(fn a, b, x -> norm(p, a * norm(p, 1 - x)) + norm(p, b * x) end)
      {:fma, _} -> n.(&(&1 * &2 + &3))
      {:smoothstep, _} -> n.(fn a, b, x -> x = norm(p, norm(p, x - a) / norm(p, b - a)) |> max(0.0) |> min(1.0); norm(p, x * x) * norm(p, 3 - norm(p, 2 * x)) end)
      {:modf, _} -> pair(t, of, values, fn x -> whole = trunc(x) * 1.0; {x - whole, whole} end)
      {:frexp, _} -> pair(t, of, values, &frexp/1)
      {:ldexp, _} -> n.(&(&1 * :math.pow(2.0, &2)))
      # Geometry
      {:dot, [a, b]} -> dot(p, a, b)
      {:length, [a]} -> far(p, a)
      {:distance, [a, b]} -> far(p, op(:-, of, of, [a, b]))
      {:normalize, [a]} -> scale(p, a, 1 / far(p, a))
      {:cross, [{a, b, c}, {x, y, z}]} ->
        less = fn a, b, c, d -> norm(p, norm(p, a * b) - norm(p, c * d)) end
        {less.(b, z, c, y), less.(c, x, a, z), less.(a, y, b, x)}
      {:face_forward, [v, i, to]} -> if dot(p, to, i) < 0, do: v, else: op(:neg, of, of, [v])
      {:reflect, [v, by]} -> op(:-, of, of, [v, scale(p, by, norm(p, 2 * dot(p, by, v)))])
      {:refract, [v, by, ratio]} ->
        d = dot(p, by, v)
        k = norm(p, 1 - ratio * ratio * (1 - d * d))
        if k < 0, do: Type.zero(of), else: op(:-, of, of, [scale(p, v, ratio), scale(p, by, norm(p, ratio * d + :math.sqrt(k)))])
      # Bits
      {:bit_count, _} -> each(values, &(for(<<b::1 <- <<&1::32>> >>, do: b) |> Enum.sum()))
      {:bit_reverse, _} -> n.(&(for(<<b::1 <- <<&1::32>> >>, do: b) |> Enum.reverse() |> Integer.undigits(2)))
      {:find_lsb, _} -> each(values, &if(&1 == 0, do: -1, else: highest(&1 &&& -&1)))
      {:find_msb, _} -> each(values, &highest(if(&1 < 0, do: bnot(&1), else: &1)))
      {:bit_extract, [v, at, count]} ->
        at + count <= 32 || raise(ArithmeticError)
        each([v], fn v ->
          v = v >>> at &&& (1 <<< count) - 1
          if Type.kind(p) == :signed and count > 0 and v >>> (count - 1) == 1, do: v - (1 <<< count), else: v
        end)
      {:bit_insert, [v, new, at, count]} ->
        at + count <= 32 || raise(ArithmeticError)
        mask = (1 <<< count) - 1 <<< at
        each([v, new], &norm(p, (&1 &&& bnot(mask)) ||| (&2 <<< at &&& mask)))
      {k, _} when k in @wide ->
        most = 1 <<< Type.bits(p)
        pair(t, of, values, fn a, b ->
          case k do
            :mul_wide -> {rem(a * b, most), div(a * b, most)}
            :add_carry -> {rem(a + b, most), div(a + b, most)}
            :sub_borrow -> {Integer.mod(a - b, most), if(a < b, do: 1, else: 0)}
          end
        end)
      {:pack_half2x16, [{a, b}]} -> <<v::32>> = <<norm(:f16, b)::float-16, norm(:f16, a)::float-16>>; v
      {:unpack_half2x16, [v]} ->
        case <<v::32>> do <<b::float-16, a::float-16>> -> {a, b}; _ -> raise(ArithmeticError) end
      {k, [v]} when k in [:pack_snorm4x8, :pack_unorm4x8, :pack_snorm2x16, :pack_unorm2x16] ->
        {low, most, bits} = small(k)
        v |> Tuple.to_list() |> Enum.reverse() |> Enum.reduce(0, fn x, all -> all <<< bits ||| (trunc(even((x |> max(low) |> min(1.0)) * most)) &&& (1 <<< bits) - 1) end)
      {k, [v]} when k in [:unpack_snorm4x8, :unpack_unorm4x8, :unpack_snorm2x16, :unpack_unorm2x16] ->
        {low, most, bits} = small(k)
        for(i <- 0..(div(32, bits) - 1), do: norm(:f32, max(cast_bits(v >>> (i * bits), bits, low) / most, low))) |> List.to_tuple()
      _ -> alone(name, p, of, values)
    end
  end

  # A subgroup with one member.
  defp alone(name, p, of, [v | rest]) do
    case to_string(name) do
      "subgroup_equal" -> true
      "subgroup_ballot" -> {if(v, do: 1, else: 0), 0, 0, 0}
      "subgroup_ballot_count" -> v |> Tuple.to_list() |> Enum.map(&op(:bit_count, nil, :u32, [&1])) |> Enum.sum()
      "subgroup_exclusive_" <> f -> with(x <- first(f, p), do: if(match?({:vec, _, _}, of), do: Tuple.duplicate(x, elem(of, 2)), else: x))
      "subgroup_" <> _ -> rest in [[], [0]] || raise(ArgumentError, "#{name} needs the other members of the subgroup, and Elixir runs only one"); v
      _ -> card(name)
    end
  end
  # What the first member of an exclusive sum gets.
  defp first(f, p) do
    bits = if p != :bool, do: Type.bits(p)
    case {f, Type.kind(p)} do
      {"mul", :float} -> 1.0
      {"mul", _} -> 1
      {f, :float} when f in ["min", "max"] -> raise ArithmeticError
      {"min", :signed} -> (1 <<< (bits - 1)) - 1
      {"max", :signed} -> -(1 <<< (bits - 1))
      {"min", _} -> (1 <<< bits) - 1
      {"and", :bool} -> true
      {"and", _} -> Type.norm(p, -1)
      _ -> Type.zero(p)
    end
  end

  defp pair({:tuple, [a, b]}, _, values, f) do
    both = values |> Enum.map(&if(is_tuple(&1), do: Tuple.to_list(&1), else: [&1])) |> Enum.zip_with(&one(f, &1))
    shape = fn list, t -> if match?({:vec, _, _}, t), do: List.to_tuple(list), else: hd(list) end
    {both |> Enum.map(&elem(&1, 0)) |> shape.(a), both |> Enum.map(&elem(&1, 1)) |> shape.(b)}
  end
  # Two numbers in the middle go to the even one.
  defp even(x) do
    low = :math.floor(x)
    cond do
      x - low < 0.5 -> low
      x - low > 0.5 -> low + 1
      true -> 2 * :math.floor(low / 2 + 0.5)
    end
  end
  defp sign(x) when x == 0, do: x
  defp sign(x), do: if(x > 0, do: 1, else: -1)
  defp frexp(x) when x == 0, do: {x, 0}
  defp frexp(x) do
    <<s::1, e::11, m::52>> = <<x::float>>
    <<v::float>> = <<s::1, 1022::11, m::52>>
    {v, e - 1022}
  end
  defp highest(0), do: -1
  defp highest(v), do: length(Integer.digits(v, 2)) - 1
  defp small(name) do
    bits = if String.ends_with?(to_string(name), "4x8"), do: 8, else: 16
    if String.contains?(to_string(name), "snorm"), do: {-1.0, (1 <<< (bits - 1)) - 1, bits}, else: {0.0, (1 <<< bits) - 1, bits}
  end
  defp cast_bits(v, bits, low) do
    v = v &&& (1 <<< bits) - 1
    if low < 0 and v >>> (bits - 1) == 1, do: v - (1 <<< bits), else: v
  end

  defp list(v), do: if(is_tuple(v), do: Tuple.to_list(v), else: [v])
  defp scale(p, v, x), do: each([v], &norm(p, &1 * x))
  defp dot(p, a, b), do: Enum.zip_with(list(a), list(b), &norm(p, &1 * &2)) |> Enum.reduce(&norm(p, &2 + &1))
  defp far(p, a), do: norm(p, :math.sqrt(dot(p, a, a)))
  defp columns(m, f), do: m |> Tuple.to_list() |> Enum.map(f) |> List.to_tuple()
  defp rows(m), do: m |> Tuple.to_list() |> Enum.map(&Tuple.to_list/1)
  defp transpose(m), do: m |> rows() |> Enum.zip_with(&List.to_tuple/1) |> List.to_tuple()
  defp mat_vec(p, m, v), do: columns(transpose(m), &dot(p, &1, v))
  # The size of the determinant does not depend on rows or columns. It has 64 bits, because the card can use any way that is as good.
  defp determinant([[a]]), do: a
  defp determinant([first | rest]) do
    first |> Enum.with_index() |> Enum.map(fn {x, i} -> x * determinant(Enum.map(rest, &List.delete_at(&1, i))) * if(rem(i, 2) == 0, do: 1, else: -1) end) |> Enum.sum()
  end
  defp inverse(p, m) do
    m = rows(m)
    d = determinant(m)
    n = length(m) - 1
    for(c <- 0..n, do: for(r <- 0..n, do: norm(p, determinant(for({row, i} <- Enum.with_index(m), i != r, do: List.delete_at(row, c))) * if(rem(r + c, 2) == 0, do: 1, else: -1) / d)) |> List.to_tuple()) |> List.to_tuple()
  end
end
