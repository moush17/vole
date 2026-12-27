defmodule Vole.Shader.Type do
  @moduledoc false
  # The types of the shader language: how the code writes them, their place in memory, and their bytes.
  #
  # A type is a term:
  # - `:f32`, `:u32`, `:i32`, `:bool` and the small and large numbers
  # - `{:vec, number, 2..4}`, `{:mat, number, columns, rows}`, `{:array, type, n}`, `{:struct, module}`, `{:tuple, types}`
  # - `{:address, type, align}` with nil for no `align:`, `{:texture, shape, number}`, `{:image, shape, format}`, `:sampler`, `:scene`
  # - `:none`, when there is no value, and `:int` or `:float` for a number in the code that has no type yet
  #
  # In Elixir a vector is a tuple, a matrix a tuple of columns, an array a list, and an address or an image is a whole number.

  # Kind and bits.
  @numbers %{f32: {:float, 32}, f16: {:float, 16}, f64: {:float, 64}, u32: {:unsigned, 32}, i32: {:signed, 32}, u8: {:unsigned, 8}, i8: {:signed, 8},
             u16: {:unsigned, 16}, i16: {:signed, 16}, u64: {:unsigned, 64}, i64: {:signed, 64}}
  @vectors for {p, t} <- [vec: :f32, ivec: :i32, uvec: :u32, bvec: :bool], n <- 2..4, into: %{}, do: {:"#{p}#{n}", {:vec, t, n}}
  @matrices for c <- 2..4, r <- 2..4, k <- [:"mat#{c}x#{r}" | if(c == r, do: [:"mat#{c}"], else: [])], into: %{}, do: {k, {:mat, :f32, c, r}}
  @shapes %{"1d" => :"1d", "2d" => :"2d", "3d" => :"3d", "_cube" => :cube, "2d_array" => :"2d_array", "_cube_array" => :cube_array, "2d_ms" => :"2d_ms"}
  @textures for {s, shape} <- @shapes, into: %{}, do: {:"texture#{s}", shape}
  @images for {s, shape} <- @shapes, shape in [:"1d", :"2d", :"3d", :"2d_array"], into: %{}, do: {:"image#{s}", shape}
  @plain @numbers |> Map.new(fn {k, _} -> {k, k} end) |> Map.merge(@vectors) |> Map.merge(@matrices)
         |> Map.merge(%{bool: :bool, sampler: :sampler, scene: :scene})
         |> Map.merge(Map.new(@textures, fn {k, s} -> {k, {:texture, s, :f32}} end)) |> Map.merge(Map.new(@images, fn {k, s} -> {k, {:image, s, nil}} end))
  # The name in the code, the name in SPIR-V and the number that a shader sees.
  @formats (for {bits, small} <- [{8, "8"}, {16, "16"}, {32, "32"}], r <- ["R", "Rg", "Rgba"],
                {suffix, t} <- [{"", :f32}, {"Snorm", :f32}, {"f", :f32}, {"ui", :u32}, {"i", :i32}],
                (bits == 32 and suffix in ["f", "ui", "i"]) or (bits == 16) or (bits == 8 and suffix != "f"), into: %{} do
    {String.to_atom(String.downcase(r) <> small <> String.downcase(suffix)), {String.to_atom(r <> small <> suffix), t}}
  end) |> Map.merge(%{rgb10a2: {:Rgb10A2, :f32}, r11g11b10f: {:R11fG11fB10f, :f32}})
  @blends %{flat: :Flat, linear: :NoPerspective, centroid: :Centroid, per_sample: :Sample, invariant: :Invariant}

  defguard is_number_type(t) when is_map_key(@numbers, t)
  defguard is_abstract(t) when t in [:int, :float]

  @doc "The names of types that a call can change a value to: `f32(x)`, `vec3(a, b, c)`."
  def casts, do: Map.merge(Map.new(@numbers, fn {k, _} -> {k, k} end), Map.merge(@vectors, @matrices))
  def bits(t), do: elem(@numbers[t], 1)
  def kind(t) when is_map_key(@numbers, t), do: elem(@numbers[t], 0)
  def kind(:bool), do: :bool
  def kind(:int), do: :int
  def kind(:float), do: :float
  def kind({:vec, t, _}), do: kind(t)
  def kind({:mat, _, _, _}), do: :matrix
  def kind(_), do: :other
  def format(nil), do: {:Unknown, :f32}
  def format(f), do: @formats[f]
  def formats, do: @formats

  @doc "The number in a vector or matrix, or the number itself."
  def part({:vec, t, _}), do: t
  def part({:mat, t, _, _}), do: t
  def part(t), do: t
  @doc "The same shape with another number."
  def with_part({:vec, _, n}, t), do: {:vec, t, n}
  def with_part(_, t), do: t

  @doc "Reads a type from the code. `env` is for aliases, and for the file and line of an error."
  def parse(ast, env) do
    # An alias of a prepared definition is an atom with no line, so it has the line of the type around it.
    env = %{env | line: line(ast, env)}
    case ast do
      {name, _, a} when is_atom(name) and is_atom(a) and is_map_key(@plain, name) -> @plain[name]
      {:array, _, [t, n]} -> {:array, parse(t, env), whole(n, env)}
      {:address, _, [t]} -> {:address, target(t, env), nil}
      {:address, _, [t, [align: n]]} ->
        to = target(t, env)
        # A struct that points to itself holds an address, so its largest number has 8 bytes.
        least = if to == {:struct, env.module}, do: 8, else: align(to)
        n = with {:"$value", [{:value, n} | _], _} <- n, do: n
        n in [4, 8, 16, 32, 64, 128, 256] and n >= least || wrong(env, "align: is a power of two from #{max(least, 4)} to 256 for #{show(to)}, not #{Macro.to_string(n)}")
        {:address, to, n}
      {:vec, _, [t, n]} when n in 2..4 -> t = parse(t, env); is_number_type(t) or t == :bool || wrong(env, "a vector has numbers, not #{show(t)}"); {:vec, t, n}
      {:mat, _, [t, c, r]} when c in 2..4 and r in 2..4 -> t = parse(t, env); kind(t) == :float and is_number_type(t) || wrong(env, "a matrix has floats, not #{show(t)}"); {:mat, t, c, r}
      {name, _, [t]} when is_map_key(@textures, name) -> {:texture, @textures[name], parse(t, env)}
      {name, _, [{f, _, a}]} when is_map_key(@images, name) and is_atom(a) and is_map_key(@formats, f) -> {:image, @images[name], f}
      {a, b} -> {:tuple, [parse(a, env), parse(b, env)]}
      {:{}, _, list} -> {:tuple, Enum.map(list, &parse(&1, env))}
      {:__aliases__, _, _} -> parse(Macro.expand(ast, env), env)
      module when is_atom(module) and module not in [nil, true, false] -> struct?(module) || wrong(env, "#{inspect(module)} is not a struct for the card. Make it with defgpustruct above this line"); {:struct, module}
      _ -> wrong(env, "#{Macro.to_string(ast)} is not a type of the shader language")
    end
  end
  # A struct can point to itself. It is not there yet when its fields are read.
  defp target(t, env), do: if(is_struct(env, Macro.Env) and Macro.expand(t, env) == env.module, do: {:struct, env.module}, else: parse(t, env))
  @doc "The length of an array."
  def whole(n, _) when is_integer(n) and n > 0, do: n
  def whole({:"$value", [{:value, n} | _], _}, _) when is_integer(n) and n > 0, do: n
  def whole(ast, env), do: wrong(%{env | line: line(ast, env)}, "the length of an array is a whole number over 0, not #{Macro.to_string(ast)}")
  defp wrong(env, text), do: raise(CompileError, file: env.file, line: env.line, description: text)
  defp line({_, m, _}, env) when is_list(m), do: m[:line] || env.line
  defp line({a, _}, env), do: line(a, env)
  defp line(_, env), do: env.line

  @doc "The fields of a struct as `{name, type, decorations}`."
  def parse_fields(fields, env) do
    for {name, ast} <- fields do
      {ast, blend} = unwrap(ast, [])
      t = parse(ast, env)
      has?(t, &match?({:tuple, _}, &1)) && wrong(%{env | line: line(ast, env)}, "a field cannot be #{show(t)}. Use a struct")
      {name, t, blend}
    end
  end
  # Says if a type, or a type in its bytes, is so.
  defp has?(t, f) do
    f.(t) or case t do
      {:vec, t, _} -> has?(t, f)
      {:array, t, _} -> has?(t, f)
      {:struct, _} -> Enum.any?(fields(t), &has?(elem(&1, 1), f))
      _ -> false
    end
  end
  defp unwrap({b, _, [t]}, found) when is_map_key(@blends, b), do: unwrap(t, [@blends[b] | found])
  defp unwrap(t, found), do: {t, found}

  @doc "The fields of a struct type."
  def fields({:struct, module}), do: module.__shader__(:fields)
  def struct?(module), do: match?({:module, _}, Code.ensure_compiled(module)) and function_exported?(module, :__shader__, 1) and module.__shader__(:kind) == :struct

  @doc "How an error writes a type."
  def show(t) do
    case t do
      {:vec, :f32, n} -> "vec#{n}"
      {:vec, :i32, n} -> "ivec#{n}"
      {:vec, :u32, n} -> "uvec#{n}"
      {:vec, :bool, n} -> "bvec#{n}"
      {:vec, t, n} -> "vec(#{t}, #{n})"
      {:mat, :f32, n, n} -> "mat#{n}"
      {:mat, :f32, c, r} -> "mat#{c}x#{r}"
      {:mat, t, c, r} -> "mat(#{t}, #{c}, #{r})"
      {:array, t, n} -> "array(#{show(t)}, #{n})"
      {:address, t, n} -> "address(#{show(t)}#{if n, do: ", align: #{n}"})"
      {:struct, m} -> "%#{inspect(m)}{}"
      {:tuple, ts} -> "{#{Enum.map_join(ts, ", ", &show/1)}}"
      {:texture, _, _} -> to_string(Enum.find_value(@textures, fn {k, s} -> s == elem(t, 1) && k end)) <> if(elem(t, 2) == :f32, do: "", else: "(#{elem(t, 2)})")
      {:image, _, f} -> to_string(Enum.find_value(@images, fn {k, s} -> s == elem(t, 1) && k end)) <> if(f, do: "(#{f})", else: "")
      :none -> "nothing"
      :int -> "a whole number"
      :float -> "a number"
      t -> to_string(t)
    end
  end

  # --- the scalar layout ---

  @doc "The largest number in the type, in bytes."
  def align(t) do
    case t do
      t when is_number_type(t) -> div(bits(t), 8)
      {:vec, t, _} -> align(t)
      {:mat, t, _, _} -> align(t)
      {:array, t, _} -> align(t)
      {:struct, _} -> t |> fields() |> Enum.map(&align(elem(&1, 1))) |> Enum.max()
      {:address, _, _} -> 8
      # A shader reads it as two numbers of 32 bits, but it is an address.
      :scene -> 8
      :sampler -> 4
      {k, _, _} when k in [:texture, :image] -> 4
      t -> raise ArgumentError, "#{show(t)} has no layout, so it cannot be in memory"
    end
  end

  @doc "The bytes from one item of an array to the next."
  def size(t) do
    case t do
      t when is_number_type(t) -> div(bits(t), 8)
      {:vec, t, n} -> size(t) * n
      {:mat, t, c, r} -> size(t) * c * r
      {:array, t, n} -> size(t) * n
      {:struct, _} -> {_, size} = offsets(fields(t)); size
      _ -> align(t)
    end
  end

  @doc "The place of each field, and the size of all."
  def offsets(fields) do
    {list, {at, align}} = Enum.map_reduce(fields, {0, 1}, fn {_, t, _}, {at, most} ->
      at = up(at, align(t))
      {at, {at + size(t), max(most, align(t))}}
    end)
    {list, up(at, align)}
  end
  defp up(n, to), do: div(n + to - 1, to) * to

  @doc "The fields that can hold a handle of `Vole.Card`, also inside, as `{name, type, place}`. It is nil when one of them is in an array, or when the struct has no layout."
  def slots(fields) do
    found = for {_, t, _} <- fields, do: slot(t)
    if nil not in found, do: for({{name, t, _}, at, true} <- Enum.zip([fields, elem(offsets(fields), 0), found]), do: {name, t, at})
  end
  defp slot(t) do
    case t do
      {k, _, _} when k in [:address, :texture, :image] -> true
      t when t in [:sampler, {:vec, :f32, 2}] -> true
      {:struct, m} -> with([_ | _] <- m.__shader__(:slots), do: true, else: ([] -> false; nil -> nil))
      {:array, t, _} -> if(slot(t) == false, do: false)
      t -> if(not has?(t, &(&1 == :bool)), do: false)
    end
  end

  @doc "The bytes of a value."
  def pack(t, v) do
    case {t, v} do
      {{:struct, m}, %m{}} -> m.__shader__(:pack, v)
      {{:struct, m}, _} -> raise ArgumentError, "this place takes a %#{inspect(m)}{}, not #{inspect(v)}"
      {{:vec, t, n}, v} when tuple_size(v) == n -> for x <- Tuple.to_list(v), into: <<>>, do: pack(t, x)
      {{:mat, t, c, r}, v} when tuple_size(v) == c -> for x <- Tuple.to_list(v), into: <<>>, do: pack({:vec, t, r}, x)
      {{:array, t, n}, v} when length(v) == n -> for x <- v, into: <<>>, do: pack(t, x)
      {t, v} when is_number_type(t) and is_number(v) -> if kind(t) == :float, do: <<v::float-little-size(bits(t))>>, else: <<v::little-size(bits(t))>>
      {t, v} when is_integer(v) and not is_number_type(t) -> <<v::little-size(align(t) * 8)>>
      _ -> raise ArgumentError, "#{inspect(v)} is not a #{show(t)}"
    end
  end

  @doc "The code that makes the bytes of a struct at once. It is for the function `__shader__(:pack, struct)` of the struct."
  def pack_code(fields, value) do
    # What goes only from one stage to the next, like `cull` of a mesh shader, can be a bool, and then the struct has no bytes.
    if Enum.any?(fields, &has?(elem(&1, 1), fn t -> t == :bool end)), do: quote(do: raise(ArgumentError, "#{inspect(unquote(value).__struct__)} has a bool, so it has no layout")), else: pack_layout(fields, value)
  end
  defp pack_layout(fields, value) do
    {places, size} = offsets(fields)
    {parts, {at, binds}} = fields |> Enum.zip(places) |> Enum.with_index() |> Enum.flat_map_reduce({0, []}, fn {{{name, t, _}, place}, i}, {at, binds} ->
      {pattern, parts} = case t do
        {:vec, p, n} -> names = Macro.generate_arguments(n, __MODULE__) |> Enum.map(&number(&1, i)); {{:{}, [], names}, for(v <- names, do: spec(v, p))}
        t when is_number_type(t) -> v = Macro.var(:"v#{i}", __MODULE__); {v, [spec(v, t)]}
        {k, _, _} when k in [:texture, :image] -> v = Macro.var(:"v#{i}", __MODULE__); {v, [spec(v, :u32)]}
        :sampler -> v = Macro.var(:"v#{i}", __MODULE__); {v, [spec(v, :u32)]}
        t when t == :scene or elem(t, 0) == :address -> v = Macro.var(:"v#{i}", __MODULE__); {v, [spec(v, :u64)]}
        _ -> v = Macro.var(:"v#{i}", __MODULE__); {v, [quote(do: unquote(__MODULE__).pack(unquote(Macro.escape(t)), unquote(v)) :: binary)]}
      end
      {pad(place - at) ++ parts, {place + size(t), [{name, pattern} | binds]}}
    end)
    quote do
      %{unquote_splicing(binds)} = unquote(value)
      <<unquote_splicing(parts ++ pad(size - at))>>
    end
  end
  defp number({name, m, c}, i), do: {:"#{name}_#{i}", m, c}
  defp pad(0), do: []
  defp pad(n), do: [quote(do: 0 :: size(unquote(n * 8)))]
  defp spec(v, t) do
    if kind(t) == :float, do: quote(do: unquote(v) :: float-little-size(unquote(bits(t)))), else: quote(do: unquote(v) :: little-size(unquote(bits(t))))
  end

  @doc "The value of bytes."
  def unpack(t, bytes) do
    case t do
      t when is_number_type(t) ->
        n = bits(t)
        case kind(t) do
          :float -> <<v::float-little-size(^n)>> = bytes; v
          :signed -> <<v::signed-little-size(^n)>> = bytes; v
          :unsigned -> <<v::little-size(^n)>> = bytes; v
        end
      {:vec, t, _} -> bytes |> items(size(t)) |> Enum.map(&unpack(t, &1)) |> List.to_tuple()
      {:mat, t, _, r} -> bytes |> items(size(t) * r) |> Enum.map(&unpack({:vec, t, r}, &1)) |> List.to_tuple()
      {:array, t, _} -> bytes |> items(size(t)) |> Enum.map(&unpack(t, &1))
      {:struct, m} ->
        fields = fields(t)
        struct!(m, for({{name, t, _}, at} <- Enum.zip(fields, elem(offsets(fields), 0)), do: {name, unpack(t, binary_part(bytes, at, size(t)))}))
      _ -> :binary.decode_unsigned(bytes, :little)
    end
  end
  def items(bytes, size), do: for(<<b::binary-size(^size) <- bytes>>, do: b)

  # --- values of Elixir ---

  @doc "The value that a field has when nobody sets it."
  def zero(t) do
    case t do
      {:vec, t, n} -> Tuple.duplicate(zero(t), n)
      {:mat, t, c, r} -> Tuple.duplicate(zero({:vec, t, r}), c)
      {:array, t, n} -> List.duplicate(zero(t), n)
      {:tuple, ts} -> ts |> Enum.map(&zero/1) |> List.to_tuple()
      {:struct, m} -> m.__struct__()
      :bool -> false
      t -> if kind(t) == :float, do: 0.0, else: 0
    end
  end

  @doc "The value as the type has it: a float with its bits, and a whole number that wraps."
  def norm(t, v) do
    case t do
      :bool when is_boolean(v) -> v
      {:vec, t, n} when tuple_size(v) == n -> v |> Tuple.to_list() |> Enum.map(&norm(t, &1)) |> List.to_tuple()
      {:mat, t, c, r} when tuple_size(v) == c -> v |> Tuple.to_list() |> Enum.map(&norm({:vec, t, r}, &1)) |> List.to_tuple()
      {:array, t, n} when length(v) == n -> Enum.map(v, &norm(t, &1))
      {:tuple, ts} when tuple_size(v) == length(ts) -> ts |> Enum.zip_with(Tuple.to_list(v), &norm/2) |> List.to_tuple()
      {:struct, m} when is_struct(v, m) -> struct!(m, for({k, t, _} <- fields(t), do: {k, norm(t, Map.fetch!(v, k))}))
      t when is_number_type(t) and is_number(v) ->
        case @numbers[t] do
          {:float, n} -> float(t, v, n)
          {:signed, n} when is_integer(v) -> <<v::signed-size(^n)>> = <<v::size(n)>>; v
          {:unsigned, n} when is_integer(v) -> <<v::size(^n)>> = <<v::size(n)>>; v
          _ -> raise ArgumentError, "#{inspect(v)} is not a #{show(t)}"
        end
      t when is_integer(v) and not is_number_type(t) and t != :bool -> v
      _ -> raise ArgumentError, "#{inspect(v)} is not a #{show(t)}"
    end
  end

  defp float(_, v, 64) when is_float(v), do: v
  defp float(t, v, n) do
    <<v::float-size(^n)>> = <<v::float-size(n)>>
    v
  rescue
    _ in [MatchError, ArgumentError] -> reraise(ArgumentError, "#{v} does not fit into #{t}", __STACKTRACE__)
  end

  @doc "The type of a value of Elixir, when the code does not say it. nil for a value that the card does not know."
  def of(v) do
    case v do
      v when is_float(v) -> :f32
      v when is_integer(v) and v in -0x80000000..0x7FFFFFFF -> :i32
      v when is_integer(v) and v in 0..0xFFFFFFFF -> :u32
      v when is_boolean(v) -> :bool
      %m{} -> if struct?(m), do: {:struct, m}
      [first | _] = list -> with t when t != nil <- of(first), do: {:array, t, length(list)}
      v when is_tuple(v) and tuple_size(v) in 2..4 ->
        types = v |> Tuple.to_list() |> Enum.map(&of/1)
        cond do
          match?([_], Enum.uniq(types)) and is_atom(hd(types)) and hd(types) != nil -> {:vec, hd(types), tuple_size(v)}
          Enum.sort(Enum.uniq(types)) == [:f32, :i32] -> {:vec, :f32, tuple_size(v)}
          match?([{:vec, :f32, _}], Enum.uniq(types)) -> {:mat, :f32, tuple_size(v), elem(hd(types), 2)}
          nil in types -> nil
          true -> {:tuple, types}
        end
      _ -> nil
    end
  end
end
