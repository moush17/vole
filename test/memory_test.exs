defmodule Vole.MemoryTest do
  use ExUnit.Case, async: true
  alias Vole.Card.Memory

  test "200,000 random takes and gives: no two places overlap, and at the end each block is one free place" do
    :rand.seed(:exsss, {1, 2, 3})
    me = self()
    new = fn _, _ -> %{} end
    gone = fn _ -> send(me, :gone) end
    # `taken` has the start of each place in its block, so the neighbors are quick to find.
    {m, held} = Enum.reduce(1..200_000, {%Memory{block: 4096 * 64}, {%{}, 0}}, fn _, {m, {held, n}} ->
      if n > 0 and :rand.uniform() < 0.48 do
        i = :rand.uniform(n) - 1
        held_last = held[n - 1]
        {place, held} = Map.pop!(held, i)
        held = if i == n - 1, do: held, else: held |> Map.delete(n - 1) |> Map.put(i, held_last)
        {Memory.give(m, place, gone), {held, n - 1}}
      else
        align = Enum.random([1, 16, 256, 1024])
        size = :rand.uniform(if(:rand.uniform() < 0.01, do: 400_000, else: 3000))
        {{_, _, at, ^size} = place, m} = Memory.take(m, Enum.random([:a, :b]), size, align, new)
        assert rem(at, align) == 0
        {m, {Map.put(held, n, place), n + 1}}
      end
    end)
    {held, _} = held
    for {_, places} <- Enum.group_by(Map.values(held), fn {kind, n, _, _} -> {kind, n} end) do
      places |> Enum.map(fn {_, _, at, size} -> {at, at + size} end) |> Enum.sort() |> Enum.reduce(0, fn {from, to}, last -> assert from >= last; to end)
    end
    assert {used, _, _} = Memory.used(m)
    assert used == Enum.sum_by(Map.values(held), &elem(&1, 3))
    m = Enum.reduce(Map.values(held), m, &Memory.give(&2, &1, gone))
    # One block of each kind stays.
    assert Memory.used(m) == {0, 2 * 4096 * 64, 2}
    assert Enum.all?(m.blocks, fn {_, b} -> b.starts == %{0 => b.size} and :gb_sets.size(b.free) == 1 end)
    assert_received :gone
  end

  test "a large thing has a block of its own, and a place that is given two times raises" do
    {a, m} = Memory.take(%Memory{block: 1000}, :a, 501, 1, fn :a, 501 -> %{} end)
    assert {501, 501, 1} = Memory.used(m)
    {b, m} = Memory.take(m, :a, 500, 1, fn :a, 1000 -> %{} end)
    m = Memory.give(m, a, fn b -> assert b.size == 501 end)
    m = Memory.give(m, b, fn _ -> flunk("the last block stays") end)
    assert_raise ArgumentError, ~r/free already/, fn -> Memory.give(m, {:a, 1, 0, 1000}, fn _ -> :ok end) end
  end
end
