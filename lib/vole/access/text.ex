defmodule Vole.Access.Text do
  @moduledoc false
  # The text of a node of `Vole.access/2`: its check, the part of it that goes to a system, and the places in it.
  # All places are bytes from the start of the whole text of the program. `first` is the place where `text` of a node starts.
  alias Vole.Text.{Runs, Unicode}

  # A system gets so many bytes at most. The text of a program can be much longer.
  # shortcut: a reader that reads all of a long text stops at the end of the part, until the caret moves on. A letter of several characters at the edge of the part can lose some of them.
  @most 262_144
  # A new part has so many bytes on each side of the caret, so it can grow while a person writes.
  @side 98_304
  # When the caret comes nearer to an edge of the part, or further from one, there is a new part.
  @near 16_384
  @far 131_072

  # ---- In the process of the program

  @doc """
  The node with its text options in the form for `next/2`: `all` is `{first, text, rows}` with the whole text and the places of the rows near the caret, and `layout` has only the rows that show. A wrong option goes to `wrong`, which raises.
  The cost must not grow with the text, so only the text near the caret is looked at.
  """
  def check!(%{password: true, role: role}, wrong) when role != :text_field, do: wrong.("only a :text_field has password:")
  def check!(%{password: true, lines: true}, wrong), do: wrong.("a password has one line, so it has no lines:")
  def check!(%{text: nil, layout: nil} = node, wrong) do
    key = Enum.find([:first, :selection, :rows], &Map.fetch!(node, &1))
    key && wrong.("#{key}: needs text: or layout:")
    if(node.role == :text_field, do: wrong.("a :text_field needs text: or layout:, or nobody can read it"), else: node)
  end
  def check!(node, wrong) do
    node.role in [:text_field, :text] || wrong.("only a :text_field and a :text have text: or layout:")
    first = node.first || 0
    layouts = layouts(node.layout, first) || wrong.("layout: is {x, y, layout}, with that of Vole.Text.layout/2, or a list of {x, y, layout, first}")
    text = node.text || (match?({_, _, _}, node.layout) && elem(node.layout, 2).text) || wrong.("a list in layout: needs text:")
    node.password and String.replace(text, "•", "") != "" && wrong.("the text of a password has one • for each letter, and nothing else")
    stop = first + byte_size(text)
    {from, to} = node.selection || {first, first}
    from in first..stop and to in first..stop || wrong.("selection: is not in the text, which has the places #{first} to #{stop}")
    # No part around the caret reaches further.
    {low, high} = if(stop - first <= @most, do: {first, stop}, else: {max(first, to - @far), min(stop, to + @far)})
    near = binary_part(text, low - first, high - low)
    # The two edges can stand inside of a character, but not those of the text of the program.
    {low, near} = whole(low, near, low > first, high < stop)
    case :unicode.characters_to_binary(near) do
      ^near -> :ok
      {_, good, _} -> wrong.("the text is not UTF-8 at the place #{low + byte_size(good)}")
    end
    high = low + byte_size(near)
    for {_, _, l, at} <- layouts, at < first or at + byte_size(l.text) > stop or binary_part(text, at - first, byte_size(l.text)) != l.text, do: wrong.("the layout at the place #{at} has another text than text:")
    place?(text, from - first) and place?(text, to - first) || wrong.("selection: #{inspect(node.selection)} is inside of a character")
    rows = rows(node.rows || [], first, stop, low, high, text, []) || wrong.("rows: is a list of places where a character of the text starts, from #{first} to #{stop}")
    # One binary, because a list with thousands of places takes long to send and to compare.
    rows = for at <- :lists.usort(Enum.reduce(layouts, rows, &begins(&1, low, high, &2))), into: <<>>, do: <<at - first::64>>
    %{node | text: nil, first: nil, rows: nil, selection: node.selection, layout: for(l <- layouts, l = shown(l, node.box), do: l), all: {first, text, rows}}
  end

  defp layouts(nil, _), do: []
  defp layouts({x, y, layout}, first), do: layouts([{x, y, layout, first}], first)
  defp layouts(list, _) when is_list(list) do
    if List.improper?(list) == false and Enum.all?(list, &match?({x, y, %{text: _, rows: rows, direction: _}, first} when is_number(x) and is_number(y) and is_tuple(rows) and is_integer(first), &1)), do: list
  end
  defp layouts(_, _), do: nil

  defp whole(low, near, before, after_it) do
    skip = if(before, do: Enum.find(0..3, 0, &place?(near, &1)), else: 0)
    near = binary_part(near, skip, byte_size(near) - skip)
    # A character with 4 bytes, of which 1 to 3 are there.
    cut = if(after_it, do: Enum.find(1..3, 0, fn n -> byte = :binary.at(near, byte_size(near) - n); byte >= 0xC0 and n < bytes(byte) end), else: 0)
    {low + skip, binary_part(near, 0, byte_size(near) - cut)}
  end
  defp bytes(byte), do: if(byte >= 0xF0, do: 4, else: if(byte >= 0xE0, do: 3, else: 2))

  # Only the rows near the caret, because each of them goes to another process.
  defp rows([at | rest], first, stop, low, high, text, out) when is_integer(at) and at >= first and at <= stop do
    cond do
      at < low or at > high -> rows(rest, first, stop, low, high, text, out)
      place?(text, at - first) -> rows(rest, first, stop, low, high, text, [at | out])
      true -> nil
    end
  end
  defp rows([], _, _, _, _, _, out), do: out
  defp rows(_, _, _, _, _, _, _), do: nil

  defp begins({_, _, %{rows: rows}, first}, low, high, out), do: begins(rows, Vole.Text.last(rows, &(&1.from + first <= high)), first, low, high, out)
  defp begins(_, -1, _, _, _, out), do: out
  defp begins(rows, n, first, low, high, out) do
    case elem(rows, n).from + first do
      at when at < low -> out
      at when at > high -> begins(rows, n - 1, first, low, high, out)
      at -> begins(rows, n - 1, first, low, high, [at | out])
    end
  end

  # A layout with the rows that are in the box, and nil when there are none. A row can start above the box.
  defp shown(_, nil), do: nil
  defp shown({x, y, %{rows: rows} = layout, first}, {_, top, _, height}) do
    {from, to} = {Vole.Text.last(rows, &(&1.y + y <= top)), Vole.Text.last(rows, &(&1.y + y < top + height))}
    row = elem(rows, from)
    if row.y + y < top + height and elem(rows, to).y + y + elem(rows, to).height > top,
      do: {x, y, %{text: layout.text, direction: layout.direction, rows: List.to_tuple(for(n <- from..to, do: elem(rows, n)))}, first}
  end

  # ---- In `Vole.Access`

  @doc """
  The new node with the part of its text for a system, and what changed in the text since the old node, which can be nil: `{node, change}`.
  A change is nil, `{from, old, new}` when one place of the part changed and all else stayed, or `:part` for another part of the text.
  """
  # A `:text` that had no text of its own before.
  def next(%{all: nil}, node), do: {elem(next(nil, node), 0), :part}
  def next(old, %{all: {first, text, given}, selection: selection} = node) do
    stop = first + byte_size(text)
    caret = if(selection, do: elem(selection, 1), else: first)
    change = old && between(old.all, node.all)
    moved = old && moved({old.first, old.first + byte_size(old.text)}, change)
    {from, to} = part = cond do
      stop - first <= @most -> {first, stop}
      moved && fits?(moved, caret, first, stop) -> moved
      true ->
        {from, to} = {max(first, caret - @side), min(stop, caret + @side)}
        {first + border(text, from - first), first + border(text, to - first)}
    end
    shown = binary_part(text, from - first, to - from)
    change = cond do
      old == nil or (from == old.first and shown == old.text) -> nil
      moved == part and match?({at, _, _} when at >= from and at <= to, change) ->
        {at, was, is} = change
        # In this case the old part starts at the same place.
        {at, binary_part(old.text, at - from, was), binary_part(text, at - first, is)}
      true -> :part
    end
    given = inside(given, from - first, to - first)
    # The program can give more rows than those of the part, and others when the caret moves.
    same = old != nil and change == nil and elem(old.all, 0) == first and inside(elem(old.all, 2), from - first, to - first) == given
    rows = if(same, do: old.rows, else: lines(shown, from, to, stop, for(<<at::64 <- given>>, do: first + at)))
    selection = with({a, b} <- selection, do: {a |> max(from) |> min(to), b})
    {%{node | text: shown, first: from, rows: rows, selection: selection}, change}
  end

  # The places of rows from one place to another.
  defp inside(rows, from, to) do
    {a, b} = {before(rows, from, 0, div(byte_size(rows), 8)), before(rows, to + 1, 0, div(byte_size(rows), 8))}
    binary_part(rows, a * 8, (b - a) * 8)
  end
  # How many of them are before a place.
  defp before(_, _, low, low), do: low
  defp before(rows, place, low, high) do
    middle = div(low + high, 2)
    <<_::binary-size(^middle * 8), at::64, _::binary>> = rows
    if(at < place, do: before(rows, place, middle + 1, high), else: before(rows, place, low, middle))
  end

  # A line end starts a new row, whatever the program says.
  defp lines(text, from, to, stop, given) do
    ends = for {at, 1} <- :binary.matches(text, "\n"), do: from + at + 1
    # The part can end before the next row.
    last = if(to < stop, do: to - 1, else: to)
    List.to_tuple([from | for(at <- :lists.umerge(ends, given), at > from and at <= last, do: at)])
  end

  # What changed in the whole text: `:same`, `{at, bytes before, bytes now}`, or nil when the two have nothing in common.
  defp between({first, text, _}, {first, text, _}), do: :same
  defp between({first, old, _}, {first, new, _}) do
    at = border(new, :binary.longest_common_prefix([old, new]))
    room = min(byte_size(old), byte_size(new)) - at
    back = min(:binary.longest_common_suffix([old, new]), room)
    back = Enum.find(back..max(back - 3, 0)//-1, 0, &place?(new, byte_size(new) - &1))
    {first + at, byte_size(old) - at - back, byte_size(new) - at - back}
  end
  defp between({a, old, _}, {b, new, _}) do
    {from, to} = {max(a, b), min(a + byte_size(old), b + byte_size(new))}
    if(from < to and binary_part(old, from - a, to - from) == binary_part(new, from - b, to - from), do: :same)
  end

  # Where the old part is after the change.
  defp moved(part, :same), do: part
  defp moved({from, to}, {at, was, is}) when at >= from and at + was <= to, do: {from, to + is - was}
  defp moved({from, to}, {at, was, is}) when at + was <= from, do: {from + is - was, to + is - was}
  defp moved({_, to} = part, {at, _, _}) when at >= to, do: part
  defp moved(_, _), do: nil
  defp fits?({from, to}, caret, first, stop), do: from >= first and to <= stop and side?(caret - from, from == first) and side?(to - caret, to == stop)
  defp side?(size, edge), do: size <= @far and (edge or size >= @near)

  # ---- For the systems

  @doc "The next place in the text of a node after `at`: where a `:letter`, a `:word` or a `:row` starts, or the end of the text. Spaces belong to the word before them."
  def next(node, at, unit) when unit in [:letter, :word, :row] do
    stop = node.first + byte_size(node.text)
    cond do
      at >= stop -> stop
      unit == :row -> n = Vole.Text.last(node.rows, &(&1 <= at)); if(n + 1 < tuple_size(node.rows), do: elem(node.rows, n + 1), else: stop)
      unit == :letter -> node.first + Vole.Text.next(node.text, border(node.text, at - node.first), :grapheme)
      true -> node.first + ahead(node.text, at - node.first)
    end
  end

  @doc "The place before `at`, as in `next/3`, or the start of the text. For a place inside of a word it is the start of this word."
  def prev(node, at, unit) when unit in [:letter, :word, :row] do
    cond do
      at <= node.first -> node.first
      unit == :row -> elem(node.rows, Vole.Text.last(node.rows, &(&1 < at)))
      unit == :letter -> node.first + Vole.Text.prev(node.text, border(node.text, min(at - node.first, byte_size(node.text))), :grapheme)
      true -> node.first + behind(node.text, min(at - node.first, byte_size(node.text)))
    end
  end

  @doc "Where the text from one place to another shows in the window: a list of `{x, y, width, height}`, as in `Vole.Text.boxes/3`. From a place to itself, it is the caret there, with the width 0. It is empty for a text that does not show, or without `layout:`."
  def boxes(node, from, to) when from <= to do
    Enum.flat_map(node.layout || [], fn {x, y, layout, first} ->
      {low, high} = {elem(layout.rows, 0).from + first, elem(layout.rows, tuple_size(layout.rows) - 1).to + first}
      {a, b} = {max(from, low), min(to, high)}
      cond do
        # `Vole.Text.boxes/3` has none at the edge of a part with one direction.
        from == to and a == b -> {cx, cy, h, _} = Vole.Text.caret(layout, a - first); [{x + cx, y + cy, 0.0, h}]
        # Not the edge of a layout that only touches the text.
        a < b or (a == b and low == high) -> for({bx, by, w, h} <- Vole.Text.boxes(layout, a - first, b - first), do: {x + bx, y + by, w, h})
        true -> []
      end
    end)
  end

  @doc "The place in the text that is nearest to a point of the window, or nil for a text that does not show."
  def at(node, {px, py}) do
    away = fn {_, y, %{rows: rows}, _} ->
      last = elem(rows, tuple_size(rows) - 1)
      max(max(y + elem(rows, 0).y - py, py - y - last.y - last.height), 0)
    end
    with [_ | _] <- node.layout do
      {x, y, layout, first} = Enum.min_by(node.layout, away)
      {byte, _} = Vole.Text.at(layout, {px - x, py - y})
      (byte + first) |> max(node.first) |> min(node.first + byte_size(node.text))
    else
      _ -> nil
    end
  end

  @doc "Each letter that shows, with its place in the text and in the window: `[{from, to, x, y, width, height}]`."
  def letters(node), do: for({x, y, layout, first} <- node.layout || [], {from, to, lx, ly, w, h} <- Vole.Text.letters(layout), do: {from + first, to + first, x + lx, y + ly, w, h})

  @doc """
  One byte for each byte of the text of a node, for a system that looks for the places by itself: 1 where a letter starts, 2 where a word starts, and 3 for both. The first byte has 3.
  All of a long text takes long. So after `{:text, id, from, old, new}`, `marks/3` takes the marks of before and looks only at the words around the change.
  """
  def marks(node), do: fresh(node.text, 0, byte_size(node.text))
  def marks(node, {at, old, new}, marks) do
    {text, at} = {node.text, at - node.first}
    from = low(text, border(text, max(at - 1, 0)), 0)
    to = high(text, min(at + byte_size(new) + 1, byte_size(text)), byte_size(text))
    was = to - byte_size(new) + byte_size(old)
    <<binary_part(marks, 0, from)::binary, fresh(text, from, to)::binary, binary_part(marks, was, byte_size(marks) - was)::binary>>
  end

  defp fresh(_, at, at), do: ""
  defp fresh(text, from, to) do
    words = if(from == 0 or start?(text, from), do: [from], else: []) ++ starts(text, from, to)
    text |> binary_part(from, to - from) |> Runs.borders() |> marked(from, words, "")
  end
  defp marked([a, b | rest], from, words, out) do
    words = Enum.drop_while(words, &(&1 < from + a))
    marked([b | rest], from, words, <<out::binary, if(match?([w | _] when w == from + a, words), do: 3, else: 1), 0::size((b - a - 1) * 8)>>)
  end
  defp marked([_], _, _, out), do: out

  # ---- Words

  # The first start of a word after `at`, or the end.
  defp ahead(text, at) do
    to = high(text, at + 1, min(byte_size(text), at + 1 + @near))
    text |> starts(low(text, border(text, at), max(at - @near, 0)), to) |> Enum.find(&(&1 > at)) || if(to == byte_size(text), do: to, else: ahead(text, to))
  end
  # The last one before `at`, or the start.
  defp behind(text, at) do
    from = low(text, border(text, at - 1), max(at - 1 - @near, 0))
    all = starts(text, from, high(text, at, min(byte_size(text), at + @near)))
    all = if(from == 0 or start?(text, from), do: [from | all], else: all)
    all |> Enum.take_while(&(&1 < at)) |> List.last() || behind(text, from)
  end

  # The starts of words after `from`, up to `to`. Unicode has the spaces as words too, and a person who goes from word to word does not want them.
  defp starts(text, from, to), do: for(n <- text |> binary_part(from, to - from) |> Unicode.words(), at = from + n, start?(text, at), do: at)
  defp start?(text, at), do: at == byte_size(text) or :binary.at(text, at - 1) == ?\n or not space?(char(text, at))
  defp space?(c), do: c in 9..13 or c in [32, 0x85, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000] or c in 0x2000..0x200A

  # The nearest place at or before `at`, and at or after it, where a word ends whatever else the text has. So nobody must look at a long line for one word.
  # shortcut: without such a place, `next/3` and `prev/3` end at the limit, and a word can be cut there. A line of 16 KB with no space has that.
  defp low(text, at, limit), do: if(at <= limit, do: border(text, at), else: if(sure?(text, at), do: at, else: low(text, at - 1, limit)))
  defp high(text, at, limit), do: if(at >= limit, do: border(text, limit), else: if(sure?(text, at), do: at, else: high(text, at + 1, limit)))
  defp sure?(text, at) do
    case :binary.at(text, at - 1) do
      ?\n -> true
      ?\s -> elem(Unicode.of(char(text, at)), 5) not in [:extend, :format, :zwj, :wsegspace]
      _ -> false
    end
  end

  defp char(text, at), do: (<<_::binary-size(^at), c::utf8, _::binary>> = text; c)

  @doc "The place of the character that has the byte `at`."
  def border(text, at), do: if(place?(text, at), do: at, else: border(text, at - 1))
  # A byte that starts with the bits 10 goes on with a character.
  defp place?(text, at), do: not match?(<<_::binary-size(^at), 2::2, _::bitstring>>, text)
end
