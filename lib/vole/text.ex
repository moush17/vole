defmodule Vole.Text do
  @moduledoc """
  The layout of a text: its letters in rows, with their places. A layout is plain data. It needs no window and no card, and any process can make one.
  The item `:layout` of `Vole.Items` draws it, with its emoji in color.

      font = Vole.Text.font!(:default)
      bold = Vole.Text.font!(:default, weight: 700)
      text = "Vole draws text. This part is important."
      note = Vole.Text.layout(text, font: font, size: 15, width: 280, rows: 3, cut: "…", spans: [{17, 40, font: bold, color: "b00020"}])
      {width, height} = Vole.Text.size(note)

  A place in a text is a number of bytes. Where the direction of the text changes, one place in the text has two places on the screen. So a caret has a side too: `:before` stands at the letter
  before the place, and `:after` at the letter behind it. At the end of a row that goes on in the next one, `:before` is the end of this row and `:after` the start of the next.
  Left and right, `x` and `y` are those of the screen, from the top left of the layout, in pixels or in the units of its `size:`.

  A text can come from a stranger. The time grows with its length only, and one that is not UTF-8 raises an `ArgumentError` with the place of the wrong byte.
  """
  alias Vole.Text.{Fonts, Layout, Runs, Unicode}

  @doc """
  A font for `layout/2`: `{:ok, font}` or `{:error, text}`. `name` is a family of the system such as `"Segoe UI"`, a file such as `"fonts/Inter.ttf"` (a name with a `/`, or one that ends as
  a font does), or `:default`, `:mono`, `:serif` or `:emoji` for that of the system. A list of names gives a font that takes each letter from the first one that has it. A name of the list that is
  not there is left out, as long as one of them is there.

  - `weight: 400`, `width: 100` (percent) and `italic: false`. A file takes them only when it has an axis for them
  - `axes: %{"opsz" => 14}`: other axes of a font that varies. `index: 0`: which font of a file with many

  On Linux, the fonts of the system are those in the folders of `fonts.conf`, or of the file that `FONTCONFIG_FILE` names. A program sees a font that comes later when it starts again.

  The answer is small and can go to other processes. The tables of the font are read one time and stay for as long as the program runs. A family waits for the index of the fonts, for 10 seconds at most.
  """
  def font(name, opts \\ []) do
    opts = Vole.Options.check!(opts, weight: nil, width: nil, italic: false, axes: %{}, index: 0)
    for {key, ok} <- [weight: opts[:weight] == nil or is_number(opts[:weight]), width: opts[:width] == nil or is_number(opts[:width]), italic: is_boolean(opts[:italic]),
                      axes: is_map(opts[:axes]) and Enum.all?(opts[:axes], &match?({tag, n} when is_binary(tag) and is_number(n), &1)), index: is_integer(opts[:index]) and opts[:index] >= 0], not ok, do: wrong(key, opts[key])
    style = %{weight: opts[:weight] || 400, width: opts[:width] || 100, italic: opts[:italic]}
    names = name |> List.wrap() |> Vole.Options.proper!("font: is the name of a font, or a list of names")
    found = Enum.map(names, &find(&1, style, opts))
    case for {:ok, face} <- found, do: face do
      [] -> {:error, if(names == [], do: "a font needs a name", else: Enum.map_join(found, ". ", &elem(&1, 1)))}
      faces -> {:ok, Map.merge(style, %{faces: Enum.uniq(faces), like: Enum.find(names, :default, &(&1 in [:mono, :serif]))})}
    end
  end

  @doc "As `font/2`, but it gives the font and raises an `ArgumentError` when there is none."
  def font!(name, opts \\ []) do
    case font(name, opts) do
      {:ok, font} -> font
      {:error, text} -> raise ArgumentError, text
    end
  end

  defp find(name, style, opts) when is_binary(name) do
    if String.contains?(name, ["/", "\\"]) or String.downcase(Path.extname(name)) in ~w(.ttf .otf .ttc .otc) do
      source = {:file, Path.expand(name), opts[:index]}
      with {:ok, font} <- Runs.face({source, %{}}) do
        has = for {tag, _, _, _} <- font.axes, do: tag
        own = for {tag, n} <- [{"wght", opts[:weight]}, {"wdth", opts[:width]}, {"ital", if(opts[:italic], do: 1)}], n != nil, tag in has, into: %{}, do: {tag, n}
        read(source, Map.merge(own, opts[:axes]))
      end
    else
      family(name, style, opts)
    end
  end
  defp find(name, style, opts) when name in [:default, :mono, :serif, :emoji], do: family(name, style, opts)
  defp find(name, _, _), do: raise(ArgumentError, "a font is the name of a family, a file, :default, :mono, :serif, :emoji or a list of them, not #{inspect(name, limit: 5, printable_limit: 80)}")
  defp family(name, style, opts), do: with({:ok, font} <- Fonts.find(name, Map.to_list(style)), do: read(font.source, Map.merge(font.axes, opts[:axes])))
  defp read(source, axes), do: with({:ok, _} <- Runs.face({source, axes}), do: {:ok, {source, axes}})

  @doc "The families of the system, in the order of their names."
  defdelegate families, to: Fonts

  @options [font: :default, size: 16, width: nil, align: :start, direction: :auto, lang: nil, line: nil, rows: nil, cut: nil, tab: 4, features: [], spans: []]
  @doc """
  Puts a text into rows.

  - `font: :default`: that of `font/2`, or a name for it. `size: 16`: in pixels, or in units for a window with `scale: true`
  - `width: nil`: where a row ends. A row ends after a space or at another place that Unicode permits, and inside of a word only when the word is wider than a row. `nil` is no end.
    A row that ends at a soft hyphen (U+00AD) shows no hyphen
  - `align: :start`: `:start`, `:center`, `:end`, `:left` or `:right`, inside of `width`, or of the widest row when there is none
  - `direction: :auto`: `:ltr`, `:rtl`, or that of the first letter with a direction. It counts for the whole text
  - `lang: nil`: a language such as `"de"` or `"zh-Hant"`. Some fonts have other letters for it
  - `line: nil`: the height of a row. `nil` takes the highest of the fonts in the row, and the first font of `font:` counts in each row, also when no letter there is from it
  - `rows: nil`: at most so many. `cut: nil`: a text such as `"…"` for the end of the last row, when the text goes on
  - `tab: 4`: the places for a tab, in widths of a space
  - `features: []`: those of the font, by their names of four letters. `"tnum"` switches one on, `{"liga", false}` off, and `{"salt", 2}` takes the second choice
  - `spans: []`: `{from, to, opts}` for a part of the text, with `font:`, `size:` and `features:` as above, `color:`, `back:` (a color behind) and `line:` (`:under` or `:through`).
    When two spans meet, the later one wins for each option. A letter with its marks has the `font:`, `size:` and `features:` of its first character, so a span never cuts it in two

  A line end in the text begins a new row. The words that a process had before are kept, so a small change to a text is fast.

  A layout has about 10 bytes for each letter. When a process keeps a very long one, such as 100,000 lines, Erlang can clean all of its memory again and again, and each time takes 10 ms or more.
  `Process.flag(:min_bin_vheap_size, 33_554_432)` in that process prevents it: a full cleaning then waits for 256 MB. A program can also make one layout for each paragraph that shows.
  """
  def layout(text, opts \\ []) do
    is_binary(text) || raise ArgumentError, "a text is a string in UTF-8, and not #{inspect(text, limit: 5, printable_limit: 80)}"
    o = opts |> Vole.Options.check!(@options) |> Map.new()
    if not String.valid?(text) do
      {_, good, _} = :unicode.characters_to_binary(text)
      raise ArgumentError, "the text is not UTF-8 at byte #{byte_size(good)}"
    end
    for {key, ok} <- [width: o.width == nil or (is_number(o.width) and o.width >= 0), align: o.align in [:start, :center, :end, :left, :right], direction: o.direction in [:auto, :ltr, :rtl],
                      lang: o.lang == nil or is_binary(o.lang), line: o.line == nil or positive?(o.line), rows: o.rows == nil or (is_integer(o.rows) and o.rows > 0),
                      cut: o.cut == nil or (is_binary(o.cut) and String.valid?(o.cut)), tab: is_number(o.tab) and o.tab >= 0, spans: is_list(o.spans)], not ok, do: wrong(key, o[key])
    base = {o.font, o.size, o.features} |> style()
    {styles, paints} = spans(text, o.spans, base)
    Layout.make(text, %{o | direction: if(o.direction == :auto, do: direction(text), else: o.direction)} |> Map.merge(%{base: base, styles: styles, paints: paints}))
  end
  defp positive?(n), do: is_number(n) and n > 0
  @takes %{weight: "a number", width: "a number that is not under 0, or nil", italic: "true or false", axes: "a map such as %{\"opsz\" => 14}", index: "a whole number that is not under 0", align: ":start, :center, :end, :left or :right",
    direction: ":auto, :ltr or :rtl", lang: "a text such as \"ja\", or nil", line: "a number over 0, or nil", rows: "a whole number over 0, or nil", cut: "UTF-8 text, or nil", tab: "a number that is not under 0", size: "a number over 0", features: "a list such as [\"tnum\"]",
    spans: "a list of {from, to, options}, with places in the bytes of the text"}
  defp wrong(key, value, takes \\ @takes), do: raise(ArgumentError, "#{key}: is #{takes[key]}, and not #{inspect(value, limit: 5, printable_limit: 80)}")

  defp style({font, size, features}), do: {value(:font, font), value(:size, size), value(:features, features)}
  defp value(:font, %{faces: [_ | _]} = font), do: font
  defp value(:font, name), do: font!(name)
  defp value(:size, size), do: if(positive?(size), do: size, else: wrong(:size, size))
  defp value(:features, list), do: if(is_list(list), do: list, else: wrong(:features, list))
  defp value(:line, line), do: if(line in [:under, :through], do: line, else: wrong(:line, line, %{line: ":under or :through"}))
  defp value(key, value) when key in [:color, :back], do: value
  defp value(key, _), do: raise(ArgumentError, "a span has font:, size:, features:, color:, back: and line:, not #{inspect(key)}")

  # The spans as two lists with no part twice: `{from, to, style}` for the shape of the letters with no gap, and `{from, to, map}` for `color:`, `back:` and `line:`.
  defp spans(text, [], base), do: {[{0, byte_size(text), base}], []}
  defp spans(text, spans, {font, size, features} = base) do
    changes = spans |> Enum.with_index() |> Enum.flat_map(fn {span, i} ->
      with {from, to, opts} when is_integer(from) and is_integer(to) and from in 0..to//1 and to <= byte_size(text) and is_list(opts) <- span, do: :ok, else: (_ -> wrong(:spans, span))
      {from, to, opts} = span
      for at <- [from, to], not border?(text, at), do: raise(ArgumentError, "the span #{inspect(span, limit: 5, printable_limit: 80)} starts or ends inside of a character")
      for {key, value} <- opts, from < to, change <- [{from, key, i, {:on, value(key, value)}}, {to, key, i, :off}], do: change
    end)
    pick = fn keys, first, move ->
      {changes, _} = changes |> Enum.filter(&(elem(&1, 1) in keys)) |> Enum.sort() |> Enum.map_reduce(0, fn change, low -> at = move.(elem(change, 0), low); {put_elem(change, 0, at), at} end)
      sweep(changes, 0, byte_size(text), Map.new(keys, &{&1, :gb_trees.empty()}), first, [])
    end
    shapes = for {from, to, map} <- pick.([:font, :size, :features], %{font: font, size: size, features: features}, &letter(text, &1, &2)), do: {from, to, {map.font, map.size, map.features}}
    {if(shapes == [], do: [{0, 0, base}], else: shapes), for({_, _, map} = paint when map != %{} <- pick.([:color, :back, :line], %{}, fn at, _ -> at end), do: paint)}
  end
  # The first place from `at` on where a letter starts. One starts at `low` too, so many places in one long letter look at it one time.
  defp letter(text, at, low) when at in [0, byte_size(text)] or at <= low, do: max(at, low)
  defp letter(text, at, low), do: letter_from(text, safe(text, at, low), at)
  defp letter_from(_, from, at) when from >= at, do: from
  defp letter_from(text, from, at), do: letter_from(text, next(text, from, :grapheme), at)
  defp border?(text, at), do: at in [0, byte_size(text)] or :binary.at(text, at) not in 0x80..0xBF

  # Goes from change to change. `on` has the spans that are open for each option, by their number, and the last one counts.
  defp sweep([{at, key, i, change} | rest], at, size, on, first, out) do
    tree = case change do
      {:on, value} -> :gb_trees.enter(i, value, on[key])
      :off -> :gb_trees.delete_any(i, on[key])
    end
    sweep(rest, at, size, %{on | key => tree}, first, out)
  end
  defp sweep(changes, at, size, on, first, out) do
    to = with [{to, _, _, _} | _] <- changes, do: to, else: (_ -> size)
    now = for {key, tree} <- on, not :gb_trees.is_empty(tree), into: first, do: {key, elem(:gb_trees.largest(tree), 1)}
    out = case out do
      _ when at == to -> out
      [{from, ^at, ^now} | more] -> [{from, to, now} | more]
      _ -> [{at, to, now} | out]
    end
    if changes == [], do: Enum.reverse(out), else: sweep(changes, to, size, on, first, out)
  end

  @doc "The width of the widest row and the height of all rows: `{width, height}`. Spaces where a row goes on in the next one do not count."
  def size(layout), do: {layout.width, layout.height}

  @doc "The rows from the top: a list of `{from, to, y, height, baseline, width}`. `baseline` is the way from the top of the row to the line that the letters stand on."
  def rows(layout), do: for(r <- Tuple.to_list(layout.rows), do: {r.from, r.to, r.y, r.height, r.baseline, r.width})

  @doc """
  The outlines of all letters of a layout as one `Vole.Path`, for a text with a stroke, with one gradient over all of its rows, or as the hole in another shape. Its point 0, 0 is the top left of the layout.

      note = Vole.Text.layout("Vole", font: Vole.Text.font!(:default, weight: 700), size: 64)
      letters = Vole.Text.path(note)
      {width, _} = Vole.Text.size(note)
      warm = {:gradient, {:line, {0, 0}, {width, 0}}, [{0, "e67e22"}, {1, "b00020"}], []}
      items = [
        {:path, letters, fill: warm, stroke: {2, "2b2118"}, at: {20, 20}},
        {:group, [at: {20, 120}, clip: {:path, letters, []}], [{:rect, 0, 0, width, 40, fill: "2f80ed"}, {:rect, 0, 40, width, 60, fill: "0a5a61"}]}
      ]

  `Vole.Path.difference(plate, letters)` cuts the letters out of the path `plate`.

  - Only the letters are in it. The colors of `spans:` are not, and `line:` and `back:` are not either: `boxes/3` gives the rectangles for them.
  - An emoji in color is a picture and has no outline, so its place stays empty. Draw the layout itself, with `:layout`, for a text with emoji.
  - The letters of some fonts have parts that lie over each other. A fill does not show it, but a stroke does: `Vole.Path.simplify/1` takes the lines inside away.
  - A text that only shows is quicker as a `:layout`, which also takes a gradient. A path has at most 65,536 curves, which is about 5,000 Latin letters and fewer of other scripts, and a longer text raises an `ArgumentError`.
  """
  def path(layout) do
    steps = for {row, n} <- layout.rows |> Tuple.to_list() |> Enum.with_index(), {runs, _, _} = Vole.Letters.text(layout, n), {:text, {face, size}, _, glyphs} <- runs, {glyph, {x, y}, _} <- glyphs,
      step <- Vole.Letters.path({face, size, glyph}, {row.x + x, row.y + row.baseline + y}).steps, do: step
    Vole.Path.new(steps)
  end

  @doc """
  What the layout could not show as it should: a list of `{from, to, why}`. `why` is

  - `:font`: no font has these letters, so they are empty boxes
  - `:indexing`: the index of the fonts of the system is not ready yet, so these letters are empty boxes, or emoji without color. A new layout can have them a moment later
  - `{:script, name}`: Vole shows these letters, but it does not know the rules of their script, such as `:Ethi`
  """
  def missing(layout), do: layout.missing

  @doc "The direction of a text by its first letter that has one: `:ltr` or `:rtl`. A part that is isolated does not count."
  def direction(text) when is_binary(text), do: direction(text, 0)
  defp direction(<<c, rest::binary>>, depth) when c < 0x80, do: if(depth == 0 and (c in ?a..?z or c in ?A..?Z), do: :ltr, else: direction(rest, if(c in [?\n, ?\r], do: 0, else: depth)))
  defp direction(<<c::utf8, rest::binary>>, depth) do
    case elem(Unicode.of(c), 0) do
      :L when depth == 0 -> :ltr
      r when r in [:R, :AL] and depth == 0 -> :rtl
      i when i in [:LRI, :RLI, :FSI] -> direction(rest, depth + 1)
      :PDI -> direction(rest, max(depth - 1, 0))
      :B -> direction(rest, 0)
      _ -> direction(rest, depth)
    end
  end
  defp direction(_, _), do: :ltr

  # Places

  # A place on the screen is `{number of the row, :start | :end}`, or `{number of the row, parts, byte}` where the first one of `parts` has the byte.
  # The parts of a row that stand for a text. The three points of `cut:` stand for none.
  defp parts(row), do: Enum.filter(row.parts, &(elem(&1, 2) < elem(&1, 3)))

  # `[{byte, x}]` for a part, in the order of the text, from its start to its end.
  defp stops(layout, {x, width, from, to, level, face, size, glyphs}) do
    ways = if glyphs == "" do
      [{0, 0.0}, {to - from, width}]
    else
      font = Runs.face!(face)
      for {b, way} <- Runs.stops(binary_part(layout.text, from, to - from), glyphs, level, font), do: {b, way * size / font.upm}
    end
    for {b, way} <- ways, do: {from + b, if(rem(level, 2) == 0, do: x + way, else: x + width - way)}
  end

  @doc false
  # The number of the last one in a tuple, such as the rows, for which `below` is true, or 0.
  def last(rows, below), do: row(rows, below)
  defp row(rows, below), do: row(rows, below, 0, tuple_size(rows) - 1)
  defp row(_, _, low, high) when low >= high, do: low
  defp row(rows, below, low, high) do
    middle = div(low + high + 1, 2)
    if below.(elem(rows, middle)), do: row(rows, below, middle, high), else: row(rows, below, low, middle - 1)
  end

  # Where a caret stands: `{number of the row, :start | :end | {part, byte, x}}`. The start and the end of a row are those of the direction of the text.
  defp place(layout, byte, side) do
    if not (is_integer(byte) and byte in 0..byte_size(layout.text)) or side not in [:before, :after], do: raise(ArgumentError, "a place is a byte from 0 to #{byte_size(layout.text)} with :before or :after, not #{inspect({byte, side})}")
    n = row(layout.rows, &(&1.from <= byte))
    r = elem(layout.rows, n)
    wraps = n > 0 and elem(layout.rows, n - 1).soft
    cond do
      byte == r.from and side == :before and wraps -> {n - 1, :end}
      byte == r.from and (side == :before or wraps) -> {n, :start}
      byte >= r.stop and (side == :after or byte > r.stop) -> {n, :end}
      true ->
        inside = if side == :before, do: &(elem(&1, 2) < byte and byte <= elem(&1, 3)), else: &(elem(&1, 2) <= byte and byte < elem(&1, 3))
        part = Enum.find(parts(r), inside)
        {found, x} = layout |> stops(part) |> Enum.take_while(&(elem(&1, 0) <= byte)) |> List.last()
        # A place inside of a letter is the one before it.
        if found == byte, do: {n, {part, byte, x}}, else: place(layout, found, side)
    end
  end

  # The left or right side of a row.
  defp edge(row, side) do
    case {parts(row), side} do
      {[], _} -> 0.0
      {[{x, _, _, _, _, _, _, _} | _], :left} -> x
      {parts, :right} -> with {x, width, _, _, _, _, _, _} <- List.last(parts), do: x + width
    end
  end
  defp side(%{direction: :ltr}, :start), do: :left
  defp side(%{direction: :rtl}, :start), do: :right
  defp side(%{direction: :ltr}, :end), do: :right
  defp side(%{direction: :rtl}, :end), do: :left

  @doc "Where a caret stands for a byte and a side: `{x, y, height, :ltr | :rtl}`, with the direction of the letter that it stands at. A byte inside of a letter counts as the start of it."
  def caret(layout, byte, side \\ :after) do
    {n, where} = place(layout, byte, side)
    r = elem(layout.rows, n)
    {x, direction} = case where do
      {part, _, x} -> {x, if(rem(elem(part, 4), 2) == 0, do: :ltr, else: :rtl)}
      border -> {edge(r, side(layout, border)), layout.direction}
    end
    {r.x + x, r.y, r.height, direction}
  end

  @doc "The place that is nearest to a point: `{byte, side}`. A point outside of the text gives the nearest place inside."
  def at(_, point) when not (tuple_size(point) == 2 and is_number(elem(point, 0)) and is_number(elem(point, 1))), do: raise(ArgumentError, "a point is {x, y}, and not #{inspect(point, limit: 5)}")
  def at(layout, {x, y}) do
    n = row(layout.rows, &(&1.y <= y))
    r = elem(layout.rows, n)
    {x, parts} = {x - r.x, parts(r)}
    cond do
      parts == [] or x <= edge(r, :left) -> border(layout, n, :left)
      x >= edge(r, :right) -> border(layout, n, :right)
      true ->
        {_, _, from, to, _, _, _, _} = part = parts |> Enum.take_while(&(elem(&1, 0) <= x)) |> List.last()
        {byte, _} = layout |> stops(part) |> Enum.min_by(&abs(elem(&1, 1) - x))
        cond do
          # At the end of a row that goes on, these two would be another place.
          byte == to and to == r.to and r.soft and elem(part, 4) != level(layout) -> beside(layout, n, parts, part, byte)
          byte == from and from == r.from and elem(part, 4) != level(layout) -> beside(layout, n, parts, part, byte)
          byte == to -> {byte, :before}
          true -> {byte, :after}
        end
    end
  end
  defp level(layout), do: if(layout.direction == :rtl, do: 1, else: 0)

  # The place for the left or right side of a row.
  defp border(layout, n, side) do
    r = elem(layout.rows, n)
    cond do
      side == side(layout, :start) -> {r.from, if(n > 0 and elem(layout.rows, n - 1).soft, do: :after, else: :before)}
      r.soft -> {r.to, :before}
      true -> {r.stop, :after}
    end
  end

  # The place at one end of a part, by the part beside it.
  defp beside(layout, n, parts, part, byte) do
    i = Enum.find_index(parts, &(&1 == part))
    right = (byte == elem(part, 3)) == (rem(elem(part, 4), 2) == 0)
    between(layout, n, parts, if(right, do: i + 1, else: i))
  end
  # The place between the part `i` and the one to the left of it. Of two directions, the one that is nearer to that of the text counts. So each place has one name.
  defp between(layout, n, _, 0), do: border(layout, n, :left)
  defp between(layout, n, parts, i) do
    case Enum.drop(parts, i - 1) do
      [_] -> border(layout, n, :right)
      [{_, _, from, to, level, _, _, _}, {_, _, _, _, next, _, _, _} | _] when level <= next -> if rem(level, 2) == 0, do: {to, :before}, else: {from, :after}
      [_, {_, _, from, to, level, _, _, _} | _] -> if rem(level, 2) == 0, do: {from, :after}, else: {to, :before}
    end
  end

  @doc """
  The rectangles of the text from one byte to another, such as for a selection: a list of `{x, y, width, height}`, from the top and from the left. A row can have several where the direction changes.
  A letter of which only a part is between the two bytes counts as a whole. When both bytes are the same, a rectangle has the width 0, and a byte inside of a letter counts as the start of it.
  Each empty row, from the row of the first byte to that of the last one, gives a rectangle with the width 0.
  """
  def boxes(layout, from, to) when is_integer(from) and is_integer(to) and from <= to do
    if from < 0 or to > byte_size(layout.text), do: raise(ArgumentError, "the bytes #{from} to #{to} are not in the text")
    first = row(layout.rows, &(&1.from <= from))
    Enum.flat_map(first..row(layout.rows, &(&1.from <= to)), fn n ->
      r = elem(layout.rows, n)
      list = for {x, width, a, b, _, _, _, _} = part <- parts(r), a < to, b > from do
        if from <= a and b <= to, do: {x, x + width}, else: layout |> stops(part) |> cover(from, to)
      end
      list = if parts(r) == [], do: [{0.0, 0.0}], else: list
      for {left, right} <- joined(list), do: {r.x + left, r.y, right - left, r.height}
    end)
  end
  # From the last stop at or before `from` to the first one at or after `to`, when the part has them.
  defp cover([first | _] = stops, from, to) do
    {_, start} = stops |> Enum.take_while(&(elem(&1, 0) <= from)) |> List.last(first)
    {_, stop} = if from == to, do: {to, start}, else: Enum.find(stops, List.last(stops), &(elem(&1, 0) >= to))
    {min(start, stop), max(start, stop)}
  end
  defp joined([{a, b}, {c, d} | rest]) when c - b < 0.001, do: joined([{a, d} | rest])
  defp joined([one | rest]), do: [one | joined(rest)]
  defp joined([]), do: []

  @doc false
  # Each letter with its place, for `Vole.Access`: `[{from, to, x, y, width, height}]`.
  def letters(layout) do
    for r <- Tuple.to_list(layout.rows), part <- parts(r), stops = stops(layout, part), {{from, a}, {to, b}} <- Enum.zip(stops, tl(stops)), do: {from, to, r.x + min(a, b), r.y, abs(b - a), r.height}
  end

  @doc """
  The next place that a person sees to the `:left` or `:right` of `{byte, side}`: `{byte, side}`, or `:start` or `:end` when the text has no more. At the side of a row it goes on in the next one or
  the one before. From the start to the end of a text, it gives each place one time.
  """
  def step(_, place, _) when tuple_size(place) != 2, do: raise(ArgumentError, "a place in a text is {byte, :before} or {byte, :after}, and not #{inspect(place, limit: 5)}")
  def step(layout, {byte, side}, direction) when direction in [:left, :right] do
    {n, where} = place(layout, byte, side)
    parts = parts(elem(layout.rows, n))
    case where do
      {part, byte, _} -> walk(layout, n, parts, Enum.find_index(parts, &(&1 == part)), byte, direction)
      border -> if side(layout, border) == direction, do: over(layout, n, direction), else: walk(layout, n, parts, if(direction == :left, do: length(parts) - 1, else: 0), nil, direction)
    end
  end

  # From a byte of the part `i`, or from the side of it that is behind (`nil`).
  defp walk(layout, n, [], _, _, direction), do: over(layout, n, direction)
  defp walk(layout, n, parts, i, byte, direction) do
    part = Enum.at(parts, i)
    ahead = (direction == :right) == (rem(elem(part, 4), 2) == 0)
    bytes = layout |> stops(part) |> Enum.map(&elem(&1, 0))
    bytes = if ahead, do: bytes, else: Enum.reverse(bytes)
    case Enum.drop_while(bytes, &(&1 != (byte || hd(bytes)))) do
      [_, _, _ | _] = [_, next | _] -> {next, :after}
      [_, _] -> landed(layout, n, parts, if(direction == :right, do: i + 1, else: i), direction)
      [_] when direction == :right and i + 1 < length(parts) -> walk(layout, n, parts, i + 1, nil, direction)
      [_] when direction == :left and i > 0 -> walk(layout, n, parts, i - 1, nil, direction)
      [_] -> over(layout, n, direction)
    end
  end
  # The end of a row that goes on is the start of the next one.
  defp landed(layout, n, parts, i, direction) do
    side = if direction == :right, do: length(parts), else: 0
    if i == side and direction == side(layout, :end) and elem(layout.rows, n).soft, do: border(layout, n + 1, side(layout, :start)), else: between(layout, n, parts, i)
  end
  defp over(layout, n, direction) do
    ahead = direction == side(layout, :end)
    cond do
      ahead and n + 1 == tuple_size(layout.rows) -> :end
      ahead and elem(layout.rows, n).soft -> step(layout, border(layout, n + 1, side(layout, :start)), direction)
      ahead -> border(layout, n + 1, side(layout, :start))
      n == 0 -> :start
      elem(layout.rows, n - 1).soft -> step(layout, border(layout, n - 1, side(layout, :end)), direction)
      true -> border(layout, n - 1, side(layout, :end))
    end
  end

  @doc """
  The next limit after a byte in a text: the byte after a character (`:point`), after a letter as a person sees it (`:grapheme`), or at the next end or start of a word (`:word`). A row of spaces and a point
  are words too, as in Unicode. The end of the text gives itself.
  """
  def next(text, byte, unit) when is_binary(text) and unit in [:point, :grapheme, :word] do
    size = byte_size(text)
    inside!(text, byte)
    cond do
      byte == size -> size
      unit == :word ->
        from = line_start(text, byte)
        text |> line(from, byte) |> Unicode.words() |> Enum.find_value(size, &(from + &1 > byte && from + &1))
      true ->
        rest = binary_part(text, byte, size - byte)
        byte + byte_size(if(unit == :point, do: String.next_codepoint(rest), else: String.next_grapheme(rest)) |> elem(0))
    end
  end

  @doc "The limit before a byte, as in `next/3`. The start of the text gives itself."
  def prev(text, byte, unit) when is_binary(text) and unit in [:point, :grapheme, :word] do
    inside!(text, byte)
    cond do
      byte == 0 -> 0
      unit == :point -> back(text, byte - 1)
      unit == :grapheme ->
        from = safe(text, back(text, byte - 1), 0)
        text |> binary_part(from, byte - from) |> Runs.borders() |> Enum.reverse() |> tl() |> hd() |> Kernel.+(from)
      true ->
        from = line_start(text, byte - 1)
        text |> line(from, byte) |> Unicode.words() |> Enum.reduce_while(from, &if(from + &1 < byte, do: {:cont, from + &1}, else: {:halt, &2}))
    end
  end
  defp inside!(text, byte), do: if(not (is_integer(byte) and byte in 0..byte_size(text) and border?(text, byte)), do: raise(ArgumentError, "no character of the text starts at byte #{inspect(byte)}"))
  # The start of the character at a byte.
  defp back(_, 0), do: 0
  defp back(text, at), do: if(:binary.at(text, at) in 0x80..0xBF, do: back(text, at - 1), else: at)

  # A place at or before `at` where a letter starts, whatever stands before it, or `low`: two characters that are two letters by themselves, and the first one is no mark, joiner or flag.
  defp safe(_, at, low) when at <= low, do: low
  defp safe(text, at, low) do
    before = back(text, at - 1)
    <<a::utf8, c::utf8, _::binary>> = binary_part(text, before, byte_size(text) - before)
    if :erlang.band(elem(Unicode.of(a), 6), 35) == 0 and match?({<<^a::utf8>>, _}, String.next_grapheme(<<a::utf8, c::utf8>>)), do: at, else: safe(text, before, low)
  end

  # The line around a byte, up to its line end. A word never goes over it.
  defp line_start(_, 0), do: 0
  defp line_start(text, at), do: if(:binary.at(text, at - 1) == ?\n, do: at, else: line_start(text, at - 1))
  defp line(text, from, byte) do
    to = with {at, 1} <- :binary.match(text, "\n", scope: {byte, byte_size(text) - byte}), do: at + 1, else: (_ -> byte_size(text))
    binary_part(text, from, to - from)
  end
end
