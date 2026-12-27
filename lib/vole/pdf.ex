defmodule Vole.Pdf do
  @moduledoc false
  # Writes the calls of `Vole.Pages` as a PDF 1.7 (ISO 32000-1).
  #
  # Each page and each form (a picture inside of the file) has y up and the same numbers, with one point for a pixel. So a gradient, a mask and a group need no other matrix than that of their page.
  # All that changes the state of the page stands between `q` and `Q`.
  #
  # The state: `n` is the number of the last object, `objects` has their bytes, `made` the number of each one that can come again, `uses` the names that this page or form needs, `base` the matrix of the page,
  # `size` its size, `photos` and `room` those of `Vole.Pages.start/0`, and `fonts` for each face its number, the glyphs that it needs (true for one that somebody sees),
  # and their characters, see `clusters/3`. `links` are those of this page, the last one first, and `cut` is the box in which a link can be, or nil. In the picture of an emoji, `part` has the space around the things in it, else it is nil.
  import Bitwise
  import Vole.Pages, only: [number: 1, numbers: 1, spend: 2]
  alias Vole.{Font, Items, Pages, Png}
  alias Vole.Font.Subset
  alias Vole.Text.Runs

  # Other programs do not show a page with a longer side.
  @side 14_400
  # The stops of a gradient that repeats.
  @stops 4096
  # A quarter of the size of an emoji, which is one pixel of a text with four of them.
  @space 256
  # shortcut: larger images with alpha keep the black of their clear pixels, see `bleed/2`. It takes up to 1 s and about 100 MB for a million of them, so more need another way.
  @bleed 1_048_576
  @step 1 <<< 24
  @far 1 <<< 56
  @blends %{over: "Normal", multiply: "Multiply", screen: "Screen", overlay: "Overlay", darken: "Darken", lighten: "Lighten", color_dodge: "ColorDodge", color_burn: "ColorBurn",
    hard_light: "HardLight", soft_light: "SoftLight", difference: "Difference", exclusion: "Exclusion", hue: "Hue", saturation: "Saturation", color: "Color", luminosity: "Luminosity"}
  @kinds %{state: "ExtGState", pattern: "Pattern", shading: "Shading", form: "XObject", font: "Font"}

  # A glyph has at most so many bytes of characters in the table of its font. Programs hold less there than behind `/ActualText`.
  @text 100

  @doc "The bytes of the file. See `Vole.pdf/2`."
  def write(pages, opts), do: Pages.file(fn -> made(pages, opts) end)
  defp made(pages, opts) do
    o = opts |> Vole.Options.check!([:title, :author, :lang, :date, :fonts]) |> Map.new()
    head = info(o)
    is_list(pages) and pages != [] || raise ArgumentError, "the pages of a PDF are a list of {items, {width, height}} with one at least, and not #{inspect(pages, limit: 5)}"
    # The first objects are the catalog, the list of the pages and the info.
    st = Map.merge(Pages.start(), %{n: 3, objects: %{}, made: %{}, uses: MapSet.new(), base: nil, size: nil, cut: nil, fonts: %{}, links: [], part: nil, named: o[:fonts] && Items.new(o.fonts).named})
    {kids, st} = Enum.map_reduce(Vole.Options.proper!(pages, "the pages of a PDF are a list"), st, &page/2)
    st = st.fonts |> Enum.sort_by(fn {_, font} -> font.n end) |> Enum.reduce(st, &font/2)
    lang = if(o[:lang], do: ["/Lang ", text(o.lang)], else: "")
    st = object(st, 1, ["<< /Type /Catalog /Pages 2 0 R ", lang, " >>"])
    st = object(st, 2, ["<< /Type /Pages /Count #{length(kids)} /Kids [", Enum.map(kids, &"#{&1} 0 R "), "] >>"])
    file(object(st, 3, ["<< ", head, " >>"]))
  end

  defp info(o) do
    Pages.words!(o, [:title, :author, :lang])
    date = case o[:date] do
      nil -> ""
      %DateTime{} = date -> ["/CreationDate (D:", date |> DateTime.shift_zone!("Etc/UTC") |> Calendar.strftime("%Y%m%d%H%M%S"), "Z) "]
      other -> raise ArgumentError, "date: is a DateTime, and not #{inspect(other, limit: 5)}"
    end
    [for({key, name} <- [title: "Title", author: "Author"], value = o[key], do: ["/", name, " ", text(value), " "]), date]
  end
  # As hex digits, so nothing in a text can end it.
  defp text(value), do: ["<FEFF", utf16(value), ">"]
  defp utf16(value), do: value |> :unicode.characters_to_binary(:utf8, {:utf16, :big}) |> Base.encode16()

  # The objects one after the other, and then the table with their places.
  defp file(st) do
    head = "%PDF-1.7\n%\xE2\xE3\xCF\xD3\n"
    {bodies, {places, at}} = Enum.map_reduce(1..st.n, {[], byte_size(head)}, fn n, {places, at} ->
      body = IO.iodata_to_binary(["#{n} 0 obj\n", st.objects[n], "\nendobj\n"])
      {body, {[at | places], at + byte_size(body)}}
    end)
    table = for at <- Enum.reverse(places), do: [at |> Integer.to_string() |> String.pad_leading(10, "0"), " 00000 n \n"]
    IO.iodata_to_binary([head, bodies, "xref\n0 #{st.n + 1}\n0000000000 65535 f \n", table, "trailer\n<< /Size #{st.n + 1} /Root 1 0 R /Info 3 0 R >>\nstartxref\n#{at}\n%%EOF\n"])
  end

  defp page({items, {w, h}}, st) when is_number(w) and is_number(h) and w > 0 and h > 0 and w <= @side and h <= @side do
    calls = Pages.calls(items, {w, h}, st.named)
    {bytes, uses, st} = content(calls, %{st | base: {1, 0, 0, -1, 0, h}, size: {w, h}, cut: {0, 0, w, h}, links: []})
    {n, st} = stream(st, "", bytes)
    {links, st} = st.links |> Enum.reverse() |> Enum.map_reduce(st, &link/2)
    object(st, ["<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ", numbers([w, h]), "] /Group << /S /Transparency /CS /DeviceRGB >> /Resources ", uses, " /Contents #{n} 0 R ", if(links != [], do: ["/Annots [", Enum.map(links, &"#{&1} 0 R "), "] "], else: ""), ">>"])
  end
  defp page(other, _), do: raise(ArgumentError, "a page of a PDF is {items, {width, height}} with sides of more than 0 and at most #{@side}, and not #{inspect(other, limit: 5)}")

  # The address is ASCII, see `Vole.Drawing`, and only these three characters can end it.
  defp link({url, box}, st) do
    object(st, ["<< /Type /Annot /Subtype /Link /Rect [", numbers(box), "] /Border [0 0 0] /A << /S /URI /URI (", String.replace(url, ["\\", "(", ")"], &("\\" <> &1)), ") >> >>"])
  end

  # ---- Objects

  defp object(st, body), do: with(n <- st.n + 1, do: {n, object(%{st | n: n}, n, body)})
  defp object(st, n, body), do: with(body <- IO.iodata_to_binary(body), do: spend(%{st | objects: Map.put(st.objects, n, body)}, byte_size(body)))
  defp stream(st, head, bytes) do
    packed = :zlib.compress(bytes)
    # The bytes before they were packed count already.
    object(spend(st, -byte_size(packed)), ["<< ", head, " /Filter /FlateDecode /Length #{byte_size(packed)} >>\nstream\n", packed, "\nendstream"])
  end
  # The number of an object that is there one time for each key.
  defp once(st, key, make) do
    case st.made do
      %{^key => n} -> {n, st}
      _ -> with({n, st} <- make.(st), do: {n, %{st | made: Map.put(st.made, key, n)}})
    end
  end
  defp uses(st, kind, n), do: {name(kind, n), %{st | uses: MapSet.put(st.uses, {kind, n})}}
  defp name(kind, n), do: "/#{binary_part(@kinds[kind], 0, 1)}#{n}"

  # The bytes of calls for a page or a form, and the names in it.
  defp content(calls, st), do: inside(st, &draw(calls, &1))
  defp inside(st, make) do
    {bytes, own} = make.(%{st | uses: MapSet.new()})
    uses = own.uses |> Enum.sort() |> Enum.group_by(fn {kind, _} -> @kinds[kind] end) |> Enum.map(fn {kind, all} -> ["/", kind, " << ", for({kind, n} <- all, do: [name(kind, n), " #{n} 0 R "]), ">> "] end)
    {bytes, ["<< ", uses, ">>"], %{own | uses: st.uses}}
  end
  # A picture inside of the file, for this box of the page.
  defp form(st, box, space, make) do
    {bytes, uses, st} = inside(st, make)
    # One point more, because a program can cut at a whole pixel. A pixel is much more in an emoji, whose text has the size 1024.
    {l, t, r, b} = box || {0, 0, 0, 0}
    {w, h} = st.size
    more = st.part || 1
    {low, wide, high} = if(st.part, do: {-more, w + more, h + more}, else: {0, w, h})
    box = [max(l - more, low), max(h - b - more, low), min(r + more, wide), min(h - t + more, high)]
    stream(st, ["/Type /XObject /Subtype /Form /BBox [", numbers(box), "] /Group << /S /Transparency /I true /CS /", space, " >> /Resources ", uses], bytes)
  end

  # ---- The calls

  defp draw(calls, st), do: Enum.map_reduce(calls, st, &call/2)
  # Bytes in one piece, because a list with each number needs ten times the memory.
  defp done(parts, st) do
    bytes = IO.iodata_to_binary(parts)
    {bytes, spend(st, byte_size(bytes))}
  end

  defp call({:fill, steps, rule, m, paint, _} = call, st) do
    m = Pages.times(st.base, m)
    {how, st} = paint(paint, :fill, m, call, st)
    done(["q ", how, path(steps, m), if(rule == :even_odd, do: "f*", else: "f"), " Q\n"], st)
  end
  defp call({:stroke, steps, {width, how}, m, paint, _} = call, st) do
    m = Pages.times(st.base, m)
    {ink, st} = paint(paint, :stroke, m, call, st)
    dash = with({list, from} <- how.dash, do: ["[", numbers(list), "] ", number(from), " d "]) || ""
    line = [number(width), " w ", %{butt: "0", round: "1", square: "2"}[how.cap], " J ", %{miter: "0", round: "1", bevel: "2"}[how.join], " j ", number(how.miter), " M ", dash]
    done(["q ", ink, line, matrix(m), " cm ", path(steps, nil), "S Q\n"], st)
  end
  defp call({:clip, steps, rule, m, calls}, st) do
    {start, st} = done(["q ", path(steps, Pages.times(st.base, m)), if(rule == :even_odd, do: "W* n\n", else: "W n\n")], st)
    {inner, own} = draw(calls, %{st | cut: Pages.within(st.cut, steps, m)})
    {[start, inner, "Q\n"], %{own | cut: st.cut}}
  end
  defp call({:group, how, calls}, st) do
    {kind, masks} = if(how.out, do: {"Luminosity", around(how.mask, st)}, else: {"Alpha", how.mask})
    {mask, st} = if(masks, do: form(st, Pages.box(masks), "DeviceRGB", &draw(masks, &1)), else: {nil, st})
    {n, st} = form(st, Pages.box(calls), "DeviceRGB", &draw(calls, &1))
    {state, st} = state(st, how.opacity, [if(how.blend != :over, do: "/BM /#{@blends[how.blend]} ", else: ""), if(mask, do: mask(kind, mask), else: "")])
    {form, st} = uses(st, :form, n)
    done(["q ", state, form, " Do Q\n"], st)
  end
  # The part of it on the page and in the clips around it, with y up. One beside them is none.
  defp call({:link, url, steps, calls}, st) do
    {bytes, st} = draw(calls, st)
    {_, h} = st.size
    {bytes, with({l, t, r, b} <- Pages.within(st.cut, steps, {1, 0, 0, 1, 0, 0}), do: %{st | links: [{url, [l, h - b, r, h - t]} | st.links]}, else: (_ -> st))}
  end
  # The picture of an emoji is a group, so an alpha is that of the whole one.
  defp call({:part, key, {w, h}, m, alpha}, st) do
    up = {1, 0, 0, -1, 0, h}
    {n, st} = once(st, {:part, key}, fn st ->
      {n, own} = form(%{st | base: up, size: {w, h}, part: @space}, {0, 0, w, h}, "DeviceRGB", &draw(Pages.part(key), &1))
      {n, %{own | base: st.base, size: st.size, part: st.part}}
    end)
    {state, st} = state(st, alpha, "")
    {name, st} = uses(st, :form, n)
    done(["q ", state, st.base |> Pages.times(m) |> Pages.times(up) |> matrix(), " cm ", name, " Do Q\n"], st)
  end
  defp call({:image, photo, {x, y, w, h}, {px, py, pw, ph} = part, how, m, _}, st) do
    # The pixels that the part touches. One that ends inside of a pixel gets a clip.
    {l, t, r, b} = cut = {floor(px), floor(py), ceil(px + pw), ceil(py + ph)}
    {n, st} = image(st, photo, cut, how.filter)
    m = Pages.times(st.base, m)
    clip = if({l, t, r - l, b - t} == part, do: "", else: [path([from: {x, y}, line: {x + w, y}, line: {x + w, y + h}, line: {x, y + h}, close: true], m), "W n "])
    {sx, sy} = {w / pw, h / ph}
    {state, st} = state(st, how.alpha, "")
    {name, st} = uses(st, :form, n)
    done(["q ", clip, state, matrix(Pages.times(m, seat(x + (l - px) * sx, y + (t - py) * sy, (r - l) * sx, (b - t) * sy))), " cm ", name, " Do Q\n"], st)
  end
  defp call({:triangles, points, m, _}, st) do
    m = Pages.times(st.base, m)
    points = for {p, color} <- points, do: {Pages.at(m, p), color}
    {{l, r}, {t, b}} = {points |> Enum.map(&elem(elem(&1, 0), 0)) |> Enum.min_max(), points |> Enum.map(&elem(elem(&1, 0), 1)) |> Enum.min_max()}
    {w, h} = {max(r - l, 1), max(b - t, 1)}
    bytes = for {{x, y}, {r, g, b, _}} <- points, into: <<>>, do: <<0, round((x - l) / w * 0xFFFFFFFF)::32, round((y - t) / h * 0xFFFFFFFF)::32, round(r * 255), round(g * 255), round(b * 255)>>
    {n, st} = st |> spend(byte_size(bytes)) |> stream(["/ShadingType 4 /ColorSpace /DeviceRGB /BitsPerCoordinate 32 /BitsPerComponent 8 /BitsPerFlag 8 /Decode [", numbers([l, l + w, t, t + h]), " 0 1 0 1 0 1]"], bytes)
    {name, st} = uses(st, :shading, n)
    done([name, " sh\n"], st)
  end

  defp call({:glyphs, {face, size, [{_, {x, y}, _} | _] = glyphs}, _, m, paint, item} = call, st) do
    m = Pages.times(st.base, m)
    {ink, st} = if(paint, do: paint(paint, :fill, m, call, st), else: {"3 Tr ", st})
    font = Runs.face!(face)
    # The number of the font is known at its first letter, and its objects come at the end.
    st = if(is_map_key(st.fonts, face), do: st, else: %{st | n: st.n + 1, fonts: Map.put(st.fonts, face, %{n: st.n + 1, glyphs: %{}, letters: %{}, firsts: %{}})})
    if paint, do: Pages.open!(face, glyphs, item)
    {name, st} = uses(st, :font, st.fonts[face].n)
    {letters, own} = clusters(glyphs, font, st.fonts[face])
    # In thousandths of the size, as the widths of the file. `pen` is where the last letter ended in the numbers of the file, so no error adds up.
    {words, _} = Enum.flat_map_reduce(letters, {0, 0}, fn {glyphs, text}, at ->
      {words, at} = Enum.flat_map_reduce(glyphs, at, fn {g, {a, b}, _}, {pen, high} ->
        {to, up} = {(a - x) * 1000 / size, y - b}
        gap = round(pen - to)
        {if(abs(up - high) > size * 0.0005, do: [{:up, up}], else: []) ++ if(gap != 0, do: [{:in, Integer.to_string(gap)}], else: []) ++ [{:in, ["<", Base.encode16(<<g::16>>), ">"]}],
         {pen - gap + wide(font, g), if(abs(up - high) > size * 0.0005, do: up, else: high)}}
      end)
      {if(text, do: [{:out, ["/Span << /ActualText ", text(text), " >> BDC "]}] ++ words ++ [{:out, "EMC "}], else: words), at}
    end)
    words = words |> Enum.chunk_by(&elem(&1, 0)) |> Enum.map(fn
      [{:in, _} | _] = list -> ["[", Enum.map(list, &elem(&1, 1)), "] TJ "]
      [{:up, _} | _] = list -> [list |> List.last() |> elem(1) |> number(), " Ts "]
      list -> Enum.map(list, &elem(&1, 1))
    end)
    st = put_in(st.fonts[face], %{own | glyphs: for({g, _, _} <- glyphs, into: own.glyphs, do: {g, paint != nil or own.glyphs[g] == true})})
    done(["q ", ink, "BT ", name, " ", number(size), " Tf ", matrix(Pages.times(m, {1, 0, 0, -1, x, y})), " Tm ", words, "ET Q\n"], st)
  end
  # The letters have their characters.
  defp call({:words, _, _, _}, st), do: {"", st}
  defp call({:filter, _, _, _, item}, _), do: Pages.no!(item, "a PDF has no blur")
  defp wide(font, g), do: Font.advance(font, g) * 1000

  # The glyphs of a run as `{glyphs, text}`. The text is nil when the table of the font has it: that has the first characters of each glyph in `letters`.
  # Of a letter with marks, the letter has all characters and the marks have none, so a program does not take a mark for the end of a word. `firsts` has the first character of the widest glyph, which most often is its own one.
  defp clusters([], _, own), do: {[], own}
  defp clusters([{g, _, text} = one | rest], font, own) do
    {more, rest} = Enum.split_while(rest, &(elem(&1, 2) == nil))
    text = text || ""
    {parts, own} = cond do
      more != [] ->
        {base, _, _} = Enum.max_by([one | more], &Font.advance(font, elem(&1, 0)))
        {before, [base | others]} = Enum.split_while([one | more], &(elem(&1, 0) != base))
        firsts = if(text == "", do: own.firsts, else: Map.put_new(own.firsts, elem(base, 0), text |> String.next_codepoint() |> elem(0)))
        marks? = Enum.all?(before ++ others, &(Font.advance(font, elem(&1, 0)) == 0))
        {if(marks?, do: [{before, ""}, {[base], text}, {others, ""}], else: [{[one | more], text}]), %{own | firsts: firsts}}
      byte_size(text) > @text or Map.get(own.letters, g, text) != text -> {[{[one], text}], own}
      true -> {[{[one], nil}], %{own | letters: Map.put(own.letters, g, text)}}
    end
    {letters, own} = clusters(rest, font, own)
    {for({[_ | _], _} = part <- parts, do: part) ++ letters, own}
  end

  # The opacity and more words of the state for all that follows, or nothing.
  defp state(st, alpha, "") when alpha == 1, do: {"", st}
  defp state(st, alpha, ["", ""]) when alpha == 1, do: {"", st}
  defp state(st, alpha, more) do
    a = number(alpha)
    body = IO.iodata_to_binary(["<< /ca ", a, " /CA ", a, " ", more, ">>"])
    {n, st} = once(st, body, &object(&1, body))
    {name, st} = uses(st, :state, n)
    {[name, " gs "], st}
  end
  defp mask(kind, n), do: "/SMask << /Type /Mask /S /#{kind} /G #{n} 0 R >> "
  # A mask turned around: white, and black where the mask is. A PDF can also say this with a function (`/TR`), but not all programs read that.
  defp around(mask, %{size: {w, h}} = st) do
    more = st.part || 0
    all = &{:fill, [from: {-more, -more}, line: {w + more, -more}, line: {w + more, h + more}, line: {-more, h + more}, close: true], :nonzero, {1, 0, 0, 1, 0, 0}, {:color, {&1, &1, &1, 1}}, nil}
    [all.(1), {:group, %{opacity: 1, blend: :over, mask: mask, out: false}, [all.(0)]}]
  end

  # ---- Paints

  defp paint({:color, {r, g, b, a}}, way, _, _, st) do
    {state, st} = state(st, a, "")
    {[state, numbers([r, g, b]), if(way == :fill, do: " rg ", else: " RG ")], st}
  end
  defp paint({:image, photo, own, extend, filter}, way, m, call, st) do
    {_, {w, h}, _, _} = Vole.Paints.image(photo, filter)
    {{l, t, r, b} = cell, parts} = Pages.cell(extend, {w, h}, Pages.box_in(call, own))
    place = IO.iodata_to_binary(matrix(Pages.times(m, own)))
    {n, st} = once(st, {:pattern, photo.id, place, cell, extend, filter}, fn st ->
      {parts, st} = Enum.map_reduce(parts, st, fn {cut, {x, y, w, h}}, st -> with({n, st} <- image(st, photo, cut, filter), do: {{n, seat(x, y, w, h)}, st}) end)
      {bytes, uses, st} = inside(st, fn st ->
        Enum.map_reduce(parts, st, fn {n, m}, st -> with({name, st} <- uses(st, :form, n), do: {["q ", matrix(m), " cm ", name, " Do Q\n"], st}) end)
      end)
      stream(st, ["/Type /Pattern /PatternType 1 /PaintType 1 /TilingType 1 /BBox [", numbers([l, t, r, b]), "] /XStep ", number(r - l), " /YStep ", number(b - t), " /Matrix [", place, "] /Resources ", uses], bytes)
    end)
    pattern(st, n, way)
  end
  defp paint({kind, own, extend, stops}, way, m, call, st) do
    {from, to, stops} = spread(kind, extend, stops, own, call, st)
    place = matrix(Pages.times(m, own))
    coords = case kind do
      :line -> [from, 0, to, 0]
      :circle -> [0, 0, 0, 0, 0, to]
      {:circles, d, r, e} -> [d * from, 0, max(r + e * from, 0), d * to, 0, max(r + e * to, 0)]
    end
    shading = fn space, pick -> ["<< /ShadingType #{if(kind == :line, do: 2, else: 3)} /ColorSpace /", space, " /Coords [", numbers(coords), "] /Extend [true true] /Function ", function(for({t, c} <- stops, do: {(t - from) / (to - from), pick.(c)})), " >>"] end
    {n, st} = object(st, ["<< /Type /Pattern /PatternType 2 /Matrix [", place, "] /Shading ", shading.("DeviceRGB", fn {r, g, b, _} -> [r, g, b] end), " >>"])
    {state, st} = case stops |> Enum.map(fn {_, {_, _, _, a}} -> a end) |> Enum.uniq() do
      [a] -> state(st, a, "")
      _ ->
        # The alpha as a gray picture with the same gradient.
        {gray, st} = object(st, shading.("DeviceGray", fn {_, _, _, a} -> [a] end))
        {mask, st} = form(st, Pages.box([call]), "DeviceGray", fn st -> with({name, st} <- uses(st, :shading, gray), do: {[place, " cm ", name, " sh\n"], st}) end)
        state(st, 1, [mask("Luminosity", mask), ""])
    end
    {ink, st} = pattern(st, n, way)
    {[state | ink], st}
  end
  defp pattern(st, n, way) do
    {name, st} = uses(st, :pattern, n)
    {if(way == :fill, do: ["/Pattern cs ", name, " scn "], else: ["/Pattern CS ", name, " SCN "]), st}
  end

  # The gradient from the place `from` to the place `to`, over all of the call when it repeats. A PDF knows only the colors between the first and the last stop, and these beyond them.
  defp spread(kind, :pad, stops, _, _, _) do
    {{first, low}, {last, high}} = {hd(stops), List.last(stops)}
    # Two stops at an end make a border there, so the colors go on for a bit. A circle has nothing before its middle.
    {least, most} = ends(kind)
    from = if(first == 0 and match?([_, {p, _} | _] when p == 0, stops), do: max(-0.01, least), else: 0)
    to = if(last == 1 and match?([_, {p, _} | _] when p == 1, Enum.reverse(stops)), do: min(1.01, most), else: 1)
    {from, to, [{from, low}] ++ stops ++ [{to, high}]}
  end
  defp spread(kind, extend, stops, own, call, st) do
    {l, t, r, b} = Pages.box_in(call, own) || {0, 0, 1, 1}
    corners = for(x <- [l, r], y <- [t, b], do: {x, y})
    {from, to} = case kind do
      :line -> {floor(l), ceil(r)}
      :circle -> {0, corners |> Enum.map(fn {x, y} -> :math.sqrt(x * x + y * y) end) |> Enum.max() |> ceil()}
      _ -> between(kind, corners)
    end
    to = max(to, from + 1)
    cond do
      (to - from) * (length(stops) + 2) <= @stops -> extend |> repeat(stops, from, to) |> cut(ends(kind))
      st.part -> spread(kind, :pad, stops, own, call, st)
      match?({:circles, d, _, e} when d == abs(e), kind) -> Pages.no!(elem(call, tuple_size(call) - 1), "its two circles touch, so its repeats have no end there")
      true -> Pages.no!(elem(call, tuple_size(call) - 1), "its gradient repeats #{to - from} times in it, which is too often")
    end
  end
  defp repeat(extend, stops, from, to) do
    all = [{0, elem(hd(stops), 1)}] ++ stops ++ [{1, elem(List.last(stops), 1)}]
    turned = all |> Enum.reverse() |> Enum.map(fn {p, c} -> {1 - p, c} end)
    {from, to, for(i <- from..(to - 1), {p, c} <- if(extend == :mirror and rem(i, 2) != 0, do: turned, else: all), do: {i + p, c})}
  end

  # The first and the last place whose circle has a radius that is not under 0. The atoms are more than each number.
  defp ends({:circles, _, r, e}) when e > 0, do: {-r / e, :none}
  defp ends({:circles, _, r, e}) when e < 0, do: {-1.0e9, -r / e}
  defp ends({:circles, _, _, _}), do: {-1.0e9, :none}
  defp ends(:circle), do: {0, :none}
  defp ends(:line), do: {-1.0e9, :none}
  # The whole places around those of two circles in a box, or more. The names are those of `between/4` in `Vole.ItemShaders`.
  defp between({:circles, d, r, e} = kind, corners) do
    {least, most} = ends(kind)
    inside = (d - e) * (d + e)
    places = for {x, y} <- corners do
      {b, u} = {x * d + r * e, d * r + e * x}
      cond do
        inside == 0 -> 1.0e9
        inside > 0 -> (abs(b) + abs(u)) / inside
        true -> (b - if(e > 0, do: 1, else: -1) * :math.sqrt(u * u - inside * y * y)) / inside
      end
    end
    {low, high} = Enum.min_max(places)
    {low, high} = cond do
      inside >= 0 -> {-high, high}
      e > 0 -> {least, high}
      true -> {low, most}
    end
    {floor(max(low, least)), ceil(min(high, most))}
  end
  # Two circles can begin or end between two whole places, where the radius is 0.
  defp cut({from, to, stops}, {least, most}) do
    {low, high} = {max(from, least), min(to, most)}
    if {low, high} == {from, to}, do: {from, to, stops}, else: {low, high, [{low, color(stops, low)}] ++ for({p, _} = stop <- stops, p > low and p < high, do: stop) ++ [{high, color(stops, high)}]}
  end
  defp color([{p, c}, {q, _} | _], at) when at <= p or (q > p and at == p), do: c
  defp color([{p, {r, g, b, a}}, {q, {r2, g2, b2, a2}} | _], at) when at <= q do
    w = (at - p) / (q - p)
    {r + (r2 - r) * w, g + (g2 - g) * w, b + (b2 - b) * w, a + (a2 - a) * w}
  end
  defp color([{_, c}], _), do: c
  defp color([_ | stops], at), do: color(stops, at)

  # The colors from 0 to 1 as a function: a straight one between each two stops.
  defp function(stops) do
    parts = for {{p, c}, {q, d}} <- Enum.zip(stops, tl(stops)), q - p > 1.0e-7, do: {q, ["<< /FunctionType 2 /Domain [0 1] /N 1 /C0 [", numbers(c), "] /C1 [", numbers(d), "] >> "]}
    case parts do
      [{_, one}] -> one
      _ -> ["<< /FunctionType 3 /Domain [0 1] /Bounds [", parts |> Enum.drop(-1) |> Enum.map(&elem(&1, 0)) |> Enum.map_intersperse(" ", &:erlang.float_to_binary(&1 / 1, decimals: 8)), "] /Encode [", List.duplicate("0 1 ", length(parts)), "] /Functions [", Enum.map(parts, &elem(&1, 1)), "] >>"]
    end
  end

  # ---- Fonts

  # A part of a font, over all pages. A letter in the file is the number of its glyph in two bytes.
  defp font({face, %{n: n, glyphs: glyphs} = own}, st) do
    font = Runs.face!(face)
    list = glyphs |> Map.keys() |> Enum.sort()
    made = Map.new(list, fn g -> {g, if(glyphs[g], do: Pages.letter(face, g), else: {"", nil})} end)
    bytes = Subset.write(font, Map.new(made, fn {g, {bytes, _}} -> {g, bytes} end))
    <<name::binary-6, _::binary>> = for(<<v <- :erlang.md5(bytes)>>, into: "", do: <<?A + rem(v, 26)>>)
    name = ["/", name, "+", Font.title(font)]
    boxes = for {_, {_, {_, _, _, _} = box}} <- made, do: box
    side = fn i, pick -> boxes |> Enum.map(&elem(&1, i)) |> pick.(fn -> 0 end) |> Kernel.*(1000) end
    box = [side.(0, &Enum.min/2), -side.(3, &Enum.max/2), side.(2, &Enum.max/2), -side.(1, &Enum.min/2)]
    {up, down, _} = font.heights
    heights = for {key, v} <- [Ascent: up, Descent: -down, CapHeight: font.capital], do: ["/#{key} ", number(v * 1000 / font.upm), " "]
    st = spend(st, byte_size(bytes))
    {file, st} = stream(st, "/Length1 #{byte_size(bytes)}", bytes)
    # 4: this font has its own table of letters.
    {about, st} = object(st, ["<< /Type /FontDescriptor /FontName ", name, " /Flags 4 /ItalicAngle 0 /StemV 80 ", heights, "/FontBBox [", numbers(box), "] /FontFile2 #{file} 0 R >>"])
    widths = for g <- list, do: ["#{g} [", number(wide(font, g)), "] "]
    {inner, st} = object(st, ["<< /Type /Font /Subtype /CIDFontType2 /BaseFont ", name, " /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /CIDToGIDMap /Identity /FontDescriptor #{about} 0 R /W [", widths, "] >>"])
    {table, st} = stream(st, "", table(font, list, Map.merge(own.firsts, own.letters)))
    object(st, n, ["<< /Type /Font /Subtype /Type0 /BaseFont ", name, " /Encoding /Identity-H /DescendantFonts [#{inner} 0 R] /ToUnicode #{table} 0 R >>"])
  end

  # The characters of each glyph. One with none, such as a mark, has that of `cmap`, for the programs that do not know `/ActualText`.
  defp table(font, list, letters) do
    rest = Map.new(for(g <- list, not is_map_key(letters, g), do: {g, nil}))
    more = if(rest == %{}, do: %{}, else: for({ch, g} <- font.cmap, is_map_key(rest, g), ch not in 0xD800..0xDFFF, reduce: %{}, do: (all -> Map.update(all, g, ch, &min(&1, ch)))))
    lines = for g <- list, text = letters[g] || (more[g] && <<more[g]::utf8>>), text != "", do: ["<", Base.encode16(<<g::16>>), "> <", utf16(text), ">\n"]
    ["/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n/CMapName /Adobe-Identity-UCS def\n/CMapType 2 def\n",
     "1 begincodespacerange\n<0000> <FFFF>\nendcodespacerange\n",
     # The format allows 100 lines in one list.
     for(part <- Enum.chunk_every(lines, 100), do: ["#{length(part)} beginbfchar\n", part, "endbfchar\n"]),
     "endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n"]
  end

  # ---- Images

  # The object of these pixels `{left, top, right, bottom}` of an image.
  defp image(st, photo, {l, t, r, b} = cut, filter) do
    once(st, {:image, photo.id, cut, filter}, fn st ->
      {bytes, st} = Pages.cut(st, photo, cut)
      head = "/Type /XObject /Subtype /Image /Width #{r - l} /Height #{b - t} /BitsPerComponent 8"
      if Png.clear?(bytes) do
        alpha = for <<_::24, a <- bytes>>, into: <<>>, do: <<a>>
        {mask, st} = stream(st, [head, " /ColorSpace /DeviceGray", smooth(filter)], alpha)
        stream(st, [head, " /ColorSpace /DeviceRGB", smooth(filter), " /SMask #{mask} 0 R"], if(byte_size(alpha) > @bleed, do: colors(bytes), else: bleed(bytes, r - l)))
      else
        stream(st, [head, " /ColorSpace /DeviceRGB", smooth(filter)], colors(bytes))
      end
    end)
  end
  # Programs mix the pixels beside each other without looking at their alpha, and a clear one is black. So it gets the color of the nearest one that is not clear, else a picture has a dark edge.
  # A clear pixel is a number: the color, with the steps to that one above the 24 bits. The other pixels of a row stay together as bytes. The way goes down and then up over the rows, and each time to both sides.
  @doc false
  def bleed(bytes, w) do
    if color = one(bytes, nil) do
      :binary.copy(<<color::24>>, div(byte_size(bytes), 4))
    else
      rows = for <<row::binary-size(^w)-unit(32) <- bytes>>, do: row(row)
      for row <- rows |> way() |> way(), part <- row, into: <<>>, do: if(is_integer(part), do: <<part::24>>, else: colors(part))
    end
  end
  defp colors(bytes), do: for(<<v::24, _ <- bytes>>, into: <<>>, do: <<v::24>>)
  # The color of all pixels that are not clear, or nil when they have more than one.
  defp one(<<_::24, 0, rest::binary>>, color), do: one(rest, color)
  defp one(<<v::24, _, rest::binary>>, color) when color in [nil, v], do: one(rest, v)
  defp one(rest, color), do: if(rest == "", do: color || 0)
  defp row(""), do: []
  defp row(<<_::24, 0, rest::binary>>), do: [@far | row(rest)]
  defp row(bytes), do: with(n <- shown(bytes, 0), <<part::binary-size(^n)-unit(32), rest::binary>> <- bytes, do: [part | row(rest)])
  defp shown(<<_::24, a, rest::binary>>, n) when a > 0, do: shown(rest, n + 1)
  defp shown(_, n), do: n
  defp way(rows), do: rows |> Enum.reduce({[], []}, fn row, {rows, up} -> with(row <- right(row, up, @far, []), do: {[row | rows], row}) end) |> elem(0)
  # `up` is the row before from this place on, and `near` the pixel before.
  defp right([], _, _, all), do: left(all, @far, [])
  defp right([v | row], up, near, all) when is_integer(v), do: with({above, up} <- first(up), v <- min(v, min(above, near) + @step), do: right(row, up, v, [v | all]))
  defp right([part | row], up, _, all), do: with(n <- byte_size(part) - 4, <<_::binary-size(^n), v::24, _>> <- part, do: right(row, past(up, n + 4), v, [part | all]))
  defp left([], _, all), do: all
  defp left([v | row], near, all) when is_integer(v), do: with(v <- min(v, near + @step), do: left(row, v, [v | all]))
  defp left([<<v::24, _::binary>> = part | row], _, all), do: left(row, v, [part | all])
  defp first([]), do: {@far, []}
  defp first([<<v::24, _, rest::binary>> | up]), do: {v, if(rest == "", do: up, else: [rest | up])}
  defp first([v | up]), do: {v, up}
  defp past(up, n) when up == [] or n == 0, do: up
  defp past([v | up], n) when is_integer(v), do: past(up, n - 4)
  defp past([part | up], n) when byte_size(part) <= n, do: past(up, n - byte_size(part))
  defp past([part | up], n), do: [binary_part(part, n, byte_size(part) - n) | up]
  defp smooth(filter), do: if(filter == :linear, do: " /Interpolate true", else: "")
  # An image fills the square from 0 to 1 with y up. This matrix brings it into a box with y down.
  defp seat(x, y, w, h), do: {w, 0, 0, -h, x, y + h}

  # ---- Bytes

  # A curve with one point that pulls it is the same as one with two.
  defp path(steps, m) do
    to = if(m, do: &Pages.at(m, &1), else: & &1)
    {parts, _} = Enum.map_reduce(steps, nil, fn
      {:from, p}, _ -> with(p <- to.(p), do: {[point(p), "m "], p})
      {:line, p}, _ -> with(p <- to.(p), do: {[point(p), "l "], p})
      {:curve, {c, p}}, {x, y} -> with({{a, b}, {u, v} = p} <- {to.(c), to.(p)}, do: {[point({x + (a - x) * 2 / 3, y + (b - y) * 2 / 3}), point({u + (a - u) * 2 / 3, v + (b - v) * 2 / 3}), point(p), "c "], p})
      {:curve, {c, d, p}}, _ -> with(p <- to.(p), do: {[point(to.(c)), point(to.(d)), point(p), "c "], p})
      # A part after this one begins with `from:`.
      {:close, true}, _ -> {"h ", nil}
    end)
    parts
  end
  defp point({x, y}), do: [number(x), " ", number(y), " "]
  defp matrix(m), do: numbers(m)
end
