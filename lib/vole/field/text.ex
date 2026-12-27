defmodule Vole.Field.Text do
  @moduledoc false
  # The text of a field as a balanced tree of blocks. Finding a line, a byte or a row, and one change, cost the depth of the tree and one block.
  #
  # A block is {1, bytes, lines, rows, text, sizes, each, open} and a node is {depth, bytes, lines, rows, left, right, open}. The depths of the two sides differ by 1 at most.
  # sizes has the bytes of each line with its line end. The last line of the text has none, so it can be empty. rows are those on the screen: each has them for each line: a guess from its
  # bytes, or what measure/3 said. per is the guess of the bytes in a row. When lines do not wrap, per and each are nil.
  # sizes and each are binaries with 32 bits for each line. As lists they were most of what Erlang has to copy when it cleans the memory of a program with a long text.
  #
  # A line of more than @long bytes stands here as pieces, each one a line with no line end. So a layout never has more than one piece, and one letter in a line of 1 MB costs one piece.
  # open is the number of those with no line end, so number/2 knows the lines that a person counts.
  alias Vole.Text

  @ends ["\r\n", "\n", "\r", "\v", "\f", "\u0085", "\u2028", "\u2029"]
  @long 4096
  @piece 3072
  # A piece below this goes together with the one beside it. So a line with no line end has as many bytes, or is the last one.
  @short 1024
  # The bytes in a block, where each line counts for some more.
  @room 8192
  @more 64

  # one: true is a text of one line, which has no pieces.
  def new(text, one) do
    d = %{root: nil, per: nil, long: if(one, do: :infinity, else: @long)}
    pairs = for size <- cut(text, d.long, true), do: {size, nil}
    %{d | root: text |> blocks(pairs, nil) |> build()}
  end

  def ends, do: @ends
  def size(d), do: bytes(d.root)
  def lines(d), do: count(d.root)
  def rows(d), do: rows_of(d.root)
  def all(d), do: slice(d, 0, size(d))

  # The bytes of the line end of a line, and 0 for a piece and for the last line.
  def line_end(line) do
    size = byte_size(line)
    cond do
      size > 1 and binary_part(line, size, -2) in ["\r\n", "\u0085"] -> 2
      size > 0 and :binary.last(line) in 0x0A..0x0D -> 1
      size > 2 and binary_part(line, size, -3) in ["\u2028", "\u2029"] -> 3
      true -> 0
    end
  end

  # Another guess of the bytes in a row forgets what was measured.
  def wrap(%{per: per} = d, per), do: d
  def wrap(d, per), do: %{d | per: per, root: again(d.root, per)}
  defp again({1, _, _, _, text, sizes, _, open}, per), do: block(text, sizes, if(per, do: pack(for <<n::32 <- sizes>>, do: 1 + div(n, per))), open)
  defp again({_, _, _, _, l, r, _}, per), do: node(again(l, per), again(r, per))

  # The line n as {start, line}.
  def line(d, n), do: line_in(d.root, n, 0)
  defp line_in({1, _, _, _, text, sizes, _, _}, n, at) do
    <<before::binary-size(4 * ^n), size::32, _::binary>> = sizes
    from = sum(before, 0)
    {at + from, binary_part(text, from, size)}
  end
  defp line_in({_, _, _, _, l, r, _}, n, at), do: if(n < count(l), do: line_in(l, n, at), else: line_in(r, n - count(l), at + bytes(l)))

  # The line of a byte as {n, start, line}. Between two pieces, :before is the end of the first one and :after the start of the second.
  def find(d, byte, side) do
    {n, start, _} = found = find_in(d.root, byte, 0, 0)
    with true <- start == byte and side == :before and n > 0, {from, line} = line(d, n - 1), 0 <- line_end(line), do: {n - 1, from, line}, else: (_ -> found)
  end
  defp find_in({1, _, _, _, text, sizes, _, _}, byte, n, at) do
    {i, from, size} = walk(sizes, byte - at, 0, 0)
    {n + i, at + from, binary_part(text, from, size)}
  end
  defp find_in({_, _, _, _, l, r, _}, byte, n, at), do: if(byte - at < bytes(l), do: find_in(l, byte, n, at), else: find_in(r, byte, n + count(l), at + bytes(l)))
  defp walk(<<size::32, rest::binary>>, byte, i, from) when byte >= from + size and rest != "", do: walk(rest, byte, i + 1, from + size)
  defp walk(<<size::32, _::binary>>, _, i, from), do: {i, from, size}

  # The number that a person gives the line n, from 1 on. All pieces of a line have the same.
  def number(d, n), do: n + 1 - open_above(d.root, n, 0)
  defp open_above(t, _, sum) when elem(t, tuple_size(t) - 1) == 0, do: sum
  defp open_above({1, _, _, _, text, sizes, _, _}, n, sum) do
    {_, open} = for <<size::32 <- binary_part(sizes, 0, 4 * n)>>, reduce: {0, sum}, do: ({at, sum} -> {at + size, if(size >= @short and text |> binary_part(at, size) |> line_end() == 0, do: sum + 1, else: sum)})
    open
  end
  defp open_above({_, _, _, _, l, r, _}, n, sum), do: if(n < count(l), do: open_above(l, n, sum), else: open_above(r, n - count(l), sum + open(l)))

  # All pieces of the line that the line n is a part of: {first, last}.
  def pieces(d, n) do
    number = number(d, n)
    last = lines(d) - 1
    {search(0, n, &(number(d, &1) >= number)), if(n == last or number(d, n + 1) > number, do: n, else: search(n + 1, last + 1, &(&1 > last or number(d, &1) > number)) - 1)}
  end
  # The first piece of the line with this number, or of the last line when there are not so many.
  def numbered(d, number) do
    last = lines(d) - 1
    number = min(number, number(d, last))
    search(0, last, &(number(d, &1) >= number))
  end
  # The first one that is right. The last one always is.
  defp search(n, n, _), do: n
  defp search(from, to, right) do
    middle = div(from + to, 2)
    if right.(middle), do: search(from, middle, right), else: search(middle + 1, to, right)
  end

  # The rows above the line n.
  def above(d, n), do: above(d.root, n, 0)
  defp above({1, _, _, _, _, _, nil, _}, n, sum), do: sum + n
  defp above({1, _, _, _, _, _, each, _}, n, sum), do: each |> binary_part(0, 4 * n) |> sum(sum)
  defp above({_, _, _, _, l, r, _}, n, sum), do: if(n < count(l), do: above(l, n, sum), else: above(r, n - count(l), sum + rows_of(l)))

  # The line that has a row, as {n, rows above it}.
  def at_row(d, row), do: at_row(d.root, max(row, 0), 0, 0)
  defp at_row({1, _, count, _, _, _, nil, _}, row, n, sum), do: {n + min(row, count - 1), sum + min(row, count - 1)}
  defp at_row({1, _, _, _, _, _, each, _}, row, n, sum) do
    {i, from, _} = walk(each, row, 0, 0)
    {n + i, sum + from}
  end
  defp at_row({_, _, _, _, l, r, _}, row, n, sum), do: if(row < rows_of(l), do: at_row(l, row, n, sum), else: at_row(r, row - rows_of(l), n + count(l), sum + rows_of(l)))

  # The line n has so many rows.
  def measure(%{per: nil} = d, _, _), do: d
  def measure(d, n, rows), do: %{d | root: measured(d.root, n, rows)}
  defp measured({1, bytes, count, all, text, sizes, each, open} = b, n, rows) do
    <<before::binary-size(4 * ^n), old::32, later::binary>> = each
    if old == rows, do: b, else: {1, bytes, count, all - old + rows, text, sizes, <<before::binary, rows::32, later::binary>>, open}
  end
  defp measured({_, _, _, _, l, r, _} = node, n, rows) do
    if n < count(l), do: same(node, measured(l, n, rows), r), else: same(node, l, measured(r, n - count(l), rows))
  end
  defp same({_, _, _, _, l, r, _} = node, l, r), do: node
  defp same(_, l, r), do: node(l, r)

  def slice(d, from, to), do: d.root |> slice(from, to, []) |> IO.iodata_to_binary()
  defp slice(_, from, to, rest) when from >= to, do: rest
  defp slice({1, size, _, _, text, _, _, _}, from, to, rest), do: if(from == 0 and to >= size, do: [text | rest], else: [binary_part(text, from, min(to, size) - from) | rest])
  defp slice({_, _, _, _, l, r, _}, from, to, rest) do
    size = bytes(l)
    rest = if to > size, do: slice(r, max(from - size, 0), to - size, rest), else: rest
    if from < size, do: slice(l, from, min(to, size), rest), else: rest
  end

  # New text in the place of the bytes from..to. Only the lines at the change are cut again. The others keep their rows.
  def replace(d, from, to, new) do
    {left, blocks, right} = take(d.root, from, to)
    first = hd(blocks)
    last = List.last(blocks)
    a = from - bytes(left)
    b = to - bytes(left) - Enum.sum_by(blocks, &bytes/1) + bytes(last)
    {head, at} = head(pairs(first), a, 0, [])
    {tail, stop} = tail(pairs(last), b, 0)
    middle = IO.iodata_to_binary([binary_part(text(first), at, a - at), new, binary_part(text(last), b, stop - b)])
    %{d | root: put(d, left, {binary_part(text(first), 0, at), head}, middle, {binary_part(text(last), stop, bytes(last) - stop), tail}, right)}
  end
  # The lines that end before the change, and those that start after it. One that touches it can get another line end, as in \r and \n.
  defp head([{size, _} = pair | rest], a, at, out) when at + size < a, do: head(rest, a, at + size, [pair | out])
  defp head(_, _, at, out), do: {Enum.reverse(out), at}
  defp tail([{size, _} | rest], b, at) when at <= b, do: tail(rest, b, at + size)
  defp tail(pairs, _, at), do: {pairs, at}

  defp put(d, left, {above, head}, middle, {below, tail}, right) do
    sizes = cut(middle, d.long, tail == [] and right == nil)
    small = byte_size(above) + byte_size(middle) + byte_size(below) + @more * (length(head) + length(sizes) + length(tail)) < div(@room, 4)
    cond do
      # A short piece goes to the piece beside it, and a small block to its neighbour.
      left != nil and (small or (head == [] and List.first(sizes) < @short and soft?(left))) ->
        {rest, block} = pop_last(left)
        put(d, rest, {text(block) <> above, pairs(block) ++ head}, middle, {below, tail}, right)
      right != nil and (small or (tail == [] and List.last(sizes) < @short and line_end(middle) == 0)) ->
        {block, rest} = pop_first(right)
        put(d, left, {above, head}, middle, {below <> text(block), tail ++ pairs(block)}, rest)
      head != [] and List.first(sizes) < @short and line_end(above) == 0 ->
        {size, _} = List.last(head)
        keep = byte_size(above) - size
        put(d, left, {binary_part(above, 0, keep), Enum.drop(head, -1)}, binary_part(above, keep, size) <> middle, {below, tail}, right)
      tail != [] and List.last(sizes) < @short and line_end(middle) == 0 ->
        [{size, _} | tail] = tail
        put(d, left, {above, head}, middle <> binary_part(below, 0, size), {binary_part(below, size, byte_size(below) - size), tail}, right)
      true ->
        blocks = blocks(above <> middle <> below, head ++ Enum.map(sizes, &{&1, nil}) ++ tail, d.per)
        left |> join(build(blocks)) |> join(right)
    end
  end
  defp soft?({1, _, _, _, text, _, _, _}), do: line_end(text) == 0
  defp soft?({_, _, _, _, _, r, _}), do: soft?(r)

  # Lines

  # The bytes of each line. The last one of the whole text is there also when it is empty.
  defp cut(text, long, last) do
    {sizes, at} = for {at, n} <- :binary.matches(text, @ends), reduce: {[], 0}, do: ({out, from} -> {pieces(text, from, at + n, long, out), at + n})
    sizes = if last or at < byte_size(text), do: pieces(text, at, byte_size(text), long, sizes), else: sizes
    Enum.reverse(sizes)
  end
  defp pieces(_, from, to, long, out) when to - from <= long, do: [to - from | out]
  defp pieces(text, from, to, long, out) do
    size = to - from
    at = place(text, from + div(size, ceil(size / @piece)))
    # shortcut: a letter with thousands of marks is one piece of any size, so its layout is slow. The piece after it can be under 1 KB, and then the field takes it for a whole line: `spans:` gets only this end, and its colors can be wrong.
    if to - at > 3, do: pieces(text, at, to, long, [at - from | out]), else: [size | out]
  end
  # A place near at for the end of a piece: after a space, or at least between two letters.
  defp place(text, at) do
    space = Enum.find(at..(at - 256)//-1, &(:binary.at(text, &1 - 1) == ?\s and :binary.at(text, &1) < 0x80))
    if space do
      space
    else
      at = Enum.find(at..(at - 3)//-1, &(:binary.at(text, &1) not in 0x80..0xBF))
      from = Text.prev(text, at, :grapheme)
      max(Text.next(text, from, :grapheme), at)
    end
  end

  # Blocks and nodes

  defp bytes(nil), do: 0
  defp bytes(t), do: elem(t, 1)
  defp count(t), do: elem(t, 2)
  defp rows_of(t), do: elem(t, 3)
  defp open({1, _, _, _, _, _, _, open}), do: open
  defp open({_, _, _, _, _, _, open}), do: open
  defp text(block), do: elem(block, 4)
  defp pairs({1, _, _, _, _, sizes, nil, _}), do: for(<<n::32 <- sizes>>, do: {n, nil})
  defp pairs({1, _, _, _, _, sizes, each, _}), do: Enum.zip(for(<<n::32 <- sizes>>, do: n), for(<<n::32 <- each>>, do: n))

  defp block(text, sizes, each, open) do
    n = div(byte_size(sizes), 4)
    {1, byte_size(text), n, if(each, do: sum(each, 0), else: n), text, sizes, each, open}
  end
  defp pack(list), do: IO.iodata_to_binary(for n <- list, do: <<n::32>>)
  defp sum(<<n::32, rest::binary>>, all), do: sum(rest, all + n)
  defp sum("", all), do: all

  # Blocks of about the same size.
  defp blocks(text, pairs, per) do
    all = byte_size(text) + @more * length(pairs)
    fill(pairs, text, all / ceil(all / @room), per, 0, 0, [], [])
  end
  defp fill([], _, _, _, _, _, [], out), do: Enum.reverse(out)
  defp fill([], text, _, per, from, size, line, out), do: Enum.reverse([made(text, from, size, line, per) | out])
  defp fill([{n, _} = pair | rest], text, room, per, from, size, line, out) do
    line = [pair | line]
    if size + n + @more * length(line) >= room, do: fill(rest, text, room, per, from + size + n, 0, [], [made(text, from, size + n, line, per) | out]), else: fill(rest, text, room, per, from, size + n, line, out)
  end
  defp made(text, from, size, pairs, per) do
    pairs = Enum.reverse(pairs)
    each = if per, do: pack(for {n, rows} <- pairs, do: rows || 1 + div(n, per))
    text = binary_part(text, from, size)
    block(text, pack(for {n, _} <- pairs, do: n), each, open_of(pairs, text, 0, 0))
  end
  defp open_of([], _, _, sum), do: sum
  defp open_of([{n, _} | rest], text, at, sum) when n < @short, do: open_of(rest, text, at + n, sum)
  defp open_of([{n, _} | rest], text, at, sum), do: open_of(rest, text, at + n, if(text |> binary_part(at, n) |> line_end() == 0, do: sum + 1, else: sum))

  defp build([one]), do: one
  defp build(list) do
    {l, r} = Enum.split(list, div(length(list), 2))
    node(build(l), build(r))
  end
  defp node(l, r), do: {max(elem(l, 0), elem(r, 0)) + 1, bytes(l) + bytes(r), count(l) + count(r), rows_of(l) + rows_of(r), l, r, open(l) + open(r)}

  # Two trees one after the other. The sides of each node stay balanced, as in an AVL tree.
  defp join(nil, r), do: r
  defp join(l, nil), do: l
  defp join(l, r) when elem(l, 0) > elem(r, 0) + 1, do: balance(elem(l, 4), join(elem(l, 5), r))
  defp join(l, r) when elem(r, 0) > elem(l, 0) + 1, do: balance(join(l, elem(r, 4)), elem(r, 5))
  defp join(l, r), do: node(l, r)
  defp balance(l, r) when elem(r, 0) > elem(l, 0) + 1 do
    {_, _, _, _, a, b, _} = r
    if elem(a, 0) > elem(b, 0), do: node(node(l, elem(a, 4)), node(elem(a, 5), b)), else: node(node(l, a), b)
  end
  defp balance(l, r) when elem(l, 0) > elem(r, 0) + 1 do
    {_, _, _, _, a, b, _} = l
    if elem(b, 0) > elem(a, 0), do: node(node(a, elem(b, 4)), node(elem(b, 5), r)), else: node(a, node(b, r))
  end
  defp balance(l, r), do: node(l, r)

  # {tree before, the blocks that the bytes from..to touch, tree after}
  defp take({1, _, _, _, _, _, _, _} = block, _, _), do: {nil, [block], nil}
  defp take({_, _, _, _, l, r, _}, from, to) do
    size = bytes(l)
    cond do
      to < size -> ({a, blocks, b} = take(l, from, to); {a, blocks, join(b, r)})
      from > size -> ({a, blocks, b} = take(r, from - size, to - size); {join(l, a), blocks, b})
      true ->
        {a, one, _} = take(l, from, size)
        {_, two, b} = take(r, 0, to - size)
        {a, one ++ two, b}
    end
  end
  defp pop_last({1, _, _, _, _, _, _, _} = block), do: {nil, block}
  defp pop_last({_, _, _, _, l, r, _}) do
    {rest, block} = pop_last(r)
    {join(l, rest), block}
  end
  defp pop_first({1, _, _, _, _, _, _, _} = block), do: {block, nil}
  defp pop_first({_, _, _, _, l, r, _}) do
    {block, rest} = pop_first(l)
    {block, join(rest, r)}
  end

  # For the tests: what is wrong in the tree, or nil.
  def wrong(d) do
    last = lines(d) - 1
    lines = for n <- 0..last, do: d |> line(n) |> elem(1)
    cond do
      not balanced?(d.root) -> :depth
      Enum.join(lines) != all(d) -> :lines
      Enum.any?(Enum.with_index(lines), fn {line, n} -> n < last and line == "" or length(:binary.matches(line, @ends)) != if(line_end(line) > 0, do: 1, else: 0) end) -> :cut
      line_end(List.last(lines)) > 0 -> :last
      # Vole.Field takes a line under @short bytes for a whole one.
      d.long != :infinity and Enum.any?(Enum.zip(lines, tl(lines)), fn {a, b} -> line_end(a) == 0 and min(byte_size(a), byte_size(b)) < @short end) -> :short
      Enum.map(0..last, &number(d, &1)) != lines |> Enum.drop(-1) |> Enum.scan(1, &if(line_end(&1) > 0, do: &2 + 1, else: &2)) |> then(&[1 | &1]) -> :number
      true -> nil
    end
  end
  defp balanced?({1, size, n, rows, text, sizes, each, _}), do: size == byte_size(text) and size == sum(sizes, 0) and 4 * n == byte_size(sizes) and (each == nil or (rows == sum(each, 0) and byte_size(each) == 4 * n))
  defp balanced?({_, size, n, rows, l, r, _}), do: abs(elem(l, 0) - elem(r, 0)) <= 1 and size == bytes(l) + bytes(r) and n == count(l) + count(r) and rows == rows_of(l) + rows_of(r) and balanced?(l) and balanced?(r)
end
