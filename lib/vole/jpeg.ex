defmodule Vole.Jpeg do
  @moduledoc "Reads JPEG files: baseline and progressive, gray and color, with the turn that a camera wrote into the file."
  import Bitwise

  # A few bytes can say that they are 65,535 x 65,535 pixels, and these take 17 GB.
  @most 100_000_000
  # Each scan of a progressive file goes over all blocks again, and a scan can have a few bytes only. Usual files have 6 for each part of the color.
  @scans 64
  # So many bits choose a code at once. Longer codes are rare.
  @look 10
  # The rows of blocks that one process turns into pixels.
  @rows 8
  # The words of memory that such a process begins with. It saves a sixth of the time, because the lists of a line fit in without a collection.
  @heap 400_000
  # The numbers of a block that has only the first one.
  @flat :binary.copy(<<0>>, 126)

  @doc """
  Reads a picture file: `{width, height, pixels}` with red, green, blue and 255 for each pixel, from the top left. When the program has the bytes of the file already, they can come second.

  It takes 8 bits for each number, gray, YCbCr and RGB, and at most 100 million pixels. Files with CMYK, 12 bits, lossless or arithmetic coding raise.
  So does one where the size of one part of the color is no multiple of that of another, such as 3 to 2.
  A progressive file, or one with more than one scan, takes about 10 bytes of memory more for each pixel while it is read, and up to 25 MB more when it has very many scans. It can have at most 64 scans for each part of the color.
  The colors become those of sRGB when the file has a color profile with a matrix and curves, or one for gray. With `profile: false` the numbers stay as they are in the file, for a normal map, heights or other data.
  """
  def read(path, file \\ nil, opts \\ []) do
    opts = Vole.Options.check!(opts, profile: true)
    case file || File.read!(path) do
      <<255, 0xD8, rest::binary>> ->
        {{w, h, pixels}, s} = marks(rest, %{profile: [], q: %{}, codes: %{}, every: 0, frame: nil, scans: %{}, jobs: [], pixels: nil, turn: 1, jfif: false, adobe: nil})
        icc = opts[:profile] && profile(s.profile)
        # Programs that make a photo gray often leave its profile for color in the file. The pixels have three equal numbers, so it fits.
        gray = length(s.frame.parts) == 1 and not match?(<<_::binary-16, "RGB ", _::binary>>, icc)
        {w, h, Vole.Profile.srgb(pixels, icc, gray, path)}
      _ -> wrong("is no JPEG file")
    end
  catch
    {__MODULE__, why} -> raise ArgumentError, "#{path} #{why}"
  end

  @doc false
  # The width and the height that the head of a file says, or nil. It goes the way of `marks/2` to the first frame, and reads no pixel.
  def size(<<255, 0xD8, rest::binary>>) do
    head(rest)
  catch
    {__MODULE__, _} -> nil
  end
  def size(_), do: nil
  defp head(<<255, 255, rest::binary>>), do: head(<<255, rest::binary>>)
  defp head(<<255, m, _::24, high::16, w::16, _::binary>>) when m in 0xC0..0xC2, do: {w, high}
  defp head(<<255, m, rest::binary>>) when m in [0, 1] or m in 0xD0..0xD8, do: head(rest)
  defp head(<<255, m, n::16, _::binary-size(n - 2), rest::binary>>) when m not in [0xD9, 0xDA], do: head(rest)
  defp head(<<255, _::binary>>), do: nil
  defp head(rest), do: if(:binary.match(rest, <<255>>) == :nomatch, do: nil, else: rest |> to_mark() |> head())

  defp wrong(why), do: throw({__MODULE__, why})
  defp broken(why), do: wrong("is a broken JPEG file: #{why}")
  defp early, do: broken("it ends too early")

  # The file is a row of marks: 255, a number, and mostly a length with data.
  defp marks(<<255, rest::binary>>, s), do: mark(rest, s)
  defp marks(rest, s), do: rest |> to_mark() |> marks(s)

  defp mark(<<255, rest::binary>>, s), do: mark(rest, s)
  defp mark(<<0xD9, _::binary>>, s), do: finish(s)
  defp mark(<<0xDA, n::16, head::binary-size(n - 2), rest::binary>>, s), do: rest |> to_mark() |> marks(scan(head, rest, s))
  defp mark(<<m, rest::binary>>, s) when m in [0, 1] or m in 0xD0..0xD8, do: marks(rest, s)
  defp mark(<<m, n::16, data::binary-size(n - 2), rest::binary>>, s), do: marks(rest, part(m, data, s))
  defp mark(_, _), do: early()

  # The next mark that is none of a scan: 255 and 0 is a 255 of the data, and D0 to D7 start the codes again.
  defp to_mark(rest) do
    case :binary.match(rest, <<255>>) do
      :nomatch -> early()
      {at, 1} -> case rest do
        <<_::binary-size(^at), 255, m, _::binary>> when m != 0 and m not in 0xD0..0xD7 -> binary_part(rest, at, byte_size(rest) - at)
        <<_::binary-size(^at), 255, rest::binary>> -> to_mark(rest)
      end
    end
  end

  defp part(m, data, s) when m in 0xC0..0xC2, do: %{s | frame: frame(data, m == 0xC2, s.frame)}
  defp part(m, _, _) when m in [0xC3, 0xC5, 0xC6, 0xC7], do: wrong("is a lossless or hierarchical JPEG file, and Vole reads baseline and progressive ones")
  defp part(m, _, _) when m in 0xC9..0xCF, do: wrong("is a JPEG file with arithmetic coding, and Vole reads the ones with Huffman codes")
  defp part(0xC4, data, s), do: %{s | codes: codes(data, s.codes)}
  defp part(0xDB, data, s), do: %{s | q: numbers(data, s.q)}
  defp part(0xDD, <<every::16>>, s), do: %{s | every: every}
  defp part(0xE0, "JFIF" <> _, s), do: %{s | jfif: true}
  # Long Exif data can go on in a second part, which says nothing about the turn.
  defp part(0xE1, <<"Exif", 0, _, tiff::binary>>, s), do: %{s | turn: if(s.turn == 1, do: Vole.Exif.turn(tiff), else: s.turn)}
  defp part(0xEE, <<"Adobe", _::48, way, _::binary>>, s), do: %{s | adobe: way}
  # A color profile can come in up to 255 parts, each with its number and their count.
  defp part(0xE2, <<"ICC_PROFILE", 0, i, n, data::binary>>, s), do: %{s | profile: [{i, n, data} | s.profile]}
  defp part(_, _, s), do: s

  defp profile([]), do: nil
  defp profile([{_, n, _} | _] = parts) do
    all = Enum.sort(parts)
    if(Enum.map(all, &elem(&1, 0)) == Enum.to_list(1..n//1), do: all |> Enum.map(&elem(&1, 2)) |> IO.iodata_to_binary(), else: "")
  end

  defp codes(<<0::3, class::1, id::4, counts::binary-16, rest::binary>>, all) do
    n = Enum.sum(:binary.bin_to_list(counts))
    case rest do
      <<symbols::binary-size(^n), rest::binary>> -> codes(rest, Map.put(all, {class, id}, {counts, symbols}))
      _ -> broken("a table of codes ends too early")
    end
  end
  defp codes("", all), do: all
  defp codes(_, _), do: broken("a table of codes is wrong")

  defp numbers(<<0::4, id::4, list::binary-64, rest::binary>>, all), do: numbers(rest, Map.put(all, id, for(<<q <- list>>, do: q)))
  defp numbers(<<1::4, id::4, list::binary-128, rest::binary>>, all), do: numbers(rest, Map.put(all, id, for(<<q::16 <- list>>, do: q)))
  defp numbers("", all), do: all
  defp numbers(_, _), do: broken("a table of numbers is wrong")

  # `h` and `v`: how many blocks a part of the color has in each group of blocks. `wide` counts the blocks of a row, `w` and `high` the numbers that show.
  defp frame(<<bits, high::16, w::16, n, parts::binary>>, progressive, old) when byte_size(parts) == n * 3 do
    parts = for <<id, h::4, v::4, q <- parts>>, do: %{id: id, h: h, v: v, q: q}
    cond do
      old -> broken("it has two frames")
      bits != 8 -> wrong("is a JPEG file with #{bits} bits for each number, and Vole reads the ones with 8")
      n == 4 -> wrong("is a JPEG file with four colors (CMYK), and Vole reads gray, YCbCr and RGB")
      n not in [1, 3] or w == 0 or high == 0 or Enum.any?(parts, &(&1.h not in 1..4 or &1.v not in 1..4)) -> broken("its frame is wrong")
      w * high > @most -> wrong("has #{w} x #{high} pixels, and Vole reads a JPEG file of at most #{@most} pixels")
      true -> :ok
    end
    parts = if(n == 1, do: [%{hd(parts) | h: 1, v: 1}], else: parts)
    {h, v} = {parts |> Enum.map(& &1.h) |> Enum.max(), parts |> Enum.map(& &1.v) |> Enum.max()}
    Enum.all?(parts, &(rem(h, &1.h) == 0 and rem(v, &1.v) == 0)) || wrong("is a JPEG file with a rare sampling that Vole does not read: the size of one part of the color is no multiple of that of another")
    {across, down} = {up(w, h * 8), up(high, v * 8)}
    parts = for {p, i} <- Enum.with_index(parts), do: Map.merge(p, %{at: i, w: up(w * p.h, h), high: up(high * p.v, v), wide: across * p.h, rows: down * p.v, over: div(h, p.h), down: div(v, p.v)})
    %{w: w, high: high, v: v, across: across, down: down, parts: parts, progressive: progressive}
  end
  defp frame(_, _, _), do: broken("its frame is wrong")
  defp up(a, b), do: div(a + b - 1, b)

  # One scan. A usual baseline file has one with all parts in the order of the frame, and its rows go to the pixels at once. The scans of all other files wait for `finish/1`.
  defp scan(<<n, picks::binary-size(n * 2), from, last, old::4, low::4>>, rest, %{frame: %{} = f} = s) when n in 1..4 do
    picks = for <<id, dc::4, ac::4 <- picks>>, do: {Enum.find(f.parts, &(&1.id == id)) || broken("a scan has no such part of the color"), dc, ac}
    ids = for {p, _, _} <- picks, do: p.at
    ids == Enum.uniq(ids) || broken("a scan has a part of the color twice")
    {from, last, old, low} = if(f.progressive, do: {from, last, old, low}, else: {0, 63, 0, 0})
    f.progressive and (last > 63 or low > 13 or (from == 0 and last > 0) or (from > 0 and (last < from or n > 1)) or (old > 0 and old != low + 1)) && broken("a scan has wrong limits")
    first = Enum.reject(ids, &is_map_key(s.scans, &1))
    s = Enum.reduce(picks, s, fn {p, _, _}, s ->
      count = Map.get(s.scans, p.at, 0) + 1
      count > if(f.progressive, do: @scans, else: 1) && if(f.progressive, do: wrong("is a JPEG file with more than #{@scans} scans for one part of the color, and Vole does not read so many"), else: broken("it has a part of the color twice"))
      # The numbers of the first scan stay, also when the file has others later.
      %{s | scans: Map.put(s.scans, p.at, count), q: Map.put_new(s.q, {:of, p.at}, s.q[p.q] || broken("it has no table of numbers"))}
    end)
    # The next scans must know which numbers of a block are 0, so none can become 0 through the table.
    f.progressive and Enum.any?(ids, &(0 in s.q[{:of, &1}])) && broken("its table of numbers has a 0")
    kind = case {f.progressive, from, old} do {false, _, _} -> :all; {_, 0, 0} -> :dc; {_, 0, _} -> :dc_more; {_, _, 0} -> :ac; _ -> :ac_more end
    code = fn class, id, kinds -> if(kind in kinds, do: table(s.codes[{class, id}] || broken("it has no table of codes"), class)) end
    plan = for {p, dc, ac} <- picks do
      {if(n == 1, do: 1, else: p.h * p.v), p.at, code.(0, dc, [:all, :dc]), code.(1, ac, [:all, :ac, :ac_more]), List.to_tuple(for q <- s.q[{:of, p.at}], do: q <<< low)}
    end
    Enum.sum_by(plan, &elem(&1, 0)) > 10 && broken("a scan has too many blocks in a group")
    job = %{kind: kind, plan: for({n, at, dc, ac, q} <- plan, _ <- 1..n, do: {at, dc, ac, q}), every: s.every, from: from, last: last, across: f.across, down: f.down}
    # A scan with one part leaves the blocks out that do not show.
    job = if(n == 1, do: (p = elem(hd(picks), 0); %{job | across: up(p.w, 8), down: up(p.high, 8)}), else: job)
    start = {rest, 0, 0, if(s.every > 0, do: s.every, else: -1), if(kind in [:ac, :ac_more], do: 0, else: {0, 0, 0})}
    if kind == :all and ids == Enum.map(f.parts, & &1.at) do
      rows = Stream.unfold({start, 0}, fn
        {state, y} when y == f.down -> whole(state) && nil
        {state, y} -> {row, state} = row(state, job); {{row, picks}, {state, y + 1}}
      end)
      %{s | pixels: pixels(rows, f, s)}
    else
      %{s | jobs: [{picks, start, job, first} | s.jobs]}
    end
  end
  defp scan(_, _, _), do: broken("a scan is wrong")

  # Each scan needs only the same row of the scan before it. So each one is a process that gets rows from the one before and sends them on, and the pixels are the last one.
  defp finish(%{pixels: nil, frame: f, jobs: jobs} = s) do
    f && map_size(s.scans) == length(f.parts) || early()
    s = %{s | jobs: []}
    last = task(fn -> 1..f.down |> Stream.map(fn _ -> for(p <- f.parts, do: for(_ <- 1..p.v, do: row(p.at))) end) |> pixels(f, s) end)
    # A few bytes can be 192 scans, and all of them live at one time.
    heap = min(div(@heap, 2), div(3_000_000, length(jobs)))
    {tasks, _} = Enum.map_reduce(jobs, Map.new(f.parts, &{&1.at, last.pid}), fn {picks, _, _, _} = job, next ->
      task = task(fn -> stored(job, next, heap) end)
      {task, for({p, _, _} <- picks, into: next, do: {p.at, task.pid})}
    end)
    tasks = Enum.reverse(tasks, [last])
    try do
      # In the order of the file, so the first fault is the one that shows.
      finish(%{s | pixels: Enum.reduce(tasks, nil, fn task, _ -> with({__MODULE__, why} <- Task.await(task, :infinity), do: wrong(why)) end)})
    after
      Vole.Pixels.stop(tasks)
    end
  end
  defp finish(%{frame: f} = s), do: {Vole.Exif.turned(s.turn, f.w, f.high, s.pixels), %{s | pixels: nil}}

  ## The codes

  # A table is a tuple with an answer for each of the next 10 bits: `{bits, zeros, 0, value}` when the value is in them too, and `{bits, zeros, size, 0}` when `size` bits with the value come next.
  # The size `:run` ends the block. The last element is a list for the longer codes.
  defp table({counts, symbols}, class) do
    {all, _, _} = for {n, len} <- Enum.with_index(:binary.bin_to_list(counts), 1), reduce: {[], 0, symbols} do
      {all, code, symbols} ->
        <<now::binary-size(^n), symbols::binary>> = symbols
        code + n > 1 <<< len && broken("a table of codes has too many codes")
        {[{len, code, now} | all], (code + n) <<< 1, symbols}
    end
    all = Enum.reverse(all)
    short = for {len, _, now} <- all, len <= @look, <<symbol <- now>>, room = @look - len, low <- 0..((1 <<< room) - 1), do: answer(class, symbol, len, room, low)
    long = for {len, code, now} <- all, len > @look, now != "", do: {(code + byte_size(now)) <<< (16 - len), code <<< (16 - len), len, for(<<symbol <- now>>, do: answer(class, symbol, len, 0, 0)) |> List.to_tuple()}
    List.to_tuple(short ++ List.duplicate({0, 0, :long, 0}, (1 <<< @look) - length(short)) ++ [long])
  end

  defp answer(0, size, len, room, low), do: answer(0, size, len, room, low, 11)
  defp answer(1, 0xF0, len, _, _), do: {len, 15, 0, 0}
  defp answer(1, symbol, len, _, _) when (symbol &&& 15) == 0, do: {len, symbol >>> 4, :run, 0}
  defp answer(1, symbol, len, room, low), do: answer(symbol >>> 4, symbol &&& 15, len, room, low, 10)
  defp answer(_, size, _, _, _, most) when size > most, do: {0, 0, :bad, 0}
  defp answer(zeros, 0, len, _, _, _), do: {len, zeros, 0, 0}
  defp answer(zeros, size, len, room, low, _) when size <= room, do: {len + size, zeros, 0, value(low, room, size)}
  defp answer(zeros, size, len, _, _, _), do: {len, zeros, size, 0}

  defp long(acc, n, table) do
    bits = acc >>> (n - 16) &&& 0xFFFF
    case Enum.find(elem(table, 1 <<< @look), fn {limit, _, _, _} -> bits < limit end) do
      {_, first, len, answers} when bits >= first -> elem(answers, (bits - first) >>> (16 - len))
      _ -> {0, 0, :bad, 0}
    end
  end

  # The next `size` bits as a number: the lower half of them is negative.
  defp value(acc, n, size) do
    v = acc >>> (n - size) &&& (1 <<< size) - 1
    if(v < 1 <<< (size - 1), do: v - (1 <<< size) + 1, else: v)
  end

  # `acc` holds the next `n` bits at its end. It gets 32 more when it has less than 27, or less than 26 after the first number of a block, which is the longest code with its value, and so it never needs more than a machine word.
  # At a mark come 32 zeros once, because the reader looks further than the data goes. `whole/1` finds out if they were used.
  defp fill(<<x::32, rest::binary>>, acc, n) when (0xFFFFFFFF - x - 0x01010101 &&& x &&& 0x80808080) == 0, do: {rest, (acc &&& (1 <<< n) - 1) <<< 32 ||| x, n + 32}
  defp fill({:end, _}, _, _), do: early()
  defp fill(rest, acc, n), do: bytes(rest, acc &&& (1 <<< n) - 1, n)
  defp bytes(rest, acc, n) when n > 26, do: {rest, acc, n}
  defp bytes(<<255, 0, rest::binary>>, acc, n), do: bytes(rest, acc <<< 8 ||| 255, n + 8)
  defp bytes(<<b, rest::binary>>, acc, n) when b != 255, do: bytes(rest, acc <<< 8 ||| b, n + 8)
  defp bytes(rest, acc, n), do: {{:end, rest}, acc <<< 32, n + 32}

  defp whole({{:end, _}, _, n, _, _}) when n < 32, do: early()
  defp whole({{:end, rest}, _, _, _, _}), do: rest
  defp whole({rest, _, _, _, _}), do: rest

  # After each `every` groups the codes start again behind a mark.
  defp again(state, job, start), do: {state |> whole() |> restart(), 0, 0, job.every, start}
  defp restart(<<255, m, rest::binary>>) when m in 0xD0..0xD7, do: rest
  defp restart(<<255, m, _::binary>>) when m not in [0, 255], do: early()
  defp restart(<<_, rest::binary>>), do: restart(rest)
  defp restart(<<>>), do: early()

  ## The blocks

  # A row of groups of blocks. A block is 64 numbers with 16 bits in the order of the file, times the numbers of the table already. Of a `:dc` scan it is only the first one.
  defp row(state, job), do: groups(state, job.across, job, <<>>)
  defp groups(state, 0, _, out), do: {out, state}
  defp groups({_, _, _, 0, _} = state, left, job, out), do: state |> again(job, {0, 0, 0}) |> groups(left, job, out)
  defp groups({rest, acc, n, every, before}, left, job, out) do
    {rest, acc, n, before, out} = blocks(job.plan, job.kind, rest, acc, n, before, out)
    groups({rest, acc, n, every - 1, before}, left - 1, job, out)
  end

  defp blocks([], _, rest, acc, n, before, out), do: {rest, acc, n, before, out}
  defp blocks(plan, kind, rest, acc, n, before, out) when n < 27 do
    {rest, acc, n} = fill(rest, acc, n)
    blocks(plan, kind, rest, acc, n, before, out)
  end
  defp blocks([{_, _, _, q} | plan], :dc_more, rest, acc, n, before, out), do: blocks(plan, :dc_more, rest, acc, n - 1, before, <<out::binary, (acc >>> (n - 1) &&& 1) * elem(q, 0)::16>>)
  defp blocks([{at, dc, ac, q} | plan], kind, rest, acc, n, before, out) do
    {n, v} = case with({_, _, :long, _} <- elem(dc, acc >>> (n - @look) &&& (1 <<< @look) - 1), do: long(acc, n, dc)) do
      {used, _, 0, v} -> {n - used, v}
      {_, _, :bad, _} -> broken("it has a wrong code")
      {used, _, size, _} -> {n - used - size, value(acc, n - used, size)}
    end
    # Each first number is the step from the one before. A wrong file could add them up without an end.
    v = v + elem(before, at)
    abs(v) > 0xFFFF && broken("its numbers are too large")
    before = put_elem(before, at, v)
    v = v * elem(q, 0)
    if kind == :all do
      {rest, acc, n, run, out} = numbers(rest, acc, n, 1, 63, ac, q, 0x10000 ||| (v &&& 0xFFFF), out)
      run == 0 || broken("it has a wrong code")
      blocks(plan, kind, rest, acc, n, before, out)
    else
      blocks(plan, kind, rest, acc, n, before, <<out::binary, v::16>>)
    end
  end

  # The numbers `k` to `last` of a block: some zeros and then a value, again and again. Each step for `out` takes as long as all the rest, so up to two numbers wait in `now`, behind a 1.
  defp numbers(rest, acc, n, k, last, _, _, now, out) when k > last, do: {rest, acc, n, 0, zeros(now, 0, out)}
  defp numbers(rest, acc, n, k, last, ac, q, now, out) when n < 26 do
    {rest, acc, n} = fill(rest, acc, n)
    numbers(rest, acc, n, k, last, ac, q, now, out)
  end
  defp numbers(rest, acc, n, k, last, ac, q, now, out) do
    case elem(ac, acc >>> (n - @look) &&& (1 <<< @look) - 1) do
      {used, 0, 0, v} when now > 0xFFFFFFFF -> numbers(rest, acc, n - used, k + 1, last, ac, q, 1, <<out::binary, now::32, v * elem(q, k)::16>>)
      {used, 0, 0, v} -> numbers(rest, acc, n - used, k + 1, last, ac, q, now <<< 16 ||| (v * elem(q, k) &&& 0xFFFF), out)
      {used, zeros, 0, v} when k + zeros <= last -> numbers(rest, acc, n - used, k + zeros + 1, last, ac, q, 0x10000 ||| (v * elem(q, k + zeros) &&& 0xFFFF), zeros(now, zeros, out))
      {used, 0, :run, _} -> {rest, acc, n - used, 0, zeros(now, last + 1 - k, out)}
      found ->
        case symbol(found, rest, acc, n, ac) do
          {rest, acc, n, zeros, v} when k + zeros <= last -> numbers(rest, acc, n, k + zeros + 1, last, ac, q, 0x10000 ||| (v * elem(q, k + zeros) &&& 0xFFFF), zeros(now, zeros, out))
          {rest, acc, n, run} -> {rest, acc, n, run - 1, zeros(now, last + 1 - k, out)}
          _ -> broken("a block has more than 64 numbers")
        end
    end
  end
  defp zeros(1, count, out), do: <<out::binary, 0::size(count * 16)>>
  defp zeros(now, count, out) when now < 0x20000, do: <<out::binary, now::16, 0::size(count * 16)>>
  defp zeros(now, count, out), do: <<out::binary, now::32, 0::size(count * 16)>>

  # What an answer of a table means: zeros and a value, or how many blocks have no more numbers, with this one.
  defp symbol({_, _, :long, _}, rest, acc, n, ac), do: symbol(long(acc, n, ac), rest, acc, n, ac)
  defp symbol({_, _, :bad, _}, _, _, _, _), do: broken("it has a wrong code")
  defp symbol({used, zeros, 0, v}, rest, acc, n, _), do: {rest, acc, n - used, zeros, v}
  defp symbol({used, size, :run, _}, rest, acc, n, _) do
    {rest, acc, n} = if(n - used < size, do: fill(rest, acc, n - used), else: {rest, acc, n - used})
    {rest, acc, n - size, (1 <<< size) + (acc >>> (n - size) &&& (1 <<< size) - 1)}
  end
  defp symbol({used, zeros, size, _}, rest, acc, n, _), do: {rest, acc, n - used - size, zeros, value(acc, n - used, size)}

  defp task(fun), do: Task.async(fn -> try do fun.() catch {__MODULE__, _} = wrong -> wrong end end)

  # The next row of a part of the color, from the scan before.
  defp row(at), do: receive(do: ({:row, ^at, row} -> row))

  # One of the scans of a file with more than one. `next` says who gets the rows of each part, and the parts in `first` have no scan before this one.
  defp stored({picks, start, job, first}, next, heap) do
    Process.flag(:min_heap_size, heap)
    zeros = for {p, _, _} <- picks, p.at in first, into: %{}, do: {p.at, :binary.copy(<<0>>, p.wide * 128)}
    old = &(zeros[&1] || row(&1))
    start = case picks do
      [{%{at: at, rows: rows}, _, _}] ->
        state = Enum.reduce(1..job.down, start, fn _, state ->
          {row, state} = over(state, old.(at), job)
          send(next[at], {:row, at, row})
          state
        end)
        for _ <- (job.down + 1)..rows//1, do: send(next[at], {:row, at, old.(at)})
        state
      _ ->
        Enum.reduce(1..job.down, start, fn _, state ->
          {row, state} = row(state, job)
          for {{p, _, _}, rows} <- Enum.zip(picks, apart(row, picks, if(job.kind == :all, do: 128, else: 2))), row <- rows, do: send(next[p.at], {:row, p.at, put(job.kind, old.(p.at), row)})
          state
        end)
    end
    whole(start)
  end

  # From groups of blocks to rows of blocks: for each part of the color a list of its rows. `size` is the bytes of a block.
  defp apart(row, [_], _), do: [[row]]
  defp apart(row, picks, size) do
    all = Enum.sum_by(picks, fn {p, _, _} -> p.h * p.v end) * size
    {parts, _} = Enum.map_reduce(picks, 0, fn {p, _, _}, at ->
      n = p.h * size
      {for(y <- 0..(p.v - 1), a = at + y * n, b = all - a - n, do: for(<<_::binary-size(^a), blocks::binary-size(^n), _::binary-size(^b) <- row>>, into: <<>>, do: blocks)), at + p.v * n}
    end)
    parts
  end

  # A row of a scan over the same row of the scans before.
  defp over(state, old, %{kind: kind} = job) when kind in [:ac, :ac_more], do: bands(state, old, job.across, job, <<>>)
  defp over(state, old, job) do
    {row, state} = row(state, job)
    {put(job.kind, old, row), state}
  end
  defp put(:all, old, row), do: if(byte_size(row) == byte_size(old), do: row, else: row <> binary_part(old, byte_size(row), byte_size(old) - byte_size(row)))
  defp put(_, old, row), do: add(old, row, <<>>)
  defp add(<<a::16, more::binary-126, old::binary>>, <<b::16, row::binary>>, out), do: add(old, row, <<out::binary, a + b::16, more::binary>>)
  defp add(old, <<>>, out), do: <<out::binary, old::binary>>

  # The numbers `from` to `last` of each block of a row. The last element of the state says how many blocks from here have no new numbers.
  defp bands(state, old, 0, _, out), do: {<<out::binary, old::binary>>, state}
  defp bands({_, _, _, 0, _} = state, old, left, job, out), do: state |> again(job, 0) |> bands(old, left, job, out)
  defp bands({rest, acc, n, every, run}, <<block::binary-128, old::binary>>, left, %{kind: :ac} = job, out) when run > 0, do: bands({rest, acc, n, every - 1, run - 1}, old, left - 1, job, <<out::binary, block::binary>>)
  defp bands({rest, acc, n, every, run}, old, left, job, out) do
    [{_, _, ac, q}] = job.plan
    {a, b} = {job.from * 2, (job.last + 1 - job.from) * 2}
    c = 128 - a - b
    <<head::binary-size(^a), band::binary-size(^b), tail::binary-size(^c), old::binary>> = old
    out = <<out::binary, head::binary>>
    {rest, acc, n, run, out} = cond do
      job.kind == :ac -> numbers(rest, acc, n, job.from, job.last, ac, q, 1, out)
      run > 0 and band == binary_part(@flat, 0, b) -> {rest, acc, n, run - 1, <<out::binary, band::binary>>}
      true ->
        {rest, acc, n, run, k, new} = better(rest, acc, n, list(band), job.from, if(run > 0, do: 99, else: -1), 0, run, job.last, ac, q, [])
        {rest, acc, n, run, <<(new |> Enum.reverse() |> packed(out))::binary, 0::size((job.last + 1 - k) * 16)>>}
    end
    bands({rest, acc, n, every - 1, run}, old, left - 1, job, <<out::binary, tail::binary>>)
  end

  # One more bit for the numbers that a block has, and new numbers between them. `zeros` says how many zeros to pass before the new number `v`. With 99 the block gets none, and -1 asks for the next code.
  # The numbers are a list here, because each step for a binary takes ten times as long. It ends where only zeros follow. The new one is the wrong way around, and `k` says how far it goes.
  defp better(rest, acc, n, [], k, zeros, v, run, last, _, _, out) when k > last or k + zeros > last, do: if(v == 0, do: {rest, acc, n, max(run - 1, 0), k, out}, else: broken("a block has more than 64 numbers"))
  defp better(rest, acc, n, band, k, -1, _, _, last, ac, q, out) do
    {rest, acc, n} = if(n < 26, do: fill(rest, acc, n), else: {rest, acc, n})
    case symbol(elem(ac, acc >>> (n - @look) &&& (1 <<< @look) - 1), rest, acc, n, ac) do
      {rest, acc, n, run} -> better(rest, acc, n, band, k, 99, 0, run, last, ac, q, out)
      {rest, acc, n, zeros, v} when v in -1..1 -> better(rest, acc, n, band, k, zeros, v, 0, last, ac, q, out)
      _ -> broken("it has a wrong code")
    end
  end
  defp better(rest, acc, n, [], k, zeros, v, run, last, ac, q, out), do: better(rest, acc, n, [], k + zeros + 1, -1, 0, run, last, ac, q, [v * elem(q, k + zeros) | pass(zeros, out)])
  defp better(rest, acc, n, [0, 0, 0, 0 | band], k, zeros, v, run, last, ac, q, out) when zeros > 3, do: better(rest, acc, n, band, k + 4, zeros - 4, v, run, last, ac, q, [0, 0, 0, 0 | out])
  defp better(rest, acc, n, [0 | band], k, 0, v, run, last, ac, q, out), do: better(rest, acc, n, band, k + 1, -1, 0, run, last, ac, q, [v * elem(q, k) | out])
  defp better(rest, acc, n, [0 | band], k, zeros, v, run, last, ac, q, out), do: better(rest, acc, n, band, k + 1, zeros - 1, v, run, last, ac, q, [0 | out])
  defp better(rest, acc, 0, band, k, zeros, v, run, last, ac, q, out) do
    {rest, acc, n} = fill(rest, acc, 0)
    better(rest, acc, n, band, k, zeros, v, run, last, ac, q, out)
  end
  defp better(rest, acc, n, [c | band], k, zeros, v, run, last, ac, q, out) do
    more = (acc >>> (n - 1) &&& 1) * elem(q, k)
    better(rest, acc, n - 1, band, k + 1, zeros, v, run, last, ac, q, [if(c > 0, do: c + more, else: c - more) | out])
  end
  defp pass(0, out), do: out
  defp pass(n, out), do: pass(n - 1, [0 | out])

  defp list(<<a::signed-16, b::signed-16, c::signed-16, d::signed-16, e::signed-16, f::signed-16, g::signed-16, band::binary>>) do
    case list(band) do
      [] when (a ||| b ||| c ||| d ||| e ||| f ||| g) == 0 -> []
      band -> [a, b, c, d, e, f, g | band]
    end
  end
  defp list(<<a::signed-16, band::binary>>), do: [a | list(band)]
  defp list(<<>>), do: []
  defp packed([a, b, c, d, e, f, g | band], out), do: packed(band, <<out::binary, a::16, b::16, c::16, d::16, e::16, f::16, g::16>>)
  defp packed([a | band], out), do: packed(band, <<out::binary, a::16>>)
  defp packed([], out), do: out

  ## The pixels

  # `rows` has a list for each row of groups: for each part of the color the rows of its blocks. The rows above and below are for the colors with fewer pixels, which are mixed from two rows.
  defp pixels(rows, f, s) do
    # The same order as in other programs: JFIF is YCbCr, then the mark of Adobe says it, then the names of the parts.
    way = cond do
      length(f.parts) == 1 -> :gray
      s.jfif -> :ycc
      s.adobe -> if(s.adobe == 0, do: :rgb, else: :ycc)
      Enum.map(f.parts, & &1.id) == ~c"RGB" -> :rgb
      true -> :ycc
    end
    [[nil], rows, [nil]] |> Stream.concat() |> Stream.chunk_every(@rows + 2, @rows) |> Stream.with_index()
    # Two more than run, so there is always one that is ready.
    |> Task.async_stream(fn {rows, i} -> piece(rows, i * @rows, f, way) end, max_concurrency: min(System.schedulers_online(), 8) + 2, timeout: :infinity)
    |> Enum.map(fn {:ok, piece} -> piece end) |> IO.iodata_to_binary()
  end

  # A line is a list of numbers with 4 pixels in each, 14 bits for a pixel. So one step of the arithmetic makes 4 pixels, and all sums below fit.
  @all 0x40010004001
  defp piece([above, row, next | rows], y, f, way) do
    Process.flag(:min_heap_size, @heap)
    [above, row, next | rows] = for row <- [above, row, next | rows], do: with({row, picks} <- row, do: apart(row, picks, 128))
    above = for lines <- parts(above, y - 1, f, false), do: List.last(lines)
    piece(parts(row, y, f, true), above, [next | rows], y, f, way, <<>>)
  end
  defp piece(_, _, _, _), do: ""
  defp piece(_, _, [], _, _, _, out), do: out
  defp piece(row, above, [next | rows], y, f, way, out) do
    below = parts(next, y + 1, f, rows != [])
    lines = min(f.v * 8, f.high - y * f.v * 8)
    out = [f.parts, row, above, below]
    |> Enum.zip_with(fn [p, lines, above, below] -> wider(lines, p, above || hd(lines), List.first(below) || List.last(lines)) end)
    |> Enum.zip() |> Enum.take(lines) |> Enum.reduce(out, &colors(way, &1, f.w, &2))
    piece(below, Enum.map(row, &List.last/1), rows, y + 1, f, way, out)
  end

  # The lines of each part of the color in a row of groups. Without `all` only of the parts that are mixed from two rows, for the row above or below.
  defp parts(nil, _, f, _), do: Enum.map(f.parts, fn _ -> [] end)
  defp parts(row, y, f, all) do
    Enum.zip_with(row, f.parts, fn rows, p -> if(all or p.down == 2, do: rows |> Enum.flat_map(&lines(&1, p.w)) |> Enum.take(p.high - y * p.v * 8), else: []) end)
  end

  # A part with half the pixels: each new one is 3/4 of the nearest and 1/4 of the next one, in each direction. The other samplings are rare, and their pixels are repeated.
  defp wider(lines, %{over: 1, down: 1}, _, _), do: lines
  defp wider(lines, %{over: 2, down: 1, w: w}, _, _) when w > 2, do: Enum.map(lines, &mix(&1, &1))
  defp wider(lines, %{over: 2, down: 2, w: w}, above, below) when w > 2, do: pairs([above | lines], below, fn near, far, _ -> mix(near, far) end)
  defp wider(lines, %{over: 1, down: 2}, above, below), do: pairs([above | lines], below, &mix(&1, &2, &3 * @all))
  defp wider(lines, %{over: h, down: v}, _, _), do: for(line <- lines, line = again(line, h), _ <- 1..v, do: line)

  defp pairs([a, b, c | rest], below, fun), do: [fun.(b, a, 1), fun.(b, c, 2) | pairs([b, c | rest], below, fun)]
  defp pairs([a, b], below, fun), do: [fun.(b, a, 1), fun.(b, below, 2)]

  # Each number of 4 pixels becomes two: first the left halves of all 4 and the right halves, and then these in their order.
  defp mix([a | near], [b | far]), do: (x = 3 * a + b; mix(x >>> 42, x, near, far))
  defp mix(before, x, near, far) do
    {next, near, far} = case near do [a | near] -> [b | far] = far; {3 * a + b, near, far}; [] -> {nil, [], []} end
    left = (3 * x + (before <<< 42 ||| x >>> 14) + 8 * @all) >>> 4
    right = (3 * x + ((x &&& 0x3FFFFFFFFFF) <<< 14 ||| if(next, do: next >>> 42, else: x &&& 0x3FFF)) + 7 * @all) >>> 4
    a = (left &&& 0xFF <<< 42) ||| (right >>> 14 &&& 0xFF <<< 28) ||| (left >>> 14 &&& 0xFF <<< 14) ||| (right >>> 28 &&& 0xFF)
    b = (left &&& 0xFF <<< 14) <<< 28 ||| (right &&& 0xFF <<< 14) <<< 14 ||| (left &&& 0xFF) <<< 14 ||| (right &&& 0xFF)
    [a, b | if(next, do: mix(x &&& 0x3FFF, next, near, far), else: [])]
  end
  defp mix([a | near], [b | far], half), do: [(3 * a + b + half) >>> 2 &&& 0xFF * @all | mix(near, far, half)]
  defp mix([], [], _), do: []

  # Each pixel `n` times.
  defp again(line, 1), do: line
  defp again(line, n), do: for(x <- line, i <- 0..(n - 1), i = i * 4, do: at(x, div(i, n)) <<< 42 ||| at(x, div(i + 1, n)) <<< 28 ||| at(x, div(i + 2, n)) <<< 14 ||| at(x, div(i + 3, n)))
  defp at(x, i), do: x >>> (42 - i * 14) &&& 0xFF

  # What Cr and Cb add to a pixel, in one number: red from bit 36 on, blue from bit 26 on, and green from bit 0 on with 16 bits behind the point. Each has 256 more, so none is under 0, and bits 8 and 9 say if it is in 0 to 255.
  # 1.402, 0.344136, 0.714136 and 1.772 of the JFIF text, times 65,536.
  @red List.to_tuple(for(c <- -128..127, do: ((91_881 * c + 32_768) >>> 16) <<< 36) |> Enum.zip_with(-128..127, &(&1 - 46_802 * &2 + (0x100 <<< 36 ||| 0x100 <<< 26 ||| 0x100 <<< 16) + 32_768)))
  @blue List.to_tuple(for(c <- -128..127, do: (((116_130 * c + 32_768) >>> 16) <<< 26) - 22_554 * c))
  @range 0x300 <<< 36 ||| 0x300 <<< 26 ||| 0x300 <<< 16
  @inside 0x100 <<< 36 ||| 0x100 <<< 26 ||| 0x100 <<< 16

  # Adds a line with `w` pixels to `out`.
  defp colors(_, _, 0, out), do: out
  defp colors(way, line, w, out) when w < 4 do
    size = byte_size(out) + w * 4
    <<out::binary-size(^size), _::binary>> = colors(way, line, 4, out)
    out
  end
  defp colors(:gray, {[y | ys]}, w, out), do: colors(:gray, {ys}, w - 4, <<out::binary, gray(y >>> 42)::32, gray(y >>> 28)::32, gray(y >>> 14)::32, gray(y)::32>>)
  defp colors(way, {ys, cbs, crs}, w, out), do: colors(way, ys, cbs, crs, w, out)
  defp colors(:ycc, [y, z | ys], [cb, db | cbs], [cr, dr | crs], w, out) when w >= 8 do
    colors(:ycc, ys, cbs, crs, w - 8, <<out::binary, ycc(y >>> 42, cb >>> 42, cr >>> 42)::32, ycc(y >>> 28, cb >>> 28, cr >>> 28)::32, ycc(y >>> 14, cb >>> 14, cr >>> 14)::32, ycc(y, cb, cr)::32,
      ycc(z >>> 42, db >>> 42, dr >>> 42)::32, ycc(z >>> 28, db >>> 28, dr >>> 28)::32, ycc(z >>> 14, db >>> 14, dr >>> 14)::32, ycc(z, db, dr)::32>>)
  end
  defp colors(:ycc, [y | ys], [cb | cbs], [cr | crs], w, out) when w >= 4 do
    colors(:ycc, ys, cbs, crs, w - 4, <<out::binary, ycc(y >>> 42, cb >>> 42, cr >>> 42)::32, ycc(y >>> 28, cb >>> 28, cr >>> 28)::32, ycc(y >>> 14, cb >>> 14, cr >>> 14)::32, ycc(y, cb, cr)::32>>)
  end
  defp colors(:rgb, [r | rs], [g | gs], [b | bs], w, out) when w >= 4 do
    colors(:rgb, rs, gs, bs, w - 4, <<out::binary, r >>> 42, g >>> 42, b >>> 42, 255, r >>> 28, g >>> 28, b >>> 28, 255, r >>> 14, g >>> 14, b >>> 14, 255, r, g, b, 255>>)
  end
  defp colors(way, ys, cbs, crs, w, out), do: colors(way, {ys, cbs, crs}, w, out)
  defp gray(y), do: (y &&& 0xFF) * 0x1010100 + 255
  defp ycc(y, cb, cr) do
    p = (y &&& 0xFF) * 0x1004010000 + elem(@blue, cb &&& 0xFF) + elem(@red, cr &&& 0xFF)
    if((p &&& @range) == @inside, do: (p >>> 12 &&& 0xFF000000) ||| (p &&& 0xFF0000) ||| (p >>> 18 &&& 0xFF00) ||| 0xFF, else: byte((p >>> 36) - 256) <<< 24 ||| byte((p >>> 16 &&& 0x3FF) - 256) <<< 16 ||| byte((p >>> 26 &&& 0x3FF) - 256) <<< 8 ||| 0xFF)
  end

  @compile {:inline, byte: 1, wave: 9, value: 3, gray: 1, ycc: 3, four: 4}
  defp byte(x), do: x |> max(0) |> min(255)

  # A row of blocks as 8 lines of `w` pixels. Behind the last pixel its number comes again, up to the end of the 4. The two passes are those of Loeffler, Ligtenberg and Moschytz with the integers of the JPEG group, so the result is that of most other programs.
  defp lines(row, w) do
    extra = byte_size(row) >>> 6
    count = div(w + 3, 4)
    for [last | line] <- lines(row, [], [], [], [], [], [], [], []) |> Enum.map(&Enum.drop(&1, extra - count)) do
      last = case rem(w, 4) do 0 -> last; n -> x = last >>> (56 - n * 14); Enum.reduce(n..3, x, fn _, x -> x <<< 14 ||| (x &&& 0xFF) end) end
      Enum.reverse(line, [last])
    end
  end
  defp lines(<<x::signed-16, unquote(@flat), row::binary>>, a, b, c, d, e, f, g, h) do
    x = byte(((x + 4) >>> 3) + 128) * @all
    lines(row, [x, x | a], [x, x | b], [x, x | c], [x, x | d], [x, x | e], [x, x | f], [x, x | g], [x, x | h])
  end
  # The names say the place: the letter is the row and the number is the column. They come in the zigzag order of the file.
  defp lines(<<a0::signed-16, a1::signed-16, b0::signed-16, c0::signed-16, b1::signed-16, a2::signed-16, a3::signed-16, b2::signed-16,
               c1::signed-16, d0::signed-16, e0::signed-16, d1::signed-16, c2::signed-16, b3::signed-16, a4::signed-16, a5::signed-16,
               b4::signed-16, c3::signed-16, d2::signed-16, e1::signed-16, f0::signed-16, g0::signed-16, f1::signed-16, e2::signed-16,
               d3::signed-16, c4::signed-16, b5::signed-16, a6::signed-16, a7::signed-16, b6::signed-16, c5::signed-16, d4::signed-16,
               e3::signed-16, f2::signed-16, g1::signed-16, h0::signed-16, h1::signed-16, g2::signed-16, f3::signed-16, e4::signed-16,
               d5::signed-16, c6::signed-16, b7::signed-16, c7::signed-16, d6::signed-16, e5::signed-16, f4::signed-16, g3::signed-16,
               h2::signed-16, h3::signed-16, g4::signed-16, f5::signed-16, e6::signed-16, d7::signed-16, e7::signed-16, f6::signed-16,
               g5::signed-16, h4::signed-16, h5::signed-16, g6::signed-16, f7::signed-16, g7::signed-16, h6::signed-16, h7::signed-16, row::binary>>, a, b, c, d, e, f, g, h) do
    {a0, b0, c0, d0, e0, f0, g0, h0} = down(a0, b0, c0, d0, e0, f0, g0, h0)
    {a1, b1, c1, d1, e1, f1, g1, h1} = down(a1, b1, c1, d1, e1, f1, g1, h1)
    {a2, b2, c2, d2, e2, f2, g2, h2} = down(a2, b2, c2, d2, e2, f2, g2, h2)
    {a3, b3, c3, d3, e3, f3, g3, h3} = down(a3, b3, c3, d3, e3, f3, g3, h3)
    {a4, b4, c4, d4, e4, f4, g4, h4} = down(a4, b4, c4, d4, e4, f4, g4, h4)
    {a5, b5, c5, d5, e5, f5, g5, h5} = down(a5, b5, c5, d5, e5, f5, g5, h5)
    {a6, b6, c6, d6, e6, f6, g6, h6} = down(a6, b6, c6, d6, e6, f6, g6, h6)
    {a7, b7, c7, d7, e7, f7, g7, h7} = down(a7, b7, c7, d7, e7, f7, g7, h7)
    lines(row, across(a, a0, a1, a2, a3, a4, a5, a6, a7), across(b, b0, b1, b2, b3, b4, b5, b6, b7), across(c, c0, c1, c2, c3, c4, c5, c6, c7), across(d, d0, d1, d2, d3, d4, d5, d6, d7),
      across(e, e0, e1, e2, e3, e4, e5, e6, e7), across(f, f0, f1, f2, f3, f4, f5, f6, f7), across(g, g0, g1, g2, g3, g4, g5, g6, g7), across(h, h0, h1, h2, h3, h4, h5, h6, h7))
  end
  defp lines(<<>>, a, b, c, d, e, f, g, h), do: [a, b, c, d, e, f, g, h]

  # The first pass keeps two bits more. The numbers that are added are one half for the shift, and 128 in the second pass.
  defp down(x, 0, 0, 0, 0, 0, 0, 0), do: (x = x <<< 2; {x, x, x, x, x, x, x, x})
  defp down(x0, x1, x2, x3, x4, x5, x6, x7) do
    {a, b, c, d, e, f, g, h} = wave(x0, x1, x2, x3, x4, x5, x6, x7, 1 <<< 10)
    {a >>> 11, b >>> 11, c >>> 11, d >>> 11, e >>> 11, f >>> 11, g >>> 11, h >>> 11}
  end
  defp across(out, x0, x1, x2, x3, x4, x5, x6, x7) do
    {a, b, c, d, e, f, g, h} = wave(x0, x1, x2, x3, x4, x5, x6, x7, (128 <<< 18) + (1 <<< 17))
    [four(e, f, g, h), four(a, b, c, d) | out]
  end
  # Most numbers are in 0 to 255 already.
  defp four(a, b, c, d) when (a ||| b ||| c ||| d) >>> 26 == 0, do: a >>> 18 <<< 42 ||| b >>> 18 <<< 28 ||| c >>> 18 <<< 14 ||| d >>> 18
  defp four(a, b, c, d), do: byte(a >>> 18) <<< 42 ||| byte(b >>> 18) <<< 28 ||| byte(c >>> 18) <<< 14 ||| byte(d >>> 18)

  defp wave(x0, x1, x2, x3, x4, x5, x6, x7, add) do
    z = (x2 + x6) * 4433
    {s, t} = {z + x2 * 6270, z - x6 * 15_137}
    {p, m} = {((x0 + x4) <<< 13) + add, ((x0 - x4) <<< 13) + add}
    {e0, e1, e2, e3} = {p + s, m + t, m - t, p - s}
    five = (x7 + x3 + x5 + x1) * 9633
    {z1, z2, z3, z4} = {(x7 + x1) * 7373, (x5 + x3) * 20_995, five - (x7 + x3) * 16_069, five - (x5 + x1) * 3196}
    {o0, o1, o2, o3} = {x1 * 12_299 - z1 + z4, x3 * 25_172 - z2 + z3, x5 * 16_819 - z2 + z4, x7 * 2446 - z1 + z3}
    {e0 + o0, e1 + o1, e2 + o2, e3 + o3, e3 - o3, e2 - o2, e1 - o1, e0 - o0}
  end
end
