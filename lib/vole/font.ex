defmodule Vole.Font do
  @moduledoc """
  Reads a font file: letter outlines (`glyf`, `CFF ` and `CFF2`), widths (`hmtx`), the character table (`cmap` in the formats 4, 6, 12, 13 and 14) and what a layout
  of text needs. A character that the font does not have gives glyph 0, the empty box.

  A font can come from a stranger. A wrong font gives an error with a text. A wrong glyph in a good font gives the empty box and a line in the log.
  """
  import Bitwise
  alias Vole.Font.{Cff, Glyf, Vary}

  @bytes 256 * 1024 * 1024
  # A font is read in a process of its own, with this many words of memory (512 MB) and this many milliseconds.
  @words 64 * 1024 * 1024
  @wait 5000

  @doc """
  Reads a font. `source` is a path, `{:file, path}` or `{:bytes, bytes}`. For a file with many fonts, `{:file, path, index}` and
  `{:bytes, bytes, index}` say which one, and 0 is the first.

  Gives `{:ok, font}` or `{:error, text}`. `font` is a map. All lengths are in the units of the font, and y goes up:

  - `name`: what the errors call it. `tables`: a map from a tag to bytes. `kind`: where its outlines are, `:glyf`, `:cff`, `:cff2`, or `nil` for a font of pictures. `cff`: what is in the table `CFF ` or `CFF2`, or `nil`
  - `upm`: the units in the size of the text. `glyphs`: how many it has. `advances`: a tuple with the width of each glyph
  - `cmap`: a map from a character to a glyph. `variants`: a map from `{character, selector}` to a glyph
  - `class`: a map from a glyph to 1 (base), 2 (ligature), 3 (mark) or 4 (part). A mark has its own class 8 bits higher
  - `sets`: a tuple with sets of marks, each one a map with the glyphs as keys. `carets`: a map from a ligature to the places of the caret inside of it
  - `heights`: `{up, down, gap}` of a line, where `down` is the way below the line that the letters stand on. `line`: `{place, width}` of the underline
  - `small` and `capital`: the tops of x and H. `axes`: a list of `{tag, least, default, most}` of a font that varies
  - `at`: where the font is on its axes, `gvar` and `store`: the changes there. `wide`: how many glyphs have a width of their own in `hmtx`
  """
  def load(path) when is_binary(path), do: load({:file, path, 0})
  def load(path) when is_list(path), do: load({:file, List.to_string(path), 0})
  def load({from, what}), do: load({from, what, 0})
  def load({from, what, index}) when from in [:file, :bytes] and is_binary(what) and is_integer(index) and index >= 0 do
    name = if from == :file, do: "the font #{what}", else: "the font"
    held(name, fn -> from |> bytes(what) |> tables(index) |> font(name, %{}) end)
  end
  def load(other), do: raise(ArgumentError, "a font is the path of its file, {:file, path}, {:bytes, bytes}, or one of these with the number of the font in the file, such as {:file, path, 0}, and not #{inspect(other, limit: 5, printable_limit: 80)}")

  @doc """
  A font at a place of its axes, as a font of its own. `axes` is a map such as `%{"wght" => 700, "wdth" => 80}`. An axis that it does not name is at its default, and a
  number that is too small or too large becomes the least or the most of the axis. Gives `{:ok, font}` or `{:error, text}`. It takes as long as `load/1`, so keep the answer.
  """
  def vary(font, axes) when is_map(axes) do
    for {tag, v} <- axes, not is_binary(tag) or not is_number(v), do: raise(ArgumentError, "an axis is a name of four letters with a number, not #{inspect({tag, v})}")
    {name, tables} = {font.name, font.tables}
    held(name, fn -> font(tables, name, axes) end)
  end

  # An index of fonts reads no table that is larger than this.
  @part 16 * 1024 * 1024
  @widths {50, 62.5, 75, 87.5, 100, 112.5, 125, 150, 200}

  @doc """
  What an index must know of the fonts in a file, with none of their outlines read: `{:ok, list}` or `{:error, text}`. A font with no Unicode table, such as Wingdings, is not in the list.
  Each one is a map: `index` in the file, `names` of the family (the English ones first), `style`, `weight` (1 to 1000), `width` (100 is normal), `italic`,
  `outlines` (`false` for a font of pictures), `axes` as in `load/1`, and `ranges`, the characters as `<<first::24, last::24>>` in rising order.
  """
  def faces(path) do
    name = "the font #{path}"
    held(name, fn ->
      size = sized(:file, path)
      f = case :file.open(path, [:raw, :binary, :read]) do
        {:ok, f} -> f
        {:error, why} -> wrong("can not be read: #{:file.format_error(why)}")
      end
      part = fn at, long ->
        long <= @part || wrong("has a table that is too large")
        case at + long <= size && :file.pread(f, at, long) do
          {:ok, b} when byte_size(b) == long -> b
          _ when long == 0 -> ""
          _ -> wrong("is cut off, or it is not a font file")
        end
      end
      starts = case part.(0, 12) do
        <<"ttcf", _::32, n::32>> -> for <<at::32 <- part.(12, n * 4)>>, do: at
        _ -> [0]
      end
      # The fonts of a collection often have one `cmap` together.
      {faces, _} = starts |> Enum.with_index() |> Enum.map_reduce(%{}, &face(&1, &2, part, size, path))
      Enum.reject(faces, &is_nil/1)
    end)
  end

  defp face({start, index}, seen, part, size, path) do
    name = "the font #{path}"
    <<_::32, n::16, _::48>> = part.(start, 12)
    places = for <<tag::binary-4, _::32, o::32, l::32 <- part.(start + 12, n * 16)>>, into: %{}, do: {tag, {o, l}}
    Enum.any?(places, fn {_, {o, l}} -> o + l > size end) && wrong("is cut off, or it is not a font file")
    t = for tag <- ["cmap", "maxp", "head", "name", "OS/2", "fvar"], {o, l} <- [places[tag]], into: %{}, do: {tag, part.(o, l)}
    glyphs = table(t, "maxp", fn <<_::32, n::16, _::binary>> when n > 0 -> n end)
    key = {places["cmap"], glyphs}
    ranges = Map.get_lazy(seen, key, fn -> table(t, "cmap", fn b -> if s = unicode(b), do: s |> letters(glyphs) |> Map.keys() |> Enum.sort() |> ranges(<<>>) end) end)
    {weight, width, italic} = table(t, "head", fn <<_::binary-44, _::14, italic::1, bold::1, _::binary>> -> {if(bold == 1, do: 700, else: 400), 100, italic == 1} end)
    {weight, width, italic} = extra(t, "OS/2", name, {weight, width, italic}, fn <<_::32, w::16, wide::16, _::binary-54, bits::16, _::binary>> ->
      {if(w in 1..1000, do: w, else: weight), if(wide in 1..9, do: elem(@widths, wide - 1), else: 100), (bits &&& 0x201) != 0}
    end)
    names = extra(t, "name", name, [], &names(&1, [1, 2, 16, 17]))
    one = &for({id, _, text} <- names, id == &1, uniq: true, do: text)
    face = ranges && %{
      index: index, names: with([] <- one.(16) ++ one.(1), do: [Path.basename(path, Path.extname(path))]) |> Enum.uniq() |> Enum.take(32),
      style: List.first(one.(17) ++ one.(2), "Regular"), weight: weight, width: width, italic: italic, ranges: ranges, axes: extra(t, "fvar", name, [], &axes/1),
      outlines: Enum.any?(["glyf", "CFF ", "CFF2"], &is_map_key(places, &1))}
    {face, Map.put(seen, key, ranges)}
  end
  defp ranges([], all), do: all
  defp ranges([a | r], all), do: ranges(r, a, a, all)
  defp ranges([c | r], a, z, all) when c == z + 1, do: ranges(r, a, c, all)
  defp ranges(r, a, z, all), do: ranges(r, <<all::binary, a::24, z::24>>)
  # `{id, language, text}` of the wanted names: 1 and 16 are the family, 2 and 17 the style, 6 the name for programs, and 4 the whole name. Those in English first. The old names of the Mac count when they are plain ASCII.
  defp names(<<_::16, n::16, start::16, list::binary-size(n)-unit(96), _::binary>> = b, wanted) do
    all = for <<system::16, _::16, language::16, id::16, l::16, o::16 <- list>>, id in wanted, l in 1..200, text = text(system, binary_part(b, start + o, l)), do: {id, language, text}
    Enum.sort_by(all, fn {_, language, _} -> language not in [0x409, 0] end)
  end
  defp text(1, b), do: if(List.ascii_printable?(:binary.bin_to_list(b)), do: b)
  defp text(_, b) do
    with text when is_binary(text) <- :unicode.characters_to_binary(b, {:utf16, :big}), text when text != "" <- String.trim(text), true <- String.printable?(text), do: text, else: (_ -> nil)
  end

  defp held(name, fun) do
    # The process ends with the font as its reason, so one message says that it is done or that it was too large.
    {pid, ref} = :erlang.spawn_opt(fn -> exit({:font, read(name, fun)}) end, [:monitor, max_heap_size: %{size: @words, kill: true, error_logger: false}])
    receive do
      {:DOWN, ^ref, _, _, {:font, answer}} -> answer
      {:DOWN, ^ref, _, _, :killed} -> {:error, "#{name} needs too much memory"}
      {:DOWN, ^ref, _, _, _} -> {:error, "#{name} stopped the reader, and the log says why"}
    after
      @wait -> Process.demonitor(ref, [:flush]); Process.exit(pid, :kill); {:error, "#{name} needs too much time"}
    end
  end

  @doc "The same as `load/1`, but it gives the font or raises an `ArgumentError`."
  def load!(source) do
    case load(source) do
      {:ok, f} -> f
      {:error, text} -> raise ArgumentError, text
    end
  end

  defp read(name, fun) do
    {:ok, fun.()}
  catch
    {:wrong, why} -> {:error, "#{name} #{why}"}
  end
  defp wrong(why), do: throw({:wrong, why})

  defp bytes(from, what) do
    sized(from, what)
    case if(from == :bytes, do: {:ok, what}, else: File.read(what)) do
      {:ok, b} -> b
      {:error, why} -> wrong("can not be read: #{:file.format_error(why)}")
    end
  end
  defp sized(from, what) do
    case if(from == :bytes, do: {:ok, byte_size(what)}, else: size(what)) do
      {:ok, size} when size <= @bytes -> size
      {:ok, _} -> wrong("has more than 256 MB")
      {:error, why} -> wrong("can not be read: #{:file.format_error(why)}")
    end
  end
  # Not for a pipe or a device, which can have no end.
  defp size(path) do
    case File.stat(path) do
      {:ok, %{type: :regular, size: size}} -> {:ok, size}
      {:ok, _} -> {:error, :einval}
      e -> e
    end
  end

  defp tables(f, index) do
    start = case f do
      <<"ttcf", _::32, n::32, _::binary>> when index >= n -> wrong("has #{n} fonts, and the first one is 0, so it has no font #{index}")
      <<"ttcf", _::64, _::binary-size(^index)-unit(32), at::32, _::binary>> -> at
      _ when index > 0 -> wrong("is not a collection, so it has no font #{index}")
      _ -> 0
    end
    <<_::binary-size(^start), _::32, n::16, _::48, list::binary-size(n)-unit(128), _::binary>> = f
    t = for <<tag::binary-4, _::32, o::32, l::32 <- list>>, into: %{}, do: {tag, binary_part(f, o, l)}
    # One font of a large collection does not keep the bytes of the others.
    if start > 0 and Enum.sum_by(t, &byte_size(elem(&1, 1))) < div(byte_size(f), 2), do: Map.new(t, fn {tag, b} -> {tag, :binary.copy(b)} end), else: t
  rescue
    _ -> wrong("is cut off, or it is not a font file")
  end

  defp font(t, name, values) do
    axes = extra(t, "fvar", name, [], &axes/1)
    for {tag, _} <- values, not List.keymember?(axes, tag, 0), do: wrong("has no axis #{tag}" <> if(axes == [], do: "", else: ", only #{Enum.map_join(axes, ", ", &elem(&1, 0))}"))
    at = if values == %{}, do: {}, else: Vary.place(values, axes, extra(t, "avar", name, [], &Vary.bends/1))
    # The tables with changes count only away from the default.
    changes = if at == {}, do: %{}, else: t
    more = extra(changes, "MVAR", name, %{}, &Vary.numbers(&1, at))
    more = &Map.get(more, &1, 0)
    upm = table(t, "head", fn <<_::binary-18, upm::16, _::binary-32, _::binary>> when upm > 0 -> upm end)
    glyphs = table(t, "maxp", fn <<_::32, n::16, _::binary>> when n > 0 -> n end)
    {heights, wide} = table(t, "hhea", fn <<_::32, up::16-signed, down::16-signed, gap::16-signed, _::binary-24, n::16, _::binary>> when n > 0 -> {{up, -down, gap}, min(n, glyphs)} end)
    # `hmtx` can have fewer widths than `hhea` says. The glyphs after the last width all have that one.
    {wide, advances} = table(t, "hmtx", fn b ->
      [_ | _] = l = for(<<w::16, _::16 <- binary_part(b, 0, min(wide, div(byte_size(b), 4)) * 4)>>, do: w)
      {length(l), List.to_tuple(l ++ List.duplicate(List.last(l), glyphs - length(l)))}
    end)
    cmap = table(t, "cmap", &cmap(&1, glyphs))
    store = extra(changes, "GDEF", name, nil, fn
      <<1::16, minor::16, _::80, o::32, _::binary>> = b when minor >= 3 and o > 0 -> Vary.store(from(b, o), at)
      _ -> nil
    end)
    {class, sets, carets} = extra(t, "GDEF", name, {%{}, {}, %{}}, &gdef(&1, store))
    kind = Enum.find_value([{"glyf", :glyf}, {"CFF ", :cff}, {"CFF2", :cff2}], fn {tag, kind} -> t[tag] && kind end)
    if kind == :glyf, do: table(t, "loca", & &1)
    {up, down, gap} = extra(t, "OS/2", name, heights, &heights(&1, heights))
    {place, width} = extra(t, "post", name, {-div(upm, 10), div(upm, 20)}, fn <<_::64, y::16-signed, w::16-signed, _::binary>> -> {y, w} end)
    f = %{
      name: name, tables: t, upm: upm, glyphs: glyphs, advances: advances, cmap: cmap, class: class, sets: sets, carets: carets,
      kind: kind, cff: if(kind in [:cff, :cff2], do: table(t, if(kind == :cff, do: "CFF ", else: "CFF2"), &Cff.open(&1, at))),
      variants: extra(t, "cmap", name, %{}, &variants(&1, cmap, glyphs)),
      heights: {up + more.("hasc"), down - more.("hdsc"), gap + more.("hlgp")}, line: {place + more.("undo"), width + more.("unds")},
      axes: axes, at: at, store: store, wide: wide, gvar: if(kind == :glyf, do: extra(changes, "gvar", name, nil, &Vary.gvar(&1, at)))}
    f = %{f | advances: extra(changes, "HVAR", name, nil, &Vary.widths(&1, at, advances)) || if(f.gvar, do: widths(f), else: advances)}
    top = fn ch -> f |> outline(gid(f, ch)) |> Enum.concat() |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> upm end) end
    Map.merge(f, %{small: top.(?x), capital: top.(?H)})
  end
  # shortcut: this reads all outlines, about 0.1 ms for each one. Needed faster when a font with more than 20,000 glyphs has no `HVAR`.
  defp widths(f), do: for(g <- 0..(f.glyphs - 1), do: (try do Glyf.width(f, g) rescue _ -> elem(f.advances, g) end)) |> List.to_tuple()
  # A table that the font must have. All reads of bytes match, or they raise.
  defp table(t, tag, fun) do
    b = t[tag] || wrong("has no table #{tag}")
    try do fun.(b) rescue _ -> wrong("has a table #{tag} that is wrong or cut off") end
  end
  # One that it can have. The font is good without it.
  defp extra(t, tag, name, default, fun) do
    if b = t[tag], do: fun.(b), else: default
  catch
    _, _ -> :logger.warning("#{name} has a table #{tag} with a wrong part, which is left out"); default
  end

  # The most entries that `load/1` keeps of the tables with a limit here, and that a plan of Vole.Text.Shape reads. The largest plan of Noto has 193,876 (Siddham), Nastaliq Urdu has 108,669 and Sans CJK 61,647.
  @entries 1_000_000
  # Each entry counts, so tables that lie over each other can not make a small file large. `counted/0` ends the count of this process.
  @doc false
  def count(n) do
    left = Process.get({__MODULE__, :entries}, @entries) - n
    if left < 0, do: throw({:wrong, "need too much memory"})
    Process.put({__MODULE__, :entries}, left)
    :ok
  end
  @doc false
  def counted, do: Process.delete({__MODULE__, :entries})

  defp from(b, o), do: binary_part(b, o, byte_size(b) - o)
  defp u16s(b), do: for(<<v::16 <- b>>, do: v)
  # Groups `{first, last, what}` must rise. So groups that lie over each other can not make a small file large.
  # `shared` is 1 when a group can start with the last one of the group before it, as in some fonts of Noto.
  defp rise(groups, most, shared \\ 0) do
    Enum.reduce(groups, -1, fn {a, z, _}, last when a > last - shared and z >= max(a, last) and z <= most -> z end)
    groups
  end

  # The tables for Unicode as {system, encoding}, the best one first. The order is that of HarfBuzz.
  # shortcut: no table for symbols (3, 0), so Wingdings gives an error. Needed when a program wants such a font.
  @unicode [{3, 10}, {0, 6}, {0, 4}, {3, 1}, {0, 3}, {0, 2}, {0, 1}, {0, 0}]
  defp cmap(b, glyphs), do: letters(unicode(b) || wrong("has no Unicode table that Vole can read (cmap in format 4, 6, 12 or 13)"), glyphs)
  defp unicode(<<_::16, n::16, list::binary-size(n)-unit(64), _::binary>> = b) do
    all = for <<p::16, e::16, o::32 <- list>>, into: %{}, do: {{p, e}, o}
    Enum.find_value(@unicode, fn key -> with o when o != nil <- all[key], <<format::16, _::binary>> = s when format in [4, 6, 12, 13] <- from(b, o), do: s, else: (_ -> nil) end)
  end
  defp letters(s, glyphs) do
    for {a, z, glyph} <- s |> groups() |> rise(0x10FFFF), ch <- a..z, g = glyph.(ch), g > 0 and g < glyphs, into: %{}, do: {ch, g}
  end
  # In format 13 all characters of a group have one glyph.
  defp groups(<<13::16, _::80, n::32, list::binary-size(n)-unit(96), _::binary>>), do: for(<<a::32, z::32, g::32 <- list>>, do: {a, z, fn _ -> g end})
  defp groups(<<12::16, _::80, n::32, list::binary-size(n)-unit(96), _::binary>>), do: for(<<a::32, z::32, g::32 <- list>>, do: {a, z, &(&1 - a + g)})
  defp groups(<<6::16, _::32, a::16, n::16, list::binary-size(n)-unit(16), _::binary>>), do: for({g, ch} <- list |> u16s() |> Enum.with_index(a), do: {ch, ch, fn _ -> g end})
  defp groups(<<4::16, _::32, n::16, _::48, last::binary-size(n), _::16, first::binary-size(n), add::binary-size(n), r::binary>>) do
    columns = Enum.map([first, last, add, binary_part(r, 0, n)], &u16s/1)
    list = columns |> Enum.zip() |> Enum.with_index()
    all = List.to_tuple(list)
    glyph = fn ch ->
      case segment(all, ch, 0, tuple_size(all) - 1) do
        {{_, _, d, 0}, _} -> ch + d &&& 0xFFFF
        {{a, _, d, o}, i} when i * 2 + o + (ch - a) * 2 + 2 <= byte_size(r) -> <<g::16>> = binary_part(r, i * 2 + o + (ch - a) * 2, 2); if g == 0, do: 0, else: g + d &&& 0xFFFF
        _ -> 0
      end
    end
    # Segments can be empty or lie over each other, and each character counts one time. 0xFFFF is no character. It ends the table, often with an offset to nowhere.
    {groups, _} = List.foldr(list, {[], 0xFFFF}, fn {{a, z, _, _}, _}, {groups, next} ->
      z = min(z, next - 1)
      if a > z, do: {groups, next}, else: {[{a, z, glyph} | groups], a}
    end)
    groups
  end
  # The segment of a character. Of two that lie over each other, it is the one that HarfBuzz finds, because the list is halved in the same way.
  defp segment(_, _, low, high) when low > high, do: nil
  defp segment(all, ch, low, high) do
    i = div(low + high, 2)
    case elem(all, i) do
      {{_, z, _, _}, _} when ch > z -> segment(all, ch, i + 1, high)
      {{a, _, _, _}, _} when ch < a -> segment(all, ch, low, i - 1)
      found -> found
    end
  end

  # A character with a selector after it. The font names those with a glyph of their own, and those that keep the glyph of the character.
  defp variants(<<_::16, n::16, list::binary-size(n)-unit(64), _::binary>> = b, cmap, glyphs) do
    for <<0::16, 5::16, o::32 <- list>>, <<14::16, _::32, n::32, list::binary-size(n)-unit(88), _::binary>> = s <- [from(b, o)],
        <<selector::24, same::32, own::32 <- list>>, {ch, g} <- same(s, same, cmap) ++ own(s, own), g < glyphs, into: %{}, do: {{ch, selector}, g}
  end
  defp same(_, 0, _), do: []
  defp same(s, o, cmap) do
    <<n::32, list::binary-size(n)-unit(32), _::binary>> = from(s, o)
    for <<a::24, more <- list>>, count(more + 1), ch <- a..(a + more), g = cmap[ch], do: {ch, g}
  end
  defp own(_, 0), do: []
  defp own(s, o) do
    <<n::32, list::binary-size(n)-unit(40), _::binary>> = from(s, o)
    count(n)
    for <<ch::24, g::16 <- list>>, do: {ch, g}
  end

  # `store` has the changes at a place of the axes.
  defp gdef(<<_::16, version::16, class::16, _::16, carets::16, marks::16, r::binary>> = b, store) do
    marks = classes(b, marks)
    sets = case r do
      <<o::16, _::binary>> when version >= 2 and o > 0 ->
        <<_::16, n::16, list::binary-size(n)-unit(32), _::binary>> = s = from(b, o)
        for <<o::32 <- list>>, do: (all = coverage(s, o); count(length(all) + 1); Map.new(all))
      _ -> []
    end
    {Map.new(classes(b, class), fn {g, c} -> {g, if(c == 3, do: 3 ||| Map.get(marks, g, 0) <<< 8, else: c)} end), List.to_tuple(sets), carets(b, carets, store)}
  end
  # Two forms of a table that OpenType has in many places. A map has one entry for each glyph. Groups can share a glyph, so a list can have it two times or more, but never more entries than groups and glyphs together.
  @doc false
  def classes(_, 0), do: %{}
  def classes(b, o) do
    case from(b, o) do
      <<1::16, a::16, n::16, list::binary-size(n)-unit(16), _::binary>> -> list |> u16s() |> Enum.with_index(a) |> Map.new(fn {c, g} -> {g, c} end)
      <<2::16, n::16, list::binary-size(n)-unit(48), _::binary>> -> for {a, z, c} <- ranges(list), g <- a..z, into: %{}, do: {g, c}
    end
  end
  @doc false
  def coverage(_, 0), do: []
  def coverage(b, o) do
    case from(b, o) do
      <<1::16, n::16, list::binary-size(n)-unit(16), _::binary>> -> list |> u16s() |> Enum.with_index()
      <<2::16, n::16, list::binary-size(n)-unit(48), _::binary>> -> for {a, z, i} <- ranges(list), g <- a..z, do: {g, i + g - a}
    end
  end
  defp ranges(list), do: rise(for(<<a::16, z::16, v::16 <- list>>, do: {a, z, v}), 0xFFFF, 1)

  # shortcut: a caret at a point of the outline (format 2) is left out. Needed when a font has one.
  defp carets(_, 0, _), do: %{}
  defp carets(b, o, store) do
    <<coverage::16, n::16, list::binary-size(n)-unit(16), _::binary>> = s = from(b, o)
    places = list |> u16s() |> List.to_tuple()
    for {g, i} <- coverage(s, coverage), i < n, into: %{} do
      <<n::16, list::binary-size(n)-unit(16), _::binary>> = one = from(s, elem(places, i))
      count(n + 1)
      {g, for(<<o::16 <- list>>, <<format::16, x::16-signed, r::binary>> = s <- [from(one, o)], format != 2, do: x + if(format == 3, do: round(change(store, s, r)), else: 0))}
    end
  end
  # A number in `GDEF` and `GPOS` can have a table behind it with its change. `r` starts with the offset of that table from the start of `s`.
  @doc false
  def change(nil, _, _), do: 0
  def change(_, _, <<0::16, _::binary>>), do: 0
  def change(store, s, <<o::16, _::binary>>) do
    case from(s, o) do
      <<list::16, row::16, 0x8000::16, _::binary>> -> Vary.change(store, list, row)
      # A change for single sizes in pixels.
      _ -> 0
    end
  end

  # Bit 7 says that the numbers of this table count and not those of hhea.
  defp heights(<<_::binary-62, bits::16, _::32, up::16-signed, down::16-signed, gap::16-signed, _::binary>>, hhea) do
    if (bits &&& 128) != 0 or match?({0, 0, _}, hhea), do: {up, -down, gap}, else: hhea
  end

  defp axes(<<_::32, o::16, _::16, n::16, size::16, _::binary>> = b) do
    for i <- 0..(n - 1)//1 do
      <<tag::binary-4, least::32-signed, default::32-signed, most::32-signed>> = binary_part(b, o + i * size, 16)
      {tag, least / 65536, default / 65536, most / 65536}
    end
  end

  @doc """
  A function from a height in the font to a height in pixels. The tops of small and capital letters go to whole pixels, so they are
  sharp, as in Windows. In small text, the round letters that stand out by a part of a pixel go to the same line. A font with 0 for both keeps its
  heights.
  """
  def fit(%{small: small, capital: capital} = f, size) when small == 0 and capital == 0, do: (k = size / f.upm; &(&1 * k))
  def fit(f, size) do
    k = size / f.upm
    {small, capital} = {f.small, f.capital}
    {small_px, capital_px} = {round(small * k), round(capital * k)}
    out = if size < 25, do: f.upm * 0.02, else: 0
    fn y ->
      cond do
        y < -out -> (y + out) * k
        y <= 0 -> 0.0
        y <= small -> y * small_px / small
        y <= small + out -> small_px
        y < capital -> small_px + (y - small - out) * (capital_px - small_px) / (capital - small - out)
        y <= capital + out -> capital_px
        true -> capital_px + (y - capital - out) * k
      end
    end
  end

  @doc "The name of the font for programs, in letters, digits and `-`."
  def title(f) do
    # Each by itself, so a wrong one does not take the others away.
    name = Enum.find_value([6, 4, 1], "", fn id -> with([{_, _, text} | _] <- extra(f.tables, "name", f.name, [], &names(&1, [id])), do: text, else: (_ -> nil)) end) |> String.replace(~r/[^A-Za-z0-9-]/, "") |> binary_slice(0, 60)
    if(name == "", do: "Font", else: name)
  end

  @doc "Why a part of this font must not go into a file, or nil. The font says it in its table `OS/2`."
  def closed(%{tables: %{"OS/2" => <<version::16, _::48, bits::16, _::binary>>}}) do
    cond do
      # When a font has more than one of these bits, the one that permits the most counts.
      (bits &&& 15) == 2 -> "its font says that it must not be embedded"
      version >= 2 and (bits &&& 0x200) != 0 -> "its font says that its outlines must not be embedded"
      version >= 2 and (bits &&& 0x100) != 0 -> "its font says that no part of it can be embedded, but only all of it"
      true -> nil
    end
  end
  def closed(_), do: nil

  @doc "The glyph of a character, or 0."
  def gid(f, ch), do: Map.get(f.cmap, ch, 0)

  @doc "The width of a glyph, as a part of the size of the text."
  def advance(f, g), do: elem(f.advances, g) / f.upm

  @doc """
  The contours of a glyph, in units of the font, with y up. A contour is `{start, [{:line, p} | {:quad, c, p} | {:cubic, c1, c2, p}]}`, and its last
  piece ends at the start. A glyph that is wrong gives the contours of the empty box and a line in the log.
  """
  def curves(f, g) do
    contours(f, g)
  rescue
    _ ->
      :logger.warning("the glyph #{g} of #{f.name} is wrong, so an empty box takes its place")
      if g == 0, do: [], else: curves(f, 0)
  end

  @doc false
  # The same as `curves/2`, but a wrong glyph raises.
  def contours(%{kind: nil}, _), do: []
  def contours(f, g), do: if(f.kind == :glyf, do: Glyf.contours(f, g), else: Cff.contours(f.cff, g))

  @doc false
  # Contours as the steps of a `Vole.Path`. `at` brings a point of the font to its place.
  def steps(contours, at) do
    for {start, pieces} <- contours, pieces != [], step <- [{:from, at.(start)} | Enum.map(pieces, fn
      {:line, p} -> {:line, at.(p)}
      {:quad, c, p} -> {:curve, {at.(c), at.(p)}}
      {:cubic, c, d, p} -> {:curve, {at.(c), at.(d), at.(p)}}
    end)] ++ [close: true], do: step
  end

  @doc "The contours of `curves/2` as lists of points, with each curve cut into 8 lines."
  def outline(f, g), do: for({start, pieces} <- curves(f, g), do: lines(pieces, start))
  defp lines([], _), do: []
  defp lines([{:line, p} | r], from), do: [from | lines(r, p)]
  defp lines([{:quad, {cx, cy}, {a, b} = p} | r], {x, y}) do
    for(i <- 0..7, t = i / 8, u = 1 - t, do: {u * u * x + 2 * u * t * cx + t * t * a, u * u * y + 2 * u * t * cy + t * t * b}) ++ lines(r, p)
  end
  defp lines([{:cubic, {cx, cy}, {dx, dy}, {a, b} = p} | r], {x, y}) do
    for(i <- 0..7, t = i / 8, u = 1 - t, do: {u * u * u * x + 3 * u * u * t * cx + 3 * u * t * t * dx + t * t * t * a, u * u * u * y + 3 * u * u * t * cy + 3 * u * t * t * dy + t * t * t * b}) ++ lines(r, p)
  end
end
