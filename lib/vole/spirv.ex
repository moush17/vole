defmodule Vole.Spirv do
  @moduledoc false
  # Turns a list of named instructions into SPIR-V, the format of the programs that run on the card.
  #
  # An instruction is `{:OpStore, [operands]}`, or `{id, :OpFAdd, [operands]}` when it makes a result. The type of the
  # result is the first operand. Names, order and kinds of the operands are those of Khronos's `registry/spirv.json`.
  # - id: any term, for example `:color`. It gets its number when it first appears.
  # - enum: a name like `:Vertex`, and a list of names for a mask. The parameters of a name follow it.
  # - literal: an integer, a float (32 bits), a string, or `{:words, binary}` for another size
  @file_name "registry/spirv.json"
  @external_resource @file_name
  json = @file_name |> File.read!() |> JSON.decode!()
  kinds = &for(o <- &1["operands"] || [], do: {String.to_atom(o["kind"]), o["quantifier"]})
  @ops Map.new(json["instructions"], &{String.to_atom(&1["opname"]), {&1["opcode"], kinds.(&1)}})
  number = fn "0x" <> h -> String.to_integer(h, 16); n -> n end
  @enums (for %{"enumerants" => es} = k <- json["operand_kinds"], into: %{} do
    named = for e <- es, n <- [e["enumerant"] | e["aliases"] || []] do
      {String.to_atom(n), {number.(e["value"]), for(p <- e["parameters"] || [], do: {String.to_atom(p["kind"]), nil})}}
    end
    {String.to_atom(k["kind"]), {k["category"], Map.new(named)}}
  end)

  # The other way: the name of a number.
  @codes Map.new(@ops, fn {name, {code, kinds}} -> {code, {name, kinds}} end)
  @names (for %{"enumerants" => es} = k <- json["operand_kinds"], into: %{} do
    {String.to_atom(k["kind"]), Map.new(es, &{number.(&1["value"]), String.to_atom(&1["enumerant"])})}
  end)

  # What a name needs: capabilities and extensions, one of each is enough. An extension that is part of version 1.6 is left out.
  need = fn e -> {for(c <- e["capabilities"] || [], do: String.to_atom(c)), if(e["version"] in [nil, "None"], do: e["extensions"] || [], else: [])} end
  @needs Map.new(json["instructions"], &{String.to_atom(&1["opname"]), need.(&1)})
         |> Map.merge(for %{"enumerants" => es} = k <- json["operand_kinds"], e <- es, n <- [e["enumerant"] | e["aliases"] || []], into: %{} do
           {{String.to_atom(k["kind"]), String.to_atom(n)}, need.(e)}
         end)

  @doc "What an instruction needs, as `{capabilities, extensions}` for each name in it. One of the capabilities is enough. For `:OpCapability` they are those that it brings with it."
  def needs(instruction) do
    {op, operands} = case instruction do {op, os} -> {op, os}; {_, op, os} -> {op, os} end
    kinds = Enum.map(elem(@ops[op], 1), &elem(&1, 0))
    kinds = if :Decoration in kinds, do: [:BuiltIn | kinds], else: kinds
    [@needs[op] | for(v <- operands, n <- List.wrap(v), is_atom(n), k <- kinds, need = @needs[{k, n}], do: need)]
  end

  @doc """
  The instructions of a shader before its first function, in the form that `build/1` takes, with numbers as ids. They tell all that a program must know of a shader.
  A constant has its bytes as `{:words, binary}`. A name that `registry/spirv.json` does not know stays a number, and an instruction that it does not know is left out.
  """
  def head(<<0x07230203::little-32, _version::32, _maker::32, _ids::32, 0::32, rest::binary>>) when rem(byte_size(rest), 4) == 0, do: head(rest, [])
  def head(_), do: raise(ArgumentError, "this is not SPIR-V. It starts with the number 0x07230203, with the small byte first")
  defp head(<<code::little-16, n::little-16, rest::binary>>, found) when n > 0 and byte_size(rest) >= (n - 1) * 4 do
    <<words::binary-size((^n - 1) * 4), rest::binary>> = rest
    case @codes[code] do
      {:OpFunction, _} -> Enum.reverse(found)
      nil -> head(rest, found)
      {op, kinds} ->
        values = values(kinds, words)
        case Enum.find_index(kinds, &(elem(&1, 0) == :IdResult)) do
          nil -> head(rest, [{op, values} | found])
          i -> head(rest, [{Enum.at(values, i), op, List.delete_at(values, i)} | found])
        end
    end
  end
  defp head("", found), do: Enum.reverse(found)
  defp head(_, _), do: raise(ArgumentError, "this SPIR-V is cut off, or it has a wrong length in it")

  defp values([], _), do: []
  defp values(_, ""), do: []
  defp values([{:LiteralContextDependentNumber, _} | _], words), do: [{:words, words}]
  defp values([{:LiteralString, _} | rest], words) do
    [text, _] = :binary.split(words <> <<0>>, <<0>>)
    size = min((div(byte_size(text), 4) + 1) * 4, byte_size(words))
    [text | values(rest, binary_part(words, size, byte_size(words) - size))]
  end
  defp values([{kind, q} | rest] = all, <<n::little-32, words::binary>>) do
    {value, more} = case @enums[kind] do
      nil -> {n, []}
      {"BitEnum", names} -> with(l = for(i <- 0..31, Bitwise.band(n, Bitwise.bsl(1, i)) != 0, do: @names[kind][Bitwise.bsl(1, i)] || Bitwise.bsl(1, i)), do: {l, Enum.flat_map(l, &parameters(names, &1))})
      {_, names} -> with(v = @names[kind][n] || n, do: {v, parameters(names, v)})
    end
    [value | values(more ++ if(q == "*", do: all, else: rest), words)]
  end
  defp parameters(names, name), do: with({_, kinds} <- names[name], do: kinds, else: (_ -> []))

  def build(instructions) do
    {code, ids} = Enum.map_reduce(instructions, %{}, fn i, ids ->
      {result, op, operands} = case i do {op, os} -> {nil, op, os}; {id, op, os} -> {id, op, os} end
      {opcode, kinds} = Map.get(@ops, op) || raise(ArgumentError, "SPIR-V has no #{inspect(op)}")
      (result != nil) == List.keymember?(kinds, :IdResult, 0) || raise ArgumentError, "#{op}: a result id is missing or not allowed"
      operands = if result != nil, do: List.insert_at(operands, Enum.find_index(kinds, &(elem(&1, 0) == :IdResult)), result), else: operands
      {words, ids} = operands(kinds, operands, op, ids)
      words = IO.iodata_to_binary(words)
      # The word count has 16 bits.
      byte_size(words) < 65_535 * 4 || raise ArgumentError, "#{op} has #{div(byte_size(words), 4)} words, and SPIR-V allows 65534. A list in the code is too long"
      {[<<opcode::little-16, div(byte_size(words), 4) + 1::little-16>>, words], ids}
    end)
    # Version 1.6, no registered maker, one more than the highest id.
    IO.iodata_to_binary([for(w <- [0x07230203, 0x00010600, 0, map_size(ids) + 1, 0], do: <<w::little-32>>), code])
  end

  defp operands([], [], _, ids), do: {[], ids}
  defp operands([{_, q} | _], [], _, ids) when q in ["?", "*"], do: {[], ids}
  defp operands([{k, "*"} | _] = all, [v | vs], op, ids), do: operand(k, v, vs, all, op, ids)
  defp operands([{k, _} | rest], [v | vs], op, ids), do: operand(k, v, vs, rest, op, ids)
  defp operands(kinds, values, op, _), do: raise(ArgumentError, "#{op}: wrong number of operands, left are #{inspect(kinds)} and #{inspect(values)}")

  defp operand(kind, v, vs, rest, op, ids) do
    {word, more, ids} = case {kind, @enums[kind]} do
      {_, {category, names}} ->
        found = for n <- List.wrap(v), do: names[n] || raise(ArgumentError, "#{op}: #{inspect(n)} is not a #{kind}")
        category == "BitEnum" or length(found) == 1 || raise ArgumentError, "#{op}: #{kind} takes one name"
        found = Enum.sort(found)
        {<<Enum.reduce(found, 0, fn {n, _}, m -> Bitwise.bor(m, n) end)::little-32>>, Enum.flat_map(found, &elem(&1, 1)), ids}
      {:PairLiteralIntegerIdRef, _} -> {[], [{:LiteralInteger, nil}, {:IdRef, nil}], ids}
      {:PairIdRefLiteralInteger, _} -> {[], [{:IdRef, nil}, {:LiteralInteger, nil}], ids}
      {:PairIdRefIdRef, _} -> {[], [{:IdRef, nil}, {:IdRef, nil}], ids}
      {:LiteralString, _} -> {[v, <<0::size((4 - rem(byte_size(v), 4)) * 8)>>], [], ids}
      {:LiteralSpecConstantOpInteger, _} -> {<<elem(Map.fetch!(@ops, v), 0)::little-32>>, [], ids}
      _ when kind in [:IdRef, :IdResult, :IdResultType, :IdScope, :IdMemorySemantics] ->
        ids = Map.put_new(ids, v, map_size(ids) + 1)
        {<<ids[v]::little-32>>, [], ids}
      _ -> {literal(v), [], ids}
    end
    # A pair is one value for this list and two operands for the card.
    vs = if word == [], do: Tuple.to_list(v) ++ vs, else: vs
    {words, ids} = operands(more ++ rest, vs, op, ids)
    {[word | words], ids}
  end
  defp literal(v) when is_integer(v), do: <<v::little-32>>
  defp literal(v) when is_float(v), do: <<v::float-little-32>>
  defp literal({:words, b}) when rem(byte_size(b), 4) == 0, do: b
end
