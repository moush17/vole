defmodule Vole.Spirv do
  @moduledoc """
  Turns a list of named instructions into SPIR-V, the format of the programs that run on the card.

  An instruction is `{:OpStore, [operands]}`, or `{id, :OpFAdd, [operands]}` when it makes a result. The type of the
  result is the first operand. Names, order and kinds of the operands are those of Khronos's `registry/spirv.json`.
  - id: any term, for example `:color`. It gets its number when it first appears.
  - enum: a name like `:Vertex`, and a list of names for a mask. The parameters of a name follow it.
  - literal: an integer, a float (32 bits), a string, or `{:words, binary}` for another size
  """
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

  def build(instructions) do
    {code, ids} = Enum.map_reduce(instructions, %{}, fn i, ids ->
      {result, op, operands} = case i do {op, os} -> {nil, op, os}; {id, op, os} -> {id, op, os} end
      {opcode, kinds} = Map.get(@ops, op) || raise(ArgumentError, "SPIR-V has no #{inspect(op)}")
      (result != nil) == List.keymember?(kinds, :IdResult, 0) || raise ArgumentError, "#{op}: a result id is missing or not allowed"
      operands = if result != nil, do: List.insert_at(operands, Enum.find_index(kinds, &(elem(&1, 0) == :IdResult)), result), else: operands
      {words, ids} = operands(kinds, operands, op, ids)
      words = IO.iodata_to_binary(words)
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
