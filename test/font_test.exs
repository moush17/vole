# Wrong fonts, and an image of the letters that gets full. Each test makes its font by itself.
Code.require_file("support/fonts.ex", __DIR__)

defmodule Vole.FontTest do
  use ExUnit.Case
  import ExUnit.CaptureLog
  alias Vole.{Drawing, Font, Items, Test.Fonts}

  # A font file with these glyphs. `letters` is a map from a character to the number of its glyph. `outlines:` is another table in place of `glyf`.
  defp font(glyphs, letters, opts \\ []) do
    {offsets, size} = Enum.map_reduce(glyphs, 0, &{&2, &2 + byte_size(&1)})
    n = length(glyphs)
    segments = Enum.sort(letters) ++ [{0xFFFF, 0}]
    column = fn f -> for s <- segments, into: <<>>, do: <<f.(s)::16>> end
    count = length(segments) * 2
    table = Keyword.get(opts, :table) || <<4::16, 0::32, count::16, 0::48>> <> column.(&elem(&1, 0)) <> <<0::16>> <> column.(&elem(&1, 0)) <> column.(fn {c, g} -> g - c end) <> column.(fn _ -> 0 end)
    outlines = Keyword.get(opts, :outlines) || [{"loca", for(o <- offsets ++ [size], into: <<>>, do: <<o::32>>)}, {"glyf", Enum.join(glyphs)}]
    tables = outlines ++ [
      {"maxp", <<0::32, n::16>>}, {"head", <<0::144, Keyword.get(opts, :upm, 1000)::16, 0::240, 1::16, 0::16>>}, {"hhea", <<0::272, n::16>>}, {"hmtx", for(_ <- glyphs, into: <<>>, do: <<1000::16, 0::16>>)},
      {"cmap", <<0::16, 1::16, Keyword.get(opts, :system, 3)::16, 1::16, 12::32>> <> table}]
    {directory, _} = Enum.map_reduce(tables, 12 + 16 * length(tables), fn {tag, t}, at -> {<<tag::binary, 0::32, at::32, byte_size(t)::32>>, at + byte_size(t)} end)
    path = Path.join(System.tmp_dir!(), "vole-font-#{System.unique_integer([:positive])}.ttf")
    File.write!(path, [<<0x10000::32, length(tables)::16, 0::48>>, directory, for({_, t} <- tables, do: t)])
    on_exit(fn -> File.rm(path) end)
    path
  end
  # A square that stands on the line. The numbers after the points: each one says how far the next point is.
  defp square(side), do: <<1::16, 0::64, 3::16, 0::16, 1, 1, 1, 1>> <> for(d <- [0, 0, side, 0, 0, side, 0, -side], into: <<>>, do: <<d::16-signed>>)
  # A glyph made of others. 2 says that the two numbers after the glyph are a way, and 32 that one more part comes.
  defp made_of(parts), do: <<-1::16-signed, 0::64>> <> for({g, i} <- Enum.with_index(parts, 1), into: <<>>, do: <<if(i < length(parts), do: 34, else: 2)::16, g::16, 10::8, 0::8>>)
  defp text(char, size), do: [{:text, 0, 0, size, "000000", <<char::utf8>>, []}]

  test "a full image raises, the state stays good, and an empty one takes the letter" do
    st = Items.new(%{reg: font([square(9), square(1000)], %{?a => 1}, upm: 40)})
    # Each size is another letter of about 500 x 500 pixels.
    fill = fn fill, st, n ->
      case (try do Items.build(text(?a, 20 - n / 250), st, 0) rescue e -> e end) do
        {_, [_], st} -> fill.(fill, st, n + 1)
        e -> {e, st, n}
      end
    end
    {e, full, n} = fill.(fill, st, 0)
    assert n == 16 and Items.full?(e)
    assert {_, [], same} = Items.build(text(?a, 20.0), full, 0)
    assert {same.letters, same.shelf} == {full.letters, full.shelf}
    assert {_, [{1, 1, _, _, _}], again} = Items.build(text(?a, 20 - n / 250), Items.empty(full), 0)
    assert map_size(again.letters) == 1
    refute Items.full?(catch_error(Items.build([:wrong], full, 0)))
  end

  test "letters with very large pictures cost as much as their pixels, and those of one picture have a limit" do
    font = %{Font.load!(font([square(9), square(2000)], %{?a => 1}, upm: 40)) | advances: {0, 0}} |> Vole.Text.Runs.own()
    assert_raise ArgumentError, ~r/asks too much of the card/, fn -> Drawing.make([{:text, 0, 0, 40, "000000", String.duplicate("a", 10_000), font: font}]) end
    # At another quarter of a pixel it is another picture.
    letters = for x <- [0, 0.25], do: {:text, x, 0, 40, "000000", "a", font: font}
    assert Items.full?(catch_error(Drawing.make(letters)))
    assert Drawing.make(tl(letters))
  end

  test "a glyph that is a part of itself, and one with too many parts" do
    two = font([square(100), made_of([0, 0])], %{?a => 1}) |> Font.load!()
    assert [[{10, 0} | _], [{10, 0} | _]] = Font.outline(two, 1)
    itself = font([square(100), made_of([1])], %{?a => 1}) |> Font.load!()
    assert_raise ArgumentError, ~r/part of itself/, fn -> Font.Glyf.contours(itself, 1) end
    # The empty box takes its place.
    assert Font.outline(itself, 1) == [[{0, 0}, {0, 100}, {100, 100}, {100, 0}]]
    # Each glyph has the one before it two times: 4095 parts on 12 levels.
    many = font([square(100) | for(g <- 0..11, do: made_of([g, g]))], %{?a => 12}) |> Font.load!()
    assert_raise ArgumentError, ~r/too many parts/, fn -> Font.Glyf.contours(many, 12) end
  end

  test "a letter that is larger than the image is the empty box before its pixels are made, and over 40 pixels it is a path" do
    st = Items.new(%{reg: font([square(10), square(1000)], %{?a => 1}, upm: 10)})
    assert {_, [{_, _, w, h, _}], _} = Items.build(text(?a, 40), st, 0)
    assert w < 60 and h < 60
    assert {[area: _], [], _} = Items.build(text(?a, 1000), st, 0)
  end

  test "a glyph with bytes and no contour is empty" do
    assert font([square(100), <<0::80, 0::16>>], %{?a => 1}) |> Font.load!() |> Font.outline(1) == []
  end

  test "a font without a table for Unicode says which file it is" do
    path = font([square(100)], %{?a => 0}, system: 1)
    e = assert_raise ArgumentError, fn -> Items.new(%{reg: path}) end
    assert e.message == "the font #{path} has no Unicode table that Vole can read (cmap in format 4, 6, 12 or 13)"
  end

  test "a character over 0xFFFF, a collection, and a part with a scale and one that a point holds" do
    # -0.5 in x and 1.5 in y, 10 to the right. Then the same square, with its point 1 on the point 2 of the first part.
    parts = <<-1::16-signed, 0::64, 32 + 64 + 2::16, 0::16, 10, 0, -8192::16-signed, 24576::16-signed, 0::16, 0::16, 2, 1>>
    path = font([square(100), parts], %{}, table: <<12::16, 0::16, 28::32, 0::32, 1::32, 0x1F600::32, 0x1F601::32, 0::32>>)
    f = Font.load!(path)
    assert f.cmap == %{0x1F601 => 1} and Font.advance(f, 1) == 1.0
    assert Font.curves(f, 1) == [{{10.0, 0.0}, line: {10.0, 150.0}, line: {-40.0, 150.0}, line: {-40.0, 0.0}, line: {10.0, 0.0}},
      {{-40.0, 50.0}, line: {-40.0, 150.0}, line: {60.0, 150.0}, line: {60.0, 50.0}, line: {-40.0, 50.0}}]
    <<head::binary-12, list::binary-size(7 * 16), rest::binary>> = File.read!(path)
    list = for <<tag::binary-8, at::32, size::32 <- list>>, into: <<>>, do: <<tag::binary, at + 16::32, size::32>>
    many = <<"ttcf", 0x10000::32, 1::32, 16::32>> <> head <> list <> rest
    assert {:ok, %{cmap: %{0x1F601 => 1}}} = Font.load({:bytes, many})
    assert Font.load({:bytes, many, 1}) == {:error, "the font has 1 fonts, and the first one is 0, so it has no font 1"}
  end

  # A list of `CFF `, or with 32 one of `CFF2`. A number in a program, and the operators of a table with their numbers.
  defp index(list, wide \\ 16)
  defp index([], wide), do: <<0::size(wide)>>
  defp index(list, wide), do: <<length(list)::size(wide), 2>> <> for(o <- Enum.scan([1 | Enum.map(list, &byte_size/1)], &+/2), into: <<>>, do: <<o::16>>) <> Enum.join(list)
  defp program(list), do: for(v <- list, into: <<>>, do: if(is_integer(v), do: <<28, v::16-signed>>, else: v))
  defp dict(list), do: for({numbers, op} <- list, into: <<>>, do: for(v <- numbers, into: <<>>, do: <<29, v::32>>) <> op)

  # The glyphs have the names `A` and `acute` of the standard encoding, 34 and 125.
  defp cff(programs, local) do
    {names, programs, private} = {<<0, 34::16, 125::16>>, index(Enum.map(programs, &program/1)), dict([{[6], <<19>>}])}
    top = fn at -> index([dict([{[at], <<15>>}, {[at + byte_size(names)], <<17>>}, {[byte_size(private), at + byte_size(names <> programs)], <<18>>}])]) end
    head = fn at -> <<1, 0, 4, 2>> <> index(["x"]) <> top.(at) <> index([]) <> index([]) end
    [{"CFF ", head.(byte_size(head.(0))) <> names <> programs <> private <> index(Enum.map(local, &program/1))}]
  end

  test "a font of CFF: a width, a subroutine, a hint with a mask, a curve, an accent on a letter, and a program that calls itself" do
    call = <<32, 10>>
    # The square has 500 as its width, and its third side is in the subroutine 0. It has 9 hints, so the mask has two bytes.
    square = [500, 0, 10, <<1>>] ++ List.duplicate(1, 16) ++ [<<19, 21, 21>>, 10, 0, <<21>>, 100, 100, <<6>>, -100, call]
    font = fn programs, local -> font(Enum.map(programs, fn _ -> "" end), %{?a => 3}, outlines: cff(programs, local)) end
    curve = [0, 200, <<21>>, 10, 20, 30, 40, <<31, 14>>]
    path = font.([[<<14>>], square, curve, [7, -5, 65, 194, <<14>>]], [[<<6>>, <<11>>]])
    f = Font.load!(path)
    box = {{10, 0}, line: {110, 0}, line: {110, 100}, line: {10, 100}, line: {10, 0}}
    assert f.kind == :cff and Font.curves(f, 0) == [] and Font.curves(f, 1) == [box]
    assert Font.curves(f, 2) == [{{0, 200}, [{:cubic, {10, 200}, {30, 230}, {30, 270}}, {:line, {0, 200}}]}]
    assert Font.curves(f, 3) == [box, {{7, 195}, [{:cubic, {17, 195}, {37, 225}, {37, 265}}, {:line, {7, 195}}]}]
    assert [points] = Font.outline(f, 2)
    assert length(points) == 9 and Enum.at(points, 4) == {18.75, 220.0}
    assert {_, [{_, _, _, _, pixels}], _} = Items.build(text(?a, 40), Items.new(%{reg: path}), 0)
    assert :binary.match(pixels, <<255>>) != :nomatch
    looped = font.([[1, <<22>>, 5, <<6, 14>>], [call]], [[call]]) |> Font.load!()
    assert_raise ArgumentError, ~r/inside of each other/, fn -> Font.Cff.contours(looped.cff, 1) end
    # The empty box takes its place.
    assert Font.curves(looped, 1) == [{{1, 0}, line: {6, 0}, line: {1, 0}}]
    assert {:error, "the font has a table CFF  that is wrong or cut off"} = Font.load({:bytes, path |> File.read!() |> String.replace(<<1, 0, 4, 2>>, <<1, 0, 200, 2>>)})
  end

  # One axis from 100 to 900, with its default at 100.
  @fvar {"fvar", <<1::16, 0::16, 16::16, 2::16, 1::16, 20::16, 0::32, "wght", 100::16, 0::16, 100::16, 0::16, 900::16, 0::16, 0::32>>}

  test "a font of CFF2 at the default place of its axes, and at another one" do
    # Two regions: the first one is all there at the end of the axis, and the second one in the middle. The first list has one of them, and the second one has both.
    # The program takes the second list, so each number has two changes.
    lists = <<1::16, 34::32, 2::16, 16::32, 24::32, 0::16, 0::16, 1::16, 0::16, 0::16, 0::16, 2::16, 0::16, 1::16>>
    store = <<50::16>> <> lists <> <<1::16, 2::16, 0::16, 16384::16, 16384::16, 0::16, 8192::16, 16384::16>>
    programs = index([program([1, <<15>>, 10, 20, 1, 2, 3, 4, 2, <<16, 21>>, 100, 7, 8, 1, <<16>>, 50, <<6>>])], 32)
    top = fn at -> dict([{[at], <<24>>}, {[at + byte_size(store)], <<17>>}, {[at + byte_size(store <> programs)], <<12, 36>>}]) end
    head = fn at -> <<2, 0, 5, byte_size(top.(0))::16>> <> top.(at) <> index([], 32) end
    table = head.(byte_size(head.(0))) <> store <> programs <> index([dict([{[0, 0], <<18>>}])], 32)
    f = font([""], %{}, outlines: [{"CFF2", table}, @fvar]) |> Font.load!()
    assert f.kind == :cff2 and Font.curves(f, 0) == [{{10, 20}, line: {110, 20}, line: {110, 70}, line: {10, 20}}]
    assert {:ok, %{at: {8192}} = half} = Font.vary(f, %{"wght" => 500})
    assert Font.curves(half, 0) == [{{12.5, 25.5}, line: {124.0, 25.5}, line: {124.0, 75.5}, line: {12.5, 25.5}}]
    assert {:ok, ^f} = Font.vary(half, %{})
  end

  # A square whose third point goes by 100, 60 at the end of the axis. Its first one and its width (the point 5) have a change too, and the points 1 and 3 have none.
  defp gvar(axes, times \\ 1) do
    change = <<3, 2, 0, 2, 3, 2, 0, 100, 50, 2, 0, 60, 0>>
    data = <<times::16, 4 + 4 * times::16>> <> :binary.copy(<<byte_size(change)::16, 0x2000::16>>, times) <> :binary.copy(change, times)
    glyf = square(100)
    [{"loca", <<0::32, byte_size(glyf)::32>>}, {"glyf", glyf}, @fvar,
     {"gvar", <<1::16, 0::16, axes::16, 1::16, 28::32, 1::16, 1::16, 30::32, 0::32, byte_size(data)::32, 16384::16>> <> data}]
  end

  test "a font with changes for some points: the points between them, the width, and wrong places and tables" do
    f = font([""], %{?x => 0}, outlines: gvar(1)) |> Font.load!()
    assert f.axes == [{"wght", 100.0, 100.0, 900.0}] and Font.curves(f, 0) == [{{0, 0}, line: {0, 100}, line: {100, 100}, line: {100, 0}, line: {0, 0}}]
    {:ok, most} = Font.vary(f, %{"wght" => 2000})
    assert Font.curves(most, 0) == [{{0, 0}, line: {0, 160}, line: {200, 160}, line: {200, 0}, line: {0, 0}}]
    assert most.advances == {1050} and most.small == 160
    {:ok, half} = Font.vary(most, %{"wght" => 500})
    assert Font.curves(half, 0) == [{{0, 0}, line: {0, 130}, line: {150, 130}, line: {150, 0}, line: {0, 0}}]
    assert half.advances == {1025}
    assert {:error, text} = Font.vary(f, %{"slnt" => 1})
    assert text =~ "has no axis slnt, only wght"
    assert_raise ArgumentError, ~r/an axis is a name/, fn -> Font.vary(f, %{wght: 1}) end
    # A table for two axes is left out.
    {:ok, wrong} = font([""], %{?x => 0}, outlines: gvar(2)) |> Font.load!() |> Font.vary(%{"wght" => 900})
    assert Font.curves(wrong, 0) == Font.curves(f, 0) and wrong.advances == {1000}
  end

  test "wrong files give an error, and groups that lie over each other do not fill the memory" do
    assert Font.load("/no/font.ttf") == {:error, "the font /no/font.ttf can not be read: no such file or directory"}
    assert {:error, "the font can" <> _} = Font.load({:file, System.tmp_dir!()}) |> then(fn {:error, text} -> {:error, String.replace(text, System.tmp_dir!() <> " ", "")} end)
    assert Font.load({:bytes, "no font"}) == {:error, "the font is cut off, or it is not a font file"}
    path = font([square(100)], %{}, table: <<12::16, 0::16, 0::64, 60_000::32>> <> :binary.copy(<<0::32, 0x10FFFF::32, 0::32>>, 60_000))
    assert Font.load(path) == {:error, "the font #{path} has a table cmap that is wrong or cut off"}
  end

  test "sets of marks, carets and selectors that all name one list are left out, and the letters stay" do
    file = Fonts.font("Made", [?A, ?B])
    load = fn tables -> held(fn -> Font.load({:bytes, Fonts.change(file, tables)}) end) end
    # `n` sets that all have the glyphs 0 to 65,535.
    sets = fn n -> <<1::16, 2::16, 0::64, 14::16, 1::16, n::16>> <> :binary.copy(<<4 + n * 4::32>>, n) <> <<2::16, 1::16, 0::16, 0xFFFF::16, 0::16>> end
    assert {:ok, %{sets: {all, all}}} = load.(%{"GDEF" => sets.(2)})
    assert map_size(all) == 0x10000
    # The glyphs 0 to 31,999 with one list of 32,000 carets.
    carets = <<1::16, 0::48, 12::16, 0::16, 64_004::16, 32_000::16>> <> :binary.copy(<<64_014::16>>, 32_000) <> <<2::16, 1::16, 0::16, 31_999::16, 0::16, 32_000::16>> <> :binary.copy(<<64_002::16>>, 32_000) <> <<1::16, 5::16>>
    # 30,000 selectors with one list of 60,000 groups.
    list = for i <- 1..30_000, into: <<>>, do: <<i::24, 330_010::32, 0::32>>
    letters = <<12::16, 0::16, 28::32, 0::32, 1::32, ?A::32, ?B::32, 1::32>>
    selectors = <<0::16, 2::16, 0::16, 5::16, 48::32, 3::16, 10::16, 20::32, letters::binary, 14::16, 0::32, 30_000::32, list::binary, 60_000::32>> <> :binary.copy(<<0::24, 255>>, 60_000)
    log = capture_log(fn ->
      for tables <- [%{"GDEF" => sets.(0xFFFF)}, %{"GDEF" => carets}, %{"cmap" => selectors}] do
        assert {:ok, %{sets: {}, carets: carets, variants: variants, cmap: %{?A => 1, ?B => 2}}} = load.(tables)
        assert {carets, variants} == {%{}, %{}}
      end
    end)
    assert length(String.split(log, "which is left out")) == 4
  end

  # Runs in a process of its own, with at most 300 MB of memory and 10 s. Gives the answer, or why the process ended.
  defp held(fun) do
    {pid, ref} = :erlang.spawn_opt(fn -> exit({:answer, fun.()}) end, [:monitor, max_heap_size: %{size: 40_000_000, kill: true, error_logger: false}])
    receive do
      {:DOWN, ^ref, _, _, {:answer, answer}} -> answer
      {:DOWN, ^ref, _, _, why} -> why
    after
      10_000 -> Process.exit(pid, :kill); :time
    end
  end
  # A glyph with one contour. Each point is `{x, y}` from the one before.
  defp contour(points), do: <<1::16, 0::64, length(points) - 1::16, 0::16, :binary.copy(<<1>>, length(points))::binary>> <> for({x, _} <- points, into: <<>>, do: <<x::16>>) <> for({_, y} <- points, into: <<>>, do: <<y::16>>)

  test "a letter that goes up and down too often is the empty box" do
    wild = contour(for i <- 1..2000, do: {rem(i, 2), if(rem(i, 2) == 0, do: 2000, else: -2000)})
    st = Items.new(%{reg: font([square(500), wild, square(500)], %{?a => 1, ?b => 2}, upm: 100)})
    pixels = fn char -> {_, [{_, _, _, _, pixels}], _} = Items.build(text(char, 40), st, 0); :erlang.md5(pixels) end
    assert held(fn -> pixels.(?a) end) == pixels.(?b)
    # When the empty box is such a letter too, nothing is drawn.
    st = Items.new(%{reg: font([wild, wild], %{?a => 1}, upm: 100)})
    assert {[], [], _} = held(fn -> Items.build(text(?a, 40), st, 0) end)
  end

  test "a glyph made of others, whose parts are held by points, copies the points before them only so often" do
    parts = fn n -> <<-1::16-signed, 0::64, 32 + 2::16, 0::16, 0::16>> <> :binary.copy(<<32::16, 1::16, 0, 0>>, n - 1) <> <<0::16, 1::16, 0, 0>> end
    f = font([contour(List.duplicate({1, 1}, 60_000)), contour([{1, 1}]), parts.(5), parts.(100)], %{}) |> Font.load!()
    assert length(Font.Glyf.contours(f, 2)) == 6
    assert_raise ArgumentError, ~r/too many parts/, fn -> Font.Glyf.contours(f, 3) end
  end

  test "changes that name more points than the glyph has count all of them" do
    # Each change names the point 0 so many times, in the list that all changes share.
    changes = fn times, named ->
      runs = div(named, 64)
      list = <<1::1, runs * 64::15>> <> :binary.copy(<<63, 0::512>>, runs)
      ways = :binary.copy(<<2::2, 63::6>>, runs * 2)
      data = <<0x8000 + times::16, 4 + 4 * times::16>> <> :binary.copy(<<byte_size(ways)::16, 0::16>>, times) <> list <> :binary.copy(ways, times)
      glyf = square(100)
      font([""], %{}, outlines: [{"loca", <<0::32, byte_size(glyf)::32>>}, {"glyf", glyf}, @fvar,
        {"gvar", <<1::16, 0::16, 1::16, 1::16, 28::32, 1::16, 1::16, 30::32, 0::32, byte_size(data)::32, 16384::16>> <> data}]) |> Font.load!() |> Font.vary(%{"wght" => 900})
    end
    {:ok, f} = changes.(10, 32_000)
    assert [_] = Font.Glyf.contours(f, 0)
    {:ok, f} = changes.(40, 32_000)
    assert_raise ArgumentError, ~r/too many changes/, fn -> Font.Glyf.contours(f, 0) end
  end

  # A font of `CFF2` with one program and a store with so many regions.
  defp blended(program, regions) do
    store = <<1::16, 12::32, 1::16, 12 + 4 + 6 * regions::32>> <> <<1::16, regions::16>> <> :binary.copy(<<0::16, 16384::16, 16384::16>>, regions) <> <<0::16, 0::16, regions::16>> <> for(i <- 0..(regions - 1), into: <<>>, do: <<i::16>>)
    store = <<min(byte_size(store), 0xFFFF)::16>> <> store
    top = fn at -> dict([{[at], <<24>>}, {[at + byte_size(store)], <<17>>}, {[at + byte_size(store) + byte_size(program)], <<12, 36>>}]) end
    head = fn at -> <<2, 0, 5, byte_size(top.(0))::16>> <> top.(at) <> index([], 32) end
    font([""], %{}, outlines: [{"CFF2", head.(byte_size(head.(0))) <> store <> program <> index([dict([{[0, 0], <<18>>}])], 32)}, @fvar])
  end

  test "a list of a CFF2 store has at most as many regions as a program has numbers" do
    program = index([program([1, 2, <<21>>, 3, 4, <<5>>, 0, <<16>>])], 32)
    assert [{{1, 2}, _}] = blended(program, 513) |> Font.load!() |> Font.curves(0)
    assert {:error, text} = blended(program, 514) |> Font.load()
    assert text =~ "has a table CFF2 that is wrong"
  end

  test "a program that divides until its numbers are too large, and an accent that is too far away" do
    # 1/65536, 63 times.
    far = [4096 | List.duplicate(<<255, 1::32, 12, 12>>, 63)]
    square = [0, 0, <<21>>, 100, 100, -100, <<6, 14>>]
    path = font(["", "", "", ""], %{?a => 1}, outlines: cff([square, far ++ [0, <<21>>, 1, 1, <<5, 14>>], [0, 0, <<21>>] ++ far ++ [0, <<5, 14>>], far ++ [0, 65, 65, <<14>>]], []))
    f = Font.load!(path)
    box = Font.curves(f, 0)
    assert [{{0, 0}, _}] = box
    for g <- 1..3, do: assert Font.curves(f, g) == box
    assert {_, [_], _} = Items.build(text(?a, 40), Items.new(%{reg: path}), 0)
  end

  test "the lists of a CFF table end at their count" do
    f = font([""], %{}, outlines: cff([[1, 2, <<21, 14>>]], [])) |> Font.load!()
    # One range for the glyph 0. Behind it stands one that is no part of the list.
    list = fn first -> %{f.cff | select: <<3, 1::16, first::16, 0, first + 1::16, 0, 9::16>>, programs: {3, 1, <<1, 1, 1, 1>>, ""}} end
    assert Font.Cff.contours(list.(2), 2) == []
    assert_raise FunctionClauseError, fn -> Font.Cff.contours(list.(0), 2) end
    # An accent with a name that no glyph has, and 10 million wrong names behind those of the glyphs.
    f = font(["", ""], %{}, outlines: cff([[1, 2, <<21, 14>>], [0, 0, 65, 66, <<14>>]], [])) |> Font.load!()
    {names, at, 2} = f.cff.names
    f = put_in(f.cff.names, {binary_part(names, 0, at + 1) <> :binary.copy(<<0>>, 20_000_000), at, 2})
    {_, before} = Process.info(self(), :reductions)
    assert Font.curves(f, 1) == Font.curves(f, 0)
    {_, now} = Process.info(self(), :reductions)
    assert now - before < 1_000_000
  end

  test "a small font of a large collection does not keep the whole file" do
    many = Vole.Test.Fonts.collection([File.read!(font([square(100)], %{?a => 0})), Vole.Test.Fonts.tables([{"none", :binary.copy("x", 1_000_000)}])])
    f = Font.load!({:bytes, many})
    assert Enum.max(for {_, t} <- f.tables, do: :binary.referenced_byte_size(t)) < 1000
  end

  test "a wrong name for programs leaves the names of the family" do
    bytes = File.read!(Path.join(__DIR__, "fonts/DejaVuSans.ttf"))
    names = Font.load!({:bytes, bytes}).tables["name"]
    <<head::binary-6, list::binary>> = names
    n = :binary.decode_unsigned(binary_part(names, 2, 2))
    <<list::binary-size(^n)-unit(96), rest::binary>> = list
    # Each record with the number 6 points behind the end of the table.
    list = for <<a::binary-6, id::16, long::16, at::16 <- list>>, into: <<>>, do: <<a::binary, id::16, long::16, if(id == 6, do: 0xFFFF, else: at)::16>>
    wrong = String.replace(bytes, names, head <> list <> rest)
    assert wrong != bytes
    path = Path.join(System.tmp_dir!(), "vole-name-#{System.unique_integer([:positive])}.ttf")
    on_exit(fn -> File.rm(path) end)
    File.write!(path, wrong)
    {:ok, [face]} = Font.faces(path)
    assert face.names == ["DejaVu Sans"]
    assert ExUnit.CaptureLog.capture_log(fn -> assert Font.title(Font.load!(path)) == "DejaVuSans" end) =~ "table name"
  end

  @tag :capture_log
  test "a font with no loca, and a crash that is no lack of memory" do
    assert Font.load({:bytes, File.read!(font([square(100)], %{?a => 0})) |> String.replace("loca", "none")}) == {:error, "the font has no table loca"}
    assert Font.vary(%{name: "the font x", tables: 1}, %{}) == {:error, "the font x stopped the reader, and the log says why"}
  end

  # `cmap` in format 4 with these segments `{first, last, way to the glyph, offset}`.
  defp segments(list) do
    column = fn i -> for s <- list ++ [{0xFFFF, 0xFFFF, 1, 0}], into: <<>>, do: <<elem(s, i)::16>> end
    <<4::16, 0::32, (length(list) + 1) * 2::16, 0::48>> <> column.(1) <> <<0::16>> <> column.(0) <> column.(2) <> column.(3)
  end

  test "segments of cmap that lie over each other, that are empty, or that point outside give the glyphs that HarfBuzz gives" do
    cmap = fn table -> (font(List.duplicate("", 60), %{}, table: table) |> Font.load!()).cmap end
    # The answers of HarfBuzz 15.0.0. It halves the list until it stands on a segment with the character, and that one can be the first or the second.
    assert cmap.(segments([{10, 14, 0, 0}, {13, 16, 20, 0}])) == %{10 => 10, 11 => 11, 12 => 12, 13 => 33, 14 => 34, 15 => 35, 16 => 36}
    assert cmap.(segments([{10, 14, 0, 0}, {13, 16, 20, 0}, {40, 40, 0, 0}, {50, 50, 0, 0}])) == %{10 => 10, 11 => 11, 12 => 12, 13 => 13, 14 => 14, 15 => 35, 16 => 36, 40 => 40, 50 => 50}
    assert cmap.(segments([{12, 13, 0, 0}, {10, 14, 20, 0}])) == %{10 => 30, 11 => 31, 12 => 32, 13 => 33, 14 => 34}
    assert cmap.(segments([{10, 11, 0, 0}, {20, 19, 0, 0}, {30, 31, 5, 2000}, {40, 40, 0, 0}])) == %{10 => 10, 11 => 11, 40 => 40}
  end

  test "an hmtx that is too short, and a cmap in format 6" do
    bytes = font([square(100), square(100), square(100)], %{}, table: <<6::16, 14::16, 0::16, ?a::16, 3::16, 2::16, 0::16, 1::16>>) |> File.read!()
    short = fn size -> :binary.replace(bytes, "hmtx", "none") |> add("hmtx", binary_part(<<700::16, 0::16, 800::16, 0::16>>, 0, size)) end
    assert {:ok, %{advances: {700, 800, 800}, wide: 2, cmap: cmap}} = Font.load({:bytes, short.(8)})
    assert cmap == %{?a => 2, ?c => 1}
    assert Font.load({:bytes, short.(0)}) == {:error, "the font has a table hmtx that is wrong or cut off"}
  end
  # The font with one more table.
  defp add(<<head::32, n::16, _::48, list::binary-size(n)-unit(128), _::binary>> = b, tag, t) do
    _ = head
    tables = for <<name::binary-4, _::32, o::32, l::32 <- list>>, do: {name, binary_part(b, o, l)}
    Vole.Test.Fonts.tables(tables ++ [{tag, t}])
  end

  test "a path as a charlist" do
    path = font([square(100)], %{?a => 0})
    assert Font.load(String.to_charlist(path)) == Font.load(path)
    assert %{fonts: %{reg: %{upm: 1000}}} = Items.new(%{reg: String.to_charlist(path)})
  end

  test "a list of glyphs can start a group with the last glyph of the group before it, as fonts of Noto do, and no group goes back" do
    list = fn groups -> <<0::16, 2::16, length(groups)::16>> <> for({a, z, i} <- groups, into: <<>>, do: <<a::16, z::16, i::16>>) end
    assert Enum.map(Vole.Font.coverage(list.([{55, 55, 0}, {55, 56, 1}, {56, 58, 3}]), 2), &elem(&1, 0)) == [55, 55, 56, 56, 57, 58]
    assert_raise FunctionClauseError, fn -> Vole.Font.coverage(list.([{10, 90, 0}, {10, 80, 81}]), 2) end
  end
end
