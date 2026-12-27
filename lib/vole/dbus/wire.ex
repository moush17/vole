defmodule Vole.Dbus.Wire do
  @moduledoc false
  # The bytes of D-Bus, with no process and no socket: signatures, values, whole messages and the addresses of a bus. The rules are those of the D-Bus Specification.
  #
  # The values of each type: numbers for `y n q i u x t d`, true and false for `b`, text for `s`, `o` and `g`, a list for an array, a binary for `ay`, a map for `a{..}`, a tuple for `(..)`,
  # and `{signature, value}` for `v`. The numbers of `d` that the BEAM does not have are `:nan`, `:infinity` and `:minus_infinity`. `h` is only its number, because no files go through a connection of Vole.
  # The bytes can be those of a stranger. So nothing here makes an atom of them, a wrong one gives an error, and a message has limits for its size, its depth and the number of its values.
  import Bitwise

  # The specification allows 128 MB.
  @most 16 * 1024 * 1024
  # A value can need 20 times the memory of its bytes.
  @values 1_000_000
  @deep 64
  @basic ~c"ybnqiuxtdsogh"
  @fixed [{?y, 1, :unsigned}, {?n, 2, :signed}, {?q, 2, :unsigned}, {?i, 4, :signed}, {?u, 4, :unsigned}, {?x, 8, :signed}, {?t, 8, :unsigned}, {?h, 4, :unsigned}]
  @kinds %{call: 1, return: 2, error: 3, signal: 4}
  # The fields of a header with their types.
  @fields %{1 => {:path, "o"}, 2 => {:interface, "s"}, 3 => {:member, "s"}, 4 => {:error, "s"}, 5 => {:reply_to, "u"}, 6 => {:to, "s"}, 7 => {:from, "s"}, 8 => {:signature, "g"}, 9 => {:files, "u"}}
  @codes Map.new(@fields, fn {code, {name, signature}} -> {name, {code, signature}} end)
  @needs %{1 => [:path, :member], 2 => [:reply_to], 3 => [:error, :reply_to], 4 => [:path, :interface, :member]}
  @message %{type: nil, flags: 0, serial: 1, path: nil, interface: nil, member: nil, error: nil, reply_to: nil, to: nil, from: nil, signature: "", args: []}

  def most, do: @most

  # ---- Messages

  @doc """
  A message as bytes. It has `type:` (`:call`, `:return`, `:error` or `:signal`), the fields of the header that it needs, `signature:` and `args:`. It raises an `ArgumentError` when a value does not fit.
  The four bytes from place 8 are the serial, so a connection can put its own there.
  """
  def message(message, order \\ :little) do
    m = Map.merge(@message, message)
    kind = @kinds[m.type]
    for name <- @needs[kind], m[name] == nil, do: raise(ArgumentError, "D-Bus: a message of the type #{m.type} needs #{name}:")
    for {name, {code, _}} <- @codes, value = m[name], not name?(code, value), do: raise(ArgumentError, "D-Bus: #{name}: cannot be #{inspect(value)}")
    body = encode(m.signature, m.args, order)
    fields = for {name, {code, signature}} <- Enum.sort_by(@codes, &elem(elem(&1, 1), 0)), value = m[name], value != "", do: {code, {signature, value}}
    {fields, at} = write({:array, {:struct, [?y, ?v]}}, fields, order, 12)
    head = [if(order == :little, do: ?l, else: ?B), kind, m.flags, 1, number(byte_size(body), order), number(m.serial, order), fields, zeros(at, 8)]
    bytes = IO.iodata_to_binary([head, body])
    byte_size(bytes) <= @most || raise ArgumentError, "D-Bus: a message has at most #{@most} bytes"
    bytes
  end
  defp number(n, :little), do: <<n::little-32>>
  defp number(n, :big), do: <<n::32>>

  @doc """
  The first message in these bytes: `{:ok, message, rest}`, `:more` when it is not whole yet, or `{:error, reason}`. After an error, the connection is of no use any more.
  The message is a map with all the keys of `message/2`. A field that is not there is nil, and `type` is a number when the specification does not know it.
  """
  def next(<<order, type, flags, 1, sizes::binary-12, _::binary>> = bytes) when order in ~c"lB" and type != 0 do
    order = if(order == ?l, do: :little, else: :big)
    [body, serial, fields] = for i <- 0..2, do: fixed(?u, order, sizes, i * 4)
    head = up(16 + fields, 8)
    cond do
      serial == 0 -> {:error, :serial}
      head + body > @most -> {:error, :size}
      byte_size(bytes) < head + body -> :more
      true ->
        <<head::binary-size(^head), body::binary-size(^body), rest::binary>> = bytes
        try do
          {fields, at, left} = read({:array, {:struct, [?y, ?v]}}, head, order, 12, @values, 0)
          pad(head, at, 8)
          m = Map.merge(%{@message | flags: flags, serial: serial}, Map.new(for {code, value} <- fields, field = field(code, value), do: field))
          for(name <- @needs[type] || [], m[name] == nil, do: throw(:field))
          {:ok, %{m | type: Enum.find_value(@kinds, type, fn {name, kind} -> kind == type && name end), args: args(m.signature, body, order, left)}, rest}
        catch
          reason -> {:error, reason}
        end
    end
  end
  def next(<<order, type, _, 1, _::binary>> = bytes) when order in ~c"lB" and type != 0 and byte_size(bytes) < 16, do: :more
  def next(bytes) when byte_size(bytes) < 4, do: :more
  def next(_), do: {:error, :header}

  defp field(0, _), do: throw(:field)
  defp field(code, {signature, value}) do
    case @fields do
      %{^code => {name, ^signature}} -> if(name?(code, value), do: {name, value}, else: throw(:field))
      # A known field with another type.
      %{^code => _} -> throw(:field)
      _ -> nil
    end
  end

  # The names in the fields. The types check the others.
  defp name?(2, name), do: name?(name, ~r/\A[A-Za-z_]\w*+(?:\.[A-Za-z_]\w*+)++\z/)
  defp name?(3, name), do: name?(name, ~r/\A[A-Za-z_]\w*+\z/)
  defp name?(4, name), do: name?(2, name)
  defp name?(code, name) when code in [6, 7], do: name?(name, ~r/\A(?::[\w-]++(?:\.[\w-]++)++|[A-Za-z_-][\w-]*+(?:\.[A-Za-z_-][\w-]*+)++)\z/)
  defp name?(code, _) when is_integer(code), do: true
  defp name?(name, regex), do: is_binary(name) and byte_size(name) <= 255 and name =~ regex

  # ---- Values

  @doc "Values as bytes that start at a place that 8 divides. It raises an `ArgumentError` when one does not fit to the signature."
  def encode(signature, values, order \\ :little) do
    types = try do types(signature) catch _ -> raise ArgumentError, "D-Bus: #{inspect(signature)} is not a signature" end
    is_list(values) and length(values) == length(types) || raise ArgumentError, "D-Bus: the signature #{inspect(signature)} has #{length(types)} values, and not #{inspect(values)}"
    {bytes, _} = all(types, values, order, 0)
    IO.iodata_to_binary(bytes)
  end

  @doc "The values of such bytes: `{:ok, values}` or `{:error, reason}`."
  def decode(signature, bytes, order \\ :little) do
    {:ok, args(signature, bytes, order, @values)}
  catch
    reason -> {:error, reason}
  end
  defp args(signature, bytes, order, left) do
    {values, at, _} = each(types(signature), bytes, order, 0, left, 0, [])
    if(at == byte_size(bytes), do: values, else: throw(:length))
  end

  # A signature as a list of types: a letter, `{:array, type}`, `{:dict, key, type}` or `{:struct, types}`. `arrays` and `structs` are around it.
  defp types(signature) when is_binary(signature) and byte_size(signature) <= 255, do: types(signature, [])
  defp types(_), do: throw(:signature)
  defp types("", types), do: Enum.reverse(types)
  defp types(s, types), do: ({type, s} = type(s, 0, 0); types(s, [type | types]))

  defp type(<<c, s::binary>>, _, _) when c in @basic or c == ?v, do: {c, s}
  defp type(<<"a{", key, s::binary>>, arrays, structs) when key in @basic and arrays < 32 do
    case type(s, arrays + 1, structs) do
      {type, "}" <> s} -> {{:dict, key, type}, s}
      _ -> throw(:signature)
    end
  end
  defp type("a" <> s, arrays, structs) when arrays < 32, do: ({type, s} = type(s, arrays + 1, structs); {{:array, type}, s})
  defp type("(" <> s, arrays, structs) when structs < 32, do: ({type, s} = type(s, arrays, structs + 1); struct(s, [type], arrays, structs + 1))
  defp type(_, _, _), do: throw(:signature)
  defp struct(")" <> s, types, _, _), do: {{:struct, Enum.reverse(types)}, s}
  defp struct(s, types, arrays, structs), do: ({type, s} = type(s, arrays, structs); struct(s, [type | types], arrays, structs))

  defp align(c) when c in ~c"ygv", do: 1
  defp align(c) when c in ~c"nq", do: 2
  defp align(c) when c in ~c"xtd", do: 8
  defp align({:struct, _}), do: 8
  defp align(_), do: 4
  defp up(at, align), do: (at + align - 1) &&& -align

  # `read` gives `{value, place after it, how many more values the message can have}`.
  defp read(_, _, _, _, 0, _), do: throw(:values)
  defp read(_, _, _, _, _, deep) when deep > @deep, do: throw(:depth)
  for {c, size, _} <- @fixed do
    defp read(unquote(c), b, order, at, left, _), do: (at = pad(b, at, unquote(size)); {fixed(unquote(c), order, b, at), at + unquote(size), left - 1})
  end
  defp read(?b, b, order, at, left, deep) do
    case read(?u, b, order, at, left, deep) do
      {n, at, left} when n in [0, 1] -> {n == 1, at, left}
      _ -> throw(:boolean)
    end
  end
  defp read(?d, b, order, at, left, deep) do
    {bits, at, left} = read(?t, b, order, at, left, deep)
    {case <<bits::64>> do
      <<v::float>> -> v
      <<0::1, 0x7FF::11, 0::52>> -> :infinity
      <<1::1, 0x7FF::11, 0::52>> -> :minus_infinity
      _ -> :nan
    end, at, left}
  end
  defp read(c, b, order, at, left, deep) when c in ~c"sog" do
    {size, at, left} = read(if(c == ?g, do: ?y, else: ?u), b, order, at, left, deep)
    case b do
      # A copy, or a short name would keep all of the message in the memory.
      <<_::binary-size(^at), text::binary-size(^size), 0, _::binary>> -> if(text?(c, text), do: {:binary.copy(text), at + size + 1, left}, else: throw(:text))
      _ -> throw(:length)
    end
  end
  defp read(?v, b, order, at, left, deep) do
    {signature, at, left} = read(?g, b, order, at, left, deep)
    case types(signature) do
      [type] -> {value, at, left} = read(type, b, order, at, left, deep + 1); {{signature, value}, at, left}
      _ -> throw(:signature)
    end
  end
  defp read({:struct, types}, b, order, at, left, deep) do
    {values, at, left} = each(types, b, order, pad(b, at, 8), left, deep + 1, [])
    {List.to_tuple(values), at, left}
  end
  defp read({:array, ?y}, b, order, at, left, _) do
    {at, stop} = range(b, order, at, 1)
    {:binary.copy(binary_part(b, at, stop - at)), stop, left - 1}
  end
  defp read({:array, type}, b, order, at, left, deep) do
    {at, stop} = range(b, order, at, align(type))
    many(type, b, order, at, stop, left - 1, deep + 1, [])
  end
  defp read({:dict, key, type}, b, order, at, left, deep) do
    {at, stop} = range(b, order, at, 8)
    {pairs, at, left} = many({:struct, [key, type]}, b, order, at, stop, left - 1, deep + 1, [])
    {Map.new(pairs), at, left}
  end

  defp each([], _, _, at, left, _, done), do: {Enum.reverse(done), at, left}
  defp each([type | types], b, order, at, left, deep, done), do: ({value, at, left} = read(type, b, order, at, left, deep); each(types, b, order, at, left, deep, [value | done]))
  defp many(_, _, _, at, at, left, _, done), do: {Enum.reverse(done), at, left}
  defp many(type, b, order, at, stop, left, deep, done) when at < stop, do: ({value, at, left} = read(type, b, order, at, left, deep); many(type, b, order, at, stop, left, deep, [value | done]))
  defp many(_, _, _, _, _, _, _, _), do: throw(:length)

  # The place of the first item of an array, and the end of the last one.
  defp range(b, order, at, align) do
    at = pad(b, at, 4)
    size = fixed(?u, order, b, at)
    at = pad(b, at + 4, align)
    if(at + size <= byte_size(b), do: {at, at + size}, else: throw(:length))
  end
  # The bytes up to the next place for such a value are 0.
  defp pad(b, at, align) do
    case up(at, align) do
      ^at -> at
      to -> size = (to - at) * 8; (case b do <<_::binary-size(^at), 0::size(^size), _::binary>> -> to; _ -> throw(:padding) end)
    end
  end
  for {c, size, sign} <- @fixed, order <- [:little, :big] do
    defp fixed(unquote(c), unquote(order), b, at) do
      case b do
        <<_::binary-size(^at), v::unquote(Macro.var(order, nil))-unquote(Macro.var(sign, nil))-size(unquote(size * 8)), _::binary>> -> v
        _ -> throw(:length)
      end
    end
  end

  defp text?(?s, text), do: String.valid?(text) and :binary.match(text, <<0>>) == :nomatch
  defp text?(?o, text), do: text =~ ~r/\A\/(?:\w++(?:\/\w++)*+)?\z/
  defp text?(?g, text), do: (try do is_list(types(text)) catch _ -> false end)

  # `write` gives `{bytes, place after them}`.
  for {c, size, sign} <- @fixed do
    bits = size * 8
    {least, most} = if(sign == :signed, do: {-(1 <<< (bits - 1)), (1 <<< (bits - 1)) - 1}, else: {0, (1 <<< bits) - 1})
    defp write(unquote(c), v, order, at) when is_integer(v) and v >= unquote(least) and v <= unquote(most) do
      {[zeros(at, unquote(size)), if(order == :little, do: <<v::little-size(unquote(bits))>>, else: <<v::size(unquote(bits))>>)], up(at, unquote(size)) + unquote(size)}
    end
  end
  defp write(?b, v, order, at) when is_boolean(v), do: write(?u, if(v, do: 1, else: 0), order, at)
  defp write(?d, v, order, at) when is_number(v), do: (<<bits::64>> = <<v::float>>; write(?t, bits, order, at))
  defp write(?d, v, order, at) when v in [:nan, :infinity, :minus_infinity], do: write(?t, %{nan: 0x7FF8000000000000, infinity: 0x7FF0000000000000, minus_infinity: 0xFFF0000000000000}[v], order, at)
  defp write(c, v, order, at) when c in ~c"sog" and is_binary(v) do
    text?(c, v) || wrong(c, v)
    {size, at} = write(if(c == ?g, do: ?y, else: ?u), byte_size(v), order, at)
    {[size, v, 0], at + byte_size(v) + 1}
  end
  defp write(?v, {signature, value} = v, order, at) when is_binary(signature) do
    case (try do types(signature) catch _ -> [] end) do
      [type] -> {head, at} = write(?g, signature, order, at); {bytes, at} = write(type, value, order, at); {[head, bytes], at}
      _ -> wrong(?v, v)
    end
  end
  defp write({:struct, types}, v, order, at) when is_tuple(v) and tuple_size(v) == length(types), do: ({bytes, to} = all(types, Tuple.to_list(v), order, up(at, 8)); {[zeros(at, 8), bytes], to})
  defp write({:array, ?y}, v, order, at) when is_binary(v), do: ({size, at} = write(?u, byte_size(v), order, at); {[size, v], at + byte_size(v)})
  defp write({:array, type}, v, order, at) when is_list(v) and type != ?y do
    start = up(up(at, 4) + 4, align(type))
    {bytes, stop} = Enum.map_reduce(v, start, &write(type, &1, order, &2))
    {size, at} = write(?u, stop - start, order, at)
    {[size, zeros(at, align(type)), bytes], stop}
  end
  defp write({:dict, key, type}, v, order, at) when is_map(v), do: write({:array, {:struct, [key, type]}}, Map.to_list(v), order, at)
  defp write(type, v, _, _), do: wrong(type, v)

  defp all(types, values, order, at), do: types |> Enum.zip(values) |> Enum.map_reduce(at, fn {type, value}, at -> write(type, value, order, at) end)
  defp zeros(at, align), do: :binary.copy(<<0>>, up(at, align) - at)
  defp wrong(type, value), do: raise(ArgumentError, "D-Bus: not a value of the type #{name(type)}: #{inspect(value)}")
  defp name({:array, type}), do: "a#{name(type)}"
  defp name({:dict, key, type}), do: "a{#{name(key)}#{name(type)}}"
  defp name({:struct, types}), do: "(#{Enum.map_join(types, &name/1)})"
  defp name(c), do: <<c>>

  # ---- Addresses

  @doc "The places of the sockets in an address of a bus, in its order. What Vole cannot use is left out: other kinds than `unix:path=` and `unix:abstract=`, and one with a wrong escape."
  def addresses(text) do
    for "unix:" <> pairs <- String.split(text, ";"), path = path(for(pair <- String.split(pairs, ","), [key, value] <- [String.split(pair, "=", parts: 2)], do: {key, plain(value, "")})), do: path
  end
  # A name that starts with a zero byte is an abstract one of Linux. `sockaddr_un` has 108 bytes.
  defp path(pairs) do
    path = case {List.keyfind(pairs, "path", 0), List.keyfind(pairs, "abstract", 0)} do
      {{_, "/" <> _ = path}, nil} -> path
      {nil, {_, name}} when is_binary(name) -> <<0, name::binary>>
      _ -> nil
    end
    if(path && byte_size(path) < 108 && Enum.all?(pairs, &elem(&1, 1)), do: path)
  end
  defp plain("", done), do: done
  defp plain(<<?%, hex::binary-2, rest::binary>>, done), do: (case Base.decode16(hex, case: :mixed) do {:ok, byte} -> plain(rest, done <> byte); :error -> nil end)
  defp plain(<<c, rest::binary>>, done) when c in ?0..?9 or c in ?A..?Z or c in ?a..?z or c in ~c"-_/.\\*", do: plain(rest, <<done::binary, c>>)
  defp plain(_, _), do: nil
end
