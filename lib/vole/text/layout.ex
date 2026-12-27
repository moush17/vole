defmodule Vole.Text.Layout do
  @moduledoc false
  # The rows of a text: words to glyphs, where a line ends, the order of its parts and their places. `Vole.Text` checks what comes in and answers questions about the result.
  #
  # A row is a map: `from`, `to` and `stop` (the end without the line end) in bytes, `y`, `height`, `baseline` (from the top of the row), `x` and `width` of what a person sees, `soft` (the text
  # goes on in the next row with no line end), and `parts` from left to right. A part is `{x, width, from, to, level, face, size, glyphs}` with `x` from that of the row. `glyphs` has 10 bytes for each
  # one, from left to right: glyph, byte of its letter from the start of the part, width, x, y in the units of the font, where x and y have a sign. A tab has no glyphs, and the text of `cut:` has
  # the same `from` and `to`, and its bytes count from the start of `cut:`.
  alias Vole.Text.{Runs, Shape, Unicode}

  # So many characters go through the directions, the line breaks and the shaping at one time. More of them would need up to 1.5 GB for 1 MB.
  @most 4096
  # So many characters after a piece say if a line can end there.
  @ahead 16
  # The kept words and plans of a process, and the longest word in bytes that is kept.
  @kept 10_000
  @longest 256
  # The bytes in a part. A question about a place looks at one part.
  @part 4096
  @loose 0.001

  # `o` has the checked options, `base` as the style of the text and `styles` as in `Runs.cut/6`.
  def make(text, o) do
    Process.put({__MODULE__, :more}, Shape.more())
    {font, size, _} = o.base
    first = Runs.face!(hd(font.faces))
    {up, down} = heights(first, size)
    s = Map.merge(o, %{text: text, room: o.width || 1.0e300, up: up, down: down, level: if(o.direction == :rtl, do: 1, else: 0), out: [], n: 0, y: 0.0, tall: 0, missing: [], stop: 0, next: 0, to: 0})
    s = Map.put(s, :tab, if(o.tab > 0, do: o.tab * Enum.sum(for {_, _, _, w, _, _, _, _} <- bits(s, " ", o.base), do: w), else: 0))
    s = lines(s, 0)
    rows = Enum.reverse(s.out)
    widest = rows |> Enum.reduce(0.0, &max(&1.width, &2))
    %{text: text, direction: o.direction, width: widest, height: s.y, tall: s.tall, rows: rows |> align(o, o.width || widest) |> List.to_tuple(), paints: o.paints, cut: o.cut, missing: Enum.reverse(s.missing), ref: make_ref()}
  end

  defp align(rows, o, width) do
    part = case {o.align, o.direction} do
      {:center, _} -> 0.5
      {:right, _} -> 1
      {:start, :rtl} -> 1
      {:end, :ltr} -> 1
      _ -> 0
    end
    if part == 0, do: rows, else: for(r <- rows, do: %{r | x: (width - r.width) * part})
  end

  defp heights(font, size) do
    {up, down, gap} = font.heights
    # Rows never go into each other for a gap below 0.
    gap = max(gap, 0)
    scale = size / font.upm
    # A wrong font can say that a line has no height.
    if up + down > 0, do: {(up + gap / 2) * scale, (down + gap / 2) * scale}, else: {size * 0.8, size * 0.2}
  end

  # A line of the text goes to its line end, and a text that ends with one has an empty row after it.
  defp lines(s, at) do
    {stop, to} = line_end(s.text, at)
    s = fill([], [], 0.0, at, %{s | next: at, stop: stop, to: to})
    if to > stop and (s.rows == nil or s.n < s.rows), do: lines(s, to), else: s
  end
  defp line_end(text, at), do: text |> binary_part(at, byte_size(text) - at) |> find_end(at)
  defp find_end(<<?\r, ?\n, _::binary>>, at), do: {at, at + 2}
  defp find_end(<<c, _::binary>>, at) when c in 0x0A..0x0D, do: {at, at + 1}
  defp find_end(<<0x85::utf8, _::binary>>, at), do: {at, at + 2}
  defp find_end(<<c::utf8, _::binary>>, at) when c in 0x2028..0x2029, do: {at, at + 3}
  defp find_end(<<_, rest::binary>>, at), do: find_end(rest, at + 1)
  defp find_end("", at), do: {at, at}

  # A bit is a word, some spaces or a tab: `{from, to, kind, width, glyphs, breaks inside, does a line end after it, run}`. What is left of a word that was cut has the kind `{:rest, way, stops}`,
  # no glyphs and a guess of its width.
  #
  # `row` has the bits of the row, the last one first, `x` their width and `from` the start of the row.
  defp fill([], row, x, from, %{next: at, stop: stop} = s) when at < stop do
    to = piece(s.text, at, stop)
    {bits, s} = load(s, at, to, x)
    fill(bits, row, x, from, %{s | next: to})
  end
  defp fill([], row, _, from, s), do: emit(s, row, from, false, [])
  defp fill([{a, b, :tab, _, g, i, e, run} | rest], row, x, from, s) do
    w = if s.tab > 0, do: (trunc(x / s.tab + @loose) + 1) * s.tab - x, else: 0.0
    fill(rest, [{a, b, :tab, w, g, i, e, run} | row], x + w, from, s)
  end
  # Spaces hang over the end of a row.
  defp fill([{_, _, :space, w, _, _, _, _} = bit | rest], row, x, from, s), do: fill(rest, [bit | row], x + w, from, s)
  defp fill([{_, _, kind, w, _, _, _, _} = bit | rest], row, x, from, s) when x + w <= s.room + @loose do
    if kind == :word, do: fill(rest, [bit | row], x + w, from, s), else: fill(whole(s, bit) ++ rest, row, x, from, s)
  end
  defp fill([bit | rest], row, x, from, s) do
    case split(s, bit, s.room - x, :breaks) || back(s, row, []) || split(s, bit, s.room - x, if(row == [], do: :one, else: :letters)) do
      {:back, row, again} -> emit(s, row, from, true, again ++ [bit | rest])
      # One letter that is wider than the row, and the end of its word.
      {left, []} -> fill(rest, Enum.reverse(left, row), x + wide(left), from, s)
      {left, right} -> emit(s, Enum.reverse(left, row), from, true, right ++ rest)
      nil -> emit(s, row, from, true, [bit | rest])
    end
  end

  # The last place in the row where a line can end.
  defp back(_, [], _), do: nil
  defp back(_, [{_, _, _, _, _, _, true, _} | _] = row, again), do: {:back, row, again}
  defp back(s, [{_, _, _, w, _, [_ | _], _, _} = bit | row], again) do
    case split(s, bit, w, :breaks) do
      nil -> back(s, row, [bit | again])
      {left, right} -> {:back, Enum.reverse(left, row), right ++ again}
    end
  end
  defp back(s, [bit | row], again), do: back(s, row, [bit | again])

  # Cuts a word at the last place that fits: `{left, right}` or `nil`. `at` is `:breaks`, `:letters`, or `:one` for at least one letter.
  defp split(_, {_, _, _, _, _, [], _, _}, _, :breaks), do: nil
  defp split(s, {from, to, kind, _, glyphs, inside, ends, run}, room, at) do
    {way, stops} = case kind do
      {:rest, way, stops} -> {way, stops}
      _ -> {0.0, for({b, x} <- Runs.stops(binary_part(s.text, from, to - from), glyphs, run.level, run.font), b > 0, do: {from + b, x * run.scale})}
    end
    fits = fitting(stops, if(at == :breaks, do: inside, else: nil), way + room + @loose, to, [])
    fits = if fits == [] and at == :one, do: Enum.take(stops, 1), else: fits
    case shorter(s, run, from, fits, room, 0, at == :one && elem(hd(stops), 0)) do
      nil -> nil
      {b, _, left} when b == to -> {left, []}
      {b, way, left} ->
        stops = Enum.drop_while(stops, &(elem(&1, 0) <= b))
        {left, [{b, to, {:rest, way, stops}, elem(List.last(stops), 1) - way, "", Enum.drop_while(inside, &(&1 <= b)), ends, run}]}
    end
  end

  # The places up to `most`, the last one first. `inside` has the only ones that count, or `nil` for all.
  defp fitting([{b, x} | _], _, most, to, out) when x > most or b >= to, do: out
  defp fitting(_, [], _, _, out), do: out
  defp fitting([{b, _} | _] = stops, [i | inside], most, to, out) when i < b, do: fitting(stops, inside, most, to, out)
  defp fitting([{b, _} = stop | stops], [b | inside], most, to, out), do: fitting(stops, inside, most, to, [stop | out])
  defp fitting([_ | stops], [_ | _] = inside, most, to, out), do: fitting(stops, inside, most, to, out)
  defp fitting([stop | stops], nil, most, to, out), do: fitting(stops, nil, most, to, [stop | out])
  defp fitting([], _, _, _, out), do: out

  # The letters beside a cut can have other forms, so the start of the word is shaped again. When it is too wide now, it gets shorter.
  defp shorter(_, _, _, [], _, _, _), do: nil
  defp shorter(s, run, from, [{b, x} | fits], room, tries, one) do
    left = words(s, run, from, b, [])
    if b == one or wide(left) <= room + @loose, do: {b, x, left}, else: shorter(s, run, from, if(tries < 4, do: fits, else: Enum.drop(fits, div(length(fits), 2))), room, tries + 1, one)
  end
  defp wide(bits), do: bits |> Enum.reverse() |> Enum.drop_while(&(elem(&1, 2) == :space)) |> Enum.reduce(0.0, &(elem(&1, 3) + &2))
  defp whole(s, {from, to, _, _, _, inside, ends, run}), do: words(s, run, from, to, if(ends, do: inside ++ [to], else: inside))

  # The end of the next piece: after a space when there is one, else between two letters, else anywhere.
  defp piece(_, at, stop) when stop - at <= @most, do: stop
  defp piece(text, at, stop) do
    window = binary_part(text, at, min(stop - at, 4 * @most + 4))
    chars = window |> first(@most, 0) |> then(&binary_part(window, 0, &1))
    size = byte_size(chars)
    if at + size >= stop do
      stop
    else
      at + case spaces(window, size) do
        0 -> with 0 <- chars |> Runs.borders() |> Enum.reverse() |> tl() |> hd(), do: size
        n -> n
      end
    end
  end
  defp first(<<c, rest::binary>>, n, at) when c in 0x80..0xBF, do: first(rest, n, at + 1)
  defp first(<<_, rest::binary>>, n, at) when n > 0, do: first(rest, n - 1, at + 1)
  defp first(_, _, at), do: at
  defp spaces(_, 0), do: 0
  defp spaces(window, n) do
    if :binary.at(window, n - 1) == ?\s and not hangs?(binary_part(window, n, byte_size(window) - n)), do: n, else: spaces(window, n - 1)
  end
  # A mark or a joiner after a space belongs to it. Another character that shows nothing does not.
  defp hangs?(<<c, _::binary>>) when c < 0x80, do: false
  defp hangs?(<<c::utf8, _::binary>>), do: :erlang.band(elem(Unicode.of(c), 6), 3) != 0 or not match?({" ", _}, String.next_grapheme(<<?\s, c::utf8>>))
  defp hangs?(_), do: false

  # The bits of a piece that starts at `x` in its row.
  defp load(s, at, to, x) do
    {runs, missing} = Runs.cut(s.text, at, to, s.direction, s.styles, s.lang)
    runs = for {from, to, level, script, face, style} <- runs, do: {from, to, run(s, level, script, face, style)}
    # The end of a line that fits into the row needs no places for a line end. The guess is for a long one, which would be done two times.
    took = Process.get({__MODULE__, :more})
    bits = if s.width == nil or (to == s.stop and x + (to - at) * elem(s.base, 1) * 0.3 <= s.room), do: Enum.flat_map(runs, fn {from, to, run} -> words(s, run, from, to, []) end)
    bits = if bits != nil and (s.width == nil or fits?(bits, x, s)), do: bits, else: (Process.put({__MODULE__, :more}, took); breaks(s, runs, at, to))
    {bits, %{s | styles: Enum.drop_while(s.styles, fn {_, till, _} -> till <= to and till < byte_size(s.text) end), missing: joined(Enum.reverse(missing), s.missing)}}
  end
  defp fits?([{_, _, kind, w, _, _, _, _} | rest], x, s) do
    x = x + if(kind == :tab, do: s.tab, else: w)
    x <= s.room and fits?(rest, x, s)
  end
  defp fits?([], _, _), do: true
  defp breaks(s, runs, at, to) do
    more = s.text |> binary_part(to, min(s.stop - to, 4 * @ahead)) |> first(@ahead, 0)
    breaks = for {b, _} <- s.text |> binary_part(at, to - at + more) |> Unicode.breaks(), at + b <= to, do: at + b
    {bits, _} = Enum.flat_map_reduce(runs, breaks, fn {from, to, run}, breaks ->
      {mine, breaks} = Enum.split_while(breaks, &(&1 <= to))
      {words(s, run, from, to, mine), breaks}
    end)
    bits
  end
  defp joined([{a, b, why} | new], [{from, a, why} | old]), do: joined(new, [{from, b, why} | old])
  defp joined([one | new], old), do: joined(new, [one | old])
  defp joined([], old), do: old

  # The bits of a text that stands by itself, such as the three points of `cut:`.
  defp bits(s, text, style) do
    {runs, _} = Runs.cut(text, 0, byte_size(text), s.direction, [{0, byte_size(text), style}], s.lang)
    Enum.flat_map(runs, fn {from, to, level, script, face, style} -> words(%{s | text: text}, run(s, level, script, face, style), from, to, []) end)
  end

  defp run(s, level, script, face, {_, size, features}) do
    {id, plan, whole, key} = plan({face, script, if(rem(level, 2) == 1, do: :rtl, else: :ltr), s.lang, features})
    font = Runs.face!(face)
    {up, down} = heights(font, size)
    %{level: level, face: face, size: size, scale: size / font.upm, up: up, down: down, key: key, id: id, plan: plan, whole: whole, font: font}
  end

  # The words of a run, each one with its glyphs. `breaks` are the places for a line end up to the end of the run.
  # When a rule of the font sees the space, the run stays whole but for the spaces at its end.
  # shortcut: only U+0020 hangs over the end of a row. Another space, such as U+3000, counts as a letter. Change this when a text needs it.
  defp words(s, run, from, to, breaks) do
    text = binary_part(s.text, from, to - from)
    till = if run.whole, do: byte_size(text) - blank(text, byte_size(text), 0), else: 0
    text |> scan(0, 0, nil, till, []) |> with_breaks(breaks, s.text, from, run, [])
  end
  defp blank(text, n, k), do: if(k < n and :binary.at(text, n - k - 1) == ?\s, do: blank(text, n, k + 1), else: k)

  defp scan(<<?\t, rest::binary>>, at, from, kind, till, out), do: scan(rest, at + 1, at + 1, nil, till, [{at, at + 1, :tab} | shut(from, at, kind, out)])
  defp scan(<<?\s, rest::binary>>, at, from, kind, till, out) do
    new = if at < till or hangs?(rest), do: :word, else: :space
    if kind == new, do: scan(rest, at + 1, from, kind, till, out), else: scan(rest, at + 1, at, new, till, shut(from, at, kind, out))
  end
  # No line ends between a space and U+200B, but one can end after them. So U+200B hangs over the end of a row too.
  defp scan(<<0x200B::utf8, rest::binary>>, at, from, :space, till, out), do: scan(rest, at + 3, from, :space, till, out)
  defp scan(<<_, rest::binary>>, at, from, :word, till, out), do: scan(rest, at + 1, from, :word, till, out)
  defp scan(<<_, rest::binary>>, at, from, kind, till, out), do: scan(rest, at + 1, at, :word, till, shut(from, at, kind, out))
  defp scan("", at, from, kind, _, out), do: Enum.reverse(shut(from, at, kind, out))
  defp shut(_, _, nil, out), do: out
  defp shut(from, to, kind, out), do: [{from, to, kind} | out]

  defp with_breaks([{a, b, kind} | rest], breaks, text, from, run, out) do
    to = from + b
    {inside, breaks} = Enum.split_while(breaks, &(&1 < to))
    {ends, breaks} = case breaks do
      [^to | breaks] -> {true, breaks}
      _ -> {false, breaks}
    end
    {width, glyphs} = if kind == :tab, do: {0, ""}, else: glyphs(run, binary_part(text, from + a, b - a))
    with_breaks(rest, breaks, text, from, run, [{from + a, to, kind, width * run.scale, glyphs, inside, ends, run} | out])
  end
  defp with_breaks([], _, _, _, _, out), do: Enum.reverse(out)

  # `{width, glyphs}` of a word. The process that asks keeps them, with what they took of the work that the words of a text share. A kept word takes the same again, so a text looks the same
  # in a process that knows its words. A word that a limit stopped is not kept, because the words before it count too.
  defp glyphs(run, word) do
    more = Process.get({__MODULE__, :more})
    key = byte_size(word) <= @longest and {run.id, word}
    case Process.get(__MODULE__, %{}) do
      %{^key => {0, found}} -> found
      %{^key => {took, found}} when took <= more -> Process.put({__MODULE__, :more}, more - took); found
      _ ->
        {found, took, stopped} = shape(run.plan, word, more)
        Process.put({__MODULE__, :more}, max(more - took, 0))
        if key && not stopped, do: keep({run.id, :binary.copy(word)}, {took, found})
        found
    end
  end
  defp shape(plan, word, more) do
    chars = for <<c::utf8 <- word>>, do: c
    # The places of the characters in bytes, when they are not the same numbers.
    places = if length(chars) == byte_size(word), do: nil, else: chars |> Enum.scan(0, &(byte_size(<<&1::utf8>>) + &2)) |> then(&List.to_tuple([0 | &1]))
    {out, took, stopped} = Shape.shape(plan, chars, more)
    Enum.reduce(out, {0, []}, fn {g, c, w, x, y}, {sum, all} ->
      w = min(max(w, 0), 0xFFFF)
      {sum + w, [all | <<g::16, if(places, do: elem(places, c), else: c)::16, w::16, short(x)::16, short(y)::16>>]}
    end) |> then(fn {sum, all} -> {{sum, IO.iodata_to_binary(all)}, took, stopped} end)
  end
  defp short(n), do: min(max(n, -0x8000), 0x7FFF)

  defp keep(key, found) do
    kept = Process.get(__MODULE__, %{})
    Process.put(__MODULE__, if(map_size(kept) >= @kept, do: %{key => found}, else: Map.put(kept, key, found)))
    found
  end

  # The rules of a font for a run: `{number, plan, does a rule see the space, key}`. The key has the script that stands for all with the same plan. The rules take up to 25 ms, so all processes share them. A plan has its font inside, which is shared already.
  # shortcut: at most 512 plans, and two that want the same place do not share. Then each process makes its own. Change this when programs have more fonts than that.
  # The shared plans take at most `@room` bytes together. None of them goes away, because each process that uses it would then get a copy.
  @plans 512
  @room 256_000_000
  defp plan({face, script, direction, lang, features} = key) do
    with nil <- Process.get(__MODULE__, %{})[{:plan, key}] do
      font = Runs.face!(face)
      case Shape.same(font, script) do
        ^script -> plan(key, font)
        same -> plan({face, same, direction, lang, features})
      end |> then(&keep({:plan, key}, &1))
    end
  end
  defp plan({_, script, direction, lang, features} = key, font) do
    place = {__MODULE__, :erlang.phash2(key, @plans)}
    {more, whole} = case :persistent_term.get(place, nil) do
      {^key, more, whole, _} -> {more, whole}
      other ->
        plan = Shape.plan(font, script, direction, lang, features)
        more = Map.reject(plan, fn {k, v} -> is_map_key(font, k) and :erlang.map_get(k, font) === v end)
        whole = Shape.space?(plan)
        if other == nil do
          size = :erts_debug.flat_size(more) * :erlang.system_info(:wordsize)
          taken = Enum.sum(for i <- 0..(@plans - 1), {_, _, _, size} <- [:persistent_term.get({__MODULE__, i}, nil)], do: size)
          if taken + size <= @room, do: :persistent_term.put(place, {key, more, whole, size})
        end
        {more, whole}
    end
    {System.unique_integer(), Map.merge(font, more), whole, key}
  end

  # Puts a row on `out` and goes on with `rest`. `row` has its last bit first.
  defp emit(s, row, from, soft, rest) do
    last = s.rows != nil and s.n + 1 >= s.rows
    if last and s.cut != nil and (soft or s.to < byte_size(s.text)) do
      trim(s, Enum.reverse(row, rest), from)
    else
      to = with [{_, to, _, _, _, _, _, _} | _] <- row, do: to, else: (_ -> from)
      s = put(s, row, from, to, if(soft, do: to, else: s.to), soft)
      case s.out do
        [r | out] when soft and last -> %{s | out: [%{r | soft: false} | out]}
        _ when soft -> fill(rest, [], 0.0, to, s)
        _ -> s
      end
    end
  end

  # The last row that is permitted ends with the text of `cut:`.
  defp trim(s, bits, from) do
    points = for {at, _, kind, w, g, i, e, run} <- bits(s, s.cut, s.base), kind != :tab, do: {w, moved(g, at), i, e, run}
    wide = Enum.reduce(points, 0.0, &(elem(&1, 0) + &2))
    {points, wide} = if wide <= s.room + @loose, do: {points, wide}, else: {[], 0.0}
    row = bits |> fit(s, s.room - wide, 0.0, []) |> Enum.drop_while(&(elem(&1, 2) == :space))
    to = with [{_, to, _, _, _, _, _, _} | _] <- row, do: to, else: (_ -> from)
    # The points stand for no byte of the text.
    points = for {w, g, i, e, run} <- points, do: {to, to, :word, w, g, i, e, run}
    put(s, Enum.reverse(points, row), from, to, to, false)
  end
  defp fit([{_, _, kind, w, _, _, _, _} = bit | rest], s, room, x, row) do
    cond do
      x + w <= room + @loose and kind in [:word, :space, :tab] -> fit(rest, s, room, x + w, [bit | row])
      x + w <= room + @loose -> fit(whole(s, bit) ++ rest, s, room, x, row)
      kind in [:space, :tab] -> row
      true -> with {left, _} <- split(s, bit, room - x, :letters), do: Enum.reverse(left, row), else: (_ -> row)
    end
  end
  defp fit([], _, _, _, row), do: row

  defp put(s, row, from, stop, to, soft) do
    {hanging, seen} = Enum.split_while(row, &(elem(&1, 2) in [:space, :tab]))
    # L1: the spaces at the end of a line have the direction of the text.
    row = if soft, do: Enum.map(hanging, &level(&1, s.level)) ++ seen, else: row
    # Spaces at the end of a text count as long as they fit.
    [hang, all] = for bits <- [hanging, row], do: Enum.reduce(bits, 0.0, &(elem(&1, 3) + &2))
    width = if soft, do: all - hang, else: min(all, max(all - hang, s.room))
    {up, down} = Enum.reduce(row, {s.up, s.down}, fn {_, _, _, _, _, _, _, run}, {up, down} -> {max(up, run.up), max(down, run.down)} end)
    {height, baseline} = if s.line, do: {s.line, (s.line - s.up - s.down) / 2 + s.up}, else: {up + down, up}
    row = Enum.reverse(row)
    row = if Enum.all?(row, &(elem(&1, 7).level == 0)), do: row, else: turned(row)
    parts = parts(row, if(s.level == 1, do: width - all, else: 0.0), [])
    out = %{from: from, to: to, stop: stop, y: s.y, height: height, baseline: baseline, x: 0.0, width: width, soft: soft, parts: parts}
    %{s | out: [out | s.out], n: s.n + 1, y: s.y + height, tall: max(s.tall, up + down)}
  end
  defp level({_, _, _, _, _, _, _, %{level: level}} = bit, level), do: bit
  defp level({from, to, kind, w, glyphs, inside, ends, run}, level) do
    glyphs = if rem(run.level + level, 2) == 1, do: for(<<g::binary-10 <- glyphs>>, do: g) |> Enum.reverse() |> IO.iodata_to_binary(), else: glyphs
    {from, to, kind, w, glyphs, inside, ends, %{run | level: level}}
  end
  defp turned(row) do
    bits = List.to_tuple(row)
    for i <- row |> Enum.map(&elem(&1, 7).level) |> Unicode.order(), do: elem(bits, i)
  end

  # Joins neighbors with one font and direction, so a row has few parts.
  defp parts([{from, to, kind, w, glyphs, _, _, run} | rest], x, out) do
    {all, rest, from, to, w} = if kind == :tab or from == to, do: {[{from, glyphs}], rest, from, to, w}, else: near(rest, run, from, to, w, [{from, glyphs}])
    glyphs = with [{_, glyphs}] <- all, do: glyphs, else: (_ -> all |> Enum.reduce([], fn {at, g}, out -> [moved(g, at - from) | out] end) |> IO.iodata_to_binary())
    parts(rest, x + w, [{x, w, from, to, run.level, run.face, run.size, glyphs} | out])
  end
  defp parts([], _, out), do: Enum.reverse(out)
  defp near([{a, b, kind, w, glyphs, _, _, %{key: key, size: size, level: level}} | rest], %{key: key, size: size, level: level} = run, from, to, sum, out)
       when kind != :tab and a < b and max(b, to) - min(a, from) <= @part and (a == to or b == from), do: near(rest, run, min(a, from), max(b, to), sum + w, [{a, glyphs} | out])
  defp near(rest, _, from, to, sum, out), do: {out, rest, from, to, sum}
  defp moved(glyphs, 0), do: glyphs
  defp moved(glyphs, by), do: for(<<g::16, c::16, rest::48 <- glyphs>>, into: "", do: <<g::16, c + by::16, rest::48>>)
end
