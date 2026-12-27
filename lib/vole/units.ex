defmodule Vole.Units do
  @moduledoc false
  # The border between the units of a program and the pixels of the system, for a window with `scale: true`. `k` is the pixels of one unit: 1.5 on a screen with 150 %, and 1 without the option.
  # The state of `Vole` has pixels, and its options have units. The items of a picture come in with `scale:` of `Vole.Drawing.make/2`.

  @doc "What is wrong with `scale:`, or nil."
  def wrong(scale, true), do: if(not is_boolean(scale), do: "true or false. A number is for window: false")
  def wrong(scale, false), do: if(not (is_boolean(scale) or (is_number(scale) and scale >= 0.25 and scale <= 16)), do: "true, false or a number from 0.25 to 16 with window: false")

  @doc "Numbers of a program in pixels: options, a rectangle `{x, y, w, h}` or a size."
  def into(what, k) when k == 1, do: what
  def into(%{} = opts, k), do: Map.new(opts, fn {key, v} -> {key, if(key in [:size, :min, :max] or (key == :at and tuple_size(v) == 4), do: into(v, k), else: v)} end)
  # The edges are rounded and not the width, so two rectangles that touch also touch in pixels.
  def into({x, y, w, h}, k), do: with({l, t} <- {round(x * k), round(y * k)}, do: {l, t, round((x + w) * k) - l, round((y + h) * k) - t})
  # 0 is no limit for `min:` and `max:`.
  def into({w, h}, k), do: {side(w, k), side(h, k)}
  defp side(0, _), do: 0
  defp side(v, k), do: v * k |> round() |> max(1) |> min(16384)

  @doc "The size of a window in units. It covers all pixels but for half of one, and `out(into(size, k), k)` is `size` when k is not under 1."
  def out({w, h}, k), do: if(k == 1, do: {w, h}, else: {least(w, k), least(h, k)})
  defp least(0, _), do: 0
  defp least(v, k), do: max(ceil((v - 0.5) / k - 1.0e-9), 1)

  @doc "An event in units. A place is the unit in which it is."
  def event(event, k)
  def event(event, k) when k == 1, do: event
  def event({:size, w, h}, k), do: with({w, h} <- out({w, h}, k), do: {:size, w, h})
  def event({:mouse, :move, x, y}, k), do: {:mouse, :move, unit(x, k), unit(y, k)}
  def event({:mouse, what, button, x, y}, k), do: {:mouse, what, button, unit(x, k), unit(y, k)}
  def event({:touch, what, id, x, y}, k), do: {:touch, what, id, unit(x, k), unit(y, k)}
  def event({:drop, what, x, y, data}, k), do: {:drop, what, unit(x, k), unit(y, k), data}
  def event(event, _), do: event
  # The middle of the pixel counts.
  defp unit(v, k), do: floor((v + 0.5) / k)

  @doc "The same layout with all places and letters k times as large. The rows break at the same letters."
  def layout(layout, k) when k == 1, do: layout
  def layout(%{ref: ref} = l, k) do
    rows = for row <- Tuple.to_list(l.rows) do
      parts = for {x, w, from, to, level, face, size, glyphs} <- row.parts, do: {x * k, w * k, from, to, level, face, size * k, glyphs}
      %{row | x: row.x * k, y: row.y * k, width: row.width * k, height: row.height * k, baseline: row.baseline * k, parts: parts}
    end
    %{l | rows: List.to_tuple(rows), width: l.width * k, height: l.height * k, tall: l.tall * k, ref: {ref, k}}
  end

  @doc "The boxes and the layouts of a tree of `Vole.access/3` that is checked already."
  def tree(tree, k) when k == 1, do: tree
  def tree({role, id, name, opts}, k), do: {role, id, name, places(opts, k)}
  def tree({role, id, name, opts, children}, k), do: {role, id, name, places(opts, k), Enum.map(children, &tree(&1, k))}
  defp places(opts, k) do
    for {key, v} <- opts do
      {key, case {key, v} do
        {:box, {_, _, _, _}} -> into(v, k)
        {:layout, {x, y, l}} -> {x * k, y * k, layout(l, k)}
        {:layout, [_ | _]} -> for({x, y, l, first} <- v, do: {x * k, y * k, layout(l, k), first})
        _ -> v
      end}
    end
  end
end
