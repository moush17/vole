defmodule Vole.Vk.Pack do
  @moduledoc """
  Turns Elixir values into the bytes that Vulkan reads, and back.

  A struct is a map with the names of Vulkan. What is not given is 0, and `sType` and the length of a given list fill themselves.
  - number, enum or flag: a number, a name like `:VK_FORMAT_R8_UNORM`, or a list of names for flags
  - pointer: `nil`, a number (an address), a map (one struct), a list (an array), a binary (bytes or a string)
  - pointer that Vulkan fills: `:out` (one), `{:out, n}` (an array), `{:one, value}` (one, with a first value)
  - `{:each, {bytes, ...}}`: another value for each list of `Vole.Vk.Call.play_each/3`, as the bytes of the type, or as the bytes that a pointer points to. `{:each, :list}` is the list itself
  - `pNext`: a list of `{:VkName, map}`. A pointer to anything (`void*`) also takes one `{:VkName, map}`.
  """
  alias Vole.Vk.{Const, Layout}

  # `heads` is for `Vole.Vk.Call.pack/1`. `each` has the place and the values of each `{:each, _}`, and the bytes there are 0.
  defstruct next: 0, chunks: [], places: [], reads: %{}, heads: %{}, each: []

  @sizes %{void: 1, char: 1, i8: 1, u8: 1, i16: 2, u16: 2, i32: 4, u32: 4, f32: 4, bool: 4, flags: 4, u64: 8, i64: 8, f64: 8, flags64: 8}

  def size({:struct, s}), do: elem(Layout.get(s), 0)
  def size({:array, n, t}), do: n * size(t)
  def size({:enum, _}), do: 4
  def size({k, _}) when k in [:ptr, :out], do: 8
  def size(t), do: Map.fetch!(@sizes, t)

  @doc "The bytes and the places (see `Vole.Vk.Door.play/3`) of all that was put into `st`."
  def finish(st) do
    bytes = for {_, b} <- Enum.sort_by(st.chunks, &elem(&1, 0)), do: [b, pad(IO.iodata_length(b))]
    {IO.iodata_to_binary(bytes), IO.iodata_to_binary(st.places)}
  end

  @doc "Puts `n` values of a type one after the other in new memory. `fun` gets the place of each and returns `{iodata, st}`."
  def alloc(st, size, items, fun) do
    at = st.next
    total = size * length(items)
    st = %{st | next: at + total + byte_size(pad(total))}
    {data, {_, st}} = Enum.map_reduce(items, {at, st}, fn v, {p, st} ->
      {b, st} = fun.(v, p, st)
      {b, {p + size, st}}
    end)
    {at, %{st | chunks: [{at, data} | st.chunks]}}
  end
  defp pad(n), do: <<0::size(rem(8 - rem(n, 8), 8) * 8)>>

  @doc "What `fun` makes of a number, or of the numbers with 32 bits of an `{:each, _}`."
  def each({:each, all}, fun), do: {:each, all |> Tuple.to_list() |> Enum.map(fn <<n::little-32>> -> <<fun.(n)::little-32>> end) |> List.to_tuple()}
  def each(n, fun), do: fun.(n)

  @doc "One value of a type as `{iodata, st}`. `at` is its place, for the pointers in it."
  def put(t, nil, _, st), do: {<<0::size(size(t) * 8)>>, st}
  def put(:u64, {:each, :list}, at, st), do: {<<0::64>>, %{st | each: [{at, :list} | st.each]}}
  def put({:ptr, _}, {:each, all}, at, st) do
    size = byte_size(elem(all, 0))
    {target, st} = alloc(st, size, [all], &put({:array, size, :u8}, {:each, &1}, &2, &3))
    {<<0::64>>, %{st | places: [<<at::little-32, target::little-32>> | st.places]}}
  end
  def put(t, {:each, all}, at, st) do
    size = size(t)
    Enum.all?(Tuple.to_list(all), &(byte_size(&1) == size)) || raise ArgumentError, "each value of #{inspect(t)} has #{size} bytes"
    {<<0::size(size * 8)>>, %{st | each: [{at, all} | st.each]}}
  end
  def put({:struct, _}, v, _, st) when is_binary(v), do: {v, st}
  def put({:struct, s}, v, at, st), do: struct(Layout.get(s), s, v, at, st)
  def put({:array, n, t}, v, _, st) when is_binary(v) do
    size = n * size(t)
    byte_size(v) <= size || raise ArgumentError, "#{byte_size(v)} bytes do not fit in #{size}"
    {[v, <<0::size((size - byte_size(v)) * 8)>>], st}
  end
  def put({:array, n, t}, v, at, st) do
    length(v) <= n || raise ArgumentError, "#{length(v)} values do not fit in #{n}"
    each = size(t)
    {data, {_, st}} = Enum.map_reduce(v, {at, st}, fn e, {p, st} ->
      {b, st} = put(t, e, p, st)
      {b, {p + each, st}}
    end)
    {[data, <<0::size((n - length(v)) * each * 8)>>], st}
  end
  def put({k, _}, v, _, st) when k in [:ptr, :out] and is_integer(v), do: {<<v::little-64>>, st}
  # An empty chain is no address. The one of an empty list is the end of the block, and Vulkan would read there.
  def put({k, :void}, [], at, st) when k in [:ptr, :out], do: {<<0::64>>, if(k == :out, do: put_in(st.reads[at], {0, {:list, :void, 0}}), else: st)}
  def put({k, t}, v, at, st) when k in [:ptr, :out] do
    {target, read, st} = target(t, v, st)
    st = %{st | places: [<<at::little-32, target::little-32>> | st.places]}
    {<<0::64>>, if(k == :out, do: put_in(st.reads[at], {target, read}), else: st)}
  end
  def put(:f32, v, _, st), do: {<<number(v)::float-little-32>>, st}
  def put(:f64, v, _, st), do: {<<number(v)::float-little-64>>, st}
  def put(t, v, _, st), do: {<<number(v)::little-size(size(t) * 8)>>, st}

  defp number(v) when is_number(v), do: v
  defp number(true), do: 1
  defp number(false), do: 0
  defp number(v) when is_atom(v), do: Const.get(v)
  defp number(v) when is_list(v), do: Enum.reduce(v, 0, &Bitwise.bor(number(&1), &2))

  # What a pointer points to: its place, and how to read it back.
  defp target(t, :out, st), do: target(t, {:one, nil}, st)
  defp target(t, {:out, n}, st) when t in [:void, :char, :u8] do
    {at, st} = alloc(st, n, [nil], fn _, _, st -> {<<0::size(n * 8)>>, st} end)
    {at, {:bytes, n}, st}
  end
  defp target(t, {:out, n}, st), do: target(t, List.duplicate(nil, n), st)
  defp target(:void, {name, v}, st) when is_atom(name), do: target({:struct, name}, {:one, v}, st)
  defp target(:void, [{name, v} | rest], st) when is_atom(name) do
    {at, {:one, t}, st} = target({:struct, name}, {:one, if(rest == [], do: v, else: Map.put(v, :pNext, rest))}, st)
    {at, {:chain, t}, st}
  end
  defp target(:char, v, st) when is_binary(v), do: target(:void, v <> <<0>>, st)
  defp target(_, v, st) when is_binary(v) do
    {at, st} = alloc(st, byte_size(v), [v], fn v, _, st -> {v, st} end)
    {at, {:bytes, byte_size(v)}, st}
  end
  defp target(t, v, st) when is_map(v), do: target(t, {:one, v}, st)
  defp target(t, {:one, v}, st) do
    {at, st} = alloc(st, size(t), [v], &element(t, &1, &2, &3))
    {at, {:one, t}, st}
  end
  defp target(t, v, st) when is_list(v) do
    {at, st} = alloc(st, size(t), v, &element(t, &1, &2, &3))
    {at, {:list, t, length(v)}, st}
  end
  # A struct that Vulkan fills needs its sType too.
  defp element({:struct, _} = t, nil, at, st), do: put(t, %{}, at, st)
  defp element(t, v, at, st), do: put(t, v, at, st)

  defp struct({size, _, kind, stype, members, counts}, name, v, at, st) do
    v = v |> lengths(counts, members) |> then(&if stype, do: Map.put_new(&1, :sType, stype), else: &1)
    given = for {n, p, t} <- members, %{^n => e} <- [v], do: {p, t, e}
    length(given) == map_size(v) || raise ArgumentError, "#{name} has no member #{inspect(Map.keys(v) -- Enum.map(members, &elem(&1, 0)))}"
    kind == :struct or length(given) < 2 || raise ArgumentError, "#{name} is a union, so give one member"
    {data, {p, st}} = if(Enum.any?(given, &match?({_, {:bits, _, _, _}, _}, &1)), do: units(given), else: given) |> Enum.map_reduce({0, st}, fn {p, t, e}, {q, st} ->
      {b, st} = put(t, e, at + p, st)
      {[<<0::size((p - q) * 8)>>, b], {p + size(t), st}}
    end)
    {[data, <<0::size((size - p) * 8)>>], st}
  end
  # Bit fields that share a unit become one number.
  defp units(given) do
    given
    |> Enum.chunk_by(fn {p, t, _} -> if match?({:bits, _, _, _}, t), do: p, else: {p} end)
    |> Enum.flat_map(fn
      [{p, {:bits, _, _, s}, _} | _] = fields ->
        [{p, %{1 => :u8, 2 => :u16, 4 => :u32}[s], Enum.reduce(fields, 0, fn {_, {:bits, shift, width, _}, v}, acc ->
          v = number(v || 0)
          v in 0..(Bitwise.bsl(1, width) - 1)//1 || raise ArgumentError, "#{v} does not fit in #{width} bits"
          Bitwise.bor(acc, Bitwise.bsl(v, shift))
        end)}]
      other -> other
    end)
  end
  defp lengths(v, counts, members) do
    Enum.reduce(counts, v, fn {c, m, k}, v ->
      case {v[c], given(v[m], members, m)} do
        {_, nil} -> v
        {nil, n} -> Map.put(v, c, n * k)
        # A length that is given wins, for example a part of a list, but it cannot pass the end of the list.
        {had, n} when is_integer(had) and had > n * k -> raise ArgumentError, "#{c} is #{had}, but #{m} holds #{n * k}"
        _ -> v
      end
    end)
  end
  defp given(v, _, _) when is_list(v), do: length(v)
  defp given({:out, n}, _, _), do: n
  defp given(v, members, m) when is_binary(v) do
    {_, _, {_, t}} = List.keyfind(members, m, 0)
    div(byte_size(v), size(t))
  end
  defp given(_, _, _), do: nil

  @doc "The value of a type at byte `at`. `reads` says what each pointer that Vulkan can fill points to."
  def get({:struct, s}, b, at, reads) do
    {_, _, _, _, members, _} = Layout.get(s)
    Map.new(members, fn {n, p, t} -> {n, get(t, b, at + p, reads)} end)
  end
  def get({:array, n, :char}, b, at, _), do: b |> binary_part(at, n) |> :binary.split(<<0>>) |> hd()
  def get({:array, n, :u8}, b, at, _), do: binary_part(b, at, n)
  def get({:array, n, t}, b, at, reads), do: list(t, n, b, at, reads)
  def get({:bits, shift, width, s}, b, at, _) do
    b |> binary_part(at, s) |> :binary.decode_unsigned(:little) |> Bitwise.bsr(shift) |> Bitwise.band(Bitwise.bsl(1, width) - 1)
  end
  def get({k, _}, b, at, reads) when k in [:ptr, :out] do
    case reads[at] do
      nil -> get(:u64, b, at, reads)
      {p, {:one, t}} -> get(t, b, p, reads)
      {p, {:bytes, n}} -> binary_part(b, p, n)
      {p, {:list, t, n}} -> list(t, n, b, p, reads)
      {p, {:chain, {:struct, s} = t}} ->
        {next, v} = Map.pop(get(t, b, p, reads), :pNext)
        [{s, v} | if(is_list(next), do: next, else: [])]
    end
  end
  def get({:enum, e}, b, at, reads), do: Const.name(e, get(:i32, b, at, reads))
  def get(:bool, b, at, reads), do: get(:u32, b, at, reads) != 0
  def get(:f32, b, at, _), do: float(binary_part(b, at, 4))
  def get(:f64, b, at, _), do: float(binary_part(b, at, 8))
  def get(t, b, at, _) do
    b = binary_part(b, at, size(t))
    n = bit_size(b)
    if t in [:i8, :i16, :i32, :i64], do: (<<v::little-signed-size(^n)>> = b; v), else: (<<v::little-size(^n)>> = b; v)
  end
  defp list(t, n, b, at, reads), do: for(i <- 0..(n - 1)//1, do: get(t, b, at + i * size(t), reads))
  # Elixir has no infinity and no NaN.
  defp float(b) do
    n = bit_size(b)
    case b do <<v::float-little-size(^n)>> -> v; _ -> :nan end
  end
end
