defmodule Vole.Font.Color do
  @moduledoc false
  # The pictures of a font: emoji in color. It reads the tables `COLR` in the versions 1 and 0 (with `CPAL`), `sbix`, and `CBDT` (with `CBLC`), and takes the first of them that has the glyph.
  #
  #     font = Vole.Font.load!("NotoColorEmoji.ttf")
  #     case Vole.Font.Color.read(font, Vole.Font.gid(font, 0x1F600), 128, "000000") do
  #       {:items, {left, top, right, bottom}, items} -> Vole.picture([{:group, [at: {-left, -top}], items}], {ceil(right - left), ceil(bottom - top)})
  #       {:image, {left, top, right, bottom}, image} -> Vole.Card.image(image, mipmaps: true)
  #       nil -> :no_color
  #     end
  #
  # - Colors come from the first palette. A font that varies has the pictures of its default.
  # - A gradient mixes the numbers of sRGB, as browsers do, with the alpha beside the color, as SVG does.
  # - A picture of `sbix` must be a PNG.
  #
  # A font can come from a stranger. A wrong picture gives nil and a line in the log.
  import Bitwise
  alias Vole.{Drawing, Font, Paints, Path, Png}

  # Each composite is two groups inside of each other, and Vole draws at most 64. Noto Color Emoji has at most 10 levels.
  @levels 30
  # What one picture can have. The largest one of Noto Color Emoji has 6,665 paints.
  @paints 20_000
  @steps 200_000
  @blends 200
  # A clip more than this is a mask, because Vole draws at most four inside of each other, and the picture can stand in one.
  @clips 3
  @stops 250
  # The sides of a PNG in pixels, and the sizes that a font has them in.
  @side 1024
  @sizes 64
  # The parts of a size, each for some glyphs, and the glyphs that a part can name.
  @parts 4096
  @glyphs 65_535
  # A group has a layer of its own when it has an opacity and a blend in it. This one is 1 in 8 bits.
  @alone [opacity: 0.9999999]
  # The composites of `COLR` from 7 on.
  @modes {:src_out, :dst_out, :src_atop, :dst_atop, :xor, :add, :screen, :overlay, :darken, :lighten, :color_dodge, :color_burn, :hard_light, :soft_light, :difference, :exclusion, :multiply, :hue, :saturation, :color, :luminosity}

  @doc "Does the font have this glyph in color? It looks for the glyph only and not at its picture, so it is quick."
  def color?(font, g) do
    find(font, g, 0) != nil
  rescue
    _ -> false
  end

  @doc """
  The picture of a glyph for a text of `size` pixels, or nil when the glyph has no color or is wrong. The point 0 is on the line at the start of the glyph, y goes down, and the box is `{left, top, right, bottom}`.

  - `{:items, box, items}` from `COLR`. The items of `Vole.Items` are for this size, and nothing of them is outside of the box
  - `{:image, box, {width, height, pixels}}` from `sbix` and `CBDT`, a source for `Vole.Card.image/2`. It is the smallest picture of the font that is not smaller than the text, or the largest one

  `color` is the color of the text, because a font can use it in its pictures. With nil, the answer is `:color` for a picture that uses it.
  A picture of `COLR` that takes more than `longest` milliseconds is a wrong one.
  """
  def read(font, g, size, color, longest \\ 5000) do
    case find(font, g, size) do
      nil -> nil
      {:png, bytes, sizes, place} -> image(bytes, {size / elem(sizes, 0), size / elem(sizes, 1)}, place)
      found -> items(font, found, size / font.upm, size, color, now() + longest)
    end
  rescue
    e ->
      :logger.warning("the color picture of the glyph #{g} of #{font.name} is wrong, so it is left out: #{Exception.message(e)}")
      nil
  catch
    :color -> :color
  end

  defp find(%{tables: t} = f, g, size) do
    with nil <- colr(t, g), nil <- sbix(t, f, g, size), do: cbdt(t, g, size)
  end

  defp colr(%{"COLR" => <<version::16, n::16, base::32, layers::32, _::16, more::binary>> = b, "CPAL" => _}, g) do
    with nil <- if(version > 0, do: root(b, more, g)), do: (with <<^g::16, first::16, count::16>> <- search(b, base, 6, n, g), do: {:layers, layers + first * 4, count}, else: (_ -> nil))
  end
  defp colr(_, _), do: nil
  defp root(b, <<list::32, _::binary>>, g) when list > 0, do: with(<<^g::16, o::32>> <- search(b, list + 4, 6, u32(b, list), g), do: {:paint, g, list + o}, else: (_ -> nil))
  defp root(_, _, _), do: nil

  # The last one of `n` records whose first number is not over `g`. Each record has `long` bytes, and they stand in the order of this number.
  defp search(_, _, _, 0, _), do: nil
  defp search(b, o, long, 1, g), do: if(u16(b, o) <= g, do: binary_part(b, o, long))
  defp search(b, o, long, n, g), do: with(half <- div(n, 2), do: if(u16(b, o + half * long) <= g, do: search(b, o + half * long, long, n - half, g), else: search(b, o, long, half, g)))

  # ---- PNG pictures

  # A picture is `{:png, bytes, {across, down}, place}`. `across` and `down` are the pixels in the size of the text, and the place is that of its lower left or upper left corner.
  defp sbix(%{"sbix" => <<_::32, n::32, _::binary>> = b}, f, g, size) when g < f.glyphs do
    for(<<o::32 <- binary_part(b, 8, min(n, @sizes) * 4)>>, do: {u16(b, o), o}) |> best(size) |> Enum.find_value(fn {ppem, o} -> strike(b, o, ppem, g, true) end)
  end
  defp sbix(_, _, _, _), do: nil
  defp strike(b, o, ppem, g, again) do
    <<from::32, to::32>> = binary_part(b, o + 4 + g * 4, 8)
    case if(to > from, do: binary_part(b, o + from, to - from)) do
      nil -> nil
      <<_::32, "dupe", g::16, _::binary>> when again -> strike(b, o, ppem, g, false)
      <<x::16-signed, y::16-signed, "png ", png::binary>> -> {:png, png, {ppem, ppem}, {:low, x, y}}
      _ -> nil
    end
  end

  defp cbdt(%{"CBLC" => <<_::32, n::32, _::binary>> = b, "CBDT" => data}, g, size) do
    sizes = for <<list::32, _::32, n::32, _::binary-28, first::16, last::16, x, y, _::16 <- binary_part(b, 8, min(n, @sizes) * 48)>>, g in first..last//1, do: {y, {x, list, n}}
    sizes |> best(size) |> Enum.find_value(fn {y, {x, list, n}} ->
      with {at, long, format, own} <- Enum.find_value(for(<<first::16, last::16, o::32 <- binary_part(b, list, min(n, @parts) * 8)>>, g in first..last//1, do: {first, o}) |> Enum.take(1), fn {first, o} -> index(b, list + o, first, g) end),
           {png, left, top} <- glyph(format, binary_part(data, at, long), own), do: {:png, png, {x, y}, {:high, left, top}}
    end)
  end
  defp cbdt(_, _, _), do: nil
  # The head of the PNG says its size before anything is unpacked.
  defp image(<<_::binary-16, w::32, h::32, _::binary>> = png, {across, down}, {side, x, y}) when w <= @side and h <= @side do
    # Fonts have neither a turn nor a profile, and one with a broken profile in each glyph would fill the log.
    {^w, ^h, pixels} = Png.read("the picture", png, profile: false, turn: false)
    top = if side == :low, do: -(y + h) * down, else: -y * down
    {:image, {x * across, top, (x + w) * across, top + h * down}, {w, h, Png.multiply(pixels)}}
  end
  # `{place in CBDT, length, format, metrics}` of a glyph, or nil. In the formats 2 and 5 all glyphs have the same length and the same metrics.
  defp index(b, o, first, g) do
    <<kind::16, format::16, data::32, r::binary-8>> = binary_part(b, o, 16)
    {i, r} = {g - first, r}
    case kind do
      1 -> <<from::32, to::32>> = binary_part(b, o + 8 + i * 4, 8); {from, to - from, nil}
      2 -> <<long::32, _::binary>> = r; {i * long, long, binary_part(b, o + 12, 8)}
      3 -> <<from::16, to::16>> = binary_part(b, o + 8 + i * 2, 4); {from, to - from, nil}
      4 -> with <<from::16, _::16, to::16>> <- listed(binary_part(b, o + 12, min(u32(b, o + 8), @glyphs) * 4 + 4), g), do: {from, to - from, nil}
      5 -> <<long::32, _::binary>> = r; with(i when is_integer(i) <- place(binary_part(b, o + 24, min(u32(b, o + 20), @glyphs) * 2), g, 0), do: {i * long, long, binary_part(b, o + 12, 8)})
    end
    |> case do
      {from, long, own} when long > 0 -> {data + from, long, format, own}
      _ -> nil
    end
  end
  defp listed(<<g::16, _::binary>> = b, g), do: binary_part(b, 2, 6)
  defp listed(<<_::32, r::binary>>, g), do: listed(r, g)
  defp listed(_, _), do: nil
  defp place(<<g::16, _::binary>>, g, i), do: i
  defp place(<<_::16, r::binary>>, g, i), do: place(r, g, i + 1)
  defp place(_, _, _), do: nil
  defp glyph(17, <<_::16, x::8-signed, y::8-signed, _, n::32, png::binary-size(n), _::binary>>, _), do: {png, x, y}
  defp glyph(18, <<_::16, x::8-signed, y::8-signed, _::32, n::32, png::binary-size(n), _::binary>>, _), do: {png, x, y}
  defp glyph(19, <<n::32, png::binary-size(n), _::binary>>, <<_::16, x::8-signed, y::8-signed, _::32>>), do: {png, x, y}
  # Pixels with no color, for old screens.
  defp glyph(_, _, _), do: nil

  # The smallest size that is large enough, then the larger ones, then the smaller ones from the largest on.
  defp best(sizes, size), do: sizes |> Enum.filter(&(elem(&1, 0) > 0)) |> Enum.sort_by(fn {ppem, _} -> {ppem < size, abs(ppem - size)} end)

  # ---- COLR

  # `m` is {a, b, c, d, e, f} as in `matrix:` of a group, and brings a point of the font to its pixel.
  defp items(%{tables: %{"COLR" => b, "CPAL" => palette}} = f, found, k, size, color, till) do
    ink = with {r, g, b, a} <- color && Drawing.color(color), do: if(a > 0, do: {r / a, g / a, b / a, a}, else: {0, 0, 0, 0})
    far = 4 * size
    c = %{font: f, b: b, palette: palette, ink: ink, far: {-far, -far, far, far}, lists: if(byte_size(b) >= 26, do: binary_part(b, 14, 12))}
    here = %{m: {k, 0, 0, -k, 0, 0}, area: c.far, levels: @levels, clips: 0}
    st = %{paints: @paints, steps: @steps, blends: @blends, till: till, paths: %{}, box: nil, flood: false}
    {items, st} = case found do
      {:paint, g, o} -> picture(c, g, o, here, st)
      {:layers, o, n} ->
        Enum.flat_map_reduce(for(<<g::16, i::16 <- binary_part(b, o, n * 4)>>, do: {g, i}), spend(st, :paints, n), fn {g, i}, st ->
          {path, st} = path(c, g, here.m, st)
          {[{:path, path, fill: ink(c, i, 16384)}], %{st | box: around(st.box, Path.box(path))}}
        end)
    end
    if st.box && items != [], do: {:items, st.box, items}
  end

  # An outline can be dear and have no steps, so the time has an end too.
  defp spend(st, what, n) do
    now() < st.till || raise ArgumentError, "the picture takes too long"
    if st[what] >= n, do: Map.update!(st, what, &(&1 - n)), else: raise(ArgumentError, "the picture has too many #{what}")
  end
  defp now, do: System.monotonic_time(:millisecond)
  defp around(nil, box), do: box
  defp around(box, nil), do: box
  defp around({l, t, r, b}, {l2, t2, r2, b2}), do: {min(l, l2), min(t, t2), max(r, r2), max(b, b2)}

  # The picture of a glyph with its clip. `box` of the state then has what the glyph covers.
  defp picture(c, g, o, here, st) do
    clip = clip(c, g, here.m)
    {items, own} = flood(c, o, if(clip, do: %{here | area: Path.box(clip), clips: here.clips + 1}, else: here), %{st | box: nil, flood: false})
    # Without a clip, only the glyphs in it say how large a picture is.
    whole = if clip, do: Path.box(clip), else: own.box
    cut = clip || (own.box && corners(own.box, {1, 0, 0, 1, 0, 0}))
    items = if own.flood or around(whole, own.box) != whole, do: cut(cut, items, here.clips), else: items
    {items, %{own | box: around(st.box, whole), flood: st.flood}}
  end
  defp clip(%{b: b, lists: <<_::64, list::32>>}, g, m) when list > 0 do
    with <<_::16, last::16, o::24>> when g <= last <- search(b, list + 5, 7, u32(b, list + 1), g) do
      <<l::16-signed, t::16-signed, r::16-signed, b::16-signed>> = binary_part(b, list + o + 1, 8)
      corners({l, t, r, b}, m)
    else
      _ -> nil
    end
  end
  defp clip(_, _, _), do: nil
  defp corners({l, t, r, b}, m), do: Path.points(for(p <- [{l, t}, {r, t}, {r, b}, {l, b}], do: at(m, p)))
  defp cut(nil, _, _), do: []
  defp cut(path, items, clips), do: [{:group, if(clips < @clips, do: [clip: {:path, path, []}], else: [mask: [{:path, path, fill: "000000"}]]), items}]

  # The outline of a glyph at its place. A flag has each one two times, because its shine goes only where the flag is.
  defp path(_, g, m, %{paths: paths} = st) when is_map_key(paths, {g, m}), do: {paths[{g, m}], st}
  defp path(c, g, m, st) do
    g < c.font.glyphs || raise ArgumentError, "there is no such glyph"
    steps = c.font |> Font.contours(g) |> Font.steps(&at(m, &1))
    st = spend(st, :steps, length(steps))
    path = Path.new(steps)
    {path, %{st | paths: Map.put(st.paths, {g, m}, path)}}
  end

  # The items of a paint. One without an end fills the box of what is around it.
  defp flood(c, o, here, st) do
    case draw(c, o, here, st) do
      {{:fill, fill}, st} -> {l, t, r, b} = here.area; {[{:rect, l, t, r - l, b - t, fill: fill}], %{st | flood: true}}
      other -> other
    end
  end

  # A paint is a list of items, or `{:fill, color}` when it has no end. A paint in a loop comes to the end of the levels.
  defp draw(c, o, here, st) do
    here.levels > 0 || raise ArgumentError, "the picture is too deep, or it is a part of itself"
    here = %{here | levels: here.levels - 1}
    st = spend(st, :paints, 1)
    <<_::binary-size(^o), format, r::binary>> = c.b
    # From 2 on, an odd format is the even one before it, with places at its end for a font that varies.
    case if(format in [1, 11], do: format, else: format &&& 254) do
      1 ->
        <<n, first::32, _::binary>> = r
        <<_::32, list::32, _::32>> = c.lists
        list > 0 and first + n <= u32(c.b, list) || raise ArgumentError, "there is no such layer"
        Enum.flat_map_reduce(for(<<o::32 <- binary_part(c.b, list + 4 + first * 4, n * 4)>>, do: list + o), st, &flood(c, &1, here, &2))
      2 ->
        <<i::16, alpha::16-signed, _::binary>> = r
        {{:fill, ink(c, i, alpha)}, st}
      kind when kind in [4, 6, 8] ->
        <<line::24, numbers::binary>> = r
        {gradient(kind, numbers, here.m, line(c, o + line, format - kind)), st}
      10 ->
        <<paint::24, g::16, _::binary>> = r
        {path, inner} = path(c, g, here.m, st)
        box = Path.box(path)
        {items, inner} = draw(c, o + paint, %{here | area: box, clips: here.clips + 1}, inner)
        items = case items do
          {:fill, fill} -> [{:path, path, fill: fill}]
          [] -> []
          items -> cut(path, items, here.clips)
        end
        {items, %{inner | box: around(st.box, box)}}
      11 ->
        <<g::16, _::binary>> = r
        {:paint, g, o} = root(c.b, c.lists, g)
        picture(c, g, o, here, st)
      32 when format == 32 ->
        <<source::24, mode, below::24, _::binary>> = r
        {below, st} = flood(c, o + below, here, st)
        {source, st} = flood(c, o + source, here, st)
        {composite(mode, source, below), spend(st, :blends, 1)}
      kind when kind in 12..30//2 ->
        <<paint::24, _::binary>> = r
        draw(c, o + paint, %{here | m: times(here.m, transform(kind, c.b, o, r))}, st)
    end
  end

  defp composite(0, _, _), do: []
  defp composite(1, source, _), do: source
  defp composite(2, _, below), do: below
  defp composite(4, source, below), do: source ++ below
  defp composite(5, source, below), do: [{:group, [mask: below], source}]
  defp composite(6, source, below), do: [{:group, [mask: source], below}]
  defp composite(mode, source, below) when mode in 7..27, do: [{:group, @alone, below ++ [{:group, [blend: elem(@modes, mode - 7)], source}]}]
  defp composite(3, source, below), do: below ++ source

  defp transform(12, b, o, <<_::24, at::24, _::binary>>), do: for(<<v::32-signed <- binary_part(b, o + at, 24)>>, do: v / 65536) |> List.to_tuple()
  defp transform(kind, _, _, <<_::24, r::binary>>) do
    case {kind, for(<<v::16-signed <- binary_part(r, 0, min(byte_size(r), 8))>>, do: v)} do
      {14, [x, y | _]} -> {1, 0, 0, 1, x, y}
      {16, [x, y | _]} -> {x / 16384, 0, 0, y / 16384, 0, 0}
      {18, [x, y, u, v]} -> around(x / 16384, 0, 0, y / 16384, u, v)
      {20, [s | _]} -> {s / 16384, 0, 0, s / 16384, 0, 0}
      {22, [s, u, v | _]} -> around(s / 16384, 0, 0, s / 16384, u, v)
      {24, [turn | _]} -> turn(turn, 0, 0)
      {26, [turn, u, v | _]} -> turn(turn, u, v)
      {28, [x, y | _]} -> skew(x, y, 0, 0)
      {30, [x, y, u, v]} -> skew(x, y, u, v)
    end
  end
  defp around(a, b, c, d, u, v), do: {a, b, c, d, u - a * u - c * v, v - b * u - d * v}
  defp turn(v, x, y), do: with({s, c} <- {:math.sin(angle(v)), :math.cos(angle(v))}, do: around(c, s, -s, c, x, y))
  defp skew(x, y, u, v), do: around(1, :math.tan(angle(y)), -:math.tan(angle(x)), 1, u, v)
  defp angle(v), do: v / 16384 * :math.pi()
  defp at({a, b, c, d, e, f}, {x, y}), do: {a * x + c * y + e, b * x + d * y + f}
  # First the second one, then the first one.
  defp times({a, b, c, d, _, _} = m, {p, q, r, s, x, y}), do: with({e, f} <- at(m, {x, y}), do: {a * p + c * q, b * p + d * q, a * r + c * s, b * r + d * s, e, f})

  # ---- Colors

  defp ink(c, i, alpha) do
    {r, g, b, a} = if i == 0xFFFF, do: c.ink || throw(:color), else: color(c.palette, i)
    {:srgb, r, g, b, a * min(max(alpha / 16384, 0), 1)}
  end
  defp color(<<_::16, n::16, _::32, colors::32, first::16, _::binary>> = b, i) when i < n do
    <<b, g, r, a>> = binary_part(b, colors + (first + i) * 4, 4)
    {r / 255, g / 255, b / 255, a / 255}
  end

  # `{extend, stops}` of a gradient. The stops can go from -2 to 2.
  defp line(c, o, varies) do
    <<extend, n::16>> = binary_part(c.b, o, 3)
    n in 1..@stops and extend < 3 || raise ArgumentError, "a gradient has a wrong number of colors"
    long = 6 + 4 * varies
    stops = for <<t::16-signed, i::16, alpha::16-signed, _::binary-size(^long - 6) <- binary_part(c.b, o + 3, n * long)>>, do: {t / 16384, ink(c, i, alpha)}
    {elem({:pad, :repeat, :mirror}, extend), Enum.sort_by(stops, &elem(&1, 0))}
  end

  # Each gradient gets places from 0 to 1. One that the format calls wrong paints nothing.
  defp gradient(4, <<x::16-signed, y::16-signed, x1::16-signed, y1::16-signed, x2::16-signed, y2::16-signed, _::binary>>, m, {extend, stops}) do
    # The colors stand along the line from p0 to p2, so they change in the direction across it.
    {{u, v}, {p, q}} = {{x1 - x, y1 - y}, {x2 - x, y2 - y}}
    cross = u * q - v * p
    {{first, _}, {last, _}} = {hd(stops), List.last(stops)}
    long = if last > first, do: last - first, else: 1
    if cross != 0 and (last > first or extend == :pad) do
      s = cross / (p * p + q * q)
      on = fn t -> {x + q * s * t, y - p * s * t} end
      fill(m, &{:line, &1.(on.(first)), &1.(on.(first + long))}, for({t, color} <- stops, do: {(t - first) / long, color}), extend)
    else
      []
    end
  end
  # The larger place counts, and only circles with a radius over 0, as for `:circles` of `Vole.Items`.
  defp gradient(6, <<x0::16-signed, y0::16-signed, r0::16, x1::16-signed, y1::16-signed, r1::16, _::binary>>, m, {extend, stops}) do
    {{first, _}, {last, _}} = {hd(stops), List.last(stops)}
    if {x0, y0, r0} != {x1, y1, r1} and r0 + r1 > 0 and (last > first or extend == :pad) do
      radius = &(r0 + (r1 - r0) * &1)
      {first, last, stops} = both(extend, first, if(last > first, do: last, else: first + 1), stops, r1 - r0, radius)
      on = fn at, t -> with({x, _} <- at.({max(radius.(t), 0), 0}), do: {at.({x0 + (x1 - x0) * t, y0 + (y1 - y0) * t}), x}) end
      fill(m, fn at -> with({{p, r}, {q, r2}} <- {on.(at, first), on.(at, last)}, do: {:circles, p, r, q, r2}) end, for({t, color} <- stops, do: {min(max((t - first) / (last - first), 0), 1), color}), extend)
    else
      []
    end
  end
  defp gradient(8, <<x::16-signed, y::16-signed, from::16-signed, to::16-signed, _::binary>>, m, {extend, stops}) do
    with {stops, _} <- spread(extend, stops, from / 32768 + 0.5, (to - from) / 32768, 1), do: fill(m, &{:sweep, &1.({x, y}), 0}, stops, :pad), else: (_ -> [])
  end

  # The stops can begin or end where the radius would be under 0. A color line that repeats has the same colors some repeats away from there, and one that does not begins or ends at the radius 0.
  defp both(extend, first, last, stops, grows, radius) do
    under = min(radius.(first), radius.(last))
    zero = if(grows != 0, do: first - radius.(first) / grows)
    cond do
      under >= 0 -> {first, last, stops}
      extend != :pad ->
        n = ceil(-under / (abs(grows) * (last - first)))
        away = if(grows > 0, do: 1, else: -1) * (last - first) * if(extend == :mirror, do: n + rem(n, 2), else: n)
        {first + away, last + away, for({t, color} <- stops, do: {t + away, color})}
      grows > 0 -> with(own = [{zero, mixed(stops, zero)} | for({t, _} = stop <- stops, t > zero, do: stop)], do: {zero, if(last > zero, do: last, else: zero + 1), own})
      true -> with(own = for({t, _} = stop <- stops, t < zero, do: stop) ++ [{zero, mixed(stops, zero)}], do: {if(first < zero, do: first, else: zero - 1), zero, own})
    end
  end

  # The matrix gets the size 1, and the form of the gradient has the scale. So a small one is not flat for Vole.
  defp fill({a, b, c, d, e, f}, form, stops, extend) do
    k = :math.sqrt(abs(a * d - b * c))
    if k > 1.0e-6 do
      fill = {:gradient, form.(fn {x, y} -> {x * k, y * k} end), stops, extend: extend, matrix: {a / k, b / k, c / k, d / k, e, f}}
      # It raises when a number is too large.
      Paints.new(fill)
      {:fill, fill}
    else
      []
    end
  end

  # The colors from 0 to `room`, when the place t of the color line stands at a + b * t: `{stops, room}`, with the stops from 0 to 1, or nil when nothing repeats.
  # Without a `room` it goes to the last color, or for as many repeats as a gradient can have.
  defp spread(extend, stops, a, b, room) do
    stops = for {t, color} <- if(b < 0, do: Enum.reverse(stops), else: stops), do: {a + b * t, color}
    {{low, _}, {high, _}} = {hd(stops), List.last(stops)}
    long = high - low
    cond do
      extend == :pad -> between(stops, room || max(high, 0.001))
      long <= 0 -> nil
      true ->
        first = floor(-low / long)
        # nil is more than each number.
        last = min(first + div(@stops, length(stops)) - 1, if(room, do: ceil((room - low) / long) - 1))
        back = if extend == :mirror, do: for({p, color} <- Enum.reverse(stops), do: {low + high - p, color}), else: stops
        between(for(i <- first..last//1, {p, color} <- if((i &&& 1) == 1, do: back, else: stops), do: {p + i * long, color}), room || high + last * long)
    end
  end
  defp between(stops, room), do: {[{0, mixed(stops, 0)}] ++ for({p, color} <- stops, p >= 0 and p <= room, do: {p / room, color}) ++ [{1, mixed(stops, room)}], room}
  defp mixed([{low, color} | _], p) when p < low, do: color
  defp mixed([_ | [{next, _} | _] = stops], p) when next <= p, do: mixed(stops, p)
  defp mixed([{low, {:srgb, r, g, b, a}}, {high, {:srgb, r2, g2, b2, a2}} | _], p) do
    w = (p - low) / (high - low)
    {:srgb, r + (r2 - r) * w, g + (g2 - g) * w, b + (b2 - b) * w, a + (a2 - a) * w}
  end
  defp mixed([{_, color}], _), do: color

  defp u16(b, o), do: b |> binary_part(o, 2) |> :binary.decode_unsigned()
  defp u32(b, o), do: b |> binary_part(o, 4) |> :binary.decode_unsigned()
end
