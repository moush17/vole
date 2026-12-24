# Wrong fonts, and an image of the letters that gets full. Each test makes its font by itself.
defmodule Vole.FontTest do
  use ExUnit.Case
  alias Vole.{Font, Items}

  # A font file with these glyphs. `letters` is a map from a character to the number of its glyph.
  defp font(glyphs, letters, opts \\ []) do
    {offsets, size} = Enum.map_reduce(glyphs, 0, &{&2, &2 + byte_size(&1)})
    n = length(glyphs)
    segments = Enum.sort(letters) ++ [{0xFFFF, 0}]
    column = fn f -> for s <- segments, into: <<>>, do: <<f.(s)::16>> end
    count = length(segments) * 2
    table = <<4::16, 0::32, count::16, 0::48>> <> column.(&elem(&1, 0)) <> <<0::16>> <> column.(&elem(&1, 0)) <> column.(fn {c, g} -> g - c end) <> column.(fn _ -> 0 end)
    tables = [
      {"head", <<0::144, Keyword.get(opts, :upm, 1000)::16, 0::240, 1::16, 0::16>>}, {"hhea", <<0::272, n::16>>}, {"hmtx", for(_ <- glyphs, into: <<>>, do: <<1000::16, 0::16>>)},
      {"loca", for(o <- offsets ++ [size], into: <<>>, do: <<o::32>>)}, {"glyf", Enum.join(glyphs)}, {"cmap", <<0::16, 1::16, Keyword.get(opts, :system, 3)::16, 1::16, 12::32>> <> table}]
    {directory, _} = Enum.map_reduce(tables, 12 + 16 * length(tables), fn {tag, t}, at -> {<<tag::binary, 0::32, at::32, byte_size(t)::32>>, at + byte_size(t)} end)
    path = Path.join(System.tmp_dir!(), "vole-font-#{System.unique_integer([:positive])}.ttf")
    File.write!(path, [<<0x10000::32, length(tables)::16, 0::48>>, directory, for({_, t} <- tables, do: t)])
    on_exit(fn -> File.rm(path) end)
    path
  end
  # A square that stands on the line. The numbers after the points: each one says how far the next point is.
  defp square(side), do: <<1::16, 0::64, 3::16, 0::16, 1, 1, 1, 1>> <> for(d <- [0, 0, side, 0, 0, side, 0, -side], into: <<>>, do: <<d::16-signed>>)
  # A glyph made of others. 32 says that one more part comes.
  defp made_of(parts), do: <<-1::16-signed, 0::64>> <> for({g, i} <- Enum.with_index(parts, 1), into: <<>>, do: <<if(i < length(parts), do: 32, else: 0)::16, g::16, 10::8, 0::8>>)
  defp text(char, size), do: [{:text, 0, 0, size, "000000", <<char::utf8>>, []}]

  test "a full image raises, the state stays good, and an empty one takes the letter" do
    st = Items.new(%{reg: font([square(1000)], %{?a => 0})})
    # Each size is another letter of about 500 x 500 pixels.
    fill = fn fill, st, n ->
      case (try do Items.build(text(?a, 500 - n / 10), st, 0) rescue e -> e end) do
        {_, [_], st} -> fill.(fill, st, n + 1)
        e -> {e, st, n}
      end
    end
    {e, full, n} = fill.(fill, st, 0)
    assert n == 16 and Items.full?(e)
    assert {_, [], ^full} = Items.build(text(?a, 500.0), full, 0)
    assert {_, [{1, 1, _, _, _}], again} = Items.build(text(?a, 500 - n / 10), Items.empty(full), 0)
    assert map_size(again.letters) == 1
    refute Items.full?(catch_error(Items.build([:sheet], full, 0)))
  end

  test "a glyph that is a part of itself, and one with too many parts" do
    two = font([square(100), made_of([0, 0])], %{?a => 1}) |> Font.load()
    assert [[{10, 0} | _], [{10, 0} | _]] = Font.outline(two, 1)
    itself = font([square(100), made_of([1])], %{?a => 1}) |> Font.load()
    assert_raise ArgumentError, ~r/part of itself/, fn -> Font.outline(itself, 1) end
    # Each glyph has the one before it two times: 4095 parts on 12 levels.
    many = font([square(100) | for(g <- 0..11, do: made_of([g, g]))], %{?a => 12}) |> Font.load()
    assert_raise ArgumentError, ~r/too many parts/, fn -> Font.outline(many, 12) end
  end

  test "a letter that is larger than the image raises before its pixels are made" do
    st = Items.new(%{reg: font([square(1000)], %{?a => 0}, upm: 100)})
    assert {_, [_], _} = Items.build(text(?a, 200), st, 0)
    e = assert_raise ArgumentError, ~r/"a" of the font :reg is too large at the size 1000/, fn -> Items.build(text(?a, 1000), st, 0) end
    refute Items.full?(e)
  end

  test "a glyph with bytes and no contour is empty" do
    assert font([square(100), <<0::80, 0::16>>], %{?a => 1}) |> Font.load() |> Font.outline(1) == []
  end

  test "a font without the table of Windows says which file it is" do
    path = font([square(100)], %{?a => 0}, system: 1)
    e = assert_raise ArgumentError, fn -> Items.new(%{reg: path}) end
    assert e.message == "the font #{path} has no Unicode table for Windows (cmap 3, 1 in format 4)"
  end
end
