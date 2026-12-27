defmodule Vole.Layers do
  @moduledoc false
  # Groups that the card first draws into an image of their own, a layer, and then puts into the picture as one thing.
  #
  # 1. `Vole.Drawing` makes the items of all groups as if no group has a layer. `new/2` then looks at the boxes of the items and says which groups need one. The others go on as items.
  # 2. An item in a layer stands at the same pixels as on the screen, so the shaders of the items know nothing about layers. An image is as large as the window, and layers beside each other share it.
  #    Only the items in a group with a depth (a matrix of 16 numbers) stand in a flat world of their own. The card draws this world as one image, and then reads it through the matrix.
  # 3. `open/3`, `half/2`, `close/2` and `restart/2` put the draws of `Vole.Paint` into an order: each layer before the pass that reads it. An image is free again when that pass is over.
  #    So groups inside of each other need only two images, and not one for each group.
  # 4. A blend of `Vole.Blends` reads the target around the group. `mix/5` ends the draws that wait there, and its result goes into another image, and from there back into the target.
  #    With such a blend over the picture itself, this target is image 0, the ground, in place of the screen. The last pass puts the ground onto the screen.
  # 5. `behind:` of a group is two passes of `Vole.Filters` that read the target around in the same way, see `behind/6`. The group over the result then stands for the group, so all that cuts the group cuts it too.
  # 6. A filter of `Vole.Filters` is a chain of passes between the image of its group and the quad. A group with a filter has nothing else: `Vole.Drawing` puts its clip, mask, opacity and blend into a group around it.
  #    When such a filter reads items outside of the picture, the group has a world of its own too: the same pixels, moved so that all of them are in the image. Only the last pass draws at the pixels of the world around.
  import Bitwise
  alias Vole.{Blends, Filters}

  # Each layer is a pass, and each pass costs Vole about 10 to 26 us for each image of the window.
  # A blend of `Vole.Blends` has two more, see `mix/5`.
  @layers 1024
  # The images of the layers of a window have at most so many bytes together. Four images are always allowed.
  @bytes 268_435_456
  @four 4
  @step 256
  # The flat world of a depth has so many pixels for one of the screen, when it fits into an image then. With one, an edge between two of them is up to 0.1 wrong.
  @fine 2.0
  # A box around everything, for items whose place nobody knows here.
  @far 1.0e7
  @everywhere {-@far, -@far, @far, @far}

  def everywhere, do: @everywhere

  @doc "Says if the card can have so many images of this size for layers."
  def room?({w, h}, count), do: count <= @four or w * h * 4 * count <= @bytes
  @doc "The images for a window of this size grow in steps of so many pixels, up to `most` of the card. A program that makes a picture does not know `most`, and then only the steps count."
  # Each number is under an atom.
  def stepped({w, h}, most \\ :unknown), do: {min(ceil(w / @step) * @step, most), min(ceil(h / @step) * @step, most)}

  # ---- Which groups get a layer

  @doc """
  The pieces as a flat list, in which `{:into, "", n}`, `{:half, "", n}` and `{:out, "", n}` stand around the pieces of layer `n`, then the places, the clips and the layers.
  `o` has the `places` and the `cuts` as lists of bytes, the `folds` (what `Vole.Drawing` knows about each group with an opacity, a mask, a blend or a depth, by its number), the `size` of the picture, and three functions:
  `spots` reads the places, `boxes` gives the boxes of a piece on the screen, and `apart` says if no two of these pieces can touch.

  A layer has the `box` that it covers on the screen, its `place`, its `alpha` and its `blend`. `top` says that no other layer is around it, and `cut` that its mask is a clip. With a depth, `own` is the size of its flat world, and `inv` brings a pixel of the screen there.
  `behind` has the `passes` for what is below it, and the box that shows of its world (`seen`), which is nil for that of the picture.
  `passes` are those of its filters. Each one has the pixels that it draws (`rect`), those of the image that it reads (`from`), those of the image before that one (`before`), and the `shift` from `rect` to these two.
  """
  def new(pieces, o) do
    {pieces, used} = judge(pieces, o, %{})
    if used == %{} do
      {pieces, o.places, o.cuts, []}
    else
      o = Map.put(o, :used, used)
      {_, worlds} = worlds(pieces, Map.merge(o, %{read: o.spots.(o.places), plane: false}), with({w, h} <- o.size, do: {0, 0, w, h}), %{})
      o = Map.put(o, :worlds, worlds)
      {places, cuts} = {places(o, worlds), cuts(o, worlds)}
      {pieces, {_, layers}} = flat(pieces, Map.merge(o, %{read: o.spots.(places), world: nil, outer: nil}), {0, []})
      count = length(layers) + 2 * Enum.count(layers, &Blends.reads?(&1.blend)) + 2 * Enum.count(layers, & &1.behind) + Enum.sum_by(layers, &length(&1.passes))
      count <= @layers || raise ArgumentError, "this picture asks too much of the card: its groups need #{count} layers, and at most #{@layers} are allowed. A blend that reads what is below counts as three, behind: counts two more, and a group with filters counts one more for each :colors and :shader and two more for each :blur and :shadow"
      {pieces, places, cuts, Enum.reverse(layers)}
    end
  end

  # First the groups inside.
  defp judge(pieces, o, used) do
    Enum.flat_map_reduce(pieces, used, fn
      {:layer, id, must, inner, mask}, used ->
        {inner, used} = judge(inner, o, used)
        {mask, used} = if(mask, do: judge(mask, o, used), else: {nil, used})
        %{blend: blend, cut: cut, passes: passes, behind: behind} = o.folds[id]
        beside = Blends.beside?(blend) or Enum.any?(passes, & &1.fill)
        cond do
          (inner == [] and behind == [] and not beside) or (mask == [] and (cut or not beside)) -> {[], used}
          must == :filter or must or layer?(inner, blend, o) -> {[{:layer, id, must, inner, mask}], Map.put(used, id, true)}
          blend == :over -> {inner, used}
          true -> {Enum.map(inner, &{:blended, blend, &1}), used}
        end
      piece, used -> {[piece], used}
    end)
  end
  # A blend inside mixes with this group only, and not with what is below it.
  defp layer?(inner, blend, o) do
    Enum.any?(inner, &match?({:blended, _, _}, &1)) or blends?(inner, o.folds) or (blend != :over and Enum.any?(inner, &(match?({:layer, _, _, _, _}, &1) or match?({:shape, :sum, _, _, _, _}, &1)))) or
      (several?(inner) and not o.apart.(inner))
  end
  @doc "Does a group in these pieces mix in another way than `:over`, or read what is below it?"
  def blends?(pieces, folds), do: Enum.any?(pieces, &(match?({:layer, _, _, _, _}, &1) and (folds[elem(&1, 1)].blend != :over or folds[elem(&1, 1)].behind != [])))
  @doc "Can these pieces touch each other? All places of a `:many` are one piece."
  def several?([]), do: false
  def several?([piece]), do: match?({:many, _, _, _}, piece)
  def several?(_), do: true

  # The places: the opacity of the groups up to the next layer, no clip that the layer has already, and the numbers of the flat world.
  defp places(o, worlds) do
    # The matrix of these two is a turn only.
    turns = Map.new(for(<<_::binary-56, n::little-32, _::binary-4>> <- o.cuts, do: {n, true}) ++ for({id, %{depth: d, place: n}} <- o.folds, d != nil, is_map_key(o.used, id), do: {n, true}))
    swept(o.places, ranges(o, :places), fn <<m::binary-16, _::binary-16, u::float-little-32, v::float-little-32, dx::float-little-32, dy::float-little-32, time::binary-8, clip::little-32, turn::binary>>, n, %{alpha: a, strip: strip, world: id} ->
      {f, {x, y}} = moved(worlds, id)
      m = if(f == 1 or is_map_key(turns, n), do: m, else: for(<<v::float-little-32 <- m>>, into: <<>>, do: <<v * f::float-little-32>>))
      alpha = <<a::float-little-32>>
      <<m::binary, alpha::binary, alpha::binary, alpha::binary, alpha::binary, u * f + x::float-little-32, v * f + y::float-little-32, dx * f::float-little-32, dy * f::float-little-32, time::binary, if(clip == strip, do: 0, else: clip)::little-32, turn::binary>>
    end)
  end
  defp cuts(o, worlds) do
    swept(o.cuts, ranges(o, :cuts), fn <<inv::binary-16, u::float-little-32, v::float-little-32, a::binary-28, next::little-32, b::binary>>, _, %{strip: strip, world: id} ->
      {f, _} = moved(worlds, id)
      <<for(<<v::float-little-32 <- inv>>, into: <<>>, do: <<v / f::float-little-32>>)::binary, u * f::float-little-32, v * f::float-little-32, a::binary, if(next == strip, do: 0, else: next)::little-32, b::binary>>
    end)
  end
  defp moved(worlds, id), do: with(%{^id => %{f: f, off: off}} <- worlds, do: {f, off}, else: (_ -> {1, {0, 0}}))
  # The numbers of the groups grow from the outer one to the inner one, so these ranges stand in their order.
  defp ranges(o, key), do: for({id, f} <- Enum.sort_by(o.folds, &elem(&1, 0)), {from, to} = f[key], to > from, do: {from, to, {id, f, is_map_key(o.used, id), is_map_key(o.worlds, id)}})

  # Goes through a list one time and changes what stands in a range. `value` is that of the inner one.
  defp swept(list, ranges, fun) do
    {list, _} = list |> Enum.with_index() |> Enum.map_reduce({ranges, []}, fn {bytes, n}, {ranges, stack} ->
      {ranges, stack} = enter(ranges, Enum.drop_while(stack, &(elem(&1, 0) <= n)), n)
      {with([{_, value} | _] when value != nil <- stack, do: fun.(bytes, n, value), else: (_ -> bytes)), {ranges, stack}}
    end)
    list
  end
  # The places in a `:many` stay.
  defp enter([{from, to, {_, %{many: true}, _, _}} | rest], stack, n) when from <= n, do: enter(rest, [{to, nil} | stack], n)
  defp enter([{from, to, {id, f, layer?, world?}} | rest], stack, n) when from <= n do
    around = with([{_, v} | _] <- stack, do: v, else: (_ -> %{alpha: 1.0, strip: nil, world: nil}))
    value = if layer?, do: %{alpha: 1.0, strip: f.clip, world: if(world?, do: id, else: around.world)}, else: %{around | alpha: around.alpha * f.opacity}
    enter(rest, [{to, value} | stack], n)
  end
  defp enter(ranges, stack, _), do: {ranges, stack}

  # The box of these pieces in the numbers of `Vole.Drawing`, and the world of each group with a depth or a filter in them. The inner ones come first. `need` is the box that the picture or a filter around can show of them.
  # In a depth (`plane`) a filter has no world of its own, because all of it stands in the image of the depth.
  defp worlds(pieces, o, need, all) do
    {boxes, all} = Enum.map_reduce(pieces, all, fn
      {:layer, id, :filter, inner, _}, all ->
        f = o.folds[id]
        {whole, need} = {need, inside([need | f.fence])}
        [seen | _] = needs(need, f.passes, 1, whole)
        {box, all} = worlds(inner, o, seen, all)
        areas = chain(box, need, f.passes, 1, whole)
        {areas && List.last(areas), if(o.plane, do: all, else: Map.put(all, id, moved_in(areas, o.size, seen)))}
      {:layer, id, _, inner, mask}, all ->
        f = o.folds[id]
        {o, need} = if(f.depth, do: {%{o | plane: true}, @everywhere}, else: {o, need})
        {box, all} = worlds(inner, o, need, all)
        {mask, all} = if(mask, do: worlds(mask, o, need, all), else: {@everywhere, all})
        case f.depth do
          # In the plane of a depth, what is below shows no further than the items do. Else the plane had no end.
          # A filter inside reads what the mask cuts after it, and the plane must have that.
          nil -> {inside([if(f.behind == [] or o.plane, do: box, else: @everywhere), if(mask && o.plane, do: with(n <- read(inner, o), do: grown(mask, {n, n})), else: mask) | f.fence]), all}
          depth -> with(world <- box && world(box, depth, o.size), do: {world && world.quad, Map.put(all, id, world)})
        end
      piece, all -> {around(o.boxes.(piece, o.read)), all}
    end)
    {around(boxes), all}
  end

  # How far the filters in these pieces read together.
  defp read(pieces, o) do
    pieces |> Enum.map(fn {:layer, id, :filter, inner, _} -> elem(Filters.around(%{reach: {Filters.reach(o.folds[id].passes), 0}}, 1), 0) + read(inner, o); {:layer, _, _, inner, _} -> read(inner, o); _ -> 0 end) |> Enum.max(fn -> 0 end)
  end

  # The boxes that the passes of a filter need, when `need` shows of the last one: first that of the group, and then that of each pass. A shader of the program can read all of `whole`.
  defp needs(need, passes, f, whole), do: passes |> Enum.reverse() |> Enum.scan(need, &if(&1[:whole], do: around([&2, whole]), else: grown(&2, Filters.around(&1, f)))) |> Enum.reverse() |> Kernel.++([need])
  # The pixels of the group and of each pass, or nil when nothing shows. All of them stand in `room`. A pass that fills clear pixels changes all that is needed.
  defp chain(box, need, passes, f, whole, room \\ @everywhere) do
    boxes = Enum.scan([box | passes], &if(&1.fill, do: @everywhere, else: grown(&2, Filters.around(&1, f))))
    areas = boxes |> Enum.zip(needs(need, passes, f, whole)) |> Enum.map(fn {box, need} -> with({l, t, r, b} <- inside([box, need, room]), do: {floor(l), floor(t), ceil(r), ceil(b)}) end)
    # An image has at least one pixel, also with no item in it.
    with({l, t, _, _} <- List.last(areas), do: Enum.map(areas, &(&1 || {l, t, l + 1, t + 1})))
  end
  defp grown(nil, _), do: nil
  defp grown({l, t, r, b}, {x, y}), do: {l - x, t - y, r + x, b + y}
  defp shifted({l, t, r, b}, {x, y}), do: {l + x, t + y, r + x, b + y}
  # The world of a group with a filter. Its images are no larger than the picture when the picture holds all areas.
  # `seen` is what the filter reads of it.
  defp moved_in(nil, _, _), do: %{f: 1, off: {0, 0}, areas: nil}
  defp moved_in(areas, {wide, high}, seen) do
    {areas, [last]} = Enum.split(areas, -1)
    {l, t, r, b} = around(areas)
    off = if(l >= 0 and t >= 0 and r <= wide and b <= high, do: {0, 0}, else: {-l, -t})
    %{f: 1, off: off, areas: Enum.map(areas, &shifted(&1, off)), last: last, seen: shifted(seen, off)}
  end
  # The same areas as they are now, and the world: those of the group and of all passes but the last one in its own world, and that of the last one in the world around.
  defp seats(id, inner, f, o) do
    case o.worlds do
      %{^id => %{areas: nil}} -> nil
      # A mask can make the group around smaller than what the filter gives, and its image can end there.
      %{^id => %{areas: areas, last: last} = world} -> with({l, t, r, b} <- inside([shifted(last, off(o.world)), o.outer || @everywhere]), do: {areas, {floor(l), floor(t), ceil(r), ceil(b)}, world})
      # The world of a depth has all that the filters in it read, see `world/3`.
      _ -> with(room <- with({w, h} <- o.world.size, do: {0, 0, w, h}), [_ | _] = all <- chain(all(inner, %{o | outer: room}), o.outer, f.passes, o.world.f, room, room), {areas, [last]} <- Enum.split(all, -1), do: {areas, last, o.world})
    end
  end
  defp off(world), do: if(world, do: world.off, else: {0, 0})
  defp wide({l, t, r, b}), do: {l, t, r - l, b - t}

  # The flat list, with the boxes of the layers in the numbers that they have now. A layer that nobody can see goes.
  defp flat(pieces, o, all) do
    Enum.flat_map_reduce(pieces, all, fn
      {:layer, id, :filter, inner, _}, all ->
        f = o.folds[id]
        case seats(id, inner, f, o) do
          nil -> {[], all}
          {[from | _] = areas, last, world} ->
            {inner, {n, layers}} = flat(inner, %{o | world: world, outer: from}, all)
            {{x, y}, {u, v}, count} = {world.off, off(o.world), length(areas)}
            passes = for {{p, from, before, rect}, i} <- Enum.zip([f.passes, areas, [from | areas], tl(areas) ++ [last]]) |> Enum.with_index(1),
              do: Map.merge(p, %{rect: wide(rect), from: wide(from), before: wide(before), away: {x - u, y - v}, shift: if(i == count, do: {x - u, y - v}, else: {0, 0}), reads: p.reads * world.f})
            layer = %{box: last, own: nil, inv: nil, place: f.place, alpha: 1, blend: :over, mask: false, cut: false, top: o.outer == nil, passes: passes, behind: nil}
            {[{:into, "", n} | inner] ++ [{:out, "", n}], {n + 1, [layer | layers]}}
        end
      {:layer, id, _, inner, mask}, all ->
        f = o.folds[id]
        world = f.depth && o.worlds[id]
        beside = Blends.beside?(f.blend)
        # A sheet behind the eye shows nothing, and this blend also changes what is beside it.
        {f, inner, mask} = if(beside and f.depth && world == nil, do: {%{f | depth: nil}, [], nil}, else: {f, inner, mask})
        box = cond do
          beside -> inside([o.outer || @everywhere, if(f.cut, do: all(mask, o), else: @everywhere) | f.fence])
          f.depth && world == nil -> nil
          true -> box(inner, mask, f, world, o)
        end
        case box do
          nil -> {[], all}
          box ->
            within = if(world, do: %{o | world: world, outer: with({w, h} <- world.size, do: {0, 0, w, h})}, else: %{o | outer: box})
            {inner, all} = flat(inner, within, all)
            {mask, {n, layers}} = if(mask, do: flat(mask, within, all), else: {nil, all})
            layer = %{box: box, own: world && world.size, inv: world && inverse(f.depth, world, o.world), place: f.place, alpha: f.opacity, blend: f.blend, mask: mask != nil, cut: f.cut, top: o.outer == nil, passes: [], behind: if(f.behind != [], do: glass(f.behind, o.world))}
            {[{:into, "", n} | inner] ++ if(mask, do: [{:half, "", n} | mask], else: []) ++ [{:out, "", n}], {n + 1, [layer | layers]}}
        end
      piece, all -> {[piece], all}
    end)
  end
  defp glass(passes, world) do
    f = if(world, do: world.f, else: 1)
    seen = case world do nil -> nil; %{seen: seen} -> seen; %{size: {w, h}} -> {0, 0, w, h} end
    %{seen: seen, passes: for(p <- passes, do: Map.merge(p, %{shift: {0, 0}, reads: p.reads * f, around: Filters.around(p, f)}))}
  end
  defp box(_, _, _, %{quad: {l, t, r, b}}, %{world: w}) do
    {f, {x, y}} = if(w, do: {w.f, w.off}, else: {1, {0, 0}})
    {l * f + x - 1, t * f + y - 1, r * f + x + 1, b * f + y + 1}
  end
  defp box(inner, mask, f, nil, o), do: inside([if(f.behind == [], do: all(inner, o), else: o.outer || @everywhere), if(mask, do: all(mask, o), else: @everywhere) | f.fence])
  defp all(pieces, o) do
    around(Enum.map(pieces, fn
      {:layer, id, :filter, inner, _} -> with({_, last, _} <- seats(id, inner, o.folds[id], o), do: last)
      {:layer, id, _, inner, mask} -> with(f <- o.folds[id], do: if(f.depth, do: o.worlds[id] && box(nil, nil, f, o.worlds[id], o), else: box(inner, mask, f, nil, o)))
      piece -> around(o.boxes.(piece, o.read))
    end))
  end
  defp around(boxes), do: Enum.reduce(boxes, nil, fn nil, all -> all; box, nil -> box; {a, b, c, d}, {l, t, r, q} -> {min(a, l), min(b, t), max(c, r), max(d, q)} end)
  defp inside(boxes) do
    Enum.reduce(boxes, @everywhere, fn
      box, all when box == nil or all == nil -> nil
      {a, b, c, d}, {l, t, r, q} -> with({l, t, r, q} when l < r and t < q <- {max(a, l), max(b, t), min(c, r), min(d, q)}, do: {l, t, r, q}, else: (_ -> nil))
    end)
  end

  # ---- A depth. The matrix has three rows here, because an item has no height over its plane: {x, y, 1} of the plane to {x * w, y * w, w} of the screen. A point with w under 0 is behind the eye.

  @doc "The product of two matrices of three rows."
  def times({a, b, c}, m), do: {row(a, m), row(b, m), row(c, m)}
  defp row({x, y, z}, {{a, b, c}, {d, e, f}, {g, h, i}}), do: {x * a + y * d + z * g, x * b + y * e + z * h, x * c + y * f + z * i}

  @doc "The same matrix with 1 as its largest number. Only the ratios of the numbers count, and very small ones have no way back in floats."
  def even(m) do
    most = largest(m)
    if most > 0, do: m |> Tuple.to_list() |> Enum.map(fn {x, y, z} -> {x / most, y / most, z / most} end) |> List.to_tuple(), else: m
  end

  @doc "The way back for a matrix of `even/1`, or nil when it is flat."
  def back({{a, b, c}, {d, e, f}, {g, h, i}}) do
    det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
    # The numbers of a normal picture go to about 1/10,000 for the row of w, so this is far under each good one.
    if abs(det) > 1.0e-15 do
      k = 1 / det
      {{(e * i - f * h) * k, (c * h - b * i) * k, (b * f - c * e) * k}, {(f * g - d * i) * k, (a * i - c * g) * k, (c * d - a * f) * k}, {(d * h - e * g) * k, (b * g - a * h) * k, (a * e - b * d) * k}}
    end
  end
  defp largest({a, b, c}), do: Enum.max(for {x, y, z} <- [a, b, c], v <- [x, y, z], do: abs(v))

  @doc "How many pixels of the screen one unit of the plane has at most, where the picture can show the plane. The items are made for this scale."
  def scale(m, inv, {w, h}) do
    found = for i <- 0..4, j <- 0..4, {x, y, z} = to(inv, {w * i / 4, h * j / 4}), z > 0, do: grow(m, {x / z, y / z})
    found |> Enum.max(fn -> 1.0 end) |> max(0.125) |> min(8.0)
  end
  defp to({{a, b, c}, {d, e, f}, {g, h, i}}, {x, y}), do: {a * x + b * y + c, d * x + e * y + f, g * x + h * y + i}
  # The scale of the matrix near a point of the plane.
  defp grow({{a, b, _}, {d, e, _}, {g, h, _}} = m, p) do
    {x, y, w} = to(m, p)
    if w > 0 do
      {x, y} = {x / w, y / w}
      {a, b, c, d} = {(a - x * g) / w, (d - y * g) / w, (b - x * h) / w, (e - y * h) / w}
      {sum, det} = {a * a + b * b + c * c + d * d, a * d - b * c}
      :math.sqrt((sum + :math.sqrt(max(sum * sum - 4 * det * det, 0))) / 2)
    else
      0.0
    end
  end

  # The flat world for items in this box: how much larger it is than the items were made (`f`, at most 2), what comes to each point (`off`), its size in pixels, and the box on the screen. nil when all of it is behind the eye or beside the picture.
  # shortcut: when the part before the eye is larger than the picture, only what the picture can show gets drawn. A window that grows later shows no more of it up to the next picture.
  defp world({l, t, r, b}, %{m: m} = depth, {wide, high} = size) do
    corners = for {x, y} <- [{l, t}, {r, t}, {r, b}, {l, b}], do: {{x, y}, to(m, {x, y})}
    near = 1.0e-9 * (corners |> Enum.map(fn {_, {_, _, w}} -> abs(w) end) |> Enum.max())
    seen = cut(corners, fn {_, _, w} -> w - near end)
    seen = if fits?(seen, size), do: seen, else: with({l, t, r, b} <- sight(depth, size), do: Enum.reduce([fn {x, _, w} -> x - l * w end, fn {x, _, w} -> r * w - x end, fn {_, y, w} -> y - t * w end, fn {_, y, w} -> b * w - y end], seen, &cut(&2, &1)))
    if match?([_, _, _ | _], seen) do
      # A filter reads more of the plane than what shows.
      {l, t, r, b} = if(depth.near == 0, do: plane(seen), else: inside([{l, t, r, b}, grown(plane(seen), {depth.near, depth.near})]))
      f = Enum.min([@fine, @fine * (seen |> Enum.map(fn {p, _} -> grow(m, p) end) |> Enum.max() |> max(1.0e-3)), max(wide - 4, 1) / max(r - l, 1.0e-6), max(high - 4, 1) / max(b - t, 1.0e-6)])
      {x, y} = {floor(l * f) - 1, floor(t * f) - 1}
      {us, vs} = seen |> Enum.map(fn {_, {x, y, w}} -> {held(x / w), held(y / w)} end) |> Enum.unzip()
      %{f: f, off: {-x, -y}, size: {min(ceil(r * f) + 1 - x, max(wide, 4)), min(ceil(b * f) + 1 - y, max(high, 4))}, quad: depth.reach.({Enum.min(us), Enum.min(vs), Enum.max(us), Enum.max(vs)})}
    end
  end
  defp held(v), do: v |> max(-@far) |> min(@far)
  defp plane(seen), do: with({xs, ys} <- seen |> Enum.map(&elem(&1, 0)) |> Enum.unzip(), do: {Enum.min(xs), Enum.min(ys), Enum.max(xs), Enum.max(ys)})
  defp fits?([], _), do: true
  defp fits?(seen, {w, h}), do: with({l, t, r, b} <- plane(seen), do: r - l <= w - 4 and b - t <= h - 4)
  # The part of the screen from which the group can come into the picture in its motion. The filters around it read `rim` pixels more.
  defp sight(%{motion: {dx, dy, turn}, pivot: {u, v}, rim: rim}, {w, h}) do
    if turn == 0 do
      {min(-dx, 0) - 1 - rim, min(-dy, 0) - 1 - rim, w + max(-dx, 0) + 1 + rim, h + max(-dy, 0) + 1 + rim}
    else
      far = Enum.max(for x <- [0, w], y <- [0, h], do: :math.sqrt((x - u) ** 2 + (y - v) ** 2)) + abs(dx) + abs(dy) + 1 + rim
      {u - far, v - far, u + far, v + far}
    end
  end
  # The part of a flat shape where `side` is not under 0.
  defp cut([], _), do: []
  defp cut(points, side) do
    points |> Enum.zip(tl(points) ++ [hd(points)]) |> Enum.flat_map(fn {{{x, y}, {a, b, c} = p} = one, {{u, v}, {d, e, f} = q}} ->
      {s, t} = {side.(p), side.(q)}
      between = if (s >= 0) != (t >= 0) do
        k = s / (s - t)
        [{{x + (u - x) * k, y + (v - y) * k}, {a + (d - a) * k, b + (e - b) * k, c + (f - c) * k}}]
      else
        []
      end
      if(s >= 0, do: [one | between], else: between)
    end)
  end

  # From a pixel of the world around, counted from the point `pivot`, to a pixel of the flat world.
  defp inverse(%{inv: inv, pivot: {u, v}}, %{f: f, off: {x, y}}, around) do
    k = if(around, do: 1 / around.f, else: 1)
    m = {{f, 0, x}, {0, f, y}, {0, 0, 1}} |> times(inv) |> times({{k, 0, u}, {0, k, v}, {0, 0, 1}})
    # Only the ratios of these numbers count, so they get a good size for 32 bits.
    most = max(largest(m), 1.0e-300)
    m |> Tuple.to_list() |> Enum.flat_map(&Tuple.to_list/1) |> Enum.map(&(&1 / most))
  end

  # ---- The order of the passes. Each frame is a target that is not ready yet, the inner one first. The draws of the inner one are not in it, so a picture with no layer pays nothing for this.
  # `held` are the images that its waiting draws read, and `half` is the image of the items of a group while its mask is drawn.

  @doc "The start for these pictures of one window with this size, each with its `pieces` and `layers`."
  def plan(pics, {w, h}) do
    deep = pics |> Enum.map(&deep(&1.pieces)) |> Enum.max(fn -> 0 end)
    mixed = for %{layers: all} <- pics, layer <- all, below?(layer), do: layer
    glass = Enum.any?(mixed, & &1.behind)
    passes = for %{layers: all} <- pics, %{passes: passes} <- all, p <- passes, uniq: true, do: p.also
    # The result of a blend and of a filter needs one more, and that of a shadow and of `behind:` two.
    spare = cond do true in passes or glass -> 2; mixed != [] or passes != [] -> 1; true -> 0 end
    %{frames: [if(Enum.any?(mixed, & &1.top), do: frame(0, {0, 0, w, h}), else: frame(:screen, nil))], steps: [{:sums, 0}], image: 0, spare: spare, cap: max(@four, deep + 1 + spare)}
  end
  @doc "Does this picture need a ground, because one of its groups reads the picture itself?"
  def ground?(pic), do: Enum.any?(pic.layers, &(&1.top and below?(&1)))
  @doc "The same picture with `:over` in place of these blends, and with no `behind:` there."
  def over(pic), do: %{pic | layers: for(l <- pic.layers, do: if(l.top and below?(l), do: %{l | blend: if(Blends.reads?(l.blend), do: :over, else: l.blend), cut: false, behind: nil}, else: l))}
  defp below?(layer), do: layer.behind != nil or Blends.reads?(layer.blend)
  defp frame(to, area), do: %{to: to, area: area, begun: false, waits: [], held: [], half: nil}

  @doc "How many layers stand inside of each other at most. A mask counts as one more."
  def deep(pieces) do
    {_, _, most} = Enum.reduce(pieces, {0, [], 0}, fn
      {:into, _, _}, {now, open, most} -> {now + 1, [1 | open], max(most, now + 1)}
      {:half, _, _}, {now, [n | open], most} -> {now + 1, [n + 1 | open], max(most, now + 1)}
      {:out, _, _}, {now, [n | open], most} -> {now - n, open, most}
      _, all -> all
    end)
    most
  end

  @doc "The next draws go into a new layer with this area: `{left, top, width, height}`."
  def open(%{frames: [top | rest]} = plan, draws, area) do
    plan = %{plan | frames: [frame(nil, area), %{top | waits: draws} | rest]}
    # Each open target will need an image, so one must be free for each of them.
    {if(length(taken(plan)) + Enum.count(plan.frames, &(&1.to == nil)) + plan.spare > plan.cap, do: flush(plan), else: plan), []}
  end
  @doc "The layer is ready, and the next draws are those of its mask."
  def half(%{frames: [%{area: area} | _]} = plan, draws) do
    {image, %{frames: [top | rest]} = plan, draws} = closed(plan, draws)
    open(%{plan | frames: [%{top | half: {image, area}} | rest]}, draws, area)
  end
  @doc "The layer is ready: its image, the one of its mask or nil, the plan, and the draws of the target around it, which must get one that reads them."
  def close(%{frames: [%{area: area} | _]} = plan, draws) do
    {image, %{frames: [top | rest]} = plan, draws} = closed(plan, draws)
    {images, held} = if(top.half, do: {{elem(top.half, 0), image}, [top.half]}, else: {{image, nil}, []})
    {images, %{plan | frames: [%{top | half: nil, held: [{image, area} | held] ++ top.held} | rest]}, draws}
  end
  @doc """
  The pass of a blend that reads the target around, after `close/2` gave the `images` of the group. `area` is the box of the group, and `draw` makes the draw for the image of this target.
  It gives this image, the one with the result, and the plan. The next draw must put the result into the target.
  """
  def mix(plan, draws, images, area, draw) do
    %{frames: [open | rest]} = plan = readable(plan, draws, images)
    made = target(%{frame(nil, area) | waits: [draw.(open.to)], held: [{open.to, area} | open.held]}, plan)
    {open.to, made.to, %{plan | frames: [%{open | held: [{made.to, area}]} | rest], steps: [step(made) | plan.steps]}}
  end
  # Ends the draws that wait in the target around, which then holds only these images.
  defp readable(%{frames: [top | rest]} = plan, draws, images) do
    below = target(%{top | waits: draws}, plan)
    steps = if(draws == [] and below.begun, do: plan.steps, else: [step(below) | plan.steps])
    %{plan | frames: [%{below | waits: [], begun: true, held: for({n, _} = one <- top.held, n in Tuple.to_list(images), do: one)} | rest], steps: steps}
  end
  @doc """
  The two passes for `behind:` of a group, after `close/2` gave its `images`: the image that stands for the group then, both passes with the images that each one reads, and the plan.
  `size` is that of the layers and `window` that of the picture. `draw` is as in `filter/4`. No draw waits in the target around after this.
  """
  def behind(plan, draws, {image, _} = images, layer, {size, {w, h}}, draw) do
    %{behind: %{passes: [one, %{around: {_, high}} = two], seen: seen}} = layer
    %{frames: [open | rest]} = plan = readable(plan, draws, images)
    {seen, all, group} = {seen || {0, 0, w, h}, sides(open.area), seat(layer, size)}
    from = part([all, seen], all)
    to = part([sides(group), from], from)
    first = part([grown(to, {0, high}), from], to)
    # What is cut goes on there, and on all other sides nothing is.
    {{l, t, r, b}, {l2, t2, r2, b2}} = {from, seen}
    numbers = [0, 0, 0, 0, if(l > l2, do: l, else: -@far), if(t > t2, do: t, else: -@far), if(r < r2, do: r, else: @far), if(b < b2, do: b, else: @far) | List.duplicate(0, 12)]
    [from, to, first] = Enum.map([from, to, first], &wide/1)
    one = Map.merge(one, %{rect: first, from: from, before: from, numbers: numbers})
    two = Map.merge(two, %{rect: to, from: first, before: group, numbers: numbers})
    a = target(%{frame(nil, first) | waits: [draw.(one, 0, [open.to])], held: [{open.to, first} | open.held]}, plan)
    plan = %{plan | frames: [%{open | held: [{a.to, first} | open.held]} | rest]}
    b = target(%{frame(nil, to) | waits: [draw.(two, Filters.quads(one), [a.to, image])], held: [{a.to, first}, {image, to}]}, plan)
    {b.to, [{one, [open.to]}, {two, [a.to, image]}], %{plan | frames: [%{open | held: [{b.to, to} | List.keydelete(open.held, image, 0)]} | rest], steps: [step(b), step(a) | plan.steps]}}
  end
  # The whole pixels in all of these, or the first pixel of `other` when there are none.
  defp part(boxes, {x, y, _, _}), do: with({l, t, r, b} <- inside(boxes), do: {floor(l), floor(t), ceil(r), ceil(b)}, else: (_ -> {x, y, x + 1, y + 1}))
  defp sides({l, t, w, h}), do: {l, t, l + w, t + h}
  @doc """
  The passes of the filters of a group, after `close/2` gave its `image`: the image that stands for the group then, each pass with the images that it reads, and the plan. `draw` makes the draw of a pass from the pass, how many quads the passes before it are, and these images.
  """
  def filter(plan, image, %{passes: passes}, draw) do
    {{image, _}, {reads, plan}, _} = Enum.zip(passes, tl(passes) ++ [nil]) |> Enum.reduce({{image, nil}, {[], plan}, 0}, fn {p, next}, {{image, before}, {all, %{frames: [top | rest]} = plan}, n} ->
      reads = [image | if(p.also, do: [before], else: [])]
      made = target(%{frame(nil, p.rect) | waits: [draw.(p, n, reads)], held: for(n <- reads, do: {n, p.rect})}, plan)
      # The image of the group is the first one that is held, see `close/2`. A shadow holds two.
      held = [{made.to, p.rect} | if(next && next.also, do: [{image, p.from}], else: [])] ++ Enum.drop(top.held, length(reads))
      {{made.to, image}, {[{p, reads} | all], %{plan | frames: [%{top | held: held} | rest], steps: [step(made) | plan.steps]}}, n + Filters.quads(p)}
    end)
    {image, Enum.reverse(reads), plan}
  end
  @doc "The image of the sums starts again as number `image`, so all draws up to here must be ready."
  def restart(%{image: image} = plan, draws, image), do: {plan, draws}
  def restart(%{frames: [top | rest]} = plan, draws, image) do
    plan = flush(%{plan | frames: [%{top | waits: draws} | rest]})
    {%{plan | steps: [{:sums, image} | plan.steps], image: image}, []}
  end
  @doc """
  The passes in their order: `{:sums, image}` or `{target, area, new, draws}`. `new` says that the target must be made empty first.
  With a ground, the draw `last` puts it onto the screen. This step has `:ground` as its area.
  """
  def steps(%{frames: [top]} = plan, draws, last) do
    steps = flush(%{plan | frames: [%{top | waits: draws}]}).steps
    Enum.reverse(if(top.to == :screen, do: steps, else: [{:screen, :ground, true, [last]} | steps]))
  end
  @doc "Is image 0 the ground in these steps?"
  def ground_in?(steps), do: match?({:screen, :ground, _, _}, List.last(steps))

  defp closed(%{frames: [top | rest]} = plan, draws) do
    %{to: image} = top = target(%{top | waits: draws}, plan)
    [around | rest] = rest
    {image, %{plan | frames: [%{around | waits: []} | rest], steps: [step(top) | plan.steps]}, around.waits}
  end
  # Ends what waits in each target. The images that these draws read are free then.
  defp flush(plan) do
    Enum.reduce((length(plan.frames) - 1)..0//-1, plan, fn i, plan ->
      case Enum.at(plan.frames, i) do
        %{waits: []} -> plan
        frame ->
          frame = target(frame, plan)
          %{plan | frames: List.replace_at(plan.frames, i, %{frame | waits: [], held: [], begun: true}), steps: [step(frame) | plan.steps]}
      end
    end)
  end
  defp step(f), do: {f.to, f.area, not f.begun, Enum.reverse(f.waits)}
  # The first image that is free: no other target draws into it, this one does not read it, and nobody waits for this part of it.
  defp target(%{to: nil} = frame, plan) do
    own = frame.held |> Enum.map(&elem(&1, 0)) |> Map.new(&{&1, true})
    {open, held} = {for(%{to: n} when is_integer(n) <- plan.frames, do: n), Enum.flat_map(plan.frames, &(List.wrap(&1.half) ++ &1.held))}
    # What lies above another layer that waits is mostly in the next image, so this needs few steps.
    %{frame | to: Enum.find(Stream.iterate(0, &(&1 + 1)), fn n -> n not in open and not is_map_key(own, n) and not Enum.any?(held, fn {m, area} -> m == n and touch?(area, frame.area) end) end)}
  end
  defp target(frame, _), do: frame
  defp taken(plan), do: Enum.uniq(for(%{to: n} when is_integer(n) <- plan.frames, do: n) ++ for(f <- plan.frames, {n, _} <- List.wrap(f.half) ++ f.held, do: n))
  defp touch?({a, b, c, d}, {e, f, g, h}), do: a < e + g and e < a + c and b < f + h and f < b + d

  @doc "The part of its image that a layer needs in a picture of this size."
  def area(%{own: {w, h}}, _), do: {0, 0, w, h}
  def area(%{passes: [%{from: from} | _]}, _), do: from
  def area(%{box: box}, size), do: with({l, t, w, h} <- Vole.Sums.pixels(box, size), do: {l, t, max(w, 1), max(h, 1)})

  @doc "The part of the target around that a layer changes."
  def seat(layer, size), do: area(%{layer | own: nil}, size)

  @doc "The size for the sums and layers of these pictures: that of the window, or more when it was larger and a flat world still has the size from before, or when a filter reads what stands outside of the window."
  def whole(size, pics) do
    for %{layers: all} <- pics, layer <- all, {a, b} <- [layer.own || {0, 0} | for(p <- layer.passes, {l, t, w, h} <- [p.from, p.rect], do: {l + w, t + h})], reduce: size, do: ({w, h} -> {max(a, w), max(b, h)})
  end

  @doc "How many images `steps` need, and the smallest size of them, or nil with no layer."
  def need(steps, size) do
    case for({to, area, _, _} when is_integer(to) <- steps, do: {to, area}) do
      [] -> nil
      all -> with(size <- Enum.reduce(all, size, fn {_, {l, t, w, h}}, {a, b} -> {max(a, l + w), max(b, t + h)} end), do: {size, 1 + (all |> Enum.map(&elem(&1, 0)) |> Enum.max())})
    end
  end

  @doc "Raises when these layers need too many images at one time. `boxes` gives the box of a list of steps, because these fill the image of the sums, and all targets need an image of their own when it starts again."
  def fits!(_, [], _, _), do: :ok
  def fits!(pieces, layers, window, boxes) do
    size = whole(window, [%{layers: layers}])
    count = count(pieces, layers, size, window, boxes)
    room?(stepped(size), count) || raise ArgumentError, "this picture asks too much of the card: its groups need #{count} layers of the size of the picture at one time. All of them together can have #{div(@bytes, 1_048_576)} MB"
  end
  # The same as `Vole.Paint` does, without the draws.
  defp count(pieces, layers, size, window, boxes) do
    plan = plan([%{pieces: pieces, layers: layers}], window)
    layers = List.to_tuple(layers)
    {plan, draws, _} = Enum.reduce(pieces, {plan, [], {0, 0, 0, 0}}, fn
      {:into, _, n}, {plan, draws, shelf} -> with({plan, draws} <- open(plan, draws, area(elem(layers, n), size)), do: {plan, draws, shelf})
      {:half, _, _}, {plan, draws, shelf} -> with({plan, draws} <- half(plan, draws), do: {plan, draws, shelf})
      {:out, _, n}, {plan, draws, shelf} ->
        {{{image, mask}, plan, draws}, layer} = {close(plan, draws), elem(layers, n)}
        {image, _, plan} = if(layer.passes == [], do: {image, [], plan}, else: filter(plan, image, layer, fn _, _, _ -> 1 end))
        {image, plan, draws} = if(layer.behind, do: with({image, _, plan} <- behind(plan, draws, {image, mask}, layer, {size, window}, fn _, _, _ -> 1 end), do: {image, plan, []}), else: {image, plan, draws})
        images = {image, mask}
        if Blends.reads?(layer.blend), do: with({_, _, plan} <- mix(plan, draws, images, seat(layer, size), fn _ -> 1 end), do: {plan, [1], shelf}), else: {plan, [1 | draws], shelf}
      {:shape, :sum, _, _, _, _} = piece, {plan, draws, shelf} ->
        {plan, draws, shelf} = Enum.reduce(boxes.(piece), {plan, draws, shelf}, fn box, {plan, draws, shelf} ->
          {_, _, w, h} = Vole.Sums.pixels(box, size)
          {image, _, shelf} = Vole.Sums.place(shelf, {w, h}, size)
          with({plan, draws} <- restart(plan, draws, image), do: {plan, draws, shelf})
        end)
        {plan, [1 | draws], shelf}
      _, {plan, draws, shelf} -> {plan, if(draws == [], do: [1], else: draws), shelf}
    end)
    plan |> steps(draws, 1) |> need(size) |> elem(1)
  end

  @doc "The bytes of a `Vole.ItemShaders.Quad`, for the numbers of its images in the table."
  def quad(layer, size, image, mask) do
    {l, t, w, h} = Vole.Sums.pixels(layer.box, size)
    {inv, {x, y}} = {layer.inv || List.duplicate(0.0, 9), layer.own || {0, 0}}
    [a, b, c, d, e, f, g, h2, i] = inv
    numbers = for v <- [l, t, w, h, a, b, c, x, d, e, f, y, g, h2, i, layer.alpha], into: <<>>, do: <<v::float-little-32>>
    <<numbers::binary, image::little-32, mask || 0::little-32, layer.place::little-32, if(mask, do: if(layer.cut, do: 4, else: 1), else: 0) ||| if(layer.inv, do: 2, else: 0) ||| Blends.number(layer.blend) <<< 4::little-32>>
  end
  @doc "The bytes of a quad that copies this part of an image. The pass of a blend reads the image `below` from the quad after its own."
  def copy({l, t, w, h}, image, below \\ 0), do: <<l::float-little-32, t::float-little-32, w::float-little-32, h::float-little-32, 0::352, 1.0::float-little-32, image::little-32, below::little-32, 0::64>>
end
