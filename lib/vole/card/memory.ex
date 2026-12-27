defmodule Vole.Card.Memory do
  @moduledoc false
  # Shares out the memory of the card. A card allows about 4,096 pieces of memory, so many buffers and images stand in one block.
  # This part only counts: `new` makes a block, and `gone` destroys one. A block is a map, and its `size` is the only thing that this part needs of it.
  #
  #     {place, memory} = take(memory, kind, size, align, new)
  #     memory = give(memory, place, gone)
  #
  # A place is `{kind, number of the block, at, size}`. A free place next to another one is one place with it again.
  @block 64 * 1024 * 1024

  # `free` has the free places as `{size, at}`, `starts` as `at => size` and `ends` as `end => at`.
  defstruct blocks: %{}, next: 0, block: @block

  @doc "`new.(kind, size)` gives a block as a map. When it raises, nothing changed."
  def take(m, kind, size, align, new) do
    # A large thing gets a block of its own, or one block would hold it and much empty room.
    found = size * 2 <= m.block && Enum.find_value(m.blocks, fn {{k, _} = id, b} -> with(true <- k == kind, {_, _, _} = at <- fit(b, size, align), do: {id, at}) || nil end)
    {{kind, n} = id, {free_at, free_size, at}, m} = found_or_new(found, m, kind, size, new)
    b = m.blocks[id] |> drop(free_at, free_size) |> add(free_at, at - free_at) |> add(at + size, free_at + free_size - at - size)
    {{kind, n, at, size}, put_in(m.blocks[id], b)}
  end
  defp found_or_new({id, at}, m, _, _, _), do: {id, at, m}
  defp found_or_new(_, m, kind, size, new) do
    room = if size * 2 <= m.block, do: m.block, else: size
    b = kind |> new.(room) |> Map.merge(%{size: room, free: :gb_sets.new(), starts: %{}, ends: %{}}) |> add(0, room)
    {{kind, m.next}, {0, room, 0}, %{m | blocks: Map.put(m.blocks, {kind, m.next}, b), next: m.next + 1}}
  end

  # The smallest free place with room, after its start is a multiple of `align`.
  defp fit(b, size, align), do: {size, 0} |> :gb_sets.iterator_from(b.free) |> :gb_sets.next() |> fit_next(size, align)
  defp fit_next(:none, _, _), do: nil
  defp fit_next({{free, from}, rest}, size, align) do
    at = div(from + align - 1, align) * align
    if at + size <= from + free, do: {from, free, at}, else: rest |> :gb_sets.next() |> fit_next(size, align)
  end

  @doc "Gives a place back. A block with nothing in it goes to `gone`, but one normal block of each kind stays."
  def give(m, {kind, n, at, size}, gone) do
    id = {kind, n}
    b = m.blocks[id]
    {b, at, size} = case b.ends do
      %{^at => from} -> {drop(b, from, at - from), from, size + at - from}
      _ -> {b, at, size}
    end
    {b, size} = case b.starts do
      %{^at => _} -> raise ArgumentError, "this place is free already"
      %{} -> case b.starts[at + size] do nil -> {b, size}; more -> {drop(b, at + size, more), size + more} end
    end
    b = add(b, at, size)
    others = fn -> Enum.any?(m.blocks, fn {{k, i}, o} -> k == kind and i != n and o.size == m.block end) end
    if size == b.size and (b.size != m.block or others.()) do
      gone.(b)
      %{m | blocks: Map.delete(m.blocks, id)}
    else
      put_in(m.blocks[id], b)
    end
  end

  @doc "`{bytes in use, bytes of all blocks, number of blocks}`"
  def used(m) do
    all = Enum.sum_by(m.blocks, fn {_, b} -> b.size end)
    {all - Enum.sum_by(m.blocks, fn {_, b} -> Enum.sum(Map.values(b.starts)) end), all, map_size(m.blocks)}
  end

  defp add(b, _, 0), do: b
  defp add(b, at, size), do: %{b | free: :gb_sets.add({size, at}, b.free), starts: Map.put(b.starts, at, size), ends: Map.put(b.ends, at + size, at)}
  defp drop(b, at, size), do: %{b | free: :gb_sets.delete({size, at}, b.free), starts: Map.delete(b.starts, at), ends: Map.delete(b.ends, at + size)}
end
