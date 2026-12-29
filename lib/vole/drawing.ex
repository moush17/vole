defmodule Vole.Drawing do
  @moduledoc false
  # A picture that is checked and half made. `make/2` runs in the process that shows the items, so its time does not hold up the graphics process.
  #
  # - `pieces`: in the order of the items. `{way, bytes}` has ready `Vole.ItemShaders.Item`s, and `way` says which shader draws them.
  #   `{way, bytes, many}` is a `:many`. Its map has the places (`data`, bytes or a buffer) and how many (`n`), and the numbers of `Vole.ItemShaders.Push` for it, see `many/3`.
  #   `{:row, way, {place, paint}, key, {x, y}, bytes, area, span}` is a row of letters, see `Vole.Letters`. The graphics process puts the places in the image of the letters into its bytes.
  # - `letters`: `{width, height, bytes}` for each letter of these rows, by its name.
  # - `places`: the bytes of all `Vole.ItemShaders.Place`s. Number 0 moves nothing.
  # - `clips`: the bytes of all `Vole.ItemShaders.Clip`s. Number 0 is no clip.
  # - `paints`: the bytes of all `Vole.ItemShaders.Paint`s. Number 0 is no paint.
  # - `stops`: the bytes of all `Vole.ItemShaders.Stop`s, three for each triangle and those of the gradients.
  # - `shapes`: `{md5, bytes}` for each path, in the order of their numbers. Those of the clips come first. `Vole.Arena` keeps them.
  # - `images`: the handle of each image that an item or a paint reads. The records have only its number in the table.
  # - `plain`: the emoji that have no picture and are letters here, for `Vole.Emoji.keep/3`.
  # - `sums`: `{box, bytes}` for each item of the way `:sum`, in the order of their numbers: the pixels that it can touch in its motion, and its `Vole.ItemShaders.Edge`s. For a long line, `bytes` is `{count, line, points}` of `Vole.Sums.edges/2`.
  # - `layers`: what `Vole.Layers` knows of each group with an image of its own. `{:into, "", n}`, `{:half, "", n}` and `{:out, "", n}` in `pieces` stand around its items and its mask.
  # - `shaders`: a pass for each shader of the program in `filter:`, for `Vole.Card.Desk.pipelines/3`.
  # - `wave`: is there an item that never stands still?
  # - `until`: the time of `Vole.now/0` at which the last motion ends.
  # - `texts`: only with `letters: false`, the fonts for `font/2` and the layout for each `{string, size, font}` of a `:text`.
  import Bitwise
  alias Vole.ItemShaders.{Clip, Item, Paint, Place, Stop}
  alias Vole.Card.{Buffer, Desk, Image}
  alias Vole.{Blends, Emoji, Filters, Layers, Letters, Paints, Path, Shader, Sums, Text}

  # `from` has a mark for the items, which stay in the process that shows them, and the scale of a picture in a window with `scale:`.
  defstruct from: nil, pieces: [], letters: %{}, places: <<>>, clips: <<>>, paints: <<>>, stops: <<>>, shapes: [], images: [], plain: [], sums: [], layers: [], shaders: [], wave: false, until: 0, high: 0, texts: nil

  @tallest 1000
  # The clock of the card has 32 bits, so a motion must end while the difference to now is small.
  @longest 900_000
  @items 1_048_576
  # Each change of the way is a draw, and each draw costs Vole about 1.5 us in each new picture.
  @draws 16_384
  # The card can need about 0.7 s for so many curves in all pixels of a picture. A driver gives up after 2 s, and then all programs lose the card.
  @work 10_000_000_000
  # With more new paths than this, tasks make them. One with more curves is made alone, because the cleaning can need 400 MB.
  @few 16
  @large 4096
  @groups 64
  @clips 4
  # A clean path cuts in the shader up to so many curves in its fullest row, for each item again. Above that, one mask costs less.
  @outline 17
  # A gradient costs the card about as much as so many clips.
  @paint 2
  # A pixel of a group with a depth reads its image at up to 16 points, five times for each one.
  @samples 80
  # The opacity of a group with more pieces is not tried without a layer, because each piece is compared with each other one.
  @apart 256
  @still {1.0, 0.0, 0.0, 1.0}
  # What a blend of `Vole.Blends` costs for each pixel of its group more than another layer: the image below, and the way of the result back into it. The ground costs about so much for each pixel of the picture: it is made empty and copied.
  @mix 3
  # How far the filters of a group and of those around it reach together. The images of the groups can be larger than the picture by so much on each side.
  @rim 768
  @ground 2
  # All blends of a group.
  @blends [:over, :add, :screen | Blends.all()]
  @stand [at: {0, 0}, turn: 0, scale: 1, around: {0, 0}]
  # A motion: how far it starts away in x and y, its turn there, the start, and the length in microseconds.
  @none {0, 0, 0, 0, 0}
  # Where the next item stands: the matrix and the point of all groups around it, the motion and the point of its turn, the place with only this motion, the opacity, the clip, how many of them, how many groups, and the places of `based/1`.
  # `root` is the place that moves nothing: 0, or one of its own in a world of `Vole.Layers`. `plane` says that this world is the one of a depth, so the scale comes later. `fence` has the boxes of the clips.
  # `rim` is how far the filters around read outside of what shows.
  @start %{m: @still, g: {0, 0}, move: {@none, nil}, rest: 0, root: 0, plane: false, fence: [], rim: 0, alpha: 1, clip: 0, cut: 0, groups: 0, base: {0, {0, 0}}, flat: {0, {1, 1}, {0, 0}}}
  @where Map.keys(@start)
  @item Shader.size(Item)

  @doc """
  A picture (see `Vole.Items`) to a drawing. A wrong item raises, and so does a picture that asks too much of the card.

  - `keep:` a name. The calling process keeps the paths of its last picture with this name, so the next one with the same paths is quick.
  - `size:` the pixels of the picture, for the guess of the work and for the rows of a text that it can show. `now:` the time, `Vole.now/0` when nothing is given.
  - `fonts:` a font of `Vole.Text.font/2` for each name in a `:text`. Those of `Vole.open/1` when nothing is given.
  - `scale:` the pixels of one unit of the items. The picture begins as a group with this scale, but its letters are pictures as in one without it.
  - `letters: false` checks all items, but draws no letters and no emoji. This is for a file, which has them as text.
  """
  def make(items, opts \\ []) do
    o = Vole.Options.check!(opts, [:keep, :fonts, scale: 1, letters: true, now: nil, size: {4096, 4096}])
    fonts = o[:fonts] || if(:ets.whereis(Vole) != :undefined, do: with([{_, fonts}] <- :ets.lookup(Vole, :fonts), do: fonts, else: (_ -> :late)), else: if(o[:letters], do: :late, else: :system))
    made = (o[:keep] && Process.get({__MODULE__, o[:keep]})) || %{}
    {texts, kept} = (o[:keep] && Process.get({Letters, o[:keep]})) || {%{}, %Letters{}}
    # A window can grow while the picture stays, so the drawing also has the rows below it, as `Vole.Letters.later/4`. `grown/2` makes them.
    # shortcut: a window over 4096 pixels that grows more shows the new rows of a layout with the next picture only.
    {wide, high} = o[:size]
    seen = if(o[:keep] in [:picture, :wide], do: {wide, high}, else: {max(wide, 4096), max(high, 4096)})
    # First where the next item stands, see `based/1`. Then what all items made so far.
    st = Map.merge(@start, %{ready: make_ref(), now: o[:now] || Vole.now(), places: [Shader.pack(place(@still, {0, 0}, @none, 1, 0))], count: 1, unit: @still, cuts: [], clips: 0, stops: {0, []}, paints: {1, []}, painted: %{}, old: made, outlines: %{}, jobs: %{}, images: %{}, folds: %{}, layered: false, wave: false, until: 0, room: @items, fonts: fonts, letters: o[:letters], size: o[:size], seen: seen, link: nil, texts: {%{}, texts}, rows: %{}, kept: kept, emoji: Emoji.all(), want: %{}, plain: %{}})
    st = if(o[:scale] == 1, do: st, else: based(%{st | m: straight(o[:scale]), unit: straight(o[:scale])}))
    {pieces, st} = with {_, %{want: want} = first} when want != %{} <- items(items, st) do
      # Now all new emoji are known. They are made side by side, and then the items again with the rows that are ready.
      {now, old} = first.texts
      items(items, %{st | emoji: Emoji.make(want, first.images), texts: {%{}, Map.merge(old, now)}, kept: %{first.kept | rows: Map.merge(first.kept.rows, first.rows)}})
    end
    made = shapes(st.jobs, st.old)
    kept = Letters.keep(st.kept, st.rows)
    {pieces, places, cuts, layers} = layers(pieces, st, made)
    # Many items share a place, so each one is read once.
    spots = spots(places)
    # A filter can read what stands outside of the picture.
    full = Layers.whole(o[:size], [%{layers: layers}])
    pieces = sums(pieces, made, spots, full)
    Layers.fits!(pieces, layers, o[:size], &boxes(&1, made, spots))
    work(pieces, made, spots, full, layers, if(st.outlines != %{}, do: outlined(places, cuts, st.outlines)))
    # The outlines of the clips have the first numbers.
    outlines = st.outlines |> Map.values() |> Enum.sort(:desc)
    {pieces, {shapes, _, sums}} = Enum.flat_map_reduce(pieces, {for({_, {shape, _}} <- outlines, do: shape), Map.new(outlines, fn {n, {{key, _}, _}} -> {key, n} end), {0, []}}, &numbered(&1, &2, made))
    pieces = join(pieces)
    draws(pieces) <= @draws || raise ArgumentError, "this picture asks too much of the card: it changes the way to draw too often. It has #{draws(pieces)} draws, and at most #{@draws} are allowed. Items beside each other with the same way are one draw"
    sums = for {piece, n} <- sums |> elem(1) |> Enum.reverse() |> Enum.with_index(), do: {reached(touches(piece, made, spots)), Sums.edges(made[elem(piece, 2)], n)}
    if o[:keep], do: (Process.put({__MODULE__, o[:keep]}, made); Process.put({Letters, o[:keep]}, {elem(st.texts, 0), kept}))
    %__MODULE__{pieces: pieces, letters: kept.pixels, places: IO.iodata_to_binary(places), clips: if(cuts == [], do: <<>>, else: IO.iodata_to_binary([<<0::512>> | cuts])), paints: with({_, [_ | _] = all} <- st.paints, do: IO.iodata_to_binary([<<0::512>> | Enum.reverse(all)]), else: (_ -> <<>>)), stops: st.stops |> elem(1) |> Enum.reverse() |> IO.iodata_to_binary(), shapes: Enum.reverse(shapes), images: Map.values(st.images), plain: Map.keys(st.plain), sums: sums, layers: layers, shaders: for(l <- layers, %{draw: draw} <- l.passes, uniq: true, do: draw), wave: st.wave, until: st.until, high: high, texts: if(!o[:letters], do: {fonts, elem(st.texts, 0)})}
  end

  @doc """
  Do the same items give the same pixels as this drawing, the last one with this name? A program can change an image, a buffer and a shader, and a text from the time before the index of the fonts was ready can have more letters now.
  A motion has its own start in the items, so it goes on. A blend that reads what is below it can be wrong with another scene, and `Vole` looks at that for each picture.
  """
  def same?(drawing, keep) do
    {texts, _} = Process.get({Letters, keep})
    drawing.shaders == [] and not Layers.ground?(drawing) and Emoji.own?(drawing.images) and not Enum.any?(drawing.pieces, &match?({_, _, %{data: %{id: _}}}, &1)) and not Enum.any?(texts, fn {_, layout} -> indexing?(layout) end)
  end
  defp indexing?(layout), do: Enum.any?(layout.missing, &(elem(&1, 2) == :indexing))

  @doc "Forgets what the calling process keeps for this name."
  def forget(keep), do: (for(module <- [__MODULE__, Letters, Vole, Vole.Units], do: Process.delete({module, keep})); Emoji.keep(keep, []))

  @doc "The same drawing with all rows of letters that a window of this height shows. `grows?/2` says if it has fewer of them."
  def grown(drawing, high) do
    {pieces, kept} = Enum.flat_map_reduce(drawing.pieces, %Letters{}, fn piece, kept ->
      if later?(piece, high) do
        {:row, way, place, key, at, later, _, _} = piece
        {made, kept} = Letters.now(later, key, kept)
        {if(made.bytes == "", do: [], else: [{:row, way, place, key, at, made.bytes, made.area, made.span}]), kept}
      else
        {[piece], kept}
      end
    end)
    %{drawing | pieces: pieces, letters: Map.merge(drawing.letters, kept.pixels), high: high}
  end
  def grows?(drawing, high), do: high > drawing.high and Enum.any?(drawing.pieces, &later?(&1, high))
  # Letters can be higher than their row, and a group can move one.
  defp later?({:row, _, {place, _}, _, {_, y}, {_, _, tall}, _, _}, high), do: place != 0 or y - 2 * tall < high
  defp later?(_, _), do: false

  @doc "Pieces beside each other with the same way are one piece. `whole` makes its bytes from a list of theirs."
  def join(pieces, whole \\ &IO.iodata_to_binary/1) do
    pieces |> Enum.chunk_by(&{elem(&1, 0), tuple_size(&1)}) |> Enum.flat_map(fn
      [{:row, _, _, _, _, _, _, _} | _] = rows -> rows
      [{_, _, _} | _] = many -> many
      [{way, _} | _] = same -> [{way, whole.(for {_, bytes} <- same, do: bytes)}]
    end)
  end

  # Which groups need a layer. Only a picture with a group that can need one pays for this.
  defp layers(pieces, %{layered: false} = st, _), do: {pieces, Enum.reverse(st.places), Enum.reverse(st.cuts), []}
  defp layers(pieces, st, made) do
    places = Enum.reverse(st.places)
    {all, spots} = {List.to_tuple(places), spots(places)}
    Layers.new(pieces, %{places: places, cuts: Enum.reverse(st.cuts), folds: st.folds, size: st.size, spots: &spots/1, boxes: &boxes(&1, made, &2), apart: &apart?(&1, made, all, spots)})
  end
  defp spots(places), do: places |> Enum.map(&spot/1) |> List.to_tuple()

  # How many draws these pieces are. A row of letters goes into one draw with the pieces beside it, see `Vole.Items.seen/2`.
  defp draws(pieces) do
    {n, _} = Enum.reduce(pieces, {0, nil}, fn
      {_, _, _}, {n, _} -> {n + 1, nil}
      piece, {n, last} -> with(way <- if(elem(piece, 0) == :row, do: elem(piece, 1), else: elem(piece, 0)), do: {if(way == last, do: n, else: n + 1), way})
    end)
    n
  end

  # ---- Items

  defp items(items, st), do: items |> list!() |> List.flatten() |> Enum.flat_map_reduce(st, &item/2)
  defp list!(items), do: if(proper?(items), do: items, else: raise(ArgumentError, "a picture is a list of items such as [{:rect, 20, 20, 300, 80, fill: \"f1ece0\"}], and not #{inspect(items, limit: 5, printable_limit: 80)}"))
  defp proper?([one | rest]), do: (not is_list(one) or proper?(one)) and proper?(rest)
  defp proper?(rest), do: rest == []
  defp item(item, st), do: one(item, room(st, 1))
  defp room(%{room: room} = st, n), do: if(room >= n, do: %{st | room: room - n}, else: raise(ArgumentError, "a picture has at most #{@items} items, and each triangle and each of its outer edges is one"))

  # At the first start the index of the fonts is not ready, and a picture that is shown one time would never have its letters. So a process waits for it, but only one time.
  defp laid(string, opts) do
    layout = Text.layout(string, opts)
    if indexing?(layout) and Process.put({__MODULE__, :waited}, true) == nil,
      do: (Text.Index.wait(); Text.layout(string, opts)), else: layout
  end

  @doc "The name of the layout of a `:text` in `texts` of a drawing."
  def words(string, size, opts, fonts)
  # Most texts have no options, and a picture can have thousands of them.
  def words(string, size, [], fonts), do: {string, size, font(:reg, fonts), :start}
  def words(string, size, opts, fonts) do
    o = Vole.Options.check!(opts, font: :reg, align: :left)
    # `:left` is `:start` of a layout, so the short rows of a Hebrew text end at one line.
    {string, size, font(o[:font], fonts), case(o[:align], do: (:left -> :start; way when way in [:center, :right] -> way; _ -> raise(ArgumentError, "align: of a :text is :left, :center or :right, and not #{inspect(o[:align], limit: 5)}")))}
  end
  @doc "The top left of this layout for a `:text` at this point of its first line."
  def beside(layout, align, {x, y}), do: {x - case(align, do: (:start -> 0; :center -> layout.width / 2; :right -> layout.width)), y - elem(layout.rows, 0).baseline}

  # In a picture with a scale, a text that stands straight is one with larger numbers. One that is too large then goes on as its layout.
  defp one({:layout, x, y, _, _, _} = item, %{m: m, unit: m, plane: false, base: {_, _}} = st) when m != @still and not is_map_key(st, :many), do: straight(item, [x, y], st)
  defp one({:text, x, y, size, _, _, _} = item, %{m: m, unit: m, plane: false, base: {_, _}} = st) when m != @still and not is_map_key(st, :many) and is_number(size) and size > 0 and size * elem(m, 0) <= @tallest, do: straight(item, [x, y], st)
  # In a motion with a turn, a text and a layout turn as one item.
  defp one({:text, x, y, size, color, string, opts}, %{base: nil} = st), do: one({:group, [at: {x, y}], [{:text, 0, 0, size, {:ready, st.ready, away(color, {x, y}, st)}, string, opts}]}, st)
  defp one({:text, x, y, size, color, string, opts}, st) when size > 0 and size <= @tallest do
    {now, old} = st.texts
    {_, _, font, align} = key = words(string, size, opts, st.fonts)
    # The same text keeps its layout, and so its rows.
    # One from the time before the index of the fonts was ready is made again, because its empty boxes can have letters now.
    ready = with(%{} = same <- old[key], false <- indexing?(same), do: same, else: (_ -> nil))
    layout = now[key] || ready || laid(string, font: font, size: size, align: align)
    Enum.each([x, y], &number/1)
    {x, y} = beside(layout, align, {x, y})
    one({:layout, x, y, layout, color, []}, %{st | texts: {Map.put(now, key, layout), old}})
  end
  defp one({:layout, x, y, %{ref: _} = layout, color, opts}, %{base: nil} = st), do: one({:group, [at: {x, y}], [{:layout, 0, 0, layout, {:ready, st.ready, away(color, {x, y}, st)}, opts}]}, st)
  defp one({:layout, x, y, %{ref: ref, rows: rows} = layout, color, opts}, st) do
    # The first rows of a long layout can stand far above the picture.
    Enum.each([x, if(is_number(y), do: max(y, min(y + layout.height, 0)), else: y)], &number/1)
    color = dye(color, st)
    {n, {u, v} = shift} = st.base
    {own, st} = paint(st, color, {1, 1}, shift)
    way = way(own)
    # What the letters know of a paint is only its mean color. So they stay when it moves, and are made again when the mean changes.
    ink = with(%Paints{mean: mean} <- color, do: {:paint, mean})
    {u, v} = {x + u, y + v}
    # With no scale and no turn, the letters are pictures and stand on whole pixels. The scale of a flat world comes later, and so do the places of a `:many`.
    still = st.m == @still and not st.plane and not is_map_key(st, :many) and elem(elem(st.move, 0), 2) == 0
    step = step(st, %{m: @still})
    grow = grow(st.m) * Map.get(st, :many, 1)
    wanted = Vole.Options.check!(opts, rows: nil)[:rows]
    window = seen(layout, wanted, y, %{st | seen: st.size})
    # A file has at most as many letters as a picture.
    st = if(st.letters, do: st, else: room(st, Enum.sum_by(seen(layout, wanted, y, st), fn i -> Enum.sum_by(elem(rows, i).parts, &div(byte_size(elem(&1, 7)), 10)) end)))
    {pieces, {st, _}} = Enum.flat_map_reduce(if(st.letters, do: seen(layout, wanted, y, st), else: []), {st, nil}, fn i, {st, paints} ->
      row = elem(rows, i)
      {left, line} = {u + row.x, v + row.y + row.baseline}
      # The graphics process adds these two to the places of the letters, so a wrong one must raise here.
      if still, do: Enum.each([left, line], &number/1)
      quarters = round(left * 4)
      {left, line, quarter} = if(still, do: {quarters >>> 2, round(line), quarters &&& 3}, else: {left, line, nil})
      key = {ref, i, quarter, ink}
      shows = i in window
      {made, kept, paints} = case st.kept.rows do
        %{^key => %{bytes: bytes} = made} when is_binary(bytes) or not shows -> {made, st.kept, paints}
        _ ->
          paints = paints || List.to_tuple(layout.paints)
          later = if not shows, do: Letters.later(layout, i, quarter, paints, st.kept)
          {made, kept} = if later, do: {later, st.kept}, else: Letters.row(layout, i, quarter, ink, paints, st.kept)
          {made, kept, paints}
      end
      # The same row can stand in the picture two times. One that no window shows has no letters, so it never takes the place of one that shows.
      made = with(%{^key => %{bytes: bytes} = same} when is_binary(bytes) <- st.rows, do: same, else: (_ -> made))
      st = room(%{st | kept: kept, rows: Map.put(st.rows, key, made)}, if(is_binary(made.bytes), do: div(byte_size(made.bytes), @item), else: 0) + length(made.paths) + length(made.emoji) + length(made.backs) + length(made.lines))
      {others, emoji, st} = if made.emoji == [] do
        {made.paths, [], st}
      else
        {emoji, st} = Enum.flat_map_reduce(made.emoji, st, &emoji(&1, {left, line}, grow, still, &2))
        {plain, emoji} = Enum.split_with(emoji, &(tuple_size(&1) == 4))
        {made.paths ++ plain, emoji, st}
      end
      {paths, jobs} = Enum.map_reduce(others, st.jobs, fn {glyph, its, a, b}, jobs ->
        job = {glyph, :nonzero, nil, step}
        {{:shape, :area, job, if(its == ink, do: own, else: its), n, {left + a, line + b}}, Map.put(jobs, job, glyph)}
      end)
      # Where the first letter starts: the quarter is in the places of the letters already.
      start = left + (quarter || 0) / 4
      letters = if(made.bytes == "", do: paths, else: [{:row, way, {n, if(way == :full, do: elem(own, 1), else: 0)}, key, {left, line}, made.bytes, made.area, made.span} | paths]) ++ emoji
      ref = st.ready
      # The numbers of a rectangle are those of the item, and not of the place.
      flat = fn {x, y, w, h}, its ->
        {top, bottom} = if(still, do: {round(y), max(round(y + h), round(y) + 1)}, else: {y, y + h})
        {:rect, x - elem(elem(st.base, 1), 0), top - elem(elem(st.base, 1), 1), w, bottom - top, fill: {:ready, ref, if(its == ink, do: color, else: its)}}
      end
      backs = for {a, w, color} <- made.backs, do: flat.({start + a, v + row.y, w, row.height}, color)
      lines = for {kind, a, b, w, h, color} <- made.lines, do: {kind, flat.({start + a, if(still, do: line + round(b), else: line + b), w, if(still, do: max(round(h), 1), else: h)}, color)}
      {[{backs, for({:under, line} <- lines, do: line), letters, for({:through, line} <- lines, do: line)}], {%{st | jobs: jobs}, paints}}
    end)
    {below, st} = items(for({backs, _, _, _} <- pieces, do: backs) ++ for({_, under, _, _} <- pieces, do: under), st)
    {above, st} = items(for({_, _, _, through} <- pieces, do: through), st)
    # The letters are one piece, because a group with opacity lets a text stand in it alone.
    letters = Enum.flat_map(pieces, &elem(&1, 2))
    {below ++ if(letters == [], do: [], else: [{:text, way, letters}]) ++ above, st}
  end
  defp one({:line, {x0, y0} = p, {x1, y1}, width, color}, st) do
    Enum.each([x0, y0, x1, y1, width], &number/1)
    case form(st, @still) do
      {k, l, _} when k == l and not is_map_key(st, :many) ->
        {n, _, {u, v}, st} = stand(st, @still, p, :flat)
        {x, y} = {min(x0, x1), min(y0, y1)}
        {color, st} = paint(st, dye(color, st), {k, k}, {u - x0 * k, v - y0 * k})
        {[plain(n, {(x - x0) * k + u, (y - y0) * k + v, abs(x1 - x0) * k, abs(y1 - y0) * k}, color, {(x0 - x) * k, (y0 - y) * k, (x1 - x) * k, (y1 - y) * k}, 2, width * k / 2)], st}
      _ -> shape(%{m: @still, at: p, around: {0, 0}, fill: nil, stroke: {away(color, p, st), {width, cap: :round}}}, steps(from: {0, 0}, line: {x1 - x0, y1 - y0}), {0, 0}, st)
    end
  end
  # shortcut: with two scales the line of the wave gets wider on one side. Only a path of the wave is right there.
  defp one({:wave, x, y, w, color, opts}, st) do
    o = Vole.Options.check!(opts, height: 6, length: 26, width: 2.4)
    {way, k} = case form(st, @still) do {k, l, _} when k == l -> {:flat, k}; _ -> {:whole, 1} end
    Enum.each([x, y, w, o[:height], o[:length], o[:width]], &number/1)
    o[:length] != 0 || raise ArgumentError, "length: is the way from one top of the wave to the next one, and not 0"
    {n, _, {u, v}, st} = stand(st, @still, {x, y}, way)
    {[plain(n, {u, v, w * k, 0}, color(color), {o[:height] * k, 2 * :math.pi() / (o[:length] * k), 0, 0}, 3, o[:width] * k / 2)], %{st | wave: true}}
  end
  defp one({:image, x, y, w, h, photo, opts}, st) when is_list(opts) do
    o = opts |> Vole.Options.check!(@stand ++ [part: nil, slice: nil, filter: :linear, alpha: 1]) |> Map.new()
    # With no transform, a motion turns it around its own corner, as it does a text.
    o = standing(if(Enum.any?(@stand, fn {k, _} -> Keyword.has_key?(opts, k) end), do: o, else: %{o | around: {x, y}}))
    Enum.each([w, h], &size/1)
    number(o.alpha) == o.alpha and o.alpha <= 1 || raise ArgumentError, "alpha: is a number from 0 to 1, and not #{inspect(o.alpha)}"
    {photo, size, read, mix} = Paints.image(photo, o.filter)
    part = part(o.part, size)
    nine = nine({w, h}, o.part || with({wide, high} <- size, do: {0, 0, wide, high}), o.slice)
    nine == nil or not is_map_key(st, :own) || raise ArgumentError, "an image with slice: cannot stand at places of :many that have a part or a color of their own"
    nine == nil or o.filter != :cubic || raise ArgumentError, "an image with slice: takes filter: :linear or :nearest, and not :cubic"
    if w == 0 or h == 0 or thin?(total(st, o.m)) do
      {[], st}
    else
      {place, _, {u, v}, st} = stand(st, o.m, center(o), :whole)
      {a, b} = off(o, {x, y})
      # The shader of `:plain` has no way for a part of an image with smaller copies or for the cubic filter, because it would be slower for all items.
      way = cond do
        nine != nil or o.filter == :cubic -> :full
        mix == 1 and Desk.object(photo).mipmaps and (part != {0, 0, 1, 1} or is_map_key(st, :own)) -> :part
        true -> :plain
      end
      cubic = if(o.filter == :cubic, do: if(photo.format in [:r16f, :rg16f, :rgba16f, :r32f, :rgba32f, :bc6h, :bc6h_signed], do: 2, else: 1), else: 0)
      {{:paint, n}, st} = with({inner, pixels} <- nine, do: noted(st, Shader.pack(%Paint{inv: inner, at: {0, 0}, kind: 6, extend: 0, first: 0, count: 0, image: 0, read: 0, a: pixels})), else: (nil -> {{:paint, 0}, st}))
      {[{way, Shader.pack(%Item{rect: {a + u, b + v, w, h}, a: part, color: {o.alpha, o.alpha, o.alpha, o.alpha}, kind: 8, place: place, paint: 0, what: n, sampler: cubic, b: mix, image: photo.slot, read: read})}], used(st, photo)}
    end
  end

  # The steps to where an item stands: its own numbers, then the groups around it from the inner one to the outer one, then a motion.
  # Its opacity goes into the places here, and `Vole.Layers` takes it out of them again when the group gets a layer.
  defp one({:group, opts, items}, st) when is_list(opts) do
    # All else that a group has comes after its filter, so the filter stands in a group inside of it.
    {filter, opts} = Vole.Options.pop!(opts, :filter, [])
    items = if(filter == [], do: items, else: [{:filter, st.ready, filter, items}])
    o = opts |> Vole.Options.check!(@stand ++ [matrix: nil, clip: nil, opacity: 1, mask: nil, blend: :over, behind: nil, link: nil]) |> Map.new()
    st.groups < @groups || raise ArgumentError, "at most #{@groups} groups stand inside of each other"
    number(o.opacity) == o.opacity and o.opacity <= 1 || raise ArgumentError, "opacity: is a number from 0 to 1, and not #{inspect(o.opacity)}"
    o.mask == nil or is_list(o.mask) || raise ArgumentError, "mask: is a list of items, and not #{inspect(o.mask, limit: 5)}"
    o.blend in @blends || raise ArgumentError, "blend: is one of #{inspect(@blends)}, and not #{inspect(o.blend)}"
    Filters.behind(o.behind, @still, 0)
    o = if(o.mask, do: %{o | mask: [{:mask, st.ready, o.mask}]}, else: o)
    if o.link == nil do
      group(o, opts, items, st)
    else
      link!(o.link, st.link)
      unlinked("another link", st, &group(o, opts, items, &1))
    end
  end
  defp one({:mask, ref, items}, %{ready: ref} = st), do: unlinked("a mask", st, &items(items, &1))

  defp one({:filter, ref, filter, items}, %{ready: ref, move: {motion, _}} = st) do
    case Filters.passes(filter, st.m, elem(motion, 2)) do
      [] -> items(items, st)
      passes ->
        rim = st.rim + Filters.reach(passes)
        rim!(rim)
        {id, inner} = {map_size(st.folds), put_in(st.folds[map_size(st.folds)], nil)}
        # `Vole.Layers` can move all places of this group, so it shares none with what is around it.
        {root, inner} = put(inner, place(@still, {0, 0}, @none, 1, 0))
        {rest, inner} = put(inner, place(@still, {0, 0}, motion, 1, 0))
        # The filter is cut at the edge of the picture, so a window that grows shows no more rows of a layout in it.
        {pieces, last} = items(items, based(%{inner | root: root, rest: rest, fence: [], rim: rim, seen: st.size}))
        # The matrix of the group is for the filter.
        pivot = elem(st.move, 1) || st.g
        {place, done} = put(last, place(st.m, pivot, motion, st.alpha, st.clip))
        passes = for p <- passes, do: Map.put(p, :back, back(st.m, st.g, pivot))
        folded(pieces, nil, %{opacity: 1, blend: :over, clip: st.clip, passes: passes, rim: rim}, nil, id, true, {st, last, place, %{done | seen: st.seen}}, st)
    end
  end

  # All places of a `:many` have the same items. They stand in a small world of their own, and the shader puts each one to its places.
  defp one({:many, item, places, opts}, st) when is_list(opts) do
    %{scale: scale, own: own} = opts |> Vole.Options.check!(scale: nil, own: false) |> Map.new()
    scale == nil or number(scale) == scale || raise ArgumentError, "scale: of :many is not under 0, and not #{inspect(scale)}"
    is_boolean(own) || raise ArgumentError, "own: of :many is true or false, and not #{inspect(own)}"
    is_tuple(item) and tuple_size(item) > 0 and elem(item, 0) in [:path, :rect, :circle, :ellipse, :line, :triangles, :image, :text] || raise ArgumentError, "a :many has one shape, line, image, text or :triangles, and not #{inspect(item)}"
    %{n: n, limit: limit, each: each} = many = many(places, opts, item)
    {group, _, shift, st} = stand(st, @still, {0, 0}, :whole)
    # Its paths are exact up to the largest scale.
    grow = max(grow(st.m) * limit, 1.0e-6)
    {pieces, inner} = one(item, st |> Map.merge(@start) |> Map.put(:many, grow) |> then(&if(each == 3, do: Map.put(&1, :own, true), else: &1)))
    pieces = Enum.flat_map(pieces, fn {:text, _, letters} -> letters; piece -> [piece] end)
    count = Enum.sum_by(pieces, fn {_, bytes} -> div(byte_size(bytes), @item); _ -> 1 end)
    # The matrix of its item stands inside of that of its places, so `Vole.Layers` leaves it as it is.
    folds = if(inner.count > st.count, do: Map.put(inner.folds, map_size(inner.folds), %{places: {st.count, inner.count}, cuts: {0, 0}, many: true}), else: inner.folds)
    st = %{inner | folds: folds} |> Map.drop([:many, :own]) |> Map.merge(Map.take(st, @where)) |> room(count * n)
    {if(n == 0 or pieces == [], do: [], else: [{:many, if(Enum.any?(pieces, &(elem(&1, if(tuple_size(&1) == 2, do: 0, else: 1)) == :full)), do: :full, else: :area), pieces, Map.merge(many, %{group: group, shift: shift, grow: grow})}]), st}
  end

  # A motion inside of another one takes its place. One that is over is none.
  defp one({:move, {dx, dy}, start, ms, items}, st), do: one({:move, {dx, dy, 0}, start, ms, items}, st)
  defp one({:move, {dx, dy, turn}, start, ms, items}, st) when is_integer(start) and is_number(ms) and ms >= 0 do
    Enum.each([dx, dy, turn], &number/1)
    ms <= @longest || raise ArgumentError, "a motion takes at most #{@longest} milliseconds"
    ends = start + round(ms * 1000)
    ends <= st.now + @longest * 1000 || raise ArgumentError, "a motion ends at most #{@longest} milliseconds after the call"
    inner = if ends > st.now do
      # It goes in the directions of the group around it.
      {x, y} = turned(st.m, {dx, dy})
      motion = {x, y, around(st.m, turn), start &&& 0xFFFFFFFF, round(ms * 1000)}
      {n, st} = put(st, place(@still, {0, 0}, motion, 1, 0))
      %{st | rest: n, move: {motion, nil}, until: max(st.until, ends)}
    else
      %{st | rest: st.root, move: {@none, nil}}
    end
    {pieces, inner} = items(items, based(inner))
    {pieces, Map.merge(inner, Map.take(st, @where))}
  end

  # The points of a triangle stand in `rect` and `a`, `what` is the first of its three stops, and `sampler` has a bit for each outer edge: one that no other triangle of the item has.
  # Such an edge is soft. Its outer half is a record of its own, so two neighbors keep the same corners and no gap comes between them.
  defp one({:triangles, points, opts}, st) when is_list(points) do
    o = opts |> Vole.Options.check!(@stand) |> Map.new() |> standing()
    n = points |> Vole.Options.proper!("the points of :triangles are a list") |> length()
    rem(n, 3) == 0 || raise ArgumentError, "each triangle has three points, and #{n} points are not a number of whole triangles"
    st = room(st, div(n, 3))
    {place, _, {u, v}, st} = stand(st, o.m, center(o), :whole)
    all = points |> Enum.map(fn
      {{_, _} = p, color} -> with({a, b} <- off(o, p), do: {{a + u, b + v}, Shader.pack(%Stop{color: color(color), at: 0, spare: {0, 0, 0}})})
      other -> raise ArgumentError, "a point of a triangle is {{x, y}, color}, and not #{inspect(other)}"
    end) |> Enum.chunk_every(3)
    edges = fn [{a, _}, {b, _}, {c, _}] -> for {p, q} <- [{b, c}, {c, a}, {a, b}], do: {min(p, q), max(p, q)} end
    uses = all |> Enum.flat_map(edges) |> Enum.frequencies()
    {pieces, st} = Enum.flat_map_reduce(all, st, fn [{{x0, y0}, k0}, {{x1, y1}, k1}, {{x2, y2}, k2}] = three, st ->
      {first, stops} = st.stops
      outer = for {edge, i} <- Enum.with_index(edges.(three)), uses[edge] == 1, do: i
      one = &{:plain, record({x0, y0, x1, y1}, {0, 0, 0, 0}, {x2, y2, 0, 0}, &1, place, first, 0, &2)}
      {[one.(5, Enum.sum_by(outer, fn i -> 1 <<< i end)) | Enum.map(outer, &one.(6, &1))], room(%{st | stops: {first + 3, [[k0, k1, k2] | stops]}}, length(outer))}
    end)
    {pieces, st}
  end

  defp one({:path, %Path{} = path, opts}, st), do: opts |> options([rule: :nonzero], st) |> shape(path, {0, 0}, st)
  # A list of steps is new in each picture, so nobody cleans it. The places of a `:many` have no sums, so there it is a path.
  # The card makes the outline of a long line. Its points are ready here, in place of a block, and there is no key to make.
  defp one({:path, list, opts}, st) when is_list(list) do
    Vole.Options.proper!(list, "the steps of a path are a list")
    {o, way} = {options(opts, [rule: :nonzero], st), if(is_map_key(st, :many), do: :area, else: :sum)}
    line = if(way == :sum and o.fill == nil, do: Sums.line(list, elem(o.stroke, 1), step(st, o)))
    shape(o, if(line, do: %Path{key: make_ref(), block: line}, else: steps(list)), {0, 0}, st, way)
  end
  defp one({:rect, x, y, w, h, opts}, st) do
    o = options(opts, [radius: 0, shadow: []], st)
    [w, h] = Enum.map([w, h], &size/1)
    round(o, {x, y, w, h}, radius(o.radius, w, h), st)
  end
  defp one({:circle, x, y, r, opts}, st), do: opts |> options([shadow: []], st) |> round({x, y, size(r), nil}, r, st)
  defp one({:ellipse, x, y, rx, ry, opts}, st) do
    o = options(opts, [], st)
    if size(rx) == size(ry), do: round(o, {x, y, rx, nil}, rx, st), else: shape(o, ellipse(rx, ry, step(st, o)), {x, y}, st)
  end
  # The first word of an item that is gone, and what to write now.
  @gone %{sheet: ~s({:rect, x, y, w, h, fill: "f1ece0", radius: 4, shadow: [{{0, 3}, 3, "422c0e29"}]})}
  defp one(item, _) when is_tuple(item) and tuple_size(item) > 0 and is_map_key(@gone, elem(item, 0)), do: raise(ArgumentError, "this item is gone: #{inspect(item)}. Write #{@gone[elem(item, 0)]}")
  @forms %{text: "{:text, x, y, size, color, string, options} with a size over 0 and at most #{@tallest}", layout: "{:layout, x, y, layout, color, options} with a layout of Vole.Text.layout/2", line: "{:line, {x, y}, {x, y}, width, color}",
           wave: "{:wave, x, y, width, color, options}", image: "{:image, x, y, width, height, photo, options}", move: "{:move, {dx, dy}, start, ms, items} with a whole number of Vole.now/0 as start and ms not under 0",
           rect: "{:rect, x, y, width, height, options}", circle: "{:circle, x, y, radius, options}", ellipse: "{:ellipse, x, y, radius, radius, options}", path: "{:path, path, options} with a Vole.Path or a list of its steps",
           triangles: "{:triangles, points, options} with a list of {{x, y}, color}", group: "{:group, options, items}", many: "{:many, item, places, options}"}
  defp one(other, _) do
    form = is_tuple(other) and tuple_size(other) > 0 && @forms[elem(other, 0)]
    help = if(form, do: "It must be #{form}", else: "An item is a tuple such as {:rect, 20, 20, 300, 80, fill: \"f1ece0\"}, and Vole.Items has all of them")
    raise ArgumentError, "not an item: #{inspect(other, limit: 8, printable_limit: 80)}. #{help}"
  end

  # An emoji of a row that starts at `left, line`: the piece of its image, or the same letter for a path when it has no picture. One that is not made yet is only noted.
  defp emoji({{face, size, g}, color, x, y} = letter, {left, line}, grow, still, st) do
    {ink, alpha} = case color do
      {:paint, mean} -> {mean, 1}
      {_, _, _, a} -> {color, a}
    end
    # The opacity of the text is that of the whole picture.
    ink = with({r, g, b, a} when a > 0 <- ink, do: {:srgb, r / a, g / a, b / a, 1}, else: (_ -> {:srgb, 0, 0, 0, 1}))
    pixels = Emoji.pixels(face, size * grow)
    key = {face, g, pixels}
    case Emoji.find(st.emoji, key, ink) do
      nil -> {[], %{st | want: Map.update(st.want, key, MapSet.new([ink]), &MapSet.put(&1, ink))}}
      :none -> {[letter], put_in(st.plain[key], true)}
      {photo, {l, t, w, h}, _} ->
        {u, v} = elem(st.base, 1)
        {x, y} = {left + x - u, line + y - v}
        # One pixel of the image is one of the picture, when the text stands straight and has the size of the image.
        {x, y, k} = if(still and abs(pixels - size) <= 0.5, do: {round(x + u) - u, round(y + v) - v, 1}, else: {x, y, size / pixels})
        one({:image, x + l * k, y + t * k, w * k, h * k, photo, alpha: min(alpha, 1)}, st)
    end
  end

  # The part of an image, from 0 to 1.
  defp part(nil, _), do: {0, 0, 1, 1}
  defp part({x, y, w, h} = part, {wide, high}) do
    Enum.each([x, y, w, h], &number/1)
    x >= 0 and y >= 0 and w > 0 and h > 0 and x + w <= wide and y + h <= high || raise ArgumentError, "part: is {x, y, width, height} inside of the image with #{wide} x #{high} pixels, and not #{inspect(part)}"
    {x / wide, y / high, (x + w) / wide, (y + h) / high}
  end
  defp part(other, _), do: raise(ArgumentError, "part: is {x, y, width, height}, and not #{inspect(other)}")
  # The middle of an image in nine parts, as `{left, top, right, bottom}` in the item and in the pixels of the image. A corner has one unit for each pixel.
  # Two corners that have no room beside each other get smaller by the same factor, as in `drawImageNine` of Skia.
  @doc false
  def nine(_, _, nil), do: nil
  def nine({w, h}, {x, y, wide, high}, {left, top, right, bottom} = slice) do
    Enum.each([left, top, right, bottom], &number/1)
    Enum.min([left, top, right, bottom]) >= 0 and left + right + 1 <= wide and top + bottom + 1 <= high || raise ArgumentError, "slice: is {left, top, right, bottom} with no number under 0, and leaves at least one pixel between them in each direction. The image or its part has #{wide} x #{high} pixels, and the slice is #{inspect(slice)}"
    edges = fn a, b, long -> if(a + b < long, do: {a, long - b}, else: with(m <- if(a + b == 0, do: 0, else: long * a / (a + b)), do: {m, m})) end
    {{l, r}, {t, b}} = {edges.(left, right, w), edges.(top, bottom, h)}
    {{l, t, r, b}, {x + left, y + top, x + wide - right, y + high - bottom}}
  end
  def nine(_, _, other), do: raise(ArgumentError, "slice: is {left, top, right, bottom} in pixels of the image, and not #{inspect(other)}")
  defp used(st, %Image{} = photo), do: %{st | images: Map.put(st.images, photo.id, photo)}

  # A formula has the fill when the item keeps its form, and it is quicker than a path. The distance to a sharp corner is no good coverage, so a turned
  # rectangle with sharp corners is a path, and a small circle too.
  # `{x, y, r, nil}` is a circle around its middle. A rectangle with four radii is a path.
  defp round(o, {x, y, w, h}, r, st) do
    # In a `:many` the caller does not know the scale and the turn. In a flat world the scale comes later, and a formula with another scale has edges of a wrong width.
    form = if(is_map_key(st, :many) or st.plane, do: nil, else: form(st, o.m))
    plain = case form do
      _ when o.fill == nil or is_tuple(r) -> nil
      nil -> nil
      # The numbers of a gradient have no room for such a scale. As a path, nothing is left of it.
      {k, l, _} when k * l < 1.0e-9 and is_struct(o.fill, Paints) -> nil
      {k, l, turn} when h != nil and r == 0 -> if(turn == @still and elem(elem(st.move, 0), 2) == 0, do: {4, {0, 0}, {w * k, h * l}})
      {k, l, _} when k != l or r * k < 2 -> nil
      {k, _, _} when h == nil -> {0, {-r, -r}, {2 * r * k, 2 * r * k}}
      {k, _, _} -> {0, {0, 0}, {w * k, h * k}}
    end
    path = fn -> if(h, do: rect(w, h, r), else: circle(r)) end
    Enum.each([x, y], &number/1)
    {below, st} = shadows(o, form, if(h, do: {x, y, w, h}, else: {x - r, y - r, 2 * r, 2 * r}), r, st)
    {pieces, st} = case plain do
      nil -> shape(o, path.(), {x, y}, st)
      {kind, {dx, dy}, {w, h}} ->
        {a, b} = off(o, {x + dx, y + dy})
        {n, {k, l}, {left, top}, st} = stand(st, o.m, center(o), :flat)
        {color, st} = paint(st, o.fill, {k, l}, shift(o, {k, l}, {left, top}))
        {line, st} = if(o.stroke, do: shape(%{o | fill: nil}, path.(), {x, y}, st), else: {[], st})
        {[plain(n, {left + a * k, top + b * l, w, h}, color, {r * k, 1, 0, 0}, kind, 1) | line], st}
    end
    {below ++ pieces, st}
  end

  # The shadows of a box with round corners, in the order of the list. They are formulas, also in an item that is a path.
  # shortcut: right while the deviation is at most a sixth of the box. A larger one gives a shadow that is too dark in its middle, and then only a real blur helps.
  defp shadows(%{shadow: list}, _, _, _, _) when not is_list(list), do: raise(ArgumentError, "shadow: is a list of {{x, y}, blur, color}, and not #{inspect(list)}")
  defp shadows(%{shadow: []}, _, _, _, st), do: {[], st}
  defp shadows(%{shadow: list} = o, form, {x, y, w, h}, r, st) do
    st = room(st, length(Vole.Options.proper!(list, "shadow: is a list of {{x, y}, blur, color}")))
    # One scale for both sides goes into the numbers. With two of them, the place stretches the shadow.
    {way, k} = case form do {k, l, _} when k == l -> {:flat, k}; _ -> {:whole, 1} end
    {n, _, {left, top}, st} = stand(st, o.m, center(o), way)
    # A pixel in these numbers. In a `:many` it is one of its largest place.
    all = total(st, o.m)
    dot = if(way == :flat, do: 1, else: 1 / max(grow(all) * Map.get(st, :many, 1), 1.0e-6))
    records = Enum.map(list, fn
      {{dx, dy}, blur, color} ->
        Enum.each([dx, dy], &number/1)
        {a, b} = off(o, {x + dx, y + dy})
        # An edge that is 3.76 deviations wide has the same slope in its middle as a blurred one. A corner of a blurred box is as light as the real one with a radius of 1.58 deviations.
        soft = max(3.76 * size(blur) * k, dot)
        corner = &:math.sqrt((&1 * k) ** 2 + (1.58 * blur * k) ** 2)
        # The room of kind 9 is never under that of kind 0, because `soft` is never under `dot`.
        # shortcut: a radius over half of the shorter side has only this half in the shadow, else its quarter does not meet the next one. A formula for each corner with its own box can lift it.
        {numbers, kind, room} = case r do
          {_, _, _, _} -> {r |> Tuple.to_list() |> Enum.map(&min(corner.(&1), min(w, h) * k / 2)) |> List.to_tuple(), 9, 1.5 * soft}
          _ -> {{corner.(r), soft, 0, 0}, 0, soft / 2 + dot}
        end
        plain(n, {left + a * k, top + b * k, w * k, h * k}, color(color), numbers, kind, room)
      other -> raise ArgumentError, "a shadow is {{x, y}, blur, color}, and not #{inspect(other)}"
    end)
    {if(thin?(all), do: [], else: records), st}
  end

  # The fill and the stroke of a path that stands at `p`.
  defp shape(o, path, p, st, way \\ :area)
  defp shape(%{fill: nil, stroke: nil}, _, _, st, _), do: {[], st}
  defp shape(o, path, p, st, way) do
    # Nothing is left of an item without a width or a height.
    if thin?(total(st, o.m)) do
      {[], st}
    else
      {n, _, {u, v}, st} = stand(st, o.m, center(o), :whole)
      {a, b} = off(o, p)
      step = step(st, o)
      jobs = if(o.fill, do: [{{path.key, o[:rule] || :nonzero, nil, step}, o.fill}], else: []) ++ if(o.stroke, do: [{{path.key, :nonzero, elem(o.stroke, 1), step}, elem(o.stroke, 0)}], else: [])
      jobs = if(way == :sum, do: for({job, color} <- jobs, do: {{:sum, job}, color}), else: jobs)
      {jobs, st} = Enum.map_reduce(jobs, st, fn {job, color}, st -> with({color, st} <- paint(st, color, {1, 1}, shift(o, {1, 1}, {u, v})), do: {{job, color}, st}) end)
      {for({job, color} <- jobs, do: {:shape, if(way == :area and way(color) == :full, do: :full, else: way), job, color, n, {a + u, b + v}}), %{st | jobs: Enum.reduce(jobs, st.jobs, fn {job, _}, all -> Map.put(all, job, path) end)}}
    end
  end

  @doc "The font of a `:text`. A file needs no `Vole.open/1`, and then `fonts` is `:system` with the two names that `Vole.open/1` gives without `fonts:`."
  def font(%{faces: _} = font, _), do: font
  def font(name, :late), do: font(name, late_fonts())
  def font(name, fonts) do
    fonts = if(fonts == :system, do: %{}, else: fonts)
    # The index of the fonts was not ready when `Vole` started, or the system has none.
    fonts[name] || (fonts == %{} and name in [:reg, :bold] && system_font(name)) || raise(ArgumentError, Text.Fonts.missing(name, fonts))
  end
  defp system_font(name), do: with({:ok, font} <- Text.font(:default, weight: if(name == :bold, do: 700, else: 400)), do: font, else: (_ -> nil))
  # `Vole` starts at this moment, also after a crash of its supervisor. It answers when it has its fonts.
  defp late_fonts do
    :sys.statistics(Vole, :get, 90_000)
    with([{_, fonts}] <- :ets.lookup(Vole, :fonts), do: fonts, else: (_ -> %{}))
  catch
    _, _ -> Vole.gone!()
  end

  @doc false
  # The numbers of the rows of a layout at the height `y` that the picture can show. Letters can be higher than their row, so the height of the highest ones comes on each side.
  # Of `st` it reads `m` and `g`, the matrix and the place of the layout, `seen`, the size of the picture, and `move`, `plane` and `rim`.
  def seen(%{rows: rows, tall: tall}, wanted, y, st) do
    all = 0..(tuple_size(rows) - 1)
    {first, last} = case wanted do
      nil -> {0, all.last}
      a..b//1 when a >= 0 -> {a, min(b, all.last)}
      other -> raise ArgumentError, "rows: is a range such as 0..9, and not #{inspect(other)}"
    end
    {{dx, dy, turn, _, _}, _} = st.move
    # shortcut: a layout that turns in a motion makes all of its rows. Use `rows:` for a long one.
    # What a depth or the places of a `:many` show of it nobody knows here.
    if turn != 0 or first > last or st.plane or is_map_key(st, :many) do
      first..last//1
    else
      # The corners of the picture in the numbers of the layout, also while it moves.
      {{e, f}, {w, h}, back} = {st.g, st.seen, inverse(st.m)}
      ys = for a <- [min(-dx, 0) - st.rim, max(w - dx, w) + st.rim], b <- [min(-dy, 0) - st.rim, max(h - dy, h) + st.rim], do: elem(turned(back, {a - e, b - f}), 1) - y
      {top, bottom} = {Enum.min(ys) - tall, Enum.max(ys) + tall}
      max(first, Text.last(rows, &(&1.y <= top)))..min(last, Text.last(rows, &(&1.y <= bottom)))//1
    end
  end

  defp straight(k), do: {k / 1, 0.0, 0.0, k / 1}
  defp straight(item, at, %{unit: {k, _, _, _}} = st) do
    Enum.each(at, &number/1)
    {item, st} = larger(item, k, st)
    {n, _, shift} = st.flat
    {pieces, done} = one(item, %{st | m: @still, base: {n, shift}, flat: {n, {1, 1}, shift}})
    {pieces, Map.merge(done, Map.take(st, [:m, :base, :flat]))}
  end
  defp larger({:text, x, y, size, color, string, opts}, k, st), do: {{:text, x * k, y * k, size * k, ink(color, k, st), string, opts}, st}
  defp larger({:layout, x, y, %{ref: ref} = layout, color, opts}, k, st) do
    {now, old} = st.texts
    # The larger layout stays as long as the picture shows it.
    made = now[{ref, k}] || old[{ref, k}] || Vole.Units.layout(layout, k)
    {{:layout, x * k, y * k, made, ink(color, k, st), opts}, %{st | texts: {Map.put(now, {ref, k}, made), old}}}
  end
  # A wrong layout raises as without a scale.
  defp larger(item, _, st), do: {item, st}
  defp ink(color, k, st), do: with(%Paints{inv: {a, b, c, d}, at: {x, y}} = p <- dye(color, st), do: {:ready, st.ready, %{p | inv: {a / k, b / k, c / k, d / k}, at: {x * k, y * k}}}, else: (_ -> color))

  # Where an item stands.
  defp standing(o) do
    for {x, y} <- [o.at, o.around], v <- [x, y, o.turn], do: number(v)
    {sx, sy} = case o.scale do {_, _} = two -> two; one -> {one, one} end
    Enum.each([sx, sy], &number/1)
    {c, s} = if(o.turn == 0, do: {1.0, 0.0}, else: {:math.cos(o.turn), :math.sin(o.turn)})
    Map.put(o, :m, {c * sx, s * sx, -s * sy, c * sy})
  end
  # The matrix of a group, where its point `{0, 0}` goes, and the point around which it turns in a motion.
  @doc false
  def moved(%{matrix: nil} = o, _) do
    o = standing(o)
    {x, y} = center = center(o)
    {u, v} = turned(o.m, o.around)
    {o.m, {x - u, y - v}, center}
  end
  def moved(%{matrix: {a, b, c, d, e, f} = m}, opts) do
    alone(opts)
    Enum.each(Tuple.to_list(m), &number/1)
    {{a / 1, b / 1, c / 1, d / 1}, {e, f}, {e, f}}
  end
  def moved(%{matrix: m}, _), do: raise(ArgumentError, "matrix: has 6 numbers {a, b, c, d, e, f}, or for a group 16, and not #{inspect(m)}")
  defp alone(opts), do: Enum.any?(@stand, fn {k, _} -> Keyword.has_key?(opts, k) end) && raise(ArgumentError, "matrix: stands in place of at:, turn:, scale: and around:")
  defp options(opts, more, st) do
    o = opts |> Vole.Options.check!([fill: nil, stroke: nil] ++ @stand ++ more) |> Map.new()
    o.fill || o.stroke || raise ArgumentError, "an item needs fill: or stroke:, and this one has only #{inspect(opts, limit: 8, printable_limit: 80)}"
    o[:rule] in [nil, :nonzero, :even_odd] || raise ArgumentError, "rule: is :nonzero or :even_odd, and not #{inspect(o.rule)}"
    # The options of a stroke in one order, because the cache compares them.
    stroke = case o.stroke do
      nil -> nil
      {width, color} -> {dye(color, st), {width, []}}
      {width, color, opts} when is_list(opts) -> {dye(color, st), {width, Enum.sort(Vole.Options.list!(opts, :join))}}
      other -> raise ArgumentError, "a stroke is {width, color} or {width, color, options}, and not #{inspect(other)}"
    end
    standing(%{o | fill: o.fill && dye(o.fill, st), stroke: stroke})
  end
  # Where the point `around` comes, and how far another point of the item is away from it, before the scale and the turn.
  defp center(%{at: {x, y}, around: {u, v}}), do: {x + u, y + v}
  defp center(o), do: raise(ArgumentError, "at: and around: are {x, y}, and not #{inspect({o.at, o.around})}")
  defp off(%{around: around} = o, _) when not is_tuple(around) or tuple_size(around) != 2, do: center(o)
  defp off(%{around: {u, v}}, {a, b}) do
    Enum.each([a, b], &number/1)
    {a - u, b - v}
  end

  # ---- Paints

  # What stands in `fill:` and in a stroke: a color, or a gradient or an image for `paint/4`.
  # An item that Vole makes itself has `{:ready, ref, dye}`. No program knows the reference of this picture, so no program can write one.
  defp dye({:ready, ref, dye}, %{ready: ref}), do: dye
  defp dye(gradient, _) when is_tuple(gradient) and tuple_size(gradient) > 0 and elem(gradient, 0) == :gradient, do: Paints.new(gradient)
  defp dye(image, _) when is_tuple(image) and tuple_size(image) > 0 and elem(image, 0) == :image, do: Paints.pattern(image)
  defp dye(color, _), do: color(color)
  # The same for an item that stands at this point and counts from there.
  defp away(dye, {x, y}, st), do: dye |> dye(st) |> Paints.away({number(x), number(y)})
  # What to add to a point of an item with the scales of `stand/4`.
  defp shift(%{around: {x, y}}, {k, l}, {u, v}), do: {u - x * k, v - y * l}
  # The color of a record: a color, or `{:paint, number}`. The same gradient is there one time for each place, and its stops one time.
  defp paint(st, %Paints{stops: own} = p, scale, shift) do
    st = if(p.image, do: used(st, p.image), else: st)
    {first, st} = case st.painted do
      _ when own == <<>> -> {0, st}
      %{^own => first} -> {first, st}
      _ ->
        {first, stops} = st.stops
        first <= @items || raise ArgumentError, "the gradients and triangles of a picture have at most #{@items} stops"
        {first, %{st | stops: {first + p.count, [own | stops]}, painted: Map.put(st.painted, own, first)}}
    end
    noted(st, Paints.record(p, first, scale, shift))
  end
  defp paint(st, color, _, _), do: {color, st}
  defp noted(st, bytes) do
    case st.painted do
      %{^bytes => n} -> {{:paint, n}, st}
      _ -> with({n, all} <- st.paints, do: {{:paint, n}, %{st | paints: {n + 1, [bytes | all]}, painted: Map.put(st.painted, bytes, n)}})
    end
  end
  defp way({:paint, _}), do: :full
  defp way(_), do: :plain

  # ---- Places
  # A point p of an item comes to m * p + g, with `m` and `g` of all groups around it, and then a motion moves it.

  # A place for the next item with the matrix `m` whose point `around` comes to `p`: its number, two scales for the numbers of the item, and what to add to them then.
  # `:whole` is for a shape that takes each matrix, and there the scales are 1. `:flat` is for a formula that counts in pixels, so its place only turns, and `form/2` must not be nil.
  # An item with no matrix takes the place of its group. A turn of `:move` goes around the point `at` of the place, so there each item with no group has its own.
  defp stand(%{base: {n, {u, v}}} = st, m, {x, y}, :whole) when m == @still, do: {n, {1, 1}, {x + u, y + v}, st}
  defp stand(%{flat: {n, {k, l}, {u, v}}} = st, m, {x, y}, :flat) when m == @still, do: {n, {k, l}, {x * k + u, y * l + v}, st}
  defp stand(st, m, p, way) do
    all = total(st, m)
    {k, l, all} = if(way == :flat, do: form(all), else: {1, 1, all})
    at = point(st, p)
    pivot = elem(st.move, 1) || at
    {n, st} = put(st, place(all, pivot, elem(st.move, 0), st.alpha, st.clip))
    {n, {k, l}, back(all, at, pivot), st}
  end
  # The places that the items of a group share: `base` for `:whole` and `flat` for `:flat`, or nil.
  defp based(%{move: {{_, _, turn, _, _}, nil}} = st) when turn != 0, do: %{st | base: nil, flat: nil}
  defp based(%{m: m, move: {_, nil}, alpha: a, clip: 0} = st) when m == @still and a == 1, do: %{st | base: {st.rest, st.g}, flat: {st.rest, {1, 1}, st.g}}
  defp based(%{m: m, move: {motion, pivot}} = st) do
    # With no matrix the numbers of the items are those of the picture, so letters stand on whole pixels.
    at = pivot || if(m == @still or m == st.unit, do: {0, 0}, else: st.g)
    {n, st} = put(st, place(m, at, motion, st.alpha, st.clip))
    shift = back(m, st.g, at)
    {flat, st} = case form(m) do
      nil -> {nil, st}
      {_, _, ^m} -> {{n, {1, 1}, shift}, st}
      {k, l, turn} -> with({n, st} <- put(st, place(turn, at, motion, st.alpha, st.clip)), do: {{n, {k, l}, back(turn, st.g, at)}, st})
    end
    %{st | base: {n, shift}, flat: flat}
  end

  # ---- Groups

  # A link changes no pixel, so this only looks at it, for `Vole.Pages`. `link` of the state says in what no link can stand.
  defp unlinked(where, st, draw), do: with({pieces, done} <- draw.(%{st | link: where}), do: {pieces, %{done | link: st.link}})
  defp link!(_, where) when where != nil, do: raise(ArgumentError, "a group with link: cannot stand in #{where}")
  defp link!({url, {x, y, w, h}}, _) do
    Enum.each([x, y], &number/1)
    Enum.each([w, h], &size/1)
    link!(url, nil)
  end
  # An address of a stranger can run a script with another start, such as `javascript:`.
  defp link!(url, _) do
    is_binary(url) and url =~ ~r/\A(https?|mailto):[\x21-\x7E]*\z/i ||
      raise ArgumentError, "link: is an address, or {address, {x, y, width, height}}. It begins with https:, http: or mailto:, and has only ASCII characters and no space, so encode others with URI.encode/1. It is not #{inspect(url, limit: 5, printable_limit: 80)}"
  end

  defp group(%{matrix: m} = o, opts, items, st) when is_tuple(m) and tuple_size(m) == 16 do
    alone(opts)
    o.behind == nil || raise ArgumentError, "behind: does not stand in the same group as a depth. Put the group with the depth into one with behind:, and its form into the mask: of that one"
    Enum.each(Tuple.to_list(m), &number/1)
    {{a, b, c, d}, {e, f}} = {st.m, st.g}
    m = Layers.even(Layers.times({{a, c, e}, {b, d, f}, {0, 0, 1}}, {{elem(m, 0), elem(m, 1), elem(m, 3)}, {elem(m, 4), elem(m, 5), elem(m, 7)}, {elem(m, 12), elem(m, 13), elem(m, 15)}}))
    # What cuts and hides the items stands in the plane with them.
    own = Keyword.take(opts, [:clip, :mask])
    items = if(own == [], do: items, else: [{:group, own, items}])
    case Layers.back(m) do
      inv when inv == nil -> hidden(items, st)
      _ when o.opacity == 0 -> if(Blends.beside?(o.blend), do: group(%{o | matrix: nil, clip: nil, mask: nil, opacity: 0}, [], items, st), else: hidden(items, st))
      inv ->
        k = Layers.scale(m, inv, st.size)
        # The items count in pixels of their flat world, and these are k times smaller than the units of the plane.
        {m, inv} = {Layers.times(m, {{1 / k, 0, 0}, {0, 1 / k, 0}, {0, 0, 1}}), Layers.times({{k, 0, 0}, {0, k, 0}, {0, 0, 1}}, inv)}
        {{dx, dy, turn, _, _} = motion, pivot} = st.move
        pivot = pivot || if(turn != 0, do: point(st, {0, 0}), else: {0, 0})
        {id, inner} = {map_size(st.folds), st |> Map.merge(@start) |> Map.merge(%{m: {k / 1, 0.0, 0.0, k / 1}, groups: st.groups + 1, alpha: 0.5})}
        inner = put_in(inner.folds[id], nil)
        {root, inner} = put(inner, place(@still, {0, 0}, @none, 1, 0))
        {pieces, last} = items(items, based(%{inner | rest: root, root: root, plane: true}))
        {place, done} = put(last, place(@still, pivot, motion, st.alpha, st.clip))
        # How far the filters inside of it go.
        near = Enum.max(for({n, %{rim: rim}} <- last.folds, n > id, do: rim), fn -> 0 end)
        depth = %{m: m, inv: inv, pivot: pivot, motion: {dx, dy, turn}, rim: st.rim, near: near, reach: &reached({&1, @still, {0, 0}, {dx, dy, turn}, 0}, pivot)}
        folded(pieces, nil, %{o | clip: st.clip}, depth, id, true, {inner, last, place, done}, st)
    end
  end
  # A rectangle with four radii cuts as its path.
  defp group(%{clip: {:rect, x, y, w, h, [radius: r]}} = o, opts, items, st) when is_tuple(r) do
    Enum.each([x, y], &number/1)
    [w, h] = Enum.map([w, h], &size/1)
    case radius(r, w, h) do
      {_, _, _, _} = r -> along(rect(w, h, r), {x, y}, :nonzero, o, opts, items, st)
      r -> group(%{o | clip: {:rect, x, y, w, h, radius: r}}, opts, items, st)
    end
  end
  defp group(%{clip: {:path, path, own}} = o, opts, items, st) when (is_struct(path, Path) or is_list(path)) and is_list(own) do
    rule = Vole.Options.check!(own, rule: :nonzero)[:rule]
    rule in [:nonzero, :even_odd] || raise ArgumentError, "rule: is :nonzero or :even_odd, and not #{inspect(rule)}"
    along(path, {0, 0}, rule, o, opts, items, st)
  end
  defp group(o, opts, items, st) do
    {m, to, center} = moved(o, opts)
    all = total(st, m)
    inner = %{st | groups: st.groups + 1}
    blended = o.mask != nil or o.blend != :over or o.behind != nil
    if thin?(all) or (o.opacity == 0 and not Blends.beside?(o.blend)) do
      hidden([items, o.mask || []], st)
    else
      {motion, pivot} = st.move
      if m == @still and o.clip == nil and o.opacity == 1 and not blended and st.base != nil do
        {{e, f}, {n, {u, v}}} = {to, st.base}
        flat = with {n, {k, l}, {u, v}} <- st.flat, do: {n, {k, l}, {u + e * k, v + f * l}}
        {pieces, inner} = items(items, %{inner | g: point(st, to), base: {n, {u + e, v + f}}, flat: flat})
        {pieces, Map.merge(inner, Map.take(st, @where))}
      else
        # In a motion with a turn, a group turns as one item.
        pivot = pivot || if(elem(motion, 2) != 0, do: point(st, center))
        inner = %{inner | m: all, g: point(st, to), move: {motion, pivot}, alpha: st.alpha * o.opacity} |> clip(o.clip)
        fold = blended or o.opacity < 1
        behind = Filters.behind(o.behind, all, elem(motion, 2))
        rim!(Filters.reach(behind))
        # Such a group reads what is below it, so it is always a layer.
        reads = Blends.reads?(o.blend) or behind != []
        {id, inner} = {map_size(st.folds), if(fold, do: put_in(inner.folds[map_size(st.folds)], nil), else: inner)}
        {pieces, last} = items(items, based(inner))
        # With a clip, only the way `:full` draws an item, but not in a layer, which is cut as one thing. The groups around cannot do it for this one, because they can have a layer.
        pieces = if o.clip != nil and o.mask == nil and not reads, do: Enum.map(pieces, &full/1), else: pieces
        if fold do
          {mask, last} = if(o.mask, do: items(o.mask, last), else: {nil, last})
          # A blend inside mixes with this group only, so it needs a layer here.
          wrap = blended or Layers.several?(pieces) or Layers.blends?(pieces, last.folds)
          # The matrix is for the blur of what is below, as in a filter.
          here = if(behind == [], do: place(@still, {0, 0}, @none, st.alpha, inner.clip), else: place(all, {0, 0}, motion, st.alpha, inner.clip))
          {place, done} = if(wrap, do: put(last, here), else: {nil, last})
          folded(pieces, mask, %{o | clip: inner.clip, behind: behind}, nil, id, wrap, {inner, last, place, done}, st)
        else
          {pieces, Map.merge(last, Map.take(st, @where))}
        end
      end
    end
  end
  # A path that is clean cuts in the shader, as a rectangle does. With each other one, the group is a layer, and the path is its mask. It stands at `p` in the group.
  defp along(path, p, rule, o, opts, items, st) do
    {m, _, _} = moved(o, opts)
    all = total(st, m)
    # The card brings the matrix of a clip back in floats of 32 bits, so a group that is nearly flat gets the mask too.
    {made, st} = if(is_list(path) or thin?(all) or pull(all) > 1.0e4 or o.opacity == 0, do: {:mask, st}, else: outline(path, rule, near_step(grow(all)), st))
    case made do
      nil -> hidden([items, o.mask || []], st)
      {{_, <<_::binary-28, flags::little-32, _::binary>>}, fullest} when flags < 2 -> if(fullest <= @outline, do: group(%{o | clip: {:outline, made, p}}, opts, items, st), else: masked(o, opts, items, {:path, path, fill: "ffffff", rule: rule, at: p}, st))
      _ -> masked(o, opts, items, {:path, path, fill: "ffffff", rule: rule, at: p}, st)
    end
  end
  # A blend of `Vole.Blends` must know this mask from one of the group, because it leaves what is below as it is outside of a clip.
  # The mask of the group cuts what `behind:` shows too, so then the path stands in it.
  defp masked(%{behind: {_, _}, mask: mask} = o, opts, items, path, st) when is_list(mask) do
    # shortcut: this blend must know which part of the mask is the clip, and here both are one mask. A mask in two parts can lift it.
    Blends.beside?(o.blend) && raise ArgumentError, "a group with behind:, mask: and blend: #{inspect(o.blend)} cannot have this clip:. Take a rectangle with one radius for all corners, or a clean Vole.Path with few curves"
    masked(%{o | mask: nil}, opts, items, {:group, [mask: mask], [path]}, st)
  end
  defp masked(o, opts, items, path, st), do: group(Map.merge(o, %{clip: nil, mask: [path], cut: Blends.reads?(o.blend)}), opts, if(o.mask, do: [{:group, [mask: o.mask], items}], else: items), st)
  # The bytes of a path that cuts, as those of an item in `shapes/2`, or nil when nothing is inside. They are made here, because only they say if the path is clean.
  defp outline(path, rule, step, st) do
    job = {path.key, rule, nil, step}
    made = with(nil <- st.old[{:clip, job}] || st.old[job], do: elem(made({job, path}), 1))
    {made, %{st | old: Map.merge(st.old, %{{:clip, job} => made, job => made}), jobs: Map.put(st.jobs, {:clip, job}, path)}}
  end
  defp rim!(rim), do: rim <= @rim || raise(ArgumentError, "the filters of a group and of those around it reach at most #{@rim} pixels, which is a blur of #{div(@rim, 3)}, and these reach #{round(rim)}. A blur reaches 3 times its number, and a shadow also as far as it is away. The scale of the group counts")
  # Nothing is left of it, but a wrong item raises here too.
  defp hidden(items, st), do: with({_, inner} <- items(items, %{st | groups: st.groups + 1}), do: {[], %{st | room: inner.room}})
  # What `Vole.Layers` must know of a group: the places and clips that were made in it, and what the group does to all of its items together.
  defp folded(pieces, mask, o, depth, id, wrap, {first, last, place, done}, st) do
    # The first place of a flat world is its root.
    fold = %{places: {if(depth, do: first.count - 1, else: first.count), last.count}, cuts: {first.clips, last.clips}, opacity: o.opacity, blend: o.blend, clip: o.clip, place: place, depth: depth, fence: if(depth, do: st.fence, else: first.fence), cut: Map.get(o, :cut, false), passes: Map.get(o, :passes, []), behind: Map.get(o, :behind) || [], rim: Map.get(o, :rim, 0)}
    {if(wrap, do: [{:layer, id, if(fold.passes != [], do: :filter, else: mask != nil or depth != nil or fold.behind != [] or Blends.reads?(o.blend)), pieces, mask}], else: pieces), %{done | folds: Map.put(done.folds, id, fold), layered: done.layered or wrap} |> Map.merge(Map.take(st, @where))}
  end

  # A clip follows the motion of its group. `clip:` of the groups inside comes on top.
  defp clip(st, nil), do: st
  defp clip(%{cut: @clips}, _), do: raise(ArgumentError, "at most #{@clips} clips stand inside of each other")
  defp clip(st, {:rect, x, y, w, h, opts}) when is_list(opts) do
    Enum.each([x, y], &number/1)
    [w, h] = Enum.map([w, h], &size/1)
    cut(st, {x, y, x + w, y + h}, %{kind: 0, what: 0, rect: {x, y, w, h}, radius: radius(Vole.Options.check!(opts, radius: 0)[:radius], w, h)})
  end
  defp clip(st, {:rect, x, y, w, h}), do: clip(st, {:rect, x, y, w, h, []})
  defp clip(st, {:outline, {{key, <<l::float-little-32, t::float-little-32, r::float-little-32, b::float-little-32, _::binary>>}, _} = made, p}) do
    {n, _} = one = Map.get(st.outlines, key, {map_size(st.outlines), made})
    %{cut(%{st | outlines: Map.put(st.outlines, key, one), g: point(st, p)}, {l, t, r, b}, %{kind: 1, what: n, rect: {0, 0, 0, 0}, radius: 0}) | g: st.g}
  end
  defp clip(_, other), do: raise(ArgumentError, "clip: is {:rect, x, y, width, height, radius: 12} or {:path, path, rule: :nonzero}, and not #{inspect(other, limit: 5)}")
  defp cut(st, box, what) do
    {{n, st}, {u, v}} = case st.move do
      {_, nil} -> {{st.rest, st}, {0, 0}}
      {motion, pivot} -> {put(st, place(@still, pivot, motion, 1, 0)), pivot}
    end
    {a, b} = st.g
    cut = Shader.pack(Map.merge(%Clip{inv: inverse(st.m), at: {a - u, b - v}, next: st.clip, place: n, spare: 0}, what))
    # In a flat world the boxes change later, so there they are not used.
    fence = if(st.root == 0, do: [reached({box, st.m, st.g, elem(st.move, 0) |> then(fn {dx, dy, turn, _, _} -> {dx, dy, turn} end), 0}, elem(st.move, 1) || st.g) | st.fence], else: [])
    %{st | cuts: [cut | st.cuts], clips: st.clips + 1, clip: st.clips + 1, cut: st.cut + 1, fence: fence}
  end
  # The way of a piece with a clip.
  defp full({:layer, id, must, pieces, mask}), do: {:layer, id, must, if(must, do: pieces, else: Enum.map(pieces, &full/1)), mask}
  defp full({way, bytes}) when way in [:plain, :part, :full], do: {:full, bytes}
  defp full({:shape, :sum, _, _, _, _} = piece), do: piece
  defp full(piece), do: put_elem(piece, 1, :full)

  # The matrix of an item in its groups.
  defp total(%{m: m}, own) when m == @still, do: own
  defp total(%{m: m}, own) when own == @still, do: m
  defp total(%{m: m}, {a, b, c, d}) do
    {a, b} = turned(m, {a, b})
    {c, d} = turned(m, {c, d})
    Enum.each([a, b, c, d], &near/1)
    {a, b, c, d}
  end
  defp point(%{m: m, g: {e, f}}, p), do: with({x, y} <- turned(m, p), do: {near(x + e), near(y + f)})
  defp near(v), do: if(abs(v) <= 1_048_576, do: v, else: raise(ArgumentError, "a group brings an item more than 1048576 away, or makes it more than 1048576 times larger"))
  defp turned(m, p) when m == @still, do: p
  defp turned({a, b, c, d}, {x, y}), do: {a * x + c * y, b * x + d * y}
  defp inverse({a, b, c, d}), do: with(det <- a * d - b * c, do: {d / det, -b / det, -c / det, a / det})
  # The way from `q` to `p` in the units before the matrix.
  defp back(_, p, p), do: {0, 0}
  defp back(m, {x, y}, {u, v}) when m == @still, do: {x - u, y - v}
  defp back(m, {x, y}, {u, v}), do: if(thin?(m), do: {0, 0}, else: turned(inverse(m), {x - u, y - v}))
  defp thin?({a, b, c, d}), do: abs(a * d - b * c) < 1.0e-9
  # `{x, y, turn}` when the matrix is two scales and then a turn, with one scale or no turn. Then a formula that counts in pixels is right. Else nil.
  defp form(st, m), do: form(total(st, m))
  defp form({a, b, c, d}) when b == 0 and c == 0 and a > 0 and d > 0, do: {a, d, @still}
  defp form({a, b, c, d} = m) do
    k = :math.sqrt(a * a + b * b)
    if not thin?(m) and abs(a - d) <= 1.0e-9 * k and abs(b + c) <= 1.0e-9 * k, do: {k, k, {a / k, b / k, c / k, d / k}}
  end
  # The turn of a motion in a group. A group that turns the picture over turns this around too.
  defp around(m, turn) when turn == 0 or m == @still, do: turn
  defp around({a, b, c, d}, turn) do
    {k, l} = {a * a + b * b, c * c + d * d}
    abs(k - l) <= 1.0e-6 * k and abs(a * c + b * d) <= 1.0e-6 * k || raise ArgumentError, "a :move with a turn cannot stand in a group with two scales. Turn a group inside of the :move"
    if(a * d < b * c, do: -turn, else: turn)
  end
  @doc false
  # How many times larger a matrix can make something.
  def grow({a, b, c, d, _, _}), do: grow({a, b, c, d})
  def grow({a, b, c, d}) do
    {sum, det} = {a * a + b * b + c * c + d * d, a * d - b * c}
    :math.sqrt((sum + :math.sqrt(max(sum * sum - 4 * det * det, 0))) / 2)
  end
  # How many times more it makes one direction longer than another one.
  defp pull({a, b, c, d} = m), do: max(grow(m) ** 2 / max(abs(a * d - b * c), 1.0e-9), 1)
  # A path is exact up to this scale. Only the powers of 2 count, so a scale that grows a little makes no new path.
  defp step(%{many: more} = st, o), do: near_step(grow(total(st, o.m)) * more)
  defp step(st, o), do: near_step(grow(total(st, o.m)))
  defp near_step(scale), do: 0..20 |> Enum.find(20, &(2 ** &1 >= scale * 0.999999)) |> then(&(2 ** &1))

  # ---- The places of `:many` for `Vole.ItemShaders.Push`: `data` is their bytes or the buffer, `skip` where the first one begins in the buffer, `n` how many, `each` how many vec4 a place has,
  # and `limit` the largest scale: the one that the caller says, or the one in the places.
  @doc false
  def many({%Buffer{} = b, n}, opts, item), do: many({b, 0, n}, opts, item)
  def many({%Buffer{} = b, first, n}, opts, _) when is_integer(first) and first >= 0 and is_integer(n) and n >= 0 and n <= @items do
    # A handle can be made up, with the number of an image in it.
    %{kind: kind, size: size} = Desk.object(b)
    each = if(opts[:own], do: 3, else: 1)
    kind == :buffer || raise ArgumentError, "the places of :many are in a buffer, and not in #{inspect(kind)}"
    (first + n) * each * 16 <= size || raise ArgumentError, "a buffer of #{size} bytes has no #{n} places of :many#{if(first > 0, do: " after the first #{first}")}. Each one has #{each * 16} bytes#{if(each == 3, do: " with own: true")}"
    %{data: b, skip: first * each * 16, n: n, each: each, limit: opts[:scale] || 1}
  end
  def many(bytes, opts, _) when is_binary(bytes) do
    each = if(opts[:own], do: 3, else: 1)
    n = div(byte_size(bytes), each * 16)
    rem(byte_size(bytes), each * 16) == 0 and n <= @items || raise ArgumentError, "the places of :many are bytes with #{each * 16} for each place#{if(each == 3, do: " with own: true")}, at most #{@items} of them, and not #{byte_size(bytes)} bytes"
    # The shader draws no scale over this one. It leaves out what is no number and what is too large.
    %{data: bytes, skip: 0, n: n, each: each, limit: opts[:scale] || most(bytes, each)}
  end
  def many(list, opts, item) when is_list(list) do
    Vole.Options.proper!(list, "the places of :many are a list")
    if(opts[:own], do: throw(:own))
    {bytes, most} = Enum.map_reduce(list, 0, fn
      {x, y}, most ->
        Enum.each([x, y], &number/1)
        {<<x::float-little-32, y::float-little-32, 0.0::float-little-32, 1.0::float-little-32>>, max(most, 1)}
      {x, y, turn, scale}, most ->
        Enum.each([x, y, turn], &number/1)
        {<<x::float-little-32, y::float-little-32, turn::float-little-32, scale::float-little-32>>, max(most, number(scale))}
      {_, _, _, _, _, _}, _ -> throw(:own)
      other, _ -> wrong_place!(other)
    end)
    %{data: IO.iodata_to_binary(bytes), skip: 0, n: length(list), each: 1, limit: opts[:scale] || most}
  catch
    # One place with a part or a color, and all of them have the longer form.
    :own -> own(list, opts, item)
  end
  def many(other, _, _), do: raise(ArgumentError, "the places of :many are a list, bytes, {buffer, count} or {buffer, first, count}, at most #{@items} of them, and not #{inspect(other, limit: 5)}")

  defp own(list, opts, item) do
    size = with({:image, _, _, _, _, photo, _} <- item, do: photo |> Paints.image(:linear) |> elem(1), else: (_ -> nil))
    none = {nil, nil}
    # Sprites share few parts and colors, so the bytes of each pair are made one time.
    {bytes, {most, _}} = Enum.map_reduce(list, {0, %{}}, fn place, {most, looks} ->
      {x, y, turn, scale, look} = case place do
        {x, y} -> {x, y, 0.0, 1.0, none}
        {x, y, turn, scale} -> {x, y, turn, scale, none}
        {x, y, turn, scale, part, color} -> {x, y, turn, scale, {part, color}}
        other -> wrong_place!(other)
      end
      Enum.each([x, y, turn], &number/1)
      most = max(most, number(scale))
      {bytes, looks} = case looks do
        %{^look => bytes} -> {bytes, looks}
        _ -> with(bytes <- look(look, size), do: {bytes, Map.put(looks, look, bytes)})
      end
      {[<<x::float-little-32, y::float-little-32, turn::float-little-32, scale::float-little-32>> | bytes], {most, looks}}
    end)
    %{data: IO.iodata_to_binary(bytes), skip: 0, n: length(list), each: 3, limit: opts[:scale] || most}
  end
  defp look({part, color}, size) do
    part == nil or size != nil || raise ArgumentError, "only an image has parts, so a place of another :many has nil and not #{inspect(part)}"
    if(part, do: part(part, size))
    {x, y, w, h} = part || {0, 0, 0, 0}
    {r, g, b, a} = if(color, do: color(color), else: {1, 1, 1, 1})
    {r, g, b} = if(a == 0, do: {0, 0, 0}, else: {r / a, g / a, b / a})
    for v <- [x, y, w, h, r, g, b, a], into: <<>>, do: <<v::float-little-32>>
  end
  @spec wrong_place!(term) :: no_return
  defp wrong_place!(other), do: raise(ArgumentError, "a place of :many is {x, y}, {x, y, turn, scale} or {x, y, turn, scale, part, color}, and not #{inspect(other)}")

  # The largest scale in the bytes that the shader draws. The bits of two floats over 0 have the same order as the floats, and as a float the first NaN would end the loop.
  defp most(bytes, 1), do: float(most_of(bytes, 0))
  defp most(bytes, 3), do: float(for(<<_::96, s::little-32, _::256 <- bytes>>, s = s &&& 0x7FFFFFFF, s < 0x4B189680, reduce: 0, do: (most -> max(most, s))))
  # Most programs give each place the same scale, so four places at a time that are not over the largest one so far need no look at each of them. The place of a sign is over all of these numbers.
  defp most_of(<<_::96, a::little-32, _::96, b::little-32, _::96, c::little-32, _::96, d::little-32, more::binary>>, most) when a <= most and b <= most and c <= most and d <= most, do: most_of(more, most)
  defp most_of(<<_::96, s::little-32, more::binary>>, most), do: most_of(more, with(s <- s &&& 0x7FFFFFFF, do: if(s < 0x4B189680, do: max(most, s), else: most)))
  defp most_of(<<>>, most), do: most
  defp float(bits), do: with(<<v::float-32>> <- <<bits::32>>, do: v)
  defp number(v), do: Path.number(v)
  defp size(v), do: if(number(v) == v, do: v, else: raise(ArgumentError, "a width, a height and a radius are not under 0, and not #{inspect(v)}"))

  # ---- The steps of the shapes. All stand at 0, so two of the same size are one path. They start as in SVG, and dashes begin there.

  @pi :math.pi()
  defp steps(steps), do: %Path{steps: steps, key: :erlang.md5(:erlang.term_to_binary(steps))}
  @doc false
  # The radius of the corners of a rectangle: one number when all are the same, else four, from the top left one as the clock goes.
  # Two that have no room on their side make all four smaller by the same factor, as in CSS.
  def radius({a, b, c, d}, w, h) do
    Enum.each([a, b, c, d], &size/1)
    k = Enum.min([1 | for({r, s, side} <- [{a, b, w}, {b, c, h}, {c, d, w}, {d, a, h}], r + s > side, do: side / (r + s))])
    if(a == b and b == c and c == d, do: radius(a, w, h), else: {a * k, b * k, c * k, d * k})
  end
  def radius(r, _, _) when is_tuple(r), do: raise(ArgumentError, "radius: is one number or {top_left, top_right, bottom_right, bottom_left}, and not #{inspect(r, limit: 5)}")
  def radius(r, w, h), do: min(size(r), min(w, h) / 2)
  @doc false
  def rect(w, h, {a, b, c, d}) do
    corner = fn r, {x, y}, from -> if(r == 0, do: {:line, {x, y}}, else: {:arc, {{if(x == 0, do: r, else: x - r), if(y == 0, do: r, else: y - r)}, r, from, from + @pi / 2}}) end
    steps([from: {a, 0}] ++ [corner.(b, {w, 0}, -@pi / 2), corner.(c, {w, h}, 0), corner.(d, {0, h}, @pi / 2)] ++ if(a == 0, do: [], else: [corner.(a, {0, 0}, @pi)]) ++ [close: true])
  end
  def rect(w, h, r), do: rect(w, h, {r, r, r, r})
  @doc false
  def circle(r), do: steps(from: {r, 0}, arc: {{0, 0}, r, 0, 2 * @pi}, close: true)
  # The curves of a circle, as `Vole.Path` cuts an arc, made longer in x and in y.
  defp ellipse(rx, ry, step) do
    n = 4 * max(ceil(@pi / 4 / :math.pow(0.3 / step / max(max(rx, ry), 1), 0.25)), 2)
    on = fn i, more -> {rx * more * :math.cos(2 * @pi * i / n), ry * more * :math.sin(2 * @pi * i / n)} end
    steps([{:from, {rx, 0}} | for(i <- 1..n, do: {:curve, {on.(i - 0.5, 1 / :math.cos(@pi / n)), if(i == n, do: {rx, 0}, else: on.(i, 1))}})] ++ [close: true])
  end

  # ---- The paths for the card

  # `{{md5, bytes}, how many curves are in the fullest row}` for each job, or nil when nothing is inside. A job is `{key, rule, stroke or nil, step}`.
  # `{:sum, job}` has the curves of `Vole.Sums.new/1`: for a list of steps, and for a path that can take each of the two ways.
  defp shapes(jobs, old) do
    {kept, new} = Map.split(jobs, Map.keys(old))
    # The outline of a letter is read only here, when it is new.
    new = for {job, path} <- new, do: {job, if(is_struct(path), do: path, else: Letters.path(path))}
    # A long line is ready already.
    {large, small} = Enum.split_with(new, fn {job, path} -> match?(%Path{block: {_, _}}, path) or guess(job, path) > @large end)
    small = if length(small) <= @few do
      Enum.map(small, &made/1)
    else
      small |> Task.async_stream(fn job -> try do made(job) rescue e -> {:error, e} end end, timeout: :infinity, ordered: false)
      |> Enum.map(fn {:ok, {:error, e}} -> raise(e); {:ok, made} -> made end)
    end
    made = Map.merge(Map.take(old, Map.keys(kept)), Map.new(small ++ Enum.map(large, &made/1)))
    border = Sums.border()
    for {{_, _, _, _} = job, {{_, <<_::binary-28, 0::32, _::binary>> = block}, fullest}} when fullest > border <- made, not is_map_key(made, {:sum, job}), into: made, do: {{:sum, job}, old[{:sum, job}] || Sums.block(block)}
  end
  defp made({{:sum, _} = job, %Path{block: {_, _} = line}}), do: {job, line}
  defp made({{:sum, {_, rule, stroke, step}} = job, path}) do
    rule in [:nonzero, :even_odd] || raise ArgumentError, "rule: is :nonzero or :even_odd, and not #{inspect(rule)}"
    {job, path |> Path.parts(stroke, step) |> Sums.new()}
  end
  defp made({{_, rule, stroke, step} = job, path}) do
    path = cond do
      ring = ring(path.steps, stroke) -> Path.rings(elem(ring, 0), step, elem(ring, 1))
      stroke -> Path.stroke(path, stroke, step)
      path.step == step and path.rule == rule -> path
      true -> Path.fit(path, step, rule)
    end
    {job, if(path.block != "", do: {{:erlang.md5(path.block), path.block}, Path.fullest(path)})}
  end

  # The outline of a line along a circle is two circles. A general outline has a piece for each short line, and takes twenty times as long, too long for a ring that grows in each picture.
  defp ring([from: {r, 0}, arc: {{0, 0}, r, 0, turn}, close: true], {width, []}) when r > 0 and turn == 2 * @pi and is_number(width) and width > 0 and width <= 1_048_576 do
    out = r + width / 2
    inner = r - width / 2
    circle = [from: {out, 0}, arc: {{0, 0}, out, turn, 0}, close: true]
    if(inner > 0, do: {steps(circle ++ [from: {inner, 0}, arc: {{0, 0}, inner, 0, turn}, close: true]), min(width, inner)}, else: {steps(circle), out})
  end
  defp ring(_, _), do: nil

  # About how many curves this will be. A wrong step raises later, in `made/1`.
  defp guess({_, _, stroke, step}, %Path{steps: steps, count: count}) when is_list(steps) do
    {n, long, _} = Enum.reduce(steps, {0, 0, nil}, fn
      {:curve, {a, b, c}} = s, {n, long, at} -> {n + 1 + :math.pow(far([at, a, b, c]) * step, 1 / 3), long + far([at, a, b, c]), last(s)}
      {:arc, {_, r, a, b}} = s, {n, long, _} when is_number(r) and is_number(a) and is_number(b) -> {n + 1 + abs(b - a) * :math.pow(abs(r) * step, 0.25), long + abs((b - a) * r), last(s)}
      {:curve, {a, b}} = s, {n, long, at} -> {n + 1, long + far([at, a, b]), last(s)}
      {_, p} = s, {n, long, at} -> {n + 1, long + far([at, p]), last(s)}
      _, all -> all
    end)
    dash = with {_, opts} <- stroke, [_ | _] = dash <- Keyword.get(opts, :dash), true <- not List.improper?(dash) and Enum.all?(dash, &is_number/1), sum when sum > 0 <- Enum.sum(dash), do: long / sum * length(dash), else: (_ -> 0)
    max(n, count) + 4 * dash
  end
  defp guess(_, _), do: 0
  defp last({_, p}) when is_tuple(p), do: elem(p, tuple_size(p) - 1)
  defp last(_), do: nil
  # The way from point to point.
  defp far(points) do
    points = for {x, y} <- points, is_number(x) and is_number(y), do: {x, y}
    points |> Enum.zip(Enum.drop(points, 1)) |> Enum.sum_by(fn {{a, b}, {c, d}} -> abs(c - a) + abs(d - b) end)
  end

  # Lists of steps take the way `:sum`. A path takes it too when it is over the border, costs the card less there, and has room.
  defp sums(pieces, made, spots, size) do
    if Enum.any?(made, &match?({{:sum, _}, _}, &1)) do
      {items, edges, images} = Sums.most()
      # The items, their curves, and the last place in the images.
      more = fn {_, _, job, _, _, _} = piece, {n, count, shelf} = all ->
        with {_, _, _, _, _} = at <- touches(piece, made, spots) do
          {_, _, w, h} = at |> reached() |> Sums.pixels(size)
          {n + 1, count + Sums.count(made[job]), shelf |> Sums.place({w, h}, size) |> elem(2)}
        else
          _ -> all
        end
      end
      all = fn pieces -> Enum.reduce(pieces, {0, 0, {0, 0, 0, 0}}, fn piece, all -> if(match?({:shape, :sum, _, _, _, _}, piece), do: more.(piece, all), else: all) end) end
      {n, count, {last, _, _, _}} = lists = all.(pieces)
      n <= items || raise ArgumentError, "a picture has at most #{items} lists of steps, and this one has #{n}. A Vole.Path has no such limit"
      count <= edges || raise ArgumentError, "the lists of steps of a picture have at most #{edges} curves, and these have #{count}. A Vole.Path has no such limit"
      last < images || raise ArgumentError, "this picture asks too much of the card: its lists of steps are too large. They fill #{last + 1} images of the size of the picture, and at most #{images} are allowed. A Vole.Path has no such limit"
      {picked, _} = Enum.map_reduce(pieces, lists, fn
        {:shape, way, {_, _, _, _} = job, color, place, p} = piece, all when is_map_key(made, {:sum, job}) ->
          other = {:shape, :sum, {:sum, job}, color, place, p}
          {n, count, {last, _, _, _}} = with_it = more.(other, all)
          if n <= items and count <= edges and last < images and cost(other, made, spots, size, 0, nil) < cost(piece, made, spots, size, cuts(way), nil), do: {other, with_it}, else: {piece, all}
        piece, all -> {piece, all}
      end)
      # Thin paths between thin lists can fill more images than the count above, where the lists come first.
      if(picked |> all.() |> elem(2) |> elem(0) < images, do: picked, else: pieces)
    else
      pieces
    end
  end
  # The box of the pixels that an item touches in its motion.
  defp reached({_, _, at, _, _} = item), do: reached(item, at)
  # `{u, v}` is the point around which it turns.
  defp reached({box, m, at, {dx, dy, turn}, _}, {u, v}) do
    {x, y, p, q} = bounds(box, m, at)
    far = :math.sqrt((x - u) ** 2 + (y - v) ** 2) + :math.sqrt(p * p + q * q)
    {x, y, p, q} = if(turn == 0, do: {x, y, p, q}, else: {u, v, far, far})
    {x - p + min(dx, 0), y - q + min(dy, 0), x + p + max(dx, 0), y + q + max(dy, 0)}
  end

  # The boxes that a piece can touch on the screen, for `Vole.Layers`.
  # shortcut: those of a `:many` are unknown, so a layer with one is as large as the window.
  defp boxes({:blended, _, piece}, made, spots), do: boxes(piece, made, spots)
  defp boxes({:text, _, letters}, made, spots), do: Enum.flat_map(letters, &boxes(&1, made, spots))
  defp boxes({:row, _, {n, _}, _, {u, v}, bytes, _, _}, _, spots) when is_binary(bytes) and bytes != "" do
    <<x::float-little-32, y::float-little-32, _::binary>> = bytes
    {l, t, r, b} = for <<x::float-little-32, y::float-little-32, w::float-little-32, h::float-little-32, _::binary-64 <- bytes>>, reduce: {x, y, x, y}, do: ({l, t, r, b} -> {min(l, x), min(t, y), max(r, x + w), max(b, y + h)})
    {m, at, motion, _} = elem(spots, n)
    [reached({{l + u, t + v, r + u, b + v}, m, at, motion, n})]
  end
  defp boxes({_, <<_::binary-48, 6::little-32, _::binary>>}, _, _), do: []
  defp boxes({:shape, _, job, _, _, _} = piece, made, spots), do: if(made[job], do: [reached(touches(piece, made, spots))], else: [])
  defp boxes(piece, made, spots), do: with({_, _, _, _, _} = at <- touches(piece, made, spots), do: [reached(at)], else: (_ -> [Layers.everywhere()]))

  # Says no before the card has to do it: the pixels that each item can touch, and for a path times the curves that one pixel reads.
  # shortcut: a window that grows later is not looked at.
  defp work(pieces, made, spots, {wide, high} = size, layers, outlined) do
    {wide, high} = {wide / 1, high / 1}
    all = Enum.sum_by(pieces, fn
      {:many, way, pieces, %{n: n, grow: grow, group: group}} -> n * Enum.sum_by(pieces, &cost(&1, made, spots, size, cuts(way), {grow, pull(elem(elem(spots, group), 0))}))
      {way, <<x::float-little-32, y::float-little-32, w::float-little-32, h::float-little-32, _::binary-32, kind::little-32, place::little-32, _::binary-8, sampler::little-32, pad::float-little-32, _::binary>>} = piece ->
        # Most items stand straight and still. Then this is the same as `pixels/7`, and it needs a third of the time.
        case elem(spots, place) do
          {_, {u, v}, _, true} when is_float(u) and is_float(v) and w >= 0 and h >= 0 and kind in [0, 1, 2, 4, 8, 9] and sampler == 0 ->
            {l, t} = {x + u - pad - 1.0, y + v - pad - 1.0}
            {r, b} = {l + w + 2.0 * pad + 2.0, t + h + 2.0 * pad + 2.0}
            l = if l > 0.0, do: l, else: 0.0
            t = if t > 0.0, do: t, else: 0.0
            r = if r < wide, do: r, else: wide
            b = if b < high, do: b, else: high
            if r > l and b > t, do: (r - l) * (b - t) * (1 + cuts(way)), else: 0.0
          _ -> cost(piece, made, spots, size, cuts(way), nil)
        end
      piece -> cost(piece, made, spots, size, cuts(elem(piece, 1)), nil)
    end)
    all = all + Enum.sum_by(layers, fn layer -> with({_, _, w, h} <- Sums.pixels(layer.box, size), do: w * h * (1 + @clips + if(layer.inv, do: @samples, else: 0) + if(Blends.reads?(layer.blend), do: @mix, else: 0))) end)
    all = all + Enum.sum_by(for(layer <- layers, p <- layer.passes, do: p), fn %{rect: {_, _, w, h}, reads: reads} -> w * h * reads end)
    # The first pass of `behind:` also draws what the second one reads above and below the group.
    all = all + Enum.sum_by(for(layer <- layers, layer.behind, {_, _, w, h} = Sums.pixels(layer.box, size), p <- layer.behind.passes, do: {w, h, p}), fn {w, h, p} -> w * min(h + 2 * elem(p.around, 1), high) * p.reads end)
    all = if(layers != [] and Layers.ground?(%{layers: layers}), do: all + wide * high * @ground, else: all)
    all = if(outlined, do: all + Enum.sum_by(pieces, &outlines(&1, made, spots, size, outlined, nil)) + Enum.sum_by(layers, fn layer -> with({_, _, w, h} <- Sums.pixels(layer.box, size), do: w * h * elem(outlined, layer.place)) end), else: all)
    all <= @work || raise ArgumentError, "this picture asks too much of the card: too many large items lie above each other, or its paths have too many curves there. It is about #{round(all)} in all pixels, and at most #{@work} are allowed"
  end
  # Each pixel of `:full` can look at so many clips and a paint, and one clip costs about as much as a curve.
  defp cuts(way) when way in [:full, :add, :screen], do: @clips + @paint
  defp cuts(_), do: 0

  # How many curves of the clips by a path one pixel of each place reads.
  defp outlined(places, cuts, outlines) do
    made = Map.new(outlines, fn {_, {n, made}} -> {n, made} end)
    # A clip stands after the one around it.
    all = cuts |> Enum.with_index(1) |> Enum.reduce(%{0 => 0}, fn {<<_::binary-4, b::float-little-32, _::binary-4, d::float-little-32, _::binary-8, kind::little-32, what::little-32, _::binary-20, next::little-32, _::binary>>, n}, all ->
      # The height of a pixel in the path, as `half/1` has it. These numbers are the way back of its matrix already.
      Map.put(all, n, all[next] + if(kind == 1, do: reads(made[what], 1.415 * :math.sqrt(b * b + d * d)), else: 0))
    end)
    places |> Enum.map(fn <<_::binary-56, clip::little-32, _::binary>> -> all[clip] end) |> List.to_tuple()
  end
  # What these curves cost for all pixels of a piece.
  defp outlines({:many, _, pieces, %{n: n, grow: grow, group: group}}, made, spots, size, outlined, _) do
    n * Enum.sum_by(pieces, &more(&1, elem(outlined, group), made, spots, size, {grow, pull(elem(elem(spots, group), 0))}))
  end
  defp outlines({:blended, _, piece}, made, spots, size, outlined, many), do: outlines(piece, made, spots, size, outlined, many)
  defp outlines({:text, _, letters}, made, spots, size, outlined, many), do: Enum.sum_by(letters, &outlines(&1, made, spots, size, outlined, many))
  defp outlines({:row, _, {n, _}, _, _, _, area, _}, _, _, _, outlined, _), do: area * elem(outlined, n)
  defp outlines(piece, made, spots, size, outlined, many), do: with({_, _, _, _, n} <- touches(piece, made, spots), do: more(piece, elem(outlined, n), made, spots, size, many), else: (_ -> 0))
  defp more(_, 0, _, _, _, _), do: 0
  defp more({:shape, :sum, _, _, _, _} = piece, reads, made, spots, size, _), do: with({_, _, w, h} <- piece |> touches(made, spots) |> reached() |> Sums.pixels(size), do: w * h * reads)
  defp more(piece, reads, made, spots, size, many), do: cost(piece, made, spots, size, reads, many) - cost(piece, made, spots, size, 0, many)
  # The curves that one pixel reads, when it is `tall` high in the path: those of a row of the level that `Vole.ItemShaders.spot/1` takes.
  defp reads({{_, <<_::binary-4, t::float-little-32, _::binary-4, b::float-little-32, count::little-32, _::32, levels::little-32, _::binary>>}, fullest}, tall) do
    min(count, fullest * 2 ** (levels - 1 - (((b - t) / tall) |> max(1) |> :math.log2() |> floor() |> min(levels - 1))))
  end

  # What a piece costs. In a `:many`, `many` is how much larger its places are at most, and how far its group pulls two directions apart. Else it is nil.
  defp cost({:blended, _, piece}, made, spots, size, _, many), do: cost(piece, made, spots, size, cuts(:full), many)
  defp cost({:text, _, letters}, made, spots, size, cuts, many), do: Enum.sum_by(letters, &cost(&1, made, spots, size, cuts, many))
  defp cost({:row, _, _, _, _, _, area, _}, _, _, _, cuts, _), do: area * (1 + cuts)
  defp cost({:shape, :sum, job, _, _, _} = piece, made, spots, size, _, _) do
    case touches(piece, made, spots) do
      # The item reads all pixels of its motion in each picture.
      {_, m, _, _, _} = at -> with({_, _, w, h} <- at |> reached() |> Sums.pixels(size), do: Sums.cost(made[job], m, half(m), w * h))
      nil -> 0
    end
  end
  # The card draws a path with the room of a pixel around its box, in the units of the path. A matrix that pulls two directions apart makes this room long.
  defp cost({:shape, _, job, _, _, _} = piece, made, spots, {w, h} = size, cuts, many) do
    with {{l, t, r, b} = box, {m0, m1, m2, m3} = m, at, motion, _} <- touches(piece, made, spots) do
      {x, y} = half(m) |> then(fn {x, y} -> {2 * x, 2 * y} end)
      {{_, <<_::binary-16, count::little-32, _::binary-8, flags::little-32, _::binary>>}, _} = made[job]
      hard = if(flags > 1, do: 16, else: 1)
      read = fn tall -> reads(made[job], tall) * hard + cuts end
      case many do
        nil -> read.(y) * pixels({l - x, t - y, r + x, b + y}, m, at, motion, size, 1, 0)
        {grow, pull} ->
          # A tiny place still has the room, and there each pixel reads all curves.
          room = 2 * pull * :math.sqrt((abs(m0) * x + abs(m2) * y) ** 2 + (abs(m1) * x + abs(m3) * y) ** 2) + 2
          read.(y * pull / grow) * pixels(box, m, at, {0, 0, 1}, size, grow, room) + (count * hard + cuts) * min(room, w) * min(room, h)
      end
    else
      _ -> 0
    end
  end
  defp cost(piece, made, spots, size, cuts, many) do
    {grow, motion} = if(many, do: {elem(many, 0), {0, 0, 1}}, else: {1, nil})
    with({box, m, at, own, _} <- touches(piece, made, spots), do: (1 + cuts + more_reads(piece)) * pixels(box, m, at, motion || own, size, grow, 0)) || 0
  end
  # With `filter: :cubic` a pixel reads 16 pixels of the image and not one.
  defp more_reads({_, <<_::binary-48, 8::little-32, _::binary-12, sampler::little-32, _::binary>>}) when sampler > 0, do: 15
  defp more_reads(_), do: 0
  # Half of the largest width and height of a pixel in the path, for each turn that a motion or a place gives.
  defp half({a, b, c, d}) do
    det = max(abs(a * d - b * c), 1.0e-9)
    {0.7075 * :math.sqrt(c * c + d * d) / det, 0.7075 * :math.sqrt(a * a + b * b) / det}
  end
  # The box of a piece, where it stands, its motion, and its place. nil when nobody knows, or when it is nothing.
  defp touches({:shape, _, job, _, n, {u, v}}, made, spots) do
    with {{_, <<l::float-little-32, t::float-little-32, r::float-little-32, b::float-little-32, _::binary>>}, _} <- made[job] do
      {m, at, motion, _} = elem(spots, n)
      {{l + u, t + v, r + u, b + v}, m, at, motion, n}
    end
  end
  # The outer half of an edge is thin, and the box of its triangle has room for it.
  defp touches({_, <<_::binary-48, 6::little-32, _::binary>>}, _, _), do: nil
  defp touches({_, <<x::float-little-32, y::float-little-32, w::float-little-32, h::float-little-32, a::float-little-32, b::float-little-32, _::binary-24, kind::little-32, place::little-32, _::binary-12, pad::float-little-32, _::binary>>}, _, spots) do
    pad = if kind == 3, do: a + pad, else: pad
    box = if kind == 5, do: {min(min(x, w), a), min(min(y, h), b), max(max(x, w), a), max(max(y, h), b)}, else: {x - pad, y - pad, x + w + pad, y + h + pad}
    {m, at, motion, _} = elem(spots, place)
    {box, m, at, motion, place}
  end
  defp touches(_, _, _), do: nil
  # The matrix of a place, its point, its motion, and if it only shifts.
  defp spot(<<a::float-little-32, b::float-little-32, c::float-little-32, d::float-little-32, _::binary-16, u::float-little-32, v::float-little-32, dx::float-little-32, dy::float-little-32, _::binary-12, turn::float-little-32>>) do
    {{a, b, c, d}, {u, v}, {dx, dy, turn}, {a, b, c, d} == @still and dx == 0 and dy == 0 and turn == 0}
  end
  # The middle of a box on the screen, and half of its width and height with one more pixel.
  defp bounds({x0, y0, x1, y1}, {a, b, c, d}, {u, v}) do
    {x, y, p, q} = {(x0 + x1) / 2, (y0 + y1) / 2, abs(x1 - x0) / 2, abs(y1 - y0) / 2}
    {a * x + c * y + u, b * x + d * y + v, abs(a) * p + abs(c) * q + 1, abs(b) * p + abs(d) * q + 1}
  end
  # The pixels of the picture that a box of an item can touch, `grow` times larger and with `room` more. In a motion it can come to each place of the picture.
  defp pixels(box, m, at, {dx, dy, turn}, {w, h}, grow, room) do
    {x, y, p, q} = bounds(box, m, at)
    {wide, high} = cond do
      turn != 0 -> with(far <- 2 * :math.sqrt(p * p + q * q) * grow + 2 + room, do: {min(far, w), min(far, h)})
      dx != 0 or dy != 0 -> {min(2 * p, w), min(2 * q, h)}
      true -> {min(x + p, w) - max(x - p, 0), min(y + q, h) - max(y - q, 0)}
    end
    max(wide, 0) * max(high, 0)
  end

  # The opacity of a group can go into the color of each piece only when no two of them share a pixel.
  # shortcut: it looks at the boxes, so two lines that only cross with their boxes get a layer too. So do a text and a `:many` with something beside them.
  defp apart?(pieces, made, places, spots) do
    boxes = if length(pieces) <= @apart do
      Enum.reduce_while(pieces, [], fn piece, all ->
        cond do
          match?({_, <<_::binary-48, 6::little-32, _::binary>>}, piece) or (match?({:shape, _, _, _, _, _}, piece) and made[elem(piece, 2)] == nil) -> {:cont, all}
          at = touches(piece, made, spots) ->
            {box, m, at, _, n} = at
            # Only pieces with the same motion stay as far from each other as they are now.
            <<_::binary-32, pivot::binary-8, motion::binary-16, _::32, turn::float-little-32>> = elem(places, n)
            {:cont, [{bounds(box, m, at), {motion, turn, if(turn != 0, do: pivot)}} | all]}
          true -> {:halt, nil}
        end
      end)
    end
    boxes != nil and not Enum.any?(Enum.with_index(boxes, 1), fn {{{x, y, p, q}, motion}, i} ->
      boxes |> Enum.drop(i) |> Enum.any?(fn {{a, b, c, d}, other} -> motion != other or (abs(x - a) < p + c and abs(y - b) < q + d) end)
    end)
  end

  # Each path of the picture gets a number when it comes the first time.
  defp numbered({:shape, :sum, {_, {_, rule, _, _}} = job, color, place, {a, b}} = piece, {shapes, numbers, {n, sums}} = acc, made) do
    if made[job], do: {[{if(way(color) == :full, do: :dyed, else: :sum), record({a, b, 0, 0}, color, {0, 0, 0, 0}, 7, place, n, if(rule == :even_odd, do: 1, else: 0))}], {shapes, numbers, {n + 1, [piece | sums]}}}, else: {[], acc}
  end
  defp numbered({:shape, way, job, color, place, {a, b}}, {shapes, numbers, sums}, made) do
    case made[job] do
      nil -> {[], {shapes, numbers, sums}}
      {{key, <<_::binary-28, flags::little-32, _::binary>>} = shape, _} ->
        n = Map.get(numbers, key, map_size(numbers))
        {[{if(flags > 1, do: :full, else: way), record({a, b, 0, 0}, color, {0, 0, 0, 0}, 7, place, n, 0)}], {if(is_map_key(numbers, key), do: shapes, else: [shape | shapes]), Map.put(numbers, key, n), sums}}
    end
  end
  defp numbered({:text, way, letters}, acc, made) do
    Enum.flat_map_reduce(letters, acc, fn
      {:row, _, _, _, _, _, _, _} = row, acc -> {[put_elem(row, 1, way)], acc}
      path, acc -> numbered(if(way == :full, do: full(path), else: path), acc, made)
    end)
  end
  # One draw for all pieces, so the stroke of one place lies under the fill of the next. With two ways it takes the one that has both.
  defp numbered({:many, way, pieces, many}, acc, made) do
    {pieces, acc} = Enum.flat_map_reduce(pieces, acc, &numbered(&1, &2, made))
    ways = Enum.uniq(for {way, _} <- pieces, do: way)
    {if(pieces == [], do: [], else: [{if(way == :full or length(ways) > 1, do: :full, else: hd(ways)), IO.iodata_to_binary(for {_, bytes} <- pieces, do: bytes), Map.put(many, :pieces, length(pieces))}]), acc}
  end
  # Only the way `:full` can mix in another way, see `Vole.Paint`.
  defp numbered({:blended, blend, piece}, acc, made) do
    {pieces, acc} = piece |> full() |> numbered(acc, made)
    {Enum.map(pieces, &if(elem(&1, 0) == :row, do: put_elem(&1, 1, blend), else: put_elem(&1, 0, blend))), acc}
  end
  defp numbered(piece, acc, _), do: {[piece], acc}

  # ---- The bytes

  defp plain(place, rect, color, a, kind, b), do: {way(color), record(rect, color, a, kind, place, 0, b)}
  @doc false
  def record(rect, color, a, kind, place, what, b, sampler \\ 0) do
    {color, paint} = case color do {:paint, n} -> {{1.0, 1.0, 1.0, 1.0}, n}; _ -> {color, 0} end
    Shader.pack(%Item{rect: rect, a: a, color: color, kind: kind, place: place, paint: paint, what: what, sampler: sampler, b: b, image: 0, read: 0})
  end

  defp put(st, place), do: {st.count, %{st | places: [Shader.pack(place) | st.places], count: st.count + 1}}
  defp place(m, at, {dx, dy, turn, start, length}, alpha, clip), do: %Place{m: m, color: {alpha, alpha, alpha, alpha}, at: at, from: {dx, dy}, start: start, length: length, clip: clip, turn: turn}

  # The card blends with premultiplied colors: red, green and blue already hold the alpha.
  # Each byte to its hex digit. A byte that is none has a high bit, so one look at all digits finds it. Most items have a color, and `Base.decode16!/2` needs seven times as long.
  @hex List.to_tuple(for c <- 0..255, do: (case Integer.parse(<<c>>, 16) do {n, ""} -> n; _ -> 256 end))
  @doc false
  def color(<<r0, r1, g0, g1, b0, b1>> = hex), do: color(hex, r0, r1, g0, g1, b0, b1, ?f, ?f)
  def color(<<r0, r1, g0, g1, b0, b1, a0, a1>> = hex), do: color(hex, r0, r1, g0, g1, b0, b1, a0, a1)
  def color(<<?#, r0, r1, g0, g1, b0, b1>> = hex), do: color(hex, r0, r1, g0, g1, b0, b1, ?f, ?f)
  def color(<<?#, r0, r1, g0, g1, b0, b1, a0, a1>> = hex), do: color(hex, r0, r1, g0, g1, b0, b1, a0, a1)
  def color({space, _, _, _, _} = color) when space in [:srgb, :linear, :p3], do: Paints.color(color)
  def color(other), do: no_color!(other)
  defp no_color!(other), do: raise(ArgumentError, "not a color: #{inspect(other, limit: 5, printable_limit: 40)}. A color is \"rrggbb\" or \"rrggbbaa\" with the digits 0 to 9 and a to f, with or without a # before them, or {:srgb, r, g, b, a}, {:linear, r, g, b, a} or {:p3, r, g, b, a} with 1.0 for all of it")
  defp color(hex, r0, r1, g0, g1, b0, b1, a0, a1) do
    {r0, r1, g0, g1} = {elem(@hex, r0), elem(@hex, r1), elem(@hex, g0), elem(@hex, g1)}
    {b0, b1, a0, a1} = {elem(@hex, b0), elem(@hex, b1), elem(@hex, a0), elem(@hex, a1)}
    (r0 ||| r1 ||| g0 ||| g1 ||| b0 ||| b1 ||| a0 ||| a1) < 16 || no_color!(hex)
    a = a0 * 16 + a1
    {(r0 * 16 + r1) * a / 65025, (g0 * 16 + g1) * a / 65025, (b0 * 16 + b1) * a / 65025, a / 255}
  end
end
