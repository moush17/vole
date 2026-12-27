defmodule Vole.Letters do
  @moduledoc false
  # The rows of a layout as records for the card. All of this runs in the process that shows the picture, because the outline of one letter from a hostile font can take 0.4 s, and its pixels 2 s.
  #
  # A letter of at most 40 pixels that stands straight has a picture: `{width, height, bytes}` in `pixels`, and its name is the md5 of that. Its record has the name where the card wants the place
  # in the image of the letters, and `Vole.Items` puts the place there. A glyph with a picture in color is an image, see `Vole.Emoji`. Each other letter is a path.
  #
  # `rows` has the rows of the last picture, `names` the letters by their font, size and place in a pixel, and `most` says when letters and sizes that no row has any more go.
  # `new` counts the pixels of the letters that came with this picture. `colors` says for each font of a row if a glyph has a picture in color, as far as somebody asked, or false for a font with none.
  import Bitwise
  alias Vole.{Drawing, Font, Path, Raster, Text}
  alias Vole.Text.Runs
  require Logger

  defstruct rows: %{}, names: %{}, pixels: %{}, colors: %{}, new: 0, most: 512

  @small 40
  # The most work for a letter, as `Vole.Raster.work/1` counts it: about 200 MB and 2 s. The largest one in 20 fonts has 500,000 at the size 1000.
  @work 2_000_000
  # The most steps of the path of a letter. The largest glyph of Noto Sans JP has under 1,000.
  @steps 20_000

  @doc "The rows that a picture has. The letters of the rows before go when they are too many."
  def keep(%{pixels: pixels, names: names, most: most} = kept, rows) when map_size(pixels) <= most and map_size(names) <= most, do: %{kept | rows: rows, new: 0}
  def keep(kept, rows) do
    pixels = Map.take(kept.pixels, for({_, %{bytes: bytes}} when is_binary(bytes) <- rows, <<_::binary-16, name::binary-16, _::binary-48 <- bytes>>, uniq: true, do: name))
    # Two sizes that are almost the same can have the same pictures, so a size also goes when no row has it.
    styles = for {_, %{parts: parts}} <- rows, {_, _, _, _, _, face, size, _} <- parts, uniq: true, do: {face, size}
    names = Map.new(Map.take(kept.names, styles), fn {font, all} -> {font, Map.filter(all, fn {_, l} -> l != nil and is_map_key(pixels, binary_part(elem(l, 3), 8, 16)) end)} end)
    %{kept | rows: rows, new: 0, pixels: pixels, names: Map.reject(names, fn {_, all} -> all == %{} end), most: max(2 * max(map_size(pixels), length(styles)), 512)}
  end

  @doc """
  Row number `n` of a layout, and `kept` with its new letters. `quarter` is the part of a pixel where the row starts, in quarters, or nil when all letters must be paths. `paints` are those of the layout as a tuple.
  All places count from the start of the row on the line that the letters stand on:

  - `bytes`: the records of the letters with a picture, `area` the pixels of these pictures, and `span` the highest and the lowest pixel
  - `paths`: `{glyph, color, x, y}`. `color` can also be `{:paint, mean}`: then the record has 1 for its paint, and the paint comes later
  - `emoji`: the same for the glyphs with a picture in color. One whose picture is wrong becomes a path
  - `parts`: those of the row
  - `backs`: `{x, width, color}`, and `lines`: `{:under or :through, x, y, width, height, color}`
  """
  def row(layout, n, quarter, color, paints, kept) do
    row = elem(layout.rows, n)
    s = %{pen: 0.0, bytes: "", span: {0, 0}, area: 0, paths: [], emoji: [], kept: kept, paint: {0, 0, nil}, color: color, paints: paints, text: layout[:text], cut: layout[:cut]}
    s = Enum.reduce(row.parts, s, &part(&1, quarter, &2))
    {backs, lines} = under(layout, row, paints, color)
    {%{bytes: s.bytes, area: s.area, span: s.span, paths: Enum.reverse(s.paths), emoji: Enum.reverse(s.emoji), parts: row.parts, backs: backs, lines: lines}, s.kept}
  end

  @doc """
  The same for a row that no window shows yet: `bytes` has what `now/3` needs in place of the records, because a row of 80 letters takes 30 us. Nil when the row has more than letters with a picture.
  An emoji is more than that, because the process that shows the picture must own its image.
  A picture whose window grows makes these rows without the process that showed it.
  """
  def later(layout, n, quarter, paints, kept) do
    row = elem(layout.rows, n)
    paints = if paints == {}, do: [], else: for(i <- of(row, paints), do: elem(paints, i))
    if quarter != nil and Enum.all?(row.parts, &(elem(&1, 6) <= @small and !Map.get_lazy(kept.colors, elem(&1, 5), fn -> Runs.color?(Runs.face!(elem(&1, 5))) end))) and not Enum.any?(paints, fn {_, _, map} -> map[:back] || map[:line] end),
      do: %{bytes: {row, List.to_tuple(paints), layout.tall}, area: 0, span: {0, 0}, paths: [], emoji: [], parts: [], backs: [], lines: []}
  end
  @doc "The row of `later/4` with its key."
  def now({row, paints, _}, {_, _, quarter, color}, kept), do: row(%{rows: {row}}, 0, quarter, color, paints, kept)

  @doc """
  Row number `n` of a layout for a file, which has the letters as text: `{runs, backs, lines}`, with `backs` and `lines` as in `row/6`. A run is `{:text or :emoji, {face, size}, color, glyphs}`, and a glyph
  `{glyph, {x, y}, characters}`. A letter of a few glyphs has all of its characters in the first one, and the others have nil. `{:paint, _}` as a color is that of the item.
  """
  def text(layout, n) do
    row = elem(layout.rows, n)
    {ink, paints} = {{:paint, {0, 0, 0, 1}}, List.to_tuple(layout.paints)}
    cut = for {_, _, from, from, _, _, _, glyphs} <- row.parts, into: "", do: glyphs
    cut = if(cut != "", do: letters(cut, layout.cut))
    runs = for {_, _, from, to, _, _, _, glyphs} = part when glyphs != "" <- row.parts,
      run <- if(from == to, do: runs(part, cut, layout.cut, 0, {}, ink), else: runs(part, letters(glyphs, binary_part(layout.text, from, to - from)), layout.text, from, paints, ink)), do: run
    {backs, lines} = under(layout, row, paints, ink)
    {runs, backs, lines}
  end
  # The characters for each place where a letter starts. What stands before the first one has no glyph, so it goes to that one.
  defp letters(glyphs, text) do
    starts = for(<<_::16, at::16, _::48 <- glyphs>>, uniq: true, do: at) |> Enum.sort()
    starts |> Enum.zip([0 | tl(starts)]) |> Enum.zip_with(tl(starts) ++ [byte_size(text)], fn {at, from}, to -> {at, binary_part(text, from, to - from)} end) |> Map.new()
  end
  defp runs({x, _, _, _, _, face, size, glyphs}, letters, text, from, paints, ink) do
    font = Runs.face!(face)
    {k, colors} = {size / font.upm, Runs.color?(font)}
    {list, _} = Enum.map_reduce(for(<<one::binary-10 <- glyphs>>, do: one), {x, nil, %{paint: {0, 0, nil}, paints: paints, color: ink}}, fn <<g::16, at::16, wide::16, dx::16-signed, dy::16-signed>> = one, {pen, last, s} ->
      {_, _, {color, _}} = paint = paint(s, from + at)
      kind = if(colors and Font.Color.color?(font, g) and emoji?(one, from, font, text), do: :emoji, else: :text)
      {{kind, color, {g, {pen + dx * k, -dy * k}, if(at != last, do: letters[at])}}, {pen + wide * k, at, %{s | paint: paint}}}
    end)
    for [{kind, color, _} | _] = run <- Enum.chunk_by(list, &{elem(&1, 0), elem(&1, 1)}), do: {kind, {face, size}, color, Enum.map(run, &elem(&1, 2))}
  end

  defp part({_, _, _, _, _, _, _, ""}, _, s), do: s
  # The text of `cut:` stands for no byte, so no span colors it. Its bytes count from its own start.
  defp part({x, _, from, from, _, face, size, glyphs}, quarter, s), do: %{part(x, 0, face, size, glyphs, quarter, %{s | paints: {}, text: s.cut}) | paints: s.paints, text: s.text}
  defp part({x, _, from, _, _, face, size, glyphs}, quarter, s), do: part(x, from, face, size, glyphs, quarter, s)
  defp part(x, from, face, size, glyphs, quarter, s) do
    font = Runs.face!(face)
    # The part before can have other `paints`.
    s = %{s | pen: (quarter || 0) / 4 + x, paint: {0, 0, nil}}
    s = if is_map_key(s.kept.colors, face), do: s, else: put_in(s.kept.colors[face], Runs.color?(font) && %{})
    if s.kept.colors[face] do
      for <<one::binary-10 <- glyphs>>, reduce: s do
        s ->
          <<g::16, _::binary>> = one
          s = if is_map_key(s.kept.colors[face], g), do: s, else: put_in(s.kept.colors[face][g], Font.Color.color?(font, g))
          if s.kept.colors[face][g] and emoji?(one, from, font, s.text), do: emoji(one, from, {face, size}, size / font.upm, s), else: letters(one, quarter, from, face, size, font, s)
      end
    else
      letters(glyphs, quarter, from, face, size, font, s)
    end
  end
  defp letters(glyphs, quarter, from, face, size, font, s) do
    {top, bottom} = s.span
    if quarter != nil and size <= @small, do: pictures(glyphs, {from, size / font.upm, {face, size}, font}, s.kept.names[{face, size}] || %{}, {0, 0, nil}, s.pen, s.bytes, top, bottom, s.area, s), else: paths(glyphs, from, {face, size}, size / font.upm, s)
  end

  # With U+FE0E behind it, a character is wanted without color. A font that has no outline for it can only show the picture.
  defp emoji?(<<g::16, at::16, _::binary>>, from, font, text) do
    not match?(<<_::binary-size(^from + ^at), _::utf8, 0xFE0E::utf8, _::binary>>, text) or Font.outline(font, g) == []
  end
  defp emoji(glyph, from, style, k, s), do: with(%{paths: [one | paths]} = s <- paths(glyph, from, style, k, s), do: %{s | paths: paths, emoji: [one | s.emoji]})

  # What changes with each letter is an argument and not in `s`, because this is most of the work of a new page.
  defp pictures(<<g::16, at::16, wide::16, x::16-signed, y::16-signed, rest::binary>> = glyphs, {from, k, style, font} = run, known, paint, pen, bytes, top, bottom, area, s) do
    # A letter has a picture for each of four places inside a pixel, so the space between letters stays even.
    quarter = round((pen + x * k) * 4)
    key = g <<< 2 ||| (quarter &&& 3)
    case known do
      %{^key => letter} ->
        pen = pen + wide * k
        case letter do
          nil -> pictures(rest, run, known, paint, pen, bytes, top, bottom, area, s)
          {left, up, h, picture, all} ->
            {_, _, {_, tail}} = paint = if(from + at >= elem(paint, 0) and from + at < elem(paint, 1), do: paint, else: paint(s, from + at))
            y = up - round(y * k)
            pictures(rest, run, known, paint, pen, <<bytes::binary, (quarter >>> 2) + left::float-little-32, y::float-little-32, picture::binary, tail::binary>>, min(top, y), max(bottom, y + h), area + all, s)
        end
      _ ->
        kept = letter(s.kept, style, font, g, quarter &&& 3)
        pictures(glyphs, run, kept.names[style], paint, pen, bytes, top, bottom, area, %{s | kept: kept})
    end
  end
  defp pictures("", _, _, _, pen, bytes, top, bottom, area, s), do: %{s | pen: pen, bytes: bytes, span: {top, bottom}, area: area}

  defp paths(<<g::16, at::16, wide::16, x::16-signed, y::16-signed, rest::binary>>, from, {face, size} = style, k, s) do
    {_, _, {color, _}} = paint = paint(s, from + at)
    paths(rest, from, style, k, %{s | paint: paint, pen: s.pen + wide * k, paths: [{{face, size, g}, color, s.pen + x * k, -y * k} | s.paths]})
  end
  defp paths("", _, _, _, s), do: s

  # The color at a byte: `{from, to, {color, the end of a record}}`. Most letters have that of the letter before.
  defp paint(%{paint: {from, to, _} = paint}, byte) when byte >= from and byte < to, do: paint
  defp paint(%{paints: paints, color: color}, byte) do
    n = Text.last(paints, &(elem(&1, 0) <= byte))
    {from, to, color} = cond do
      paints == {} -> {0, 1 <<< 60, color}
      match?({from, to, _} when from <= byte and byte < to, elem(paints, n)) -> with({from, to, map} <- elem(paints, n), do: {from, to, own(map, :color, color)})
      # Between two of them, or before the first one.
      true ->
        {from, to, _} = elem(paints, n)
        if(byte < from, do: {0, from, color}, else: {to, if(n + 1 < tuple_size(paints), do: elem(elem(paints, n + 1), 0), else: 1 <<< 60), color})
    end
    # shortcut: with a gradient, all letters have the weight for its mean color. Only the shader knows the color at each letter.
    {{r, g, b, a}, ink} = case color do {:paint, mean} -> {mean, {:paint, 1}}; _ -> {color, color} end
    # A browser makes the soft edges of dark letters lighter and those of light letters stronger. The two numbers come from the ink of
    # the same words in a browser.
    # The stops of a gradient can be over 1, and a weight under 0 makes boxes of the letters.
    light = min(max((r + g + b) / max(3 * a, 0.001), 0), 1)
    weight = 1.3 - 0.45 * light
    <<_::binary-32, tail::binary>> = Drawing.record({0, 0, 0, 0}, ink, {0, 0, 0, 0}, 1, 0, 0, weight)
    {from, to, {color, tail}}
  end
  defp own(map, key, other), do: with(%{^key => color} when color != nil <- map, do: Drawing.color(color), else: (_ -> other))

  # Draws a letter one time and keeps it as `{left, top, height, the width, height and name in a record, its pixels}`, or nil when there is nothing to see.
  defp letter(kept, {_, size} = style, font, g, quarter) do
    k = size / font.upm
    fit = Font.fit(font, size)
    # A letter whose lines go up and down too often, or that is too large for the image, is the empty box. Nothing is drawn when the box is such a letter too.
    lines = Enum.find_value([g, 0], [], fn g ->
      lines = for l <- Font.outline(font, g), do: for({x, y} <- l, do: {x * k + quarter / 4, -fit.(y)})
      # Before the pixels, because a font with a wrong size of its square can ask for more of them than the memory holds.
      {l, r, t, b} = if lines == [], do: {0, 0, 0, 0}, else: Raster.box(lines)
      if max(r - l, b - t) + 2 <= Vole.Items.atlas() and Raster.work(lines) <= @work, do: lines, else: (Logger.warning("the glyph #{g} of #{font.name} is too large or has too many lines, so an empty box takes its place"); nil)
    end)
    {letter, kept} = if lines == [] do
      {nil, kept}
    else
      {left, top, w, rows} = Raster.fill(lines)
      {h, bytes} = {length(rows), IO.iodata_to_binary(rows)}
      name = :erlang.md5([<<w::16, h::16>>, bytes])
      new = if is_map_key(kept.pixels, name), do: kept.new, else: kept.new + w * h
      # They can never fit into the image of the letters, so this stops before they take all memory.
      if new > Vole.Items.atlas() ** 2, do: Vole.Items.full!()
      {{left, top, h, <<w::float-little-32, h::float-little-32, name::binary>>, w * h}, %{kept | new: new, pixels: Map.put(kept.pixels, name, {w, h, bytes})}}
    end
    %{kept | names: Map.put(kept.names, style, Map.put(Map.get(kept.names, style, %{}), g <<< 2 ||| quarter, letter))}
  end

  @doc "The path of a letter, with its point 0 on the line at `{left, line}` and y down. One with too many steps is the empty box, or nothing."
  def path({face, size, g}, {left, line} \\ {0, 0}) do
    font = Runs.face!(face)
    k = size / font.upm
    at = fn {x, y} -> {left + x * k, line - y * k} end
    steps = Enum.find_value([g, 0], [], fn g ->
      steps = font |> Font.curves(g) |> Font.steps(at)
      if length(steps) <= @steps, do: steps, else: (Logger.warning("the glyph #{g} of #{font.name} has too many curves, so an empty box takes its place"); nil)
    end)
    %Path{steps: steps, key: {face, size, g}}
  end

  # The numbers of the paints that a row can touch.
  defp of(row, paints), do: Text.last(paints, &(elem(&1, 0) <= row.from))..Text.last(paints, &(elem(&1, 0) < max(row.stop, row.from + 1)))
  # The colors behind a row and its lines.
  defp under(_, _, {}, _), do: {[], []}
  defp under(layout, row, paints, color) do
    all = for n <- of(row, paints), {from, to, map} = elem(paints, n), {from, to} = {max(from, row.from), min(to, row.stop)}, from < to, map[:back] || map[:line],
      {x, _, wide, _} <- Text.boxes(layout, from, to), wide > 0, do: {from, map, x - row.x, wide}
    {for({_, %{back: back}, x, wide} when back != nil <- all, do: {x, wide, Drawing.color(back)}),
     for {from, %{line: line} = map, x, wide} <- all do
       {_, _, _, _, _, face, size, _} = Enum.find(row.parts, hd(row.parts), &(elem(&1, 2) <= from and from < elem(&1, 3)))
       font = Runs.face!(face)
       k = size / font.upm
       {place, tall} = font.line
       # A line through the text goes through the middle of its small letters.
       {line, x, if(line == :under, do: -place * k, else: -(font.small + tall) * k / 2), wide, tall * k, own(map, :color, color)}
     end}
  end
end
