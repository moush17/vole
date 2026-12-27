defmodule Vole.Pages do
  @moduledoc false
  # The walk over the items of a page for a file with no pixels, such as a PDF. The writer of a file knows nothing of the items: `calls/2` gives it a list of these, the last one on top.
  #
  # - `{:fill, steps, rule, m, paint, item}`: a path with the rule `:nonzero` or `:even_odd`.
  # - `{:stroke, steps, {width, how}, m, paint, item}`: a line along it. `how` has `cap`, `join`, `miter`, and `dash`: `{lengths, start}` with an even number of lengths, or nil.
  # - `{:image, photo, box, part, how, m, item}`: these pixels of the image (`{x, y, w, h}`) in this box. `how` has `alpha` and `filter`, and `pixels/1` reads the image.
  # - `{:triangles, points, m, item}`: three points `{{x, y}, color}` for each triangle, with the alpha 1.
  # - `{:glyphs, {face, size, [{glyph, {x, y}, characters}]}, box, m, paint, item}`: letters of one font, with the box of their ink. The characters are for search and copy, and a letter of a few glyphs has all of them
  #   in its first one. The others have nil. `letter/2` has the outline. With nil as the paint, nobody sees the letters.
  # - `{:part, key, {width, height}, m, alpha}`: the picture of an emoji, one time in the file for each key. `part/1` gives its calls when the writer comes to the first one, and they have numbers of their own:
  #   from 0 to the width and to the height, with y down. A gradient in it that repeats too often ends as `:pad`, because an emoji never raises.
  # - `{:words, text, {x, y, width, size}, m}`: the characters of a row, behind its letters: where the row begins on its line, how wide it is and the size of its largest letters. A file whose letters have their own characters
  #   does not need it.
  # - `{:clip, steps, rule, m, calls}`: nothing outside of this path shows.
  # - `{:filter, what, m, calls, item}`: these calls after `{:blur, deviation}` or `{:shadow, {x, y}, deviation, color}`, whose numbers are those that `m` brings to the pixels of the page.
  # - `{:group, how, calls}`: a picture of its own, that then gets the `opacity`, the `mask` (calls, or nil) and the `blend` of `how`. With `out`, it shows where the mask is clear.
  # - `{:link, address, steps, calls}`: a click in these four steps, which count in the pixels of the page, opens the address. No other link is in the calls. They can be empty, because a link with a rectangle of its own comes after its items.
  #
  # The steps are those of `Vole.Path` with no `arc:`, and a part always begins with `from:`. `m` is `{a, b, c, d, e, f}` as `matrix:` of a group, from the numbers of the steps to the pixels of the page.
  # A color is `{r, g, b, a}` from 0 to 1 with the alpha beside it. A paint is one of these, and its matrix brings its own numbers to those of the steps:
  # - `{:color, color}`
  # - `{:line, matrix, extend, stops}`: from x = 0 to x = 1. `{:circle, matrix, extend, stops}`: from the radius 0 to 1.
  #   `{{:circles, d, r, e}, matrix, extend, stops}`: from the circle around 0 with the radius r to the one around {d, 0} with the radius r + e. d is the size of e when they touch from inside. The stops are `{place, color}`, and the colors between them mix as numbers of sRGB.
  # - `{:image, photo, matrix, extend, filter}`: one pixel of the image is 1.
  #
  # An image is one of the card, or `%{id: key, pixels: {width, height, bytes}}` with the picture of an emoji.
  # `item` is for the error of a writer that cannot write a call, see `no!/2`.
  alias Vole.{Card, Drawing, Emoji, Font, Letters, Paints, Png}
  alias Vole.Card.{Buffer, Passes}
  alias Vole.Font.Subset
  alias Vole.Path.Stroke
  alias Vole.Text.Runs
  require Logger

  @here {1.0, 0.0, 0.0, 1.0, 0.0, 0.0}
  @stand %{matrix: nil, at: {0, 0}, turn: 0, scale: 1, around: {0, 0}}
  @shape Map.merge(@stand, %{fill: nil, stroke: nil, rule: :nonzero, radius: 0, shadow: []})
  # What is smaller than this has no area, and its matrix no way back.
  @flat 1.0e-9
  @line %{cap: :butt, join: :miter, miter: 4, dash: [], offset: 0}
  # The blends that mix the colors where both are, and leave what is beside the group as it is. A PDF and an SVG have the same ones.
  @blends ~w(over multiply screen overlay darken lighten color_dodge color_burn hard_light soft_light difference exclusion hue saturation color luminosity)a

  # The outlines of the letters of a file take at most so many milliseconds. A wrong font can need half a second for each one.
  @time 20_000

  # The size of the text for which a font gives its emoji. Most fonts have so many units or twice as many, so most numbers are whole. The check of the items is for a smaller one, because the card has less room.
  @unit 1024
  @look 128
  # The most ms for the new emoji of a page and for one of them, and how many times as large as the text one can be: as in `Vole.Emoji`.
  @late 10_000
  @slow 5000
  @far 32
  # The most pixels that the filters of a group reach, as in `Vole.Drawing`.
  @rim 768
  # All pages and images of a file together, before they are packed. The items of a page can say the same large path a million times.
  @most 268_435_456
  # The emoji take at most half of it, so they are left out before the file raises.
  @room div(@most, 2)

  # The most images at places of `:many` in one page, as the items of a picture.
  @images 1_048_576

  @doc "Runs the function that writes one file. Its pages have their letters together, and these go at the end. The limits have other names only in a test: `most`, `late` and `slow` in ms, and `room` in bytes."
  def file(write, limits \\ %{}) do
    Process.put(__MODULE__, Map.merge(%{letters: %{}, time: 0, most: @time, emoji: %{}, parts: %{}, room: @room, late: @late, slow: @slow, rim: 0}, limits))
    write.()
  after
    Process.delete(__MODULE__)
  end

  @doc "The calls for a page of this size. A wrong item raises as in `Vole.show/2`, and so does one that a file cannot have. `fonts` are those of `Vole.Drawing.make/2`."
  def calls(items, {w, h}, fonts \\ nil) do
    # The drawing knows all rules and limits of the items, so all that comes after it is right.
    size = {ceil(w), ceil(h)}
    %{texts: texts} = Drawing.make(items, size: size, letters: false, fonts: fonts)
    Process.put(__MODULE__, Map.merge(Process.get(__MODULE__), %{size: size, texts: texts, images: @images, left: Process.get(__MODULE__).late}))
    walk(items, @here)
  end

  @doc "A glyph of a face as `{bytes, box}` of `Vole.Font.Subset.glyph/3`, with the box for the size 1 and y down."
  def letter(face, g) do
    {key, st} = {{face, g}, Process.get(__MODULE__)}
    case st.letters do
      %{^key => letter} -> letter
      _ ->
        font = Runs.face!(face)
        letter = timed(font, fn ->
          with :large <- Subset.glyph(Letters.path({face, 1, g}).steps, 1, Subset.upm(font)) do
            Logger.warning("the glyph #{g} of #{font.name} is too large for a file, so it is left out")
            {"", nil}
          end
        end)
        st = Process.get(__MODULE__)
        Process.put(__MODULE__, %{st | letters: Map.put(st.letters, key, letter)})
        letter
    end
  end
  @doc "The steps of a glyph in this size, with y down."
  def outline(face, size, g), do: timed(Runs.face!(face), fn -> Letters.path({face, size, g}).steps end)
  defp timed(font, work) do
    {us, answer} = :timer.tc(work)
    st = Process.get(__MODULE__)
    time = st.time + us
    time <= st.most * 1000 || raise ArgumentError, "the letters of this file need too much time: more than #{st.most / 1000} seconds for their outlines. #{font.name} is the last font"
    Process.put(__MODULE__, %{st | time: time})
    answer
  end

  @doc "The calls of a `:part`, one time only, so they do not stay in the memory."
  def part(key) do
    {calls, parts} = Map.pop!(Process.get(__MODULE__).parts, key)
    Process.put(__MODULE__, %{Process.get(__MODULE__) | parts: parts})
    calls
  end

  @doc "Says that the file cannot have this item."
  def no!(item, why), do: raise(ArgumentError, "this item cannot go into the file, because #{why}: #{inspect(item, limit: 8, printable_limit: 80)}. Vole.picture/3 and Vole.Card.image/2 can make an image of it, and an image can go into it")

  @doc "What a writer has at its start for `spend/2` and `cut/3`: the room that is left and the pixels of the images so far."
  def start, do: %{room: @most, photos: %{}}
  @doc "Takes these bytes from the room of the file."
  def spend(st, n), do: if(st.room >= n, do: %{st | room: st.room - n}, else: raise(ArgumentError, "the pages of this file need too much memory: more than #{@most} bytes for all paths and images"))

  @doc "Raises when one of these options is there and is no text."
  def words!(o, keys) do
    for key <- keys, value = o[key], do: is_binary(value) and String.valid?(value) || raise(ArgumentError, "#{key}: is a text, and not #{inspect(value, limit: 5)}")
  end

  @doc "Raises when the outlines of these letters must not go into a file. An emoji with a picture has none."
  def open!(face, glyphs, item) do
    why = Font.closed(Runs.face!(face))
    if why && Enum.any?(glyphs, fn {g, _, _} -> elem(letter(face, g), 0) != "" end), do: no!(item, why)
  end

  @doc "A number with no exponent. A small one is mostly one of a matrix, and gets more digits."
  def number(v) when is_integer(v), do: Integer.to_string(v)
  def number(v) do
    number(v, cond do abs(v) >= 1 -> 4; abs(v) >= 0.01 -> 6; true -> 10 end)
  end
  defp number(v, digits), do: (v / 1) |> :erlang.float_to_binary([:compact, decimals: digits]) |> String.trim_trailing(".0")
  @doc "The numbers of a list, or those of a matrix. The first four of a matrix are multiplied with a place, which can be 14,400, so they have more digits."
  def numbers(list) when is_list(list), do: Enum.map_intersperse(list, " ", &number/1)
  def numbers({a, b, c, d, e, f}), do: [for(v <- [a, b, c, d], do: [if(abs(v) < 0.01, do: number(v), else: number(v, 8)), " "]), number(e), " ", number(f)]

  @doc "The place where a matrix brings a point."
  def at({a, b, c, d, e, f}, {x, y}), do: {a * x + c * y + e, b * x + d * y + f}
  @doc "First the second matrix, then the first one."
  def times({a, b, c, d, _, _} = m, {p, q, r, s, x, y}), do: with({e, f} <- at(m, {x, y}), do: {a * p + c * q, b * p + d * q, a * r + c * s, b * r + d * s, e, f})
  @doc "The way back of a matrix."
  def back({a, b, c, d, e, f}) do
    det = a * d - b * c
    {d / det, -b / det, -c / det, a / det, (c * f - d * e) / det, (b * e - a * f) / det}
  end

  @doc "The box `{left, top, right, bottom}` in which a call or a list of calls draws, in the pixels of the page, or nil when it draws nothing. It can be larger than needed."
  def box(calls) when is_list(calls), do: calls |> Enum.map(&box/1) |> Enum.reject(&is_nil/1) |> then(&if(&1 != [], do: around(for({l, t, r, b} <- &1, p <- [{l, t}, {r, b}], do: p))))
  def box({:clip, steps, _, m, calls}), do: calls |> box() |> within(steps, m)
  def box({:group, _, calls}), do: box(calls)
  # The steps are around the calls.
  def box({:link, _, steps, _}), do: steps |> points() |> around()
  def box({:words, _, _, _}), do: nil
  def box({:filter, _, m, _, _} = call), do: call |> own() |> moved(m)
  def box({:image, _, _, _, _, m, _} = call), do: moved(own(call), m)
  def box({:triangles, _, m, _} = call), do: moved(own(call), m)
  def box(call), do: call |> own() |> moved(elem(call, 3))
  @doc "The part of a box that is in the box of the steps of a clip with the matrix `m`, or nil when none is."
  def within(box, steps, m) do
    with {l, t, r, b} <- box, {left, top, right, bottom} <- steps |> points() |> around() |> moved(m) do
      {l, t, r, b} = {max(l, left), max(t, top), min(r, right), min(b, bottom)}
      if(l < r and t < b, do: {l, t, r, b})
    end
  end
  @doc "The same for one path, image, list of triangles, run of letters or filter, in the numbers of its steps."
  def own({:fill, steps, _, _, _, _}), do: steps |> points() |> around()
  def own({:stroke, steps, {width, how}, _, _, _}) do
    # A square end goes 0.71 widths away, and a sharp corner half of its length.
    more = width * if(how.join == :miter, do: max(how.miter / 2, 0.75), else: 0.75)
    with {l, t, r, b} <- steps |> points() |> around(), do: {l - more, t - more, r + more, b + more}
  end
  def own({:glyphs, _, box, _, _, _}), do: box
  def own({:part, _, {w, h}, _, _}), do: {0, 0, w, h}
  def own({:image, _, {x, y, w, h}, _, _, _, _}), do: {x, y, x + w, y + h}
  def own({:triangles, points, _, _}), do: around(for({p, _} <- points, do: p))
  # A blur reaches three times its deviation.
  def own({:filter, what, m, calls, _}) do
    {{x, y}, far} = case what do {:blur, s} -> {{0, 0}, 3 * s}; {:shadow, at, s, _} -> {at, 3 * s} end
    with {l, t, r, b} <- moved(box(calls), back(m)), do: {min(l, l + x - far), min(t, t + y - far), max(r, r + x + far), max(b, b + y + far)}
  end
  @doc "The box of a call in the numbers of its paint, whose matrix is `m`."
  def box_in(call, m), do: call |> own() |> moved(back(m))
  defp moved(nil, _), do: nil
  defp moved({l, t, r, b}, m), do: around(for(p <- [{l, t}, {r, t}, {l, b}, {r, b}], do: at(m, p)))
  defp points(steps), do: Enum.flat_map(steps, fn {:curve, ps} -> Tuple.to_list(ps); {:close, true} -> []; {_, p} -> [p] end)
  defp around([]), do: nil
  defp around(points), do: with({{l, r}, {t, b}} <- {points |> Enum.map(&elem(&1, 0)) |> Enum.min_max(), points |> Enum.map(&elem(&1, 1)) |> Enum.min_max()}, do: {l, t, r, b})

  @doc "The pixels of an image as `{width, height, bytes}` with red, green, blue and alpha, and the alpha beside the color."
  def pixels(%{pixels: {w, h, bytes}}), do: {w, h, Png.straight(bytes)}
  def pixels(photo) do
    {w, h, bytes} = with({:error, why} <- Emoji.again(fn -> Card.read(photo) end), do: raise(ArgumentError, "the pixels of #{Passes.name(photo)} can not be read: #{inspect(why)}"))
    {w, h, Png.straight(if(photo.format == :bgra8, do: for(<<b, g, r, a <- bytes>>, into: <<>>, do: <<r, g, b, a>>), else: bytes))}
  end

  @doc "These pixels `{left, top, right, bottom}` of an image as its bytes. An image is read one time, also when many items show parts of it."
  def cut(st, photo, {l, t, r, b} = cut) do
    {{w, h, bytes}, st} = kept(st, photo)
    bytes = if(cut == {0, 0, w, h}, do: bytes, else: for(y <- t..(b - 1), into: <<>>, do: binary_part(bytes, (y * w + l) * 4, (r - l) * 4)))
    {bytes, spend(st, byte_size(bytes))}
  end
  defp kept(st, %{pixels: _} = photo), do: {pixels(photo), st}
  defp kept(st, photo) do
    case st.photos do
      %{^photo => pixels} -> {pixels, st}
      _ ->
        {w, h} = Card.Desk.object(photo).size
        st = spend(st, w * h * 4)
        pixels = pixels(photo)
        {pixels, %{st | photos: Map.put(st.photos, photo, pixels)}}
    end
  end

  @doc """
  The box `{left, top, right, bottom}` that a paint with an image of this size repeats, and the parts of the image in it: `{pixels, {x, y, width, height}}`, where a width or a height under 0 is a mirror.
  `box` is what the paint has to cover, in the pixels of the image.
  """
  def cell(:repeat, {w, h}, _), do: {{0, 0, w, h}, [{{0, 0, w, h}, {0, 0, w, h}}]}
  def cell(:mirror, {w, h}, _), do: {{0, 0, 2 * w, 2 * h}, for(place <- [{0, 0, w, h}, {2 * w, 0, -w, h}, {0, 2 * h, w, -h}, {2 * w, 2 * h, -w, -h}], do: {{0, 0, w, h}, place})}
  # The last pixels of each side go on up to the end of the box, as images with one row or one column.
  def cell(:pad, {w, h}, box) do
    {l, t, r, b} = box || {0, 0, w, h}
    {l, t, r, b} = {min(l - 1, 0), min(t - 1, 0), max(r + 1, w), max(b + 1, h)}
    {{l, t, r, b}, for({x, wide, x0, x1} <- [{l, -l, 0, 1}, {0, w, 0, w}, {w, r - w, w - 1, w}], {y, high, y0, y1} <- [{t, -t, 0, 1}, {0, h, 0, h}, {h, b - h, h - 1, h}], wide > 0 and high > 0, do: {{x0, y0, x1, y1}, {x, y, wide, high}})}
  end

  # ---- The items

  defp walk(items, m), do: items |> List.flatten() |> Enum.flat_map(&one(&1, m))

  defp one({:text, x, y, size, color, string, opts} = item, m) do
    {fonts, layouts} = Process.get(__MODULE__).texts
    {_, _, _, align} = key = Drawing.words(string, size, opts, fonts)
    letters(layouts[key], Drawing.beside(layouts[key], align, {x, y}), color, nil, m, item)
  end
  defp one({:layout, x, y, layout, color, opts} = item, m), do: letters(layout, {x, y}, color, opts[:rows], m, item)
  defp one({:wave, _, _, _, _, _} = item, _), do: no!(item, "a wave moves with the clock")
  # A motion is written at its end.
  defp one({:move, _, _, _, items}, m), do: walk(items, m)
  defp one({:line, p, q, width, color} = item, m), do: stroke([from: p, line: q], {width, color, cap: :round}, m, item)
  defp one({:path, %{steps: steps}, opts} = item, m), do: shape(steps(steps), opts, m, item)
  defp one({:path, steps, opts} = item, m), do: shape(steps(steps), opts, m, item)
  defp one({:rect, x, y, w, h, opts} = item, m) do
    x |> square(y, w, h, opts[:radius] || 0) |> shape(opts, m, item)
  end
  defp one({:circle, x, y, r, opts} = item, m), do: x |> round(y, r, r) |> shape(opts, m, item)
  defp one({:ellipse, x, y, rx, ry, opts} = item, m), do: x |> round(y, rx, ry) |> shape(opts, m, item)
  defp one({:triangles, points, opts} = item, m) do
    points = for {p, color} <- points, do: {p, beside(Drawing.color(color))}
    Enum.all?(points, fn {_, color} -> elem(color, 3) == 1 end) || no!(item, "its triangles are clear in part. A group with opacity: around it can be written")
    if(points == [], do: [], else: [{:triangles, points, stand(opts, m), item}])
  end
  defp one({:image, x, y, w, h, photo, opts} = item, m) do
    {photo, {wide, high}, _, _} = Paints.image(photo, :linear)
    # A file cannot ask for the cubic filter, only for a smooth image.
    how = %{alpha: opts[:alpha] || 1, filter: if(opts[:filter] == :nearest, do: :nearest, else: :linear)}
    part = opts[:part] || {0, 0, wide, high}
    if(w == 0 or h == 0 or how.alpha == 0, do: [], else: for({box, part} <- parts({x, y, w, h}, part, opts[:slice]), do: {:image, eight!(photo, item), box, part, how, stand(opts, m), item}))
  end
  defp one({:many, item, places, opts} = many, m) do
    %{data: bytes, limit: most, each: each} = Drawing.many(places, opts, item)
    if is_struct(bytes, Buffer), do: no!(many, "its places are in a buffer of the card")
    # The item is there one time, as large as at its largest place. A power of 2 changes no digit of a number.
    large = :math.pow(2, ceil(:math.log2(max(most * Drawing.grow(m), 1))))
    # Its places can bring each row of a text to the page.
    calls = around_page(fn -> one(item, {large, 0.0, 0.0, large, 0.0, 0.0}) end, 1.0e9)
    # The drawing counts an image with `slice:` as one item for each place, and here it is up to nine.
    st = Process.get(__MODULE__)
    images = st.images - Enum.count(calls, &(elem(&1, 0) == :image)) * div(byte_size(bytes), each * 16)
    images >= 0 || raise ArgumentError, "the places of :many have at most #{@images} images in one page, and an image with slice: is up to nine of them"
    Process.put(__MODULE__, %{st | images: images})
    # The bytes of a place can be no number, and the card does not draw such a place.
    for <<place::binary-size(^each * 16) <- bytes>>, <<x::float-little-32, y::float-little-32, turn::float-little-32, scale::float-little-32, own::binary>> <- [place], Enum.max([abs(x), abs(y), abs(turn), abs(scale)]) <= 10_000_000,
        k = max(min(scale, most), -most), k * k >= @flat, call <- own(own, calls, many) do
      {c, s} = {:math.cos(turn) * k / large, :math.sin(turn) * k / large}
      put(call, times(m, {c, s, -s, c, x, y}))
    end
  end
  defp one({:group, opts, items} = item, m) do
    o = Map.merge(Map.merge(@stand, %{clip: nil, opacity: 1, mask: nil, out: false, blend: :over, behind: nil, filter: [], link: nil}), Map.new(opts))
    if is_tuple(o.matrix) and tuple_size(o.matrix) == 16, do: no!(item, "it is a sheet that turns away from the eye")
    for filter <- o.filter, elem(filter, 0) not in [:blur, :shadow], do: no!(item, "it has filter: with #{inspect(elem(filter, 0))}")
    o.behind == nil || no!(item, "it has behind:")
    o.blend in @blends || no!(item, "it has blend: #{inspect(o.blend)}, and only #{Enum.map_join(@blends, ", ", &inspect/1)} can be written")
    m = stand(opts, m)
    if flat?(m) or o.opacity == 0 do
      # A thing that cannot be written raises here too.
      walk([items, o.mask || []], @here)
      []
    else
      calls = Enum.reduce(o.filter, if(o.filter == [], do: walk(items, m), else: around_page(fn -> walk(items, m) end)), &filter(&2, &1, m, item))
      mask = o.mask && walk(o.mask, m)
      calls = if(mask != nil or o.blend != :over or o.opacity < 1, do: [{:group, %{opacity: o.opacity, blend: o.blend, mask: mask, out: o.out}, calls}], else: calls)
      calls = case o.clip do
        nil -> calls
        {:path, path, own} -> cut(if(is_list(path), do: path, else: path.steps), own[:rule] || :nonzero, m, calls)
        {:rect, x, y, w, h} -> x |> square(y, w, h, 0) |> cut(:nonzero, m, calls)
        {:rect, x, y, w, h, own} -> x |> square(y, w, h, own[:radius] || 0) |> cut(:nonzero, m, calls)
      end
      link(o.link, m, calls)
    end
  end
  defp link(nil, _, calls), do: calls
  # An empty row of `Vole.Text.boxes/3` has no width.
  defp link({_, {_, _, w, h}}, _, calls) when w == 0 or h == 0, do: calls
  defp link({url, {x, y, w, h}}, m, calls), do: calls ++ [{:link, url, x |> square(y, w, h, 0) |> each(&at(m, &1)), []}]
  defp link(url, _, calls), do: with({l, t, r, b} <- box(calls), do: [{:link, url, square(l, t, r - l, b - t, 0), calls}], else: (_ -> calls))
  # The rectangles of an image and the pixels in them: one, or up to nine with `slice:`.
  defp parts(box, part, nil), do: [{box, part}]
  defp parts({x, y, w, h}, {u, v, s, t} = part, slice) do
    {{l, a, r, b}, {l2, a2, r2, b2}} = Drawing.nine({w, h}, part, slice)
    for {y0, y1, v0, v1} <- [{0, a, v, a2}, {a, b, a2, b2}, {b, h, b2, v + t}], y1 > y0 and v1 > v0, {x0, x1, u0, u1} <- [{0, l, u, l2}, {l, r, l2, r2}, {r, w, r2, u + s}], x1 > x0 and u1 > u0,
      do: {{x + x0, y + y0, x1 - x0, y1 - y0}, {u0, v0, u1 - u0, v1 - v0}}
  end
  # A blur or a shadow can bring a row from beside the page to it.
  defp around_page(work, rim \\ @rim) do
    old = Process.put(__MODULE__, %{Process.get(__MODULE__) | rim: rim})
    calls = work.()
    Process.put(__MODULE__, %{Process.get(__MODULE__) | rim: old.rim})
    calls
  end
  defp cut(steps, rule, m, calls), do: with([_ | _] = steps <- steps(steps), do: [{:clip, steps, rule, m, calls}])
  # The calls of a `:many` with the part and the color of one place. As on the card, a place whose numbers are wrong draws nothing.
  defp own("", calls, _), do: calls
  defp own(<<part::binary-16, r::float-little-32, g::float-little-32, b::float-little-32, a::float-little-32>>, calls, many)
    when abs(r) <= 100 and abs(g) <= 100 and abs(b) <= 100 and a > 0 and a <= 1, do: with(calls when calls != [] <- part(calls, part), do: Enum.map(calls, &dyed(&1, {r, g, b, a}, many)))
  defp own(_, _, _), do: []
  # Only an image reads its part, and with a width of 0 it shows its own one. The card adds floats of 32 bits, so a sum can be a little over the edge here.
  defp part([{:image, _, _, _, _, _, _}] = calls, <<_::64, w::float-little-32, _::32>>) when w == 0, do: calls
  defp part([{:image, photo, _, _, _, _, _} = call], <<x::float-little-32, y::float-little-32, w::float-little-32, h::float-little-32>>) do
    {_, {wide, high}, _, _} = Paints.image(photo, :linear)
    if(x >= 0 and y >= 0 and x < wide and y < high and w > 0 and h > 0 and x + w <= wide + 0.001 and y + h <= high + 0.001, do: [put_elem(call, 3, {x, y, min(w, wide - x), min(h, high - y)})], else: [])
  end
  defp part([{:image, _, _, _, _, _, _}], _), do: []
  defp part(calls, _), do: calls
  defp dyed(call, {r, g, b, a}, _) when r == 1 and g == 1 and b == 1 and a == 1, do: call
  defp dyed({:image, _, _, _, how, _, _} = call, {r, g, b, a}, _) when r == 1 and g == 1 and b == 1, do: put_elem(call, 4, %{how | alpha: how.alpha * a})
  defp dyed({:part, key, size, m, alpha}, {r, g, b, a}, _) when r == 1 and g == 1 and b == 1, do: {:part, key, size, m, alpha * a}
  # The text for search and copy, and letters with no paint.
  defp dyed({:words, _, _, _} = call, _, _), do: call
  defp dyed({:glyphs, _, _, _, nil, _} = call, _, _), do: call
  defp dyed({:filter, what, m, calls, item}, dye, many), do: {:filter, what, m, Enum.map(calls, &dyed(&1, dye, many)), item}
  defp dyed({:triangles, points, m, item}, {_, _, _, a} = dye, _) when a == 1, do: {:triangles, for({p, color} <- points, do: {p, dye(color, dye)}), m, item}
  defp dyed(call, dye, _) when elem(call, 0) in [:fill, :stroke, :glyphs] and elem(elem(call, 4), 0) == :color, do: put_elem(call, 4, {:color, dye(elem(elem(call, 4), 1), dye)})
  defp dyed(_, _, many), do: no!(many, "a place has a color of its own on an image, an emoji, a gradient or clear triangles. White with an alpha can be written for an image and an emoji")
  # A file has the colors from 0 to 1.
  defp dye({a, b, c, d}, {r, g, h, i}), do: {min(max(a * r, 0), 1), min(max(b * g, 0), 1), min(max(c * h, 0), 1), d * i}
  defp put({:filter, what, m, calls, item}, at), do: {:filter, what, times(at, m), Enum.map(calls, &put(&1, at)), item}
  defp put({:words, text, at, m}, place), do: {:words, text, at, times(place, m)}
  defp put(call, at), do: with(i <- if(elem(call, 0) in [:fill, :stroke, :glyphs], do: 3, else: tuple_size(call) - 2), do: put_elem(call, i, times(at, elem(call, i))))
  defp filter(calls, {:blur, s}, _, _) when s == 0, do: calls
  defp filter(calls, {:blur, _} = what, m, item), do: [{:filter, what, m, calls, item}]
  defp filter(calls, {:shadow, at, s, color}, m, item), do: with({:color, color} <- color(Drawing.color(color)), do: [{:filter, {:shadow, at, s, color}, m, calls, item}], else: (nil -> calls))

  defp square(x, y, w, h, r), do: Drawing.rect(w, h, Drawing.radius(r, w, h)).steps |> steps() |> each(fn {a, b} -> {a + x, b + y} end)
  # The steps of the circle around 0 with the radius 1, larger and at their place. So the dashes begin where they do in a picture.
  defp round(x, y, rx, ry), do: Drawing.circle(1).steps |> steps() |> each(fn {a, b} -> {a * rx + x, b * ry + y} end)

  defp shape(steps, opts, m, item) do
    o = Map.merge(@shape, Map.new(opts))
    m = stand(opts, m)
    # Each shadow is the form of the shape at its own place, and soft.
    shadows = for {{x, y}, s, color} <- o.shadow, ink = color(Drawing.color(color)), call <- filter([{:fill, each(steps, fn {a, b} -> {a + x, b + y} end), :nonzero, m, ink, item}], {:blur, s}, m, item), do: call
    calls = shadows ++ if(o.fill, do: List.wrap(with(paint when paint != nil <- paint(o.fill, item), do: {:fill, steps, o.rule, m, paint, item})), else: []) ++ if(o.stroke, do: stroke(steps, o.stroke, m, item), else: [])
    if(steps == [] or flat?(m), do: [], else: calls)
  end
  defp stroke(steps, {width, color}, m, item), do: stroke(steps, {width, color, []}, m, item)
  defp stroke(steps, {width, color, opts}, m, item) do
    how = Map.merge(@line, Map.new(opts))
    paint = paint(color, item)
    cond do
      width == 0 or paint == nil or flat?(m) -> []
      # No file has a line with two kinds of ends. This is its outline, exact up to four times the size.
      Map.get(how, :start_cap, how.cap) != Map.get(how, :end_cap, how.cap) -> [{:fill, steps |> Stroke.new({width, opts}, 0.0125 / max(Drawing.grow(m), 1)) |> steps(), :nonzero, m, paint, item}]
      true -> [{:stroke, dots(steps), {width, how |> Map.merge(%{cap: Map.get(how, :start_cap, how.cap), dash: dash(how.dash, how.offset)}) |> Map.take([:cap, :join, :miter, :dash])}, m, paint, item}]
    end
  end
  defp dash([], _), do: nil
  defp dash(list, offset) do
    list = if(rem(length(list), 2) == 0, do: list, else: list ++ list)
    sum = Enum.sum(list)
    left = :math.fmod(offset, sum)
    {list, if(left < 0, do: left + sum, else: left)}
  end
  # A part with one point has its ends in a picture. In a file it needs a line for that.
  defp dots([{:from, p} | [{:line, _} | _] = rest]), do: [{:from, p} | dots(rest)]
  defp dots([{:from, p} | [{:curve, _} | _] = rest]), do: [{:from, p} | dots(rest)]
  defp dots([{:from, p}, {:close, true} | rest]), do: [{:from, p}, {:line, p} | dots(rest)]
  defp dots([{:from, p} | rest]), do: [{:from, p}, {:line, p} | dots(rest)]
  defp dots([step | rest]), do: [step | dots(rest)]
  defp dots([]), do: []

  # The rows of a layout that the page shows: all colors behind them, then the lines under the letters, the letters, and the lines through them.
  defp letters(layout, {x, y}, color, wanted, {a, b, c, d, e, f} = m, item) do
    st = Process.get(__MODULE__)
    rows = if(flat?(m), do: [], else: Drawing.seen(layout, wanted, y, %{m: {a, b, c, d}, g: {e, f}, seen: st.size, move: {{0, 0, 0, 0, 0}, nil}, plane: false, rim: st.rim}))
    ink = paint(color, item)
    paint = fn {:paint, _} -> ink; own -> color(own) end
    box = fn x, y, w, h, its -> with(paint when paint != nil <- paint.(its), do: [{:fill, square(x, y, w, h, 0), :nonzero, m, paint, item}], else: (_ -> [])) end
    all = for i <- rows do
      row = elem(layout.rows, i)
      {left, line} = {x + row.x, y + row.y + row.baseline}
      {runs, backs, lines} = Letters.text(layout, i)
      runs = for {kind, {face, size}, its, glyphs} <- runs, paint = paint.(its) do
        run = {:glyphs, {face, size, for({g, {a, b}, text} <- glyphs, do: {g, {left + a, line + b}, text})}, nil, m, paint, item}
        if(kind == :emoji, do: emoji(run, color), else: inked(run))
      end
      lines = for {kind, a, b, w, h, its} <- lines, do: {kind, box.(left + a, line + b, w, h, its)}
      words = for {:glyphs, {_, size, _}, _, _, _, _} <- List.flatten(runs), do: size
      words = if(words != [], do: [{:words, binary_part(layout.text, row.from, row.stop - row.from), {left, line, row.width, Enum.max(words)}, m}], else: [])
      {for({a, w, its} <- backs, do: box.(left + a, y + row.y, w, row.height, its)), for({:under, line} <- lines, do: line), [words | runs], for({:through, line} <- lines, do: line)}
    end
    for i <- 0..3, row <- all, call <- List.flatten(elem(row, i)), do: call
  end
  defp inked({:glyphs, {face, size, glyphs}, _, m, paint, item}) do
    corners = for {g, {x, y}, _} <- glyphs, {_, {l, t, r, b}} <- [letter(face, g)], p <- [{x + l * size, y + t * size}, {x + r * size, y + b * size}], do: p
    {:glyphs, {face, size, glyphs}, around(corners), m, paint, item}
  end

  # ---- Emoji

  # The pictures of a run, and then its letters with no paint, for search and copy. One with no picture is a letter with one color, as in a picture.
  defp emoji({:glyphs, {face, size, glyphs}, _, m, paint, item} = run, color) do
    # The opacity of the text is that of the whole emoji. One in a text with a gradient knows only the middle color of it.
    {ink, alpha} = case paint do
      {:color, {r, g, b, a}} -> {{:srgb, r, g, b, 1}, min(a, 1)}
      _ -> with(%{mean: {r, g, b, _}} <- if(elem(color, 0) == :image, do: Paints.pattern(color), else: Paints.new(color)), do: {{:srgb, r, g, b, 1}, 1})
    end
    k = size / @unit
    glyphs |> Enum.map(&{&1, picture(face, elem(&1, 0), ink)}) |> Enum.chunk_by(&(elem(&1, 1) == :none)) |> Enum.map(fn all ->
      own = {face, size, Enum.map(all, &elem(&1, 0))}
      pictures = for {{_, {x, y}, _}, {what, {l, t, w, h}, _}} <- all do
        case what do
          %{pixels: {wide, high, _}} -> {:image, what, {x + l * k, y + t * k, w * k, h * k}, {0, 0, wide, high}, %{alpha: alpha, filter: :linear}, m, item}
          key -> {:part, key, {w, h}, times(m, {k, 0, 0, k, x + l * k, y + t * k}), alpha}
        end
      end
      if(pictures == [], do: run |> put_elem(1, own) |> inked(), else: [pictures, {:glyphs, own, nil, m, nil, item}])
    end)
  end

  # `{key or image, {left, top, width, height}, weight}` for the size `@unit`, or :none. The answers stand as those of `Vole.Emoji.find/3`.
  defp picture(face, g, ink) do
    {st, key} = {Process.get(__MODULE__), {face, g, @unit}}
    with nil <- Emoji.find(st.emoji, key, ink) do
      start = System.monotonic_time(:millisecond)
      read = fn color -> if(st.left > 0 and st.room > 0, do: Font.Color.read(Runs.face!(face), g, @unit, color, min(st.left, st.slow))) end
      found = st.emoji[key] || read.(nil)
      {key, found} = if(found == :color, do: {Tuple.insert_at(key, 3, ink), read.(ink)}, else: {key, found})
      {one, calls} = ready(found, key, Runs.face!(face))
      left = st.left - (System.monotonic_time(:millisecond) - start)
      room = st.room - if(one == :none, do: 0, else: elem(one, 2))
      if min(st.left, st.room) > 0 and min(left, room) <= 0, do: Logger.warning("the emoji of this file need too much memory or time, so some of them have no color")
      {one, calls} = if(room > 0, do: {one, calls}, else: {:none, nil})
      emoji = if(tuple_size(key) == 4, do: Map.put(st.emoji, Tuple.delete_at(key, 3), :color), else: st.emoji)
      Process.put(__MODULE__, %{st | left: left, room: room, emoji: Map.put(emoji, key, one), parts: if(calls, do: Map.put(st.parts, key, calls), else: st.parts)})
      one
    end
  end

  # The font can come from a stranger, so its picture can be one that no file and no card can have.
  defp ready(nil, _, _), do: {:none, nil}
  defp ready(found, key, font) do
    {l, t, r, b} = elem(found, 1)
    Enum.all?([l, t, r - l, b - t], &(abs(&1) <= @far * @unit)) || raise ArgumentError, "it is over #{@far} times as large as the text, or as far away"
    case found do
      {:image, _, {w, h, _} = pixels} -> {{%{id: key, pixels: pixels}, {l, t, r - l, b - t}, w * h * 4}, nil}
      {:items, _, items} ->
        k = @look / @unit
        Drawing.make([{:group, [at: {-l * k, -t * k}, scale: k], items}], size: {max(ceil((r - l) * k), 1), max(ceil((b - t) * k), 1)}, letters: false, fonts: %{})
        calls = items |> fit() |> walk({1.0, 0.0, 0.0, 1.0, -l, -t})
        {{key, {l, t, r - l, b - t}, weight(calls)}, calls}
    end
  rescue
    e ->
      Logger.warning("the color picture of the glyph #{elem(key, 1)} of #{font.name} can not be written, so it is left out: #{Exception.message(e)}")
      {:none, nil}
  end

  # The items of `Vole.Font.Color.read/5` with only what a file can have. What is left out of a picture there is a mask here, `:add` is `:screen`, the other blends are `:over`, and a gradient around a point is its middle color.
  defp fit(items) do
    for item <- items do
      case item do
        {:group, opts, items} ->
          case Enum.split(items, -1) do
            {below, [{:group, [blend: :src_out], source}]} -> {:group, [mask: fit(below), out: true], fit(source)}
            {below, [{:group, [blend: :dst_out], source}]} -> {:group, [mask: fit(source), out: true], fit(below)}
            _ -> {:group, for({key, v} <- opts, do: {key, case(key, do: (:mask -> fit(v); :blend -> if(v in @blends, do: v, else: if(v == :add, do: :screen, else: :over)); _ -> v))}), fit(items)}
          end
        {:path, path, [fill: fill]} -> {:path, path, fill: flat(fill)}
        {:rect, x, y, w, h, [fill: fill]} -> {:rect, x, y, w, h, fill: flat(fill)}
      end
    end
  end
  defp flat({:gradient, {:sweep, _, _}, stops, _} = fill) do
    with %{mean: {r, g, b, _}} <- Paints.new(fill), do: {:srgb, r, g, b, Enum.sum_by(stops, fn {_, {:srgb, _, _, _, a}} -> a end) / length(stops)}
  end
  defp flat(fill), do: fill

  # About the bytes of these calls in a file, and most often more. A gradient that repeats can have 4,096 stops there.
  defp weight(calls) do
    Enum.sum_by(calls, fn
      {:fill, steps, _, _, {:color, _}, _} -> 200 + 100 * length(steps)
      {:fill, steps, _, _, {_, _, extend, stops}, _} -> 1000 + 100 * length(steps) + if(extend == :pad, do: 400 * length(stops), else: 1_600_000)
      {:clip, steps, _, _, calls} -> 200 + 100 * length(steps) + weight(calls)
      {:group, how, calls} -> 1000 + weight(calls) + weight(how.mask || [])
    end)
  end

  # Where an item or a group stands.
  defp stand(opts, m) do
    {{a, b, c, d}, {e, f}, _} = Drawing.moved(Map.merge(@stand, Map.new(opts)), opts)
    times(m, {a, b, c, d, e, f})
  end
  defp flat?({a, b, c, d, _, _}), do: abs(a * d - b * c) < @flat

  # ---- The steps

  # A next step after `close:` goes on from the start of its part. `at` is where the path is, and `start` where its part began.
  defp steps(steps) do
    {steps, _} = Enum.flat_map_reduce(steps, {nil, nil, false}, fn
      {:from, p}, _ -> {[{:from, p}], {p, p, false}}
      {:close, true}, {_, start, true} -> {[], {start, start, true}}
      {:close, true}, {_, start, _} -> {[{:close, true}], {start, start, true}}
      {:arc, arc}, {at, start, closed} -> with({steps, at} <- arc(arc, at), do: {again(steps, start, closed), {at, start, false}})
      {:line, p} = step, {_, start, closed} -> {again([step], start, closed), {p, start, false}}
      {:curve, ps} = step, {_, start, closed} -> {again([step], start, closed), {elem(ps, tuple_size(ps) - 1), start, false}}
    end)
    steps
  end
  defp again(steps, start, closed), do: if(closed, do: [{:from, start} | steps], else: steps)
  # Curves of at most a quarter of a circle. Such a curve is less than 0.0003 of the radius away.
  defp arc({{x, y}, r, a, b}, at) do
    n = max(ceil(abs(b - a) / (:math.pi() / 2) - 1.0e-9), 1)
    {turn, on} = {(b - a) / n, fn angle, more -> {x + r * (:math.cos(angle) - more * :math.sin(angle)), y + r * (:math.sin(angle) + more * :math.cos(angle))} end}
    k = 4 / 3 * :math.tan(turn / 4)
    curves = for i <- 1..n, do: {:curve, {on.(a + (i - 1) * turn, k), on.(a + i * turn, -k), on.(a + i * turn, 0)}}
    first = on.(a, 0)
    {if(near?(first, at), do: curves, else: [{:line, first} | curves]), on.(b, 0)}
  end
  defp near?({x, y}, {u, v}), do: abs(x - u) < 1.0e-4 and abs(y - v) < 1.0e-4
  defp each(steps, to) do
    Enum.map(steps, fn
      {:close, true} = step -> step
      {:curve, {c, p}} -> {:curve, {to.(c), to.(p)}}
      {:curve, {c, d, p}} -> {:curve, {to.(c), to.(d), to.(p)}}
      {kind, p} -> {kind, to.(p)}
    end)
  end

  # ---- The paints

  # A paint of `Vole.Items` as one of the calls, or nil when it is clear.
  defp paint({:gradient, _, _, _} = gradient, item) do
    case Paints.new(gradient) do
      %Paints{kind: 3} -> no!(item, "it has a gradient that goes around a point")
      %Paints{kind: kind, extend: extend} = p ->
        stops = for <<r::float-little-32, g::float-little-32, b::float-little-32, a::float-little-32, at::float-little-32, _::binary-12 <- p.stops>>, do: {at, {r, g, b, a}}
        {form, own} = case kind do
          1 -> {:line, matrix(p)}
          2 -> {:circle, matrix(p)}
          5 -> circles(p.circles, matrix(p))
        end
        {form, own, elem({:pad, :repeat, :mirror}, rem(extend, 4)), mixed(stops, extend >= 4)}
      color -> color(color)
    end
  end
  defp paint({:image, _, opts} = image, item) do
    with %Paints{} = p <- Paints.pattern(image), do: {:image, eight!(p.image, item), matrix(p), opts[:extend] || :pad, opts[:filter] || :linear}, else: (_ -> nil)
  end
  defp paint(color, _), do: color(Drawing.color(color))
  defp color({_, _, _, a}) when a == 0, do: nil
  defp color(color), do: {:color, beside(color)}
  defp beside({_, _, _, a}) when a == 0, do: {0, 0, 0, 0}
  defp beside({r, g, b, a}), do: {r / a, g / a, b / a, a}
  # With 1000 for the larger of d and e, the four digits of a file are enough. When the circles touch, a program must get d and e with no difference at all, so r is a number that each float has.
  defp circles({d, r, e, inside}, own) do
    r = if(inside == 0, do: round(r * 16_000) / 16, else: r * 1000)
    {{:circles, d * 1000, r, e * 1000}, times(own, {0.001, 0, 0, 0.001, 0, 0})}
  end
  # Along the colors of a line nothing changes, so its second number is free.
  defp matrix(%{kind: 1, inv: {a, _, c, _}} = p), do: matrix(%{p | kind: nil, inv: {a, -c, c, a}})
  defp matrix(%{inv: {a, b, c, d}, at: {x, y}}), do: with({a, b, c, d, _, _} <- back({a, b, c, d, 0, 0}), do: {a, b, c, d, x, y})
  defp eight!(photo, item), do: if(photo.format in [:rgba8, :bgra8], do: photo, else: no!(item, "its image has the format #{inspect(photo.format)}, and only :rgba8 and :bgra8 can be written"))

  # A gradient that mixes light, and one with colors outside of sRGB, get more stops, and the numbers of sRGB between them are nearly right.
  defp mixed(stops, light) do
    done = fn {r, g, b, a} -> with({r, g, b} <- if(light, do: {Paints.curve(r), Paints.curve(g), Paints.curve(b)}, else: {r, g, b}), do: {cut(r), cut(g), cut(b), a}) end
    more = for {{p, c}, {q, d}} <- Enum.zip(stops, tl(stops)), q > p, light or outside?(c) or outside?(d), n = max(ceil((q - p) * 64), 8), i <- 1..(n - 1), do: {p + (q - p) * i / n, done.(between(c, d, i / n))}
    # Two stops at one place stay in their order.
    all = for({p, c} <- stops, do: {p, done.(c)})
    if(more == [], do: all, else: Enum.sort_by(all ++ more, &elem(&1, 0)))
  end
  defp cut(v), do: min(max(v, 0.0), 1.0)
  defp outside?({r, g, b, _}), do: Enum.any?([r, g, b], &(&1 < 0 or &1 > 1))
  defp between({a, b, c, d}, {e, f, g, h}, t), do: {a + (e - a) * t, b + (f - b) * t, c + (g - c) * t, d + (h - d) * t}
end
