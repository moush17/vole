defmodule Vole.Paint do
  @moduledoc false
  # What the card needs to draw items: the image of the letters, and a pipeline for each way. Pictures are a render pass of `Vole.Card`.
  alias Vole.{Arena, Blends, Filters, Items, ItemShaders, Layers, Shader, Shown, Sums}
  alias Vole.ItemShaders.{LayerPush, LinePush, Sum}
  alias Vole.Card.{Buffer, Desk, Image, Passes, Sampler}

  @item Shader.size(ItemShaders.Item)
  @sum Shader.size(Sum)
  @quad Shader.size(ItemShaders.Quad)
  # A draw that is no `:many`, see `Vole.ItemShaders.Push`.
  @one %{data: 0, n: 1, pieces: 0, group: 0, shift: {0, 0}, limit: 0, each: 1}
  # The ways that read the image of the sums.
  @summed [:sum, :dyed]
  # The ways that read the image of a group, by the blend of the group, and all blends that are not `:alpha`.
  @layers %{over: :layer, add: :layer_add, screen: :layer_screen}
  # `:mix` reads the image of a group and the one below it, and `:copy` puts a part of an image into another one.
  @layered [:mix, :copy, :blur, :colors | Map.values(@layers)]
  @blends %{edges: :add, line: :add, add: :add, screen: :screen, layer_add: :add, layer_screen: :screen, mix: :none, copy: :none, blur: :none, colors: :none}
  @marks [:into, :half, :out]
  @clear {0.0, 0.0, 0.0, 0.0}
  # The size of the image of the sums while no picture needs it.
  @none {4, 4}
  # After the card had no room for a size, the next try comes after so many milliseconds.
  @again 1000

  @doc "All of it for a new device. `st.letters` holds all letters that `Vole.Items.build/3` gave since the image was empty."
  def open(st) do
    # The options stand in the order of `Vole.Card.sampler/1`.
    {edge, st} = Desk.sampler(st, filter: :linear, wrap: :clamp, compare: nil)
    {letters, st} = letters(st)
    {sums, st} = Desk.internal(st, @none, :r16f, [])
    ways = %{plain: {ItemShaders.vertex(), ItemShaders.fragment()}, part: {ItemShaders.piece(), ItemShaders.part()}, area: {ItemShaders.shape(), ItemShaders.area()}, full: {ItemShaders.whole(), ItemShaders.full()},
      edges: {ItemShaders.edge(), ItemShaders.add()}, line: {ItemShaders.joint(), ItemShaders.add()}, sum: {ItemShaders.summed(), ItemShaders.sum()}, dyed: {ItemShaders.dyed(), ItemShaders.dye()},
      add: {ItemShaders.whole(), ItemShaders.full()}, screen: {ItemShaders.whole(), ItemShaders.full()}, mix: {ItemShaders.laid(), Blends.mix()}, copy: {ItemShaders.laid(), ItemShaders.layer()},
      blur: {Filters.cover(), Filters.blur()}, colors: {Filters.cover(), Filters.colors()}}
    ways = for {_, way} <- @layers, into: ways, do: {way, {ItemShaders.laid(), ItemShaders.layer()}}
    # Each way is checked here, and not again for each draw. The pipelines stay until the device goes, also when new code of Vole comes.
    list = check!(for {way, {vertex, fragment}} <- ways do
      {:render, [{:draw, vertex, fragment, count: 6, blend: @blends[way] || :alpha, push: [<<0::size(max(Shader.size(LinePush), Shader.size(LayerPush)) * 8)>>]}], if(way in [:edges, :line], do: [to: sums], else: [])}
    end)
    last = if(Vole.wide?(), do: check!([{:render, [{:draw, Shown.all(), Shown.shown(), count: 6, push: [<<0::64>>]}]}]), else: [])
    last = for p <- last, format <- [:bgra8, :rgba16f, :rgb10a2], do: {format, hd(onto([p], format))}
    all = Enum.zip(Map.keys(ways), list)
    # A pipeline that comes late stops a frame, so a window has all of them now. Without a window each one comes with the first picture that needs it, see `made/2`.
    now = if(st.opts[:window], do: all, else: [])
    st = Desk.pipelines!(st, Keyword.values(now ++ last))
    # What `Vole.Card.stats/0` leaves out, also the ways of the other format, which come with the first picture that asks for it.
    own = Passes.pipelines(list ++ Keyword.values(last) ++ onto(list, :bgra8) ++ onto(list, :rgba16f))
    ways = for {way, pass} <- now, into: %{}, do: {way, st.card.pipes[key(pass)]}
    Arena.open(%{st | paint: %{all: all, own: own, letters: letters, edge: %Sampler{slot: edge}, ways: ways, sums: sums, sums_size: @none, layers: {}, layers_size: {@none, 0}, needs: %{}, refused: %{}, shown: Map.new(last, fn {format, pass} -> {format, st.card.pipes[key(pass)]} end)}})
  end
  defp key(pass), do: hd(Passes.pipelines([pass]))

  @doc "Makes the pipelines that these pictures need and that are not there, and waits for them. `pics` are as in `bytes/6`."
  def made(st, pics) do
    lined = for p <- pics, {_, bytes} <- p.sums, uniq: true, do: if(is_tuple(bytes), do: :line, else: :edges)
    # As in `planned/5`: a blend that reads makes two draws, and the ground of the picture goes to the screen with one more.
    grouped = for p <- pics, l <- p.layers, do: [if(Blends.reads?(l.blend), do: [:mix, :copy], else: @layers[l.blend]) | for(f <- l.passes ++ if(l.behind, do: l.behind.passes, else: []), do: f.way)]
    need = List.flatten([lined, grouped, if(Enum.any?(pics, &Layers.ground?/1), do: :copy, else: []) | for(p <- pics, piece <- p.pieces, uniq: true, do: elem(piece, 0))])
    case for({way, _} = one <- st.paint.all, way in need and not is_map_key(st.paint.ways, way), do: one) do
      [] -> st
      new ->
        st = Desk.pipelines!(st, Keyword.values(new))
        update_in(st.paint.ways, &for({way, pass} <- new, into: &1, do: {way, st.card.pipes[key(pass)]}))
    end
  end

  @doc "These passes with an image of this format in place of the screen, for `Vole.Card.Desk.pipelines/3`."
  def onto(passes, format) do
    # An image of the program with half floats is `:rgba16f`, and `blend: :add` is not the same there, see `Vole.Card.Passes.pipeline_info/3`.
    image = %Image{format: if(format == :rgba16f, do: :wide, else: format)}
    for p <- passes, do: %{p | to: Enum.map(p.to, &if(&1 == :screen, do: image, else: &1))}
  end
  @doc "`st.paint` for a picture of this format with these shaders of the program. All pipelines of `onto/2` are there already."
  def as(st, format, shaders) do
    ways = for {way, pass} <- st.paint.all ++ Enum.map(shaders, &{key(&1), &1}), into: %{}, do: {way, st.card.pipes[key(hd(onto([pass], format)))]}
    %{st.paint | ways: ways}
  end
  # The things of `Vole.Paint` have no row in the table, and the check needs only that a buffer has an address.
  defp check!(list), do: Passes.check!(list, :scene, &Map.put_new(&1, :address, 0))

  @doc """
  The image of the sums with at least so many numbers in each direction, or as small as it can be for nil. The old one goes when no order has it.
  When the card has no room for the new one, the old one stays, and the log says so one time for each size.
  """
  def sums(st, nil), do: resized(st, @none)
  # In steps, so a window that somebody makes larger with the mouse does not make an image for each pixel.
  def sums(st, {w, h}), do: resized(st, Layers.stepped({w, h}, st.card.most))
  defp resized(%{paint: %{sums_size: size}} = st, size), do: st
  defp resized(st, size) do
    tried(st, size, "the sums of the paths in #{inspect(size)}, so a window that needs them does not draw lists of steps and paths with very many curves", fn ->
      # shortcut: half floats have no odd numbers over 2,048, so the sum of more equal layers is not exact. :r32f is, with two times the memory.
      with {:ok, [sums], new} <- images(st, size, :r16f, 1), do: {:ok, Desk.let_go(%{new | paint: %{new.paint | sums: sums, sums_size: size}}, [st.paint.sums.id])}
    end)
  end

  @doc """
  The images for the groups of all windows, when the window `name` needs `{size, count}`, see `Vole.Layers.need/2`, or nil: `{fits, state}`. The old ones go when no order has them.
  All windows share them, because each frame draws its groups again. When there is no room for them, the old ones stay, and the log says so one time. `fits` is false then, and this window must do without.
  """
  def layers(%{paint: %{layers: {}}} = st, _, nil), do: {true, st}
  def layers(st, name, need) do
    others = st.paint.needs |> Map.take(Map.keys(st.windows)) |> Map.delete(name)
    all = if(need, do: Map.put(others, name, need), else: others)
    {w, h, n} = Enum.reduce(all, {0, 0, 0}, fn {_, {{w, h}, n}}, {a, b, c} -> {max(w, a), max(h, b), max(n, c)} end)
    want = if(n == 0, do: {@none, 0}, else: {Layers.stepped({w, h}, st.card.most), n})
    %{paint: %{layers_size: {{wide, high}, count}}} = st = if(want == st.paint.layers_size, do: st, else: remade(st, want))
    fits = need == nil or with({{w, h}, n} <- need, do: w <= wide and h <= high and n <= count)
    {fits, put_in(st.paint.needs, if(fits, do: all, else: others))}
  end
  defp remade(st, {size, count} = want) do
    tried(st, want, "#{count} layers of #{inspect(size)}, so a window that needs them does not draw its groups with a layer", fn ->
      {keep, gone} = st.paint.layers |> Tuple.to_list() |> Enum.split(if(elem(st.paint.layers_size, 0) == size, do: count, else: 0))
      with {:ok, new, st} <- layers(st, size, count, length(keep)), do: {:ok, Desk.let_go(%{st | paint: %{st.paint | layers: List.to_tuple(keep ++ new), layers_size: want}}, Enum.map(gone, & &1.id))}
    end)
  end

  # Makes images, or says in the log that the card has no room for `what`, one time for each `key`.
  defp tried(st, key, what, work) do
    now = System.monotonic_time(:millisecond)
    with false <- now < Map.get(st.paint.refused, key, now), {:error, e, st} <- work.() do
      is_map_key(st.paint.refused, key) || :logger.warning("the card has no room for #{what}: #{Exception.message(e)}")
      put_in(st.paint.refused[key], now + @again)
    else
      true -> st
      {:ok, st} -> st
    end
  end
  @doc "New images for groups, so that there are `count` of them with the `old` ones: `{:ok, images, state}`, or `{:error, error, state}` with none of them. It raises when the card is lost."
  def layers(st, size, count, old, format \\ :screen), do: if(Layers.room?(size, count), do: images(st, size, format, count - old), else: {:error, %ArgumentError{message: "all layers together have a limit"}, st})
  defp images(st, size, format, count) do
    Enum.reduce_while(List.duplicate(format, count), {:ok, [], st}, fn format, {:ok, all, st} ->
      try do
        Desk.internal(st, size, format, [])
      rescue
        e ->
          Exception.message(e) =~ "_LOST" && reraise(e, __STACKTRACE__)
          {:halt, {:error, e, Desk.let_go(st, Enum.map(all, & &1.id))}}
      else
        {image, st} -> {:cont, {:ok, [image | all], st}}
      end
    end)
  end

  @doc "A new image of the letters, because the old one is full. The old one goes when no order has it."
  def again(st) do
    {letters, new} = letters(st)
    Desk.let_go(put_in(new.paint.letters, letters), [st.paint.letters.id])
  end
  defp letters(st), do: Desk.internal(st, {Items.atlas(), Items.atlas()}, :r8, st.letters)

  @doc """
  The bytes of pictures, and their draws for `passes/5`. `pics` are maps with the `pieces` of `Vole.Items.build/3`, the `places`, `clips`, `paints`, `stops`, `shapes`, `images` and `sums` of the drawing, and `until`.
  `size` is that of the picture, and `most` the largest width of an image of the card. The draws stand in steps `{target, area, new, draws}`, one for each pass. The target is `:sums`, `:screen` or the number of an image of `layers`.
  `layers` are the images for groups. With too few of them the quads of the groups are wrong, so `layers/3` says if they are there. nil leaves these groups out.
  For each picture stand all records, then the places, the clips, the paints, the stops, the bytes of each `:many`, the table with the place of each path in `Vole.Arena`, and for the way `:sum` each `Sum`, each `Edge` and the points of each long line. After all pictures stand the `Quad`s of the groups.
  """
  def bytes(pics, arena, now, size, most, layers \\ {}) do
    {window, size} = {size, Layers.whole(size, pics)}
    grid = if(Enum.any?(pics, &(&1.sums != [])), do: Sums.grid(size, most), else: 1)
    {parts, {quads, draws, edges, _}} = Enum.map_reduce(pics, {0, [], [], {0, 0, 0, 0}}, fn p, {at, draws, edges, shelf} ->
      records = for piece <- p.pieces, do: elem(piece, 1)
      places = at + IO.iodata_length(records)
      clips = places + byte_size(p.places)
      paints = clips + byte_size(p.clips)
      stops = paints + byte_size(p.paints)
      many = stops + byte_size(p.stops)
      data = for {_, _, %{data: data}} <- p.pieces, is_binary(data), do: data
      table = many + IO.iodata_length(data)
      moves = if(now < p.until, do: 1, else: 0)
      numbers = for {key, _} <- p.shapes, into: <<>>, do: <<Arena.at(arena, key)::little-32>>
      # Each part starts at a multiple of 16, because the card reads it faster so.
      numbers = [numbers, <<0::size(rem(16 - rem(byte_size(numbers), 16), 16) * 8)>>]
      sums = table + IO.iodata_length(numbers)
      lines = sums + length(p.sums) * @sum
      all = %{items: at, places: places, clips: clips, paints: paints, stops: stops, table: table, moves: moves, images: p.images, sums: sums, edges: lines, grid: grid}
      {draws, _, _, left, own, shelf} = Enum.reduce(p.pieces, {draws, 0, many, p.sums, [], shelf}, fn piece, {draws, first, many, left, own, shelf} ->
        n = div(IO.iodata_length(elem(piece, 1)), @item)
        draw = Map.merge(all, %{way: elem(piece, 0), first: first, count: n, many: @one})
        case piece do
          # The items of one draw read the same image.
          {way, _} when way in @summed ->
            {mine, left} = Enum.split(left, n)
            {mine, shelf} = mine |> Enum.with_index(first) |> Enum.map_reduce(shelf, fn {{box, bytes}, item}, shelf ->
              {l, t, w, h} = Sums.pixels(box, size)
              {image, to, shelf} = Sums.place(shelf, {w, h}, size)
              {%{image: image, item: item, bytes: bytes, tall: elem(to, 1) + h, sum: Shader.pack(%Sum{rect: {l, t, w, h}, to: to, item: item, spare: 0})}, shelf}
            end)
            parts = for [%{image: image, item: item} | _] = same <- Enum.chunk_by(mine, & &1.image), do: {image, %{draw | first: item, count: length(same)}}
            {Enum.reverse(parts, draws), first + n, many, left, Enum.reverse(mine, own), shelf}
          {_, _, %{data: data} = more} when is_binary(data) -> {[{elem(shelf, 0), %{draw | count: n * more.n, many: %{more | data: many}}} | draws], first + n, many + byte_size(data), left, own, shelf}
          {mark, _, n} when mark in @marks -> {[{mark, Enum.at(p.layers, n), draw} | draws], first, many, left, own, shelf}
          {_, _, more} -> {[{elem(shelf, 0), %{draw | count: n * more.n, many: more}} | draws], first + n, many, left, own, shelf}
          _ -> {[{elem(shelf, 0), draw} | draws], first + n, many, left, own, shelf}
        end
      end)
      [] = left
      own = Enum.reverse(own)
      {long, short} = Enum.split_with(own, &is_tuple(&1.bytes))
      {more, _} = short |> Enum.chunk_by(& &1.image) |> Enum.map_reduce(0, fn [%{image: image} | _] = same, first ->
        n = Enum.sum_by(same, &div(byte_size(&1.bytes), 32))
        {{image, Map.merge(all, %{way: :edges, first: first, count: n, many: @one, tall: same |> Enum.map(& &1.tall) |> Enum.max()})}, first + n}
      end)
      lined = for(o <- short, do: o.bytes)
      # The bytes of an odd number of points get 8 more.
      points = for(%{bytes: {_, _, bytes}} <- long, do: [bytes, <<0::size(rem(byte_size(bytes), 16) * 8)>>])
      {long, _} = long |> Enum.zip(points) |> Enum.map_reduce(lines + IO.iodata_length(lined), fn {%{bytes: {n, line, _}} = o, bytes}, at ->
        {{o.image, Map.merge(all, %{way: :line, first: 0, count: n, many: @one, tall: o.tall, line: line, points: at})}, at + IO.iodata_length(bytes)}
      end)
      lined = [lined | points]
      {[records, p.places, p.clips, p.paints, p.stops, data, numbers, for(o <- own, do: o.sum) | lined], {lines + IO.iodata_length(lined), draws, edges ++ more ++ long, shelf}}
    end)
    # The sums of each image stand before the draws that read it.
    edges = edges |> Enum.group_by(&elem(&1, 0), &elem(&1, 1)) |> Map.new(fn {image, lines} ->
      {image, {:sums, {0, 0, elem(size, 0) * grid, (lines |> Enum.map(& &1.tall) |> Enum.max() |> max(1)) * grid}, true, lines}}
    end)
    draws = Enum.reverse(draws)
    {steps, own} = if Enum.any?(pics, &(&1.layers != [])) do
      if(layers, do: planned(draws, Layers.plan(pics, window), quads, {size, window}, layers), else: planned(flat(draws), Layers.plan([], window), quads, {size, window}, {}))
    else
      {draws |> Enum.chunk_by(&elem(&1, 0)) |> Enum.flat_map(fn [{image, _} | _] = same -> [{:sums, image}, {:screen, nil, false, Enum.map(same, &elem(&1, 1))}] end), []}
    end
    steps = Enum.flat_map(steps, fn {:sums, image} -> List.wrap(edges[image]); {_, _, false, []} -> []; step -> [step] end)
    {IO.iodata_to_binary([parts | own]), steps}
  end
  # The draws with no group that has a layer.
  defp flat(draws) do
    {draws, 0} = Enum.flat_map_reduce(draws, 0, fn
      {:into, _, _}, deep -> {[], deep + 1}
      {:out, _, _}, deep -> {[], deep - 1}
      draw, deep -> {if(deep == 0, do: [draw], else: []), deep}
    end)
    draws
  end
  # The steps of `Vole.Layers` for these draws, and the quads, which stand at `at`.
  defp planned(draws, plan, at, {size, _} = sizes, images) do
    slot = &if(&1 != nil and &1 < tuple_size(images), do: elem(images, &1).slot, else: 0)
    {plan, waits, quads, n} = Enum.reduce(draws, {plan, [], [], 0}, fn
      {:into, layer, _}, {plan, waits, quads, n} -> with({plan, waits} <- Layers.open(plan, waits, Layers.area(layer, size)), do: {plan, waits, quads, n})
      {:half, _, _}, {plan, waits, quads, n} -> with({plan, waits} <- Layers.half(plan, waits), do: {plan, waits, quads, n})
      {:out, layer, draw}, {plan, waits, quads, n} ->
        {{image, mask}, plan, waits} = Layers.close(plan, waits)
        # The numbers of a pass of a filter are as large as some quads, and its draw starts there.
        pass = &Map.merge(draw, %{way: &1.way, first: 0, count: 1, quads: at + (n + &2) * @quad, layers: &3})
        {image, passes, plan} = if(layer.passes == [], do: {image, [], plan}, else: Layers.filter(plan, image, layer, pass))
        # A group with a filter has nothing else.
        {image, passes, plan, waits} = if(layer.behind, do: with({image, passes, plan} <- Layers.behind(plan, waits, {image, mask}, layer, sizes, pass), do: {image, passes, plan, []}), else: {image, passes, plan, waits})
        quads = [quads | for({p, images} <- passes, do: Filters.bytes(p, layer.place, Enum.map(images, slot)))]
        {all, n} = {{image, mask}, n + Enum.sum_by(passes, fn {p, _} -> Filters.quads(p) end)}
        draw = Map.merge(draw, %{way: @layers[layer.blend], first: n, count: 1, quads: at, layers: [image | List.wrap(mask)]})
        quads = [quads | Layers.quad(layer, size, slot.(image), mask && slot.(mask))]
        if Blends.reads?(layer.blend) do
          {below, made, plan} = Layers.mix(plan, waits, all, Layers.seat(layer, size), &%{draw | way: :mix, layers: [&1 | draw.layers]})
          {plan, [%{draw | way: :copy, first: n + 1, layers: [made]}], [quads | Layers.copy(Sums.pixels(layer.box, size), slot.(made), slot.(below))], n + 2}
        else
          {plan, [draw | waits], quads, n + 1}
        end
      {image, draw}, {plan, waits, quads, n} -> with({plan, waits} <- Layers.restart(plan, waits, image), do: {plan, [draw | waits], quads, n})
    end)
    case plan.frames do
      [%{to: :screen}] -> {Layers.steps(plan, waits, nil), quads}
      [%{area: all}] ->
        {_, _, draw} = List.keyfind(draws, :out, 0)
        {Layers.steps(plan, waits, Map.merge(draw, %{way: :copy, first: n, count: 1, quads: at, layers: [0]})), [quads | Layers.copy(all, slot.(0))]}
    end
  end

  @doc "A picture without these images: their items are left out, and a paint with one of them is clear. When an image is gone, another one can have its number in the table."
  def without(pic, []), do: pic
  def without(pic, images) do
    slots = Map.new(images, &{&1.slot, true})
    pieces = for piece <- pic.pieces, bytes = for(<<a::binary-48, kind::little-32, b::binary-20, slot::little-32, c::binary-4 <- elem(piece, 1)>>, kind != 8 or not is_map_key(slots, slot), into: <<>>, do: <<a::binary, kind::little-32, b::binary, slot::little-32, c::binary>>), bytes != "" or elem(piece, 0) in @marks, do: put_elem(piece, 1, bytes)
    paints = for <<a::binary-24, kind::little-32, b::binary-8, count::little-32, slot::little-32, c::binary-20 <- pic.paints>>, into: <<>>, do: <<a::binary, kind::little-32, b::binary, if(kind == 4 and is_map_key(slots, slot), do: 0, else: count)::little-32, slot::little-32, c::binary>>
    %{pic | pieces: pieces, paints: paints, images: pic.images -- images}
  end

  @doc "The image in which the picture stands in these steps in place of the screen, or nil. The passes below the picture must draw into it."
  def ground(paint, steps), do: if(Layers.ground_in?(steps), do: elem(paint.layers, 0))

  @doc "The passes for the steps of `bytes/6`, when their bytes stand at `at` on the card. `arena` is the buffer of the paths or nil. `clear` is as in `Vole.Card`, and `pipes` has the pipelines of the shaders of the program. A filter whose pipeline is not there leaves its image empty, so its group does not show."
  def passes(paint, arena, at, steps, clear, pipes \\ %{}) do
    things = [paint.letters | List.wrap(arena)]
    # Only the first pass that draws to the screen clears it, and one must draw there.
    steps = if(Enum.any?(steps, &(elem(&1, 0) == :screen)), do: steps, else: steps ++ [{:screen, nil, false, []}])
    ground = Layers.ground_in?(steps)
    # All draws of one picture have the same `items` and all images of it.
    {parts, _} = Enum.map_reduce(steps, clear, fn
      {:sums, area, _, draws}, clear -> {{draws, %{area: area}, {:render, [], to: paint.sums, clear: @clear, reads: things}}, clear}
      {to, area, new, draws}, clear ->
        sums = if(Enum.any?(draws, &(&1.way in @summed)), do: [paint.sums], else: [])
        layers = for(%{layers: all} <- draws, n <- all, uniq: true, do: elem(paint.layers, n))
        reads = for(%{many: %{data: %Buffer{} = b}} <- draws, uniq: true, do: b) ++ (draws |> Enum.dedup_by(& &1.items) |> Enum.flat_map(& &1.images) |> Enum.uniq()) ++ sums ++ layers ++ things
        if to == :screen do
          {{draws, %{}, {:render, [], clear: if(ground, do: @clear, else: clear), reads: reads}}, :keep}
        else
          {{draws, %{area: area}, {:render, [], to: elem(paint.layers, to), clear: cond do ground and to == 0 and new -> clear; new -> @clear; true -> :keep end, reads: reads}}, clear}
        end
    end)
    for {pass, {same, more, _}} <- Enum.zip(check!(Enum.map(parts, &elem(&1, 2))), parts) do
      # The draws of one picture have the same head.
      runs = for [d | _] = same <- Enum.chunk_by(same, & &1.items), do: {head(paint, arena, at, d), for(d <- same, pipe = paint.ways[d.way] || pipes[d.way] || late(d.way), do: {pipe, d.count, tail(paint, at, d)})}
      Map.merge(pass, Map.put(more, :runs, runs))
    end
  end

  # The pipelines of Vole are there before the draw, see `made/2`. Only one of the program can fail.
  defp late(way), do: if(is_atom(way), do: raise("Vole has no pipeline for the way #{inspect(way)}"))

  @doc "The last pass of a window with `color:`: from the image `wide` of its chain to the screen."
  def shown(paint, %{wide: image, shown: {format, space}}) do
    [pass] = check!([{:render, [], reads: [image]}])
    Map.put(pass, :runs, [{Shown.push(image, space), [{paint.shown[format], 1, <<>>}]}])
  end

  @doc false
  # The bytes of `Vole.ItemShaders.Push`, and of `SumPush` for the sums, in two parts. The first is as `push:` in `Vole.Card`, because it has the time and the size.
  def head(paint, arena, at, d) do
    arena = arena || <<0::64>>
    [<<at + d.items::little-64, at + d.places::little-64, at + d.stops::little-64, at + d.table::little-64>>, arena, arena, arena, arena, :time, :size, paint.letters, paint.edge]
  end
  @doc false
  def tail(paint, at, %{many: m} = d) do
    many = case m.data do
      %Buffer{} = b -> Desk.object(b).address + m.skip
      n -> if(m.pieces > 0, do: at + n, else: 0)
    end
    {u, v} = m.shift
    push = <<d.first::little-32, d.moves::little-32, at + d.clips::little-64, many::little-64, u::float-little-32, v::float-little-32, m.group::little-32, m.pieces::little-32, m.limit::float-little-32, m.each::little-32, at + d.paints::little-64>>
    # While the edges are drawn, the image is no texture for them.
    image = if(d.way in @summed, do: paint.sums, else: paint.letters)
    cond do
      d.way == :line -> <<push::binary, at + d.points::little-64, at + d.sums::little-64, d.line::binary, d.grid::little-32>>
      d.way in [:edges | @summed] -> <<push::binary, at + d.edges::little-64, at + d.sums::little-64, image.slot::little-32, d.grid::little-32>>
      is_tuple(d.way) or d.way in @layered -> <<push::binary, at + d.quads::little-64>>
      true -> push
    end
  end
end
