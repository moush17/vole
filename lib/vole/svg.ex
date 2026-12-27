defmodule Vole.Svg do
  @moduledoc false
  # Writes the calls of `Vole.Pages` as an SVG 1.1 file, with `mix-blend-mode`, `isolation` and `mask-type` of newer CSS, and `fr` of SVG 2.
  #
  # Each path keeps its own numbers and has its matrix beside it, and a group has none. So the matrix of a gradient is that of the call.
  # What others use (a letter, an image, a gradient, a clip) is a definition, and its name comes from its bytes. So it is there one time, and two files in one page of HTML can have the same names with no harm.
  #
  # The state: `defs` has the definitions, the last one first, `names` the ones that are there, `made` the name of a letter, an image or an emoji, and `edge` the space around a mask for a soft edge,
  # which is one pixel. `room` and `photos` are those of `Vole.Pages.start/0`.
  import Vole.Pages, only: [number: 1, spend: 2]
  alias Vole.{Items, Pages, Png}
  alias Vole.Font.Subset
  alias Vole.Text.Runs

  @side 14_400
  # One pixel for an emoji, as in `Vole.Pdf`.
  @space 256
  # The most pixels of a cell that becomes one image. shortcut: a larger one is some images, which can have thin lines between them.
  @cell 1_048_576
  @here {1.0, 0.0, 0.0, 1.0, 0.0, 0.0}

  @doc "The bytes of the file. See `Vole.svg/3`."
  def write(items, size, opts), do: Pages.file(fn -> made(items, size, opts) end)
  defp made(items, {w, h}, opts) when is_number(w) and is_number(h) and w > 0 and h > 0 and w <= @side and h <= @side do
    o = opts |> Vole.Options.check!([:title, :lang, :fonts]) |> Map.new()
    Pages.words!(o, [:title, :lang])
    calls = Pages.calls(items, {w, h}, o[:fonts] && Items.new(o.fonts).named)
    {body, st} = draw(calls, Map.merge(Pages.start(), %{defs: [], names: MapSet.new(), made: %{}, edge: 1}))
    size = [number(w), " ", number(h)]
    IO.iodata_to_binary([~s(<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"), if(o[:lang], do: [~s( xml:lang="), text(o.lang), ?"], else: ""),
      ~s( width="), number(w), ~s(" height="), number(h), ~s(" viewBox="0 0 ), size, ~s(" style="isolation:isolate">\n), if(o[:title], do: ["<title>", text(o.title), "</title>\n"], else: ""),
      if(st.defs != [], do: ["<defs>\n", Enum.reverse(st.defs), "</defs>\n"], else: ""), body, "</svg>\n"])
  end
  defp made(_, size, _), do: raise(ArgumentError, "the size of an SVG is {width, height} with sides of more than 0 and at most #{@side}, and not #{inspect(size, limit: 5)}")

  # No text can end its element or its attribute, and a character that XML forbids has another one in its place.
  defp text(value) do
    value |> String.replace(~r/[^\t\n\r\x{20}-\x{D7FF}\x{E000}-\x{FFFD}\x{10000}-\x{10FFFF}]/u, "\uFFFD")
    |> String.replace(["&", "<", ">", "\""], &%{"&" => "&amp;", "<" => "&lt;", ">" => "&gt;", "\"" => "&quot;"}[&1])
  end

  # ---- Definitions

  # `rest` is the element with no `<`, no name of its tag and no `id`.
  defp define(st, tag, rest) do
    rest = IO.iodata_to_binary(rest)
    <<name::binary-9, _::binary>> = :erlang.md5([tag, rest])
    name = "v" <> Base.url_encode64(name)
    if name in st.names, do: {name, st}, else: {name, spend(%{st | names: MapSet.put(st.names, name), defs: [["<", tag, ~s( id="), name, ?", rest, "\n"] | st.defs]}, byte_size(rest))}
  end
  defp once(st, key, make) do
    case st.made do
      %{^key => name} -> {name, st}
      _ -> with({name, st} <- make.(st), do: {name, %{st | made: Map.put(st.made, key, name)}})
    end
  end
  defp again(name, more), do: [~s(<use xlink:href="#), name, ?", more, "/>"]
  defp url(name), do: ["url(#", name, ")"]

  # ---- The calls

  defp draw(calls, st), do: Enum.map_reduce(calls, st, &call/2)
  # Bytes in one piece, because a list with each number needs ten times the memory.
  defp done(parts, st) do
    bytes = IO.iodata_to_binary(parts)
    {bytes, spend(st, byte_size(bytes))}
  end
  defp group(st, more, calls) do
    {start, st} = done(["<g", more, ">\n"], st)
    {inner, st} = draw(calls, st)
    {[start, inner, "</g>\n"], st}
  end

  defp call({:fill, steps, rule, m, paint, _} = call, st) do
    {ink, st} = paint(paint, "fill", call, st)
    done(["<path", path(steps), if(rule == :even_odd, do: ~s( fill-rule="evenodd"), else: ""), ink, matrix(m), "/>\n"], st)
  end
  defp call({:stroke, steps, {width, how}, m, paint, _} = call, st) do
    {ink, st} = paint(paint, "stroke", call, st)
    dash = with({list, from} <- how.dash, do: [attr("stroke-dasharray", Pages.numbers(list)), attr("stroke-dashoffset", number(from))]) || ""
    # A limit under 1 is an error in a file, and has no other corners than 1.
    line = [attr("stroke-width", number(width)), attr("stroke-linecap", "#{how.cap}"), attr("stroke-linejoin", "#{how.join}"), attr("stroke-miterlimit", number(max(how.miter, 1))), dash]
    done(["<path", path(steps), ~s( fill="none"), ink, line, matrix(m), "/>\n"], st)
  end
  defp call({:clip, _, _, _, _} = call, st), do: clipped(call, "", st)
  defp call({:group, how, calls}, st), do: picture(how, calls, "", st)
  defp call({:link, _, _, _} = call, st), do: linked(call, "", st)
  # The numbers of the filter are those of the group, and the calls in it have the numbers of the page.
  defp call({:filter, what, m, calls, _} = call, st) do
    case Pages.own(call) do
      nil -> {"", st}
      box ->
        way = case what do
          {:blur, s} -> ["<feGaussianBlur", attr("stdDeviation", number(s))]
          {:shadow, {x, y}, s, color} -> ["<feDropShadow", attr("dx", number(x)), attr("dy", number(y)), attr("stdDeviation", number(s)), color("flood-color", "flood-opacity", color)]
        end
        {name, st} = define(st, "filter", [~s( filterUnits="userSpaceOnUse"), box(box), ~s( color-interpolation-filters="sRGB">), way, "/></filter>"])
        {inner, st} = group(st, matrix(Pages.back(m)), calls)
        {["<g", attr("filter", url(name)), matrix(m), ">", inner, "</g>\n"], st}
    end
  end
  # The picture of an emoji is a group, so an alpha is that of the whole one.
  defp call({:part, key, _, m, alpha}, st) do
    {name, st} = once(st, {:part, key}, fn st ->
      {inner, own} = draw(Pages.part(key), %{st | edge: @space})
      define(%{own | edge: st.edge}, "g", [~s( style="isolation:isolate">), inner, "</g>"])
    end)
    done([again(name, [matrix(m), alpha(alpha)]), "\n"], st)
  end
  defp call({:image, photo, {x, y, w, h}, {px, py, pw, ph} = part, how, m, _}, st) do
    # The pixels that the part touches. One that ends inside of a pixel gets a clip.
    {l, t, r, b} = cut = {floor(px), floor(py), ceil(px + pw), ceil(py + ph)}
    {name, st} = image(st, photo, cut, how.filter)
    {sx, sy} = {w / pw, h / ph}
    one = again(name, [matrix(Pages.times(m, {sx, 0, 0, sy, x + (l - px) * sx, y + (t - py) * sy})), alpha(how.alpha)])
    if {l, t, r - l, b - t} == part do
      done([one, "\n"], st)
    else
      {clip, st} = clip(st, [from: {x, y}, line: {x + w, y}, line: {x + w, y + h}, line: {x, y + h}, close: true], :nonzero, m)
      done(["<g", clip, ">", one, "</g>\n"], st)
    end
  end
  # Those beside each other with one color are one path with one direction, so no line shows between them.
  defp call({:triangles, points, m, item}, st) do
    points |> Enum.chunk_every(3) |> Enum.chunk_by(fn all -> all |> Enum.map(&elem(&1, 1)) |> Enum.uniq() end) |> Enum.map_reduce(st, fn all, st ->
      color = case Enum.uniq(for(three <- all, {_, color} <- three, do: color)) do
        [color] -> color
        _ -> Pages.no!(item, "a triangle with more than one color has no form in an SVG")
      end
      steps = for [{{a, b} = p, _}, {{c, d} = q, _}, {{e, f} = r, _}] <- all, {q, r} = if((c - a) * (f - b) < (e - a) * (d - b), do: {r, q}, else: {q, r}), step <- [from: p, line: q, line: r, close: true], do: step
      call({:fill, steps, :nonzero, m, {:color, color}, item}, st)
    end)
  end
  # Nobody sees them, and `:words` has their characters.
  defp call({:glyphs, _, _, _, nil, _}, st), do: {"", st}
  defp call({:glyphs, {face, size, [{_, {x, y}, _} | _] = glyphs}, box, m, paint, item} = call, st) do
    Pages.open!(face, glyphs, item)
    k = size / Subset.upm(Runs.face!(face))
    {letters, st} = Enum.flat_map_reduce(glyphs, st, fn {g, {a, b}, _}, st ->
      case letter(st, face, g) do
        {nil, st} -> {[], st}
        {name, st} -> with({one, st} <- done(again(name, [attr("x", tenth((a - x) / k)), if(b != y, do: attr("y", tenth((b - y) / k)), else: "")]), st), do: {[one], st})
      end
    end)
    at = {k, 0, 0, k, x, y}
    case paint do
      _ when letters == [] -> {"", st}
      {:color, _} -> with({ink, st} <- paint(paint, "fill", call, st), do: {["<g", ink, matrix(Pages.times(m, at)), ">", letters, "</g>\n"], st})
      # A gradient in a `use` has the numbers of that letter. So this is its box, with the letters as a clip.
      _ ->
        {ink, st} = paint(paint, "fill", call, st)
        {clip, st} = define(st, "clipPath", [matrix(at), ">", letters, "</clipPath>"])
        done(["<rect", box(box), ink, attr("clip-path", url(clip)), matrix(m), "/>\n"], st)
    end
  end
  # A text with no color, for search and for a reader of the screen. No font has to have the same widths, so it says how long it is.
  defp call({:words, words, {x, y, width, size}, m}, st) do
    words = words |> String.split() |> Enum.join(" ")
    if words == "" or width <= 0, do: {"", st}, else: done(["<text", attr("x", number(x)), attr("y", number(y)), attr("font-size", number(size)), attr("textLength", number(width)), ~s( lengthAdjust="spacingAndGlyphs" fill="none"), matrix(m), ">", text(words), "</text>\n"], st)
  end

  # An element with a clip is a picture of its own, so a blend inside of it would find nothing below. So a group with a blend has the clip itself, and a clip around one with a blend is a part of that one.
  defp clipped({:clip, steps, rule, m, calls}, outer, st) do
    {clip, st} = clip(st, steps, rule, m, outer)
    pieces(calls, clip, st)
  end
  defp pieces(calls, clip, st) do
    calls |> Enum.with_index() |> Enum.chunk_by(fn {call, i} -> if(blend?(call), do: i) end) |> Enum.map_reduce(st, fn all, st ->
      case Enum.map(all, &elem(&1, 0)) do
        [{:clip, _, _, _, _} = call] -> if(blend?(call), do: clipped(call, clip, st), else: group(st, clip, [call]))
        [{:group, %{blend: blend} = how, calls}] when blend != :over -> picture(how, calls, clip, st)
        [{:link, _, _, _} = call] -> if(blend?(call), do: linked(call, clip, st), else: group(st, clip, [call]))
        calls -> group(st, clip, calls)
      end
    end)
  end
  defp blend?({:clip, _, _, _, calls}), do: Enum.any?(calls, &blend?/1)
  defp blend?({:link, _, _, calls}), do: Enum.any?(calls, &blend?/1)
  defp blend?({:group, how, _}), do: how.blend != :over
  defp blend?(_), do: false
  defp clip(st, steps, rule, m, outer \\ "") do
    {name, st} = define(st, "clipPath", [outer, "><path", path(steps), if(rule == :even_odd, do: ~s( clip-rule="evenodd"), else: ""), matrix(m), "/></clipPath>"])
    {attr("clip-path", url(name)), st}
  end

  # A link is no picture of its own, so it has no clip, and what is in it has the clip. Letters have gaps, so all of its place takes the click.
  defp linked({:link, url, steps, calls}, clip, st) do
    {start, st} = done([~s(<a xlink:href="), text(url), ~s("><path), path(steps), ~s( fill="none" pointer-events="all"), clip, "/>\n"], st)
    {inner, st} = if(clip == "", do: draw(calls, st), else: pieces(calls, clip, st))
    {[start, inner, "</a>\n"], st}
  end

  # A group with no blend says that it is one, because an opacity of nearly 1 is 1 in the file.
  defp picture(how, calls, clip, st) do
    {mask, st} = if(how.mask, do: mask(how, Pages.box(calls), st), else: {"", st})
    style = if(how.blend == :over, do: "isolation:isolate", else: "mix-blend-mode:#{String.replace("#{how.blend}", "_", "-")}")
    group(st, [alpha(how.opacity), attr("style", style), clip, mask], calls)
  end

  # What counts in a mask is its alpha. One that is turned around is white, and black where the mask is, because there the light counts.
  defp mask(_, nil, st), do: {"", st}
  defp mask(%{mask: calls, out: out}, {l, t, r, b}, st) do
    box = box({l - st.edge, t - st.edge, r + st.edge, b + st.edge})
    {inner, st} = draw(calls, st)
    {name, st} = define(st, "mask", [~s( mask-type="alpha" maskUnits="userSpaceOnUse"), box, ">", inner, "</mask>"])
    {name, st} = if(out, do: define(st, "mask", [~s( maskUnits="userSpaceOnUse"), box, "><rect", box, ~s( fill="#fff"/><rect), box, ~s( mask="), url(name), ~s("/></mask>)]), else: {name, st})
    {attr("mask", url(name)), st}
  end

  # The path of a glyph in the units of its font, with one digit behind the point. That is a tenth of a thousandth of the size, or less.
  defp letter(st, face, g) do
    once(st, {:letter, face, g}, fn st ->
      case Pages.letter(face, g) do
        {"", _} -> {nil, st}
        _ -> define(st, "path", [path(Pages.outline(face, Subset.upm(Runs.face!(face)), g), &tenth/1), "/>"])
      end
    end)
  end

  defp image(st, photo, {l, t, r, b} = cut, filter) do
    once(st, {:image, photo.id, cut, filter}, fn st ->
      {bytes, st} = Pages.cut(st, photo, cut)
      pixels(st, r - l, b - t, bytes, filter)
    end)
  end
  defp pixels(st, w, h, bytes, filter), do: define(st, "image", [attr("width", number(w)), attr("height", number(h)), if(filter == :nearest, do: ~s( image-rendering="pixelated"), else: ""), ~s( xlink:href="data:image/png;base64,), Base.encode64(Png.pack(w, bytes)), ~s("/>)])
  # The whole cell of a paint as one image. Between images beside each other a program can show a thin line.
  defp tile(st, photo, {w, h}, extend, {l, t, r, b} = cell, filter) do
    once(st, {:tile, photo.id, extend, cell, filter}, fn st ->
      {bytes, st} = Pages.cut(st, photo, {0, 0, w, h})
      rows = for <<row::binary-size(^w)-unit(32) <- bytes>> do
        if extend == :mirror, do: row <> for(i <- (w - 1)..0//-1, into: <<>>, do: binary_part(row, i * 4, 4)),
          else: :binary.copy(binary_part(row, 0, 4), -l) <> row <> :binary.copy(binary_part(row, w * 4 - 4, 4), r - w)
      end
      rows = if(extend == :mirror, do: [rows, Enum.reverse(rows)], else: [List.duplicate(hd(rows), -t), rows, List.duplicate(List.last(rows), b - h)])
      st |> spend((r - l) * (b - t) * 4) |> pixels(r - l, b - t, IO.iodata_to_binary(rows), filter)
    end)
  end

  # ---- Paints

  # The attributes for a fill or a stroke.
  defp paint({:color, color}, way, _, st), do: {color(way, way <> "-opacity", color), st}
  defp paint({:image, photo, own, extend, filter}, way, call, st) do
    {_, {w, h}, _, _} = Vole.Paints.image(photo, filter)
    {{l, t, r, b} = cell, parts} = Pages.cell(extend, {w, h}, Pages.box_in(call, own))
    {l, t, r, b} = cell = if(extend == :pad, do: {floor(l), floor(t), ceil(r), ceil(b)}, else: cell)
    {parts, st} = if extend != :repeat and (r - l) * (b - t) <= @cell do
      with({name, st} <- tile(st, photo, {w, h}, extend, cell, filter), do: {again(name, ""), st})
    else
      Enum.map_reduce(parts, st, fn {{x0, y0, x1, y1} = cut, {x, y, w, h}}, st ->
        with({name, st} <- image(st, photo, cut, filter), do: {again(name, matrix({w / (x1 - x0), 0, 0, h / (y1 - y0), x - l, y - t})), st})
      end)
    end
    # What is in a pattern counts from its corner, so the corner is 0 and the matrix brings it to its place.
    {name, st} = define(st, "pattern", [~s( patternUnits="userSpaceOnUse"), box({0, 0, r - l, b - t}), matrix(Pages.times(own, {1, 0, 0, 1, l, t}), "patternTransform"), ">", parts, "</pattern>"])
    {attr(way, url(name)), st}
  end
  # The first circle must be inside of the second one, so they change their places when it is the other way around.
  defp paint({{:circles, d, r, e}, own, extend, stops}, way, call, st) when d >= abs(e) do
    st.edge == @space || Pages.no!(elem(call, tuple_size(call) - 1), "an SVG has a gradient between two circles only when one is inside of the other and does not touch it")
    # An emoji never raises. As in SVG 1.1, the smaller circle moves until it is inside of the larger one.
    own = if(e > 0, do: Pages.times(own, {1, 0, 0, 1, d - 0.99 * e, 0}), else: own)
    if(e == 0, do: paint({:color, stops |> List.last() |> elem(1)}, way, call, st), else: paint({{:circles, 0.99 * abs(e), r, e}, own, extend, stops}, way, call, st))
  end
  defp paint({kind, own, extend, stops}, way, _, st) do
    {tag, place, stops} = case kind do
      :line -> {"linearGradient", ~s( x1="0" y1="0" x2="1" y2="0"), stops}
      :circle -> {"radialGradient", ~s( cx="0" cy="0" r="1"), stops}
      {:circles, d, r, e} when e > 0 -> two(extend, {d, r + e}, {0, r}, stops)
      {:circles, d, r, e} -> two(extend, {0, r}, {d, r + e}, for({p, color} <- Enum.reverse(stops), do: {1 - p, color}))
    end
    stops = for {p, color} <- stops, do: ["<stop", attr("offset", number(p)), color("stop-color", "stop-opacity", color), "/>"]
    spread = %{pad: "", repeat: ~s( spreadMethod="repeat"), mirror: ~s( spreadMethod="reflect")}[extend]
    {name, st} = define(st, tag, [~s( gradientUnits="userSpaceOnUse"), place, spread, matrix(own, "gradientTransform"), ">", stops, "</", tag, ">"])
    {attr(way, url(name)), st}
  end

  # From the second circle, which is inside, to the first one. Some programs do not know `fr`. One that does not repeat has only its first color before the second circle, so it begins at the radius 0.
  defp two(:pad, {x, r}, {from, r2}, stops) when r2 > 0 do
    before = r2 / (r - r2)
    two(:pad, {x, r}, {from - (x - from) * before, 0}, for({p, color} <- stops, do: {(p + before) / (1 + before), color}))
  end
  defp two(_, {x, r}, {from, r2}, stops), do: {"radialGradient", [attr("cx", number(x)), ~s( cy="0"), attr("r", number(r)), attr("fx", number(from)), ~s( fy="0"), if(r2 > 0, do: attr("fr", number(r2)), else: "")], stops}

  # ---- Bytes

  defp attr(name, value), do: [?\s, name, ?=, ?", value, ?"]
  defp alpha(alpha), do: if(alpha == 1, do: "", else: attr("opacity", number(alpha)))
  defp color(name, opacity, {r, g, b, a}), do: [attr(name, ["#", for(v <- [r, g, b], do: Base.encode16(<<round(min(max(v, 0), 1) * 255)>>, case: :lower))]), if(a == 1, do: "", else: attr(opacity, number(a)))]
  defp box({l, t, r, b}), do: [attr("x", number(l)), attr("y", number(t)), attr("width", number(r - l)), attr("height", number(b - t))]
  defp matrix(m, name \\ "transform")
  defp matrix(m, _) when m == @here, do: ""
  defp matrix({1.0, +0.0, +0.0, 1.0, x, y}, name), do: attr(name, ["translate(", number(x), " ", number(y), ")"])
  defp matrix(m, name), do: attr(name, ["matrix(", Pages.numbers(m), ")"])
  defp tenth(v), do: number(Float.round(v / 1, 1))
  defp path(steps, number \\ &number/1) do
    point = fn {x, y} -> [number.(x), " ", number.(y)] end
    attr("d", for step <- steps do
      case step do
        {:from, p} -> ["M", point.(p)]
        {:line, p} -> ["L", point.(p)]
        {:curve, {c, p}} -> ["Q", point.(c), " ", point.(p)]
        {:curve, {c, d, p}} -> ["C", point.(c), " ", point.(d), " ", point.(p)]
        {:close, true} -> "Z"
      end
    end)
  end
end
