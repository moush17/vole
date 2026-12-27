defmodule Vole.Arena do
  @moduledoc false
  # One buffer in the memory of the card with the paths of all pictures. A path is a block of bytes (see `Vole.Path`) that never changes, and its md5 is its name.
  # So the same path has one place, also from two processes.
  #
  # A block is here as long as a picture or a frame uses it. `hold/2` and `release/2` count that, and touch no card. `fill/1` then brings the new blocks to the card.
  # They go to places that no frame reads, so the frames go on. When the buffer is full, a new one of two times its size takes its place, and the old one ends with its last frame.
  # All bytes stay in Elixir, so a new card gets them again.
  alias Vole.Card.{Desk, Memory}

  # The shaders count in steps of 96 bytes, because each part of a block then starts at a whole number of its own size.
  @step 96
  @start 4_194_240

  # `blocks` has `{bytes, uses, place or nil}` for each md5.
  defstruct handle: nil, size: @start, memory: nil, blocks: %{}

  @doc "One more use for each of these blocks, `{md5, bytes}`."
  def hold(a, shapes), do: update_in(a.blocks, &Enum.reduce(shapes, &1, fn {key, bytes}, all -> Map.update(all, key, {bytes, 1, nil}, fn {b, uses, place} -> {b, uses + 1, place} end) end))

  @doc "One use less. A block with no use is gone, and its place is free."
  def release(a, shapes) do
    Enum.reduce(shapes, a, fn {key, _}, a ->
      case a.blocks[key] do
        {_, 1, nil} -> %{a | blocks: Map.delete(a.blocks, key)}
        {_, 1, place} -> %{a | blocks: Map.delete(a.blocks, key), memory: Memory.give(a.memory, place, fn _ -> :ok end)}
        {bytes, uses, place} -> put_in(a.blocks[key], {bytes, uses - 1, place})
      end
    end)
  end

  @doc "The place of a block, as a number of steps of 96 bytes."
  def at(a, key), do: with({_, _, {_, _, at, _}} <- a.blocks[key], do: div(at, @step))

  @doc "Brings all blocks with no place to the card. `st` is the state of `Vole`, and this waits for the card."
  def fill(%{arena: a} = st) do
    new = for {key, {bytes, _, nil}} <- a.blocks, do: {key, bytes}
    cond do
      new == [] -> st
      a.handle == nil -> larger(st, a.size)
      true -> case places(a, new) do :full -> larger(st, a.size * 2); a -> upload(%{st | arena: a}, new) end
    end
  end

  @doc "The same for a new card, which has nothing yet."
  def open(%{arena: a} = st), do: fill(%{st | arena: %{a | handle: nil, blocks: Map.new(a.blocks, fn {key, {bytes, uses, _}} -> {key, {bytes, uses, nil}} end)}})

  defp larger(%{arena: a} = st, size) do
    all = for {key, {bytes, _, _}} <- a.blocks, do: {key, bytes}
    case places(%{a | size: size, memory: %Memory{block: size}}, all) do
      :full -> larger(st, size * 2)
      new ->
        {handle, st} = Desk.internal(st, size)
        st = upload(%{st | arena: %{new | handle: handle}}, all)
        if a.handle, do: Desk.let_go(st, [a.handle.id]), else: st
    end
  end

  defp places(a, new) do
    Enum.reduce(new, a, fn {key, bytes}, a ->
      {place, memory} = Memory.take(a.memory, :arena, byte_size(bytes), @step, fn _, size -> if(a.memory.blocks == %{} and size == a.size, do: %{}, else: throw(:full)) end)
      %{a | memory: memory, blocks: Map.update!(a.blocks, key, fn {b, uses, _} -> {b, uses, place} end)}
    end)
  catch
    :full -> :full
  end

  defp upload(%{arena: a} = st, new), do: Desk.add(st, a.handle, for({key, bytes} <- new, do: {at(a, key) * @step, bytes}))
end
