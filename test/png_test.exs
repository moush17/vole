Code.require_file("support/setup.ex", __DIR__)

defmodule Vole.PngTest do
  use ExUnit.Case, async: true
  alias Vole.Png
  @images Path.join(__DIR__, "images")

  setup do
    path = Path.join(System.tmp_dir!(), "vole-png-#{System.unique_integer([:positive])}.png")
    on_exit(fn -> File.rm(path) end)
    {:ok, path: path}
  end

  # A file whose row number y has the filter `rem(y, 5)`, by the words of the PNG specification.
  defp file(w, h, kind, n, rows, more \\ []) do
    part = fn name, data -> [<<byte_size(data)::32>>, name, data, <<:erlang.crc32([name, data])::32>>] end
    byte = fn x, y -> if x < 0 or y < 0, do: 0, else: :binary.at(rows, y * w * n + x) end
    packed = for y <- 0..(h - 1), into: <<>> do
      filter = rem(y, 5)
      for x <- 0..(w * n - 1), into: <<filter>> do
        {a, b, c} = {byte.(x - n, y), byte.(x, y - 1), if(x < n, do: 0, else: byte.(x - n, y - 1))}
        from = case filter do 0 -> 0; 1 -> a; 2 -> b; 3 -> div(a + b, 2); 4 -> Enum.min_by([a, b, c], &abs(a + b - c - &1)) end
        <<byte.(x, y) - from>>
      end
    end
    # The data can stand in more than one part.
    <<one::binary-5, two::binary>> = :zlib.compress(packed)
    [<<137, "PNG\r\n", 26, 10>>, part.("IHDR", <<w::32, h::32, 8, kind, 0, 0, 0>>), more |> Enum.map(fn {name, data} -> part.(name, data) end), part.("IDAT", one), part.("IDAT", two), part.("IEND", "")]
  end

  test "each filter and each kind of color", %{path: path} do
    {w, h} = {11, 10}
    for {kind, n, color} <- [{0, 1, fn <<g>> -> <<g, g, g, 255>> end}, {2, 3, &(&1 <> <<255>>)}, {4, 2, fn <<g, a>> -> <<g, g, g, a>> end}, {6, 4, & &1}] do
      rows = :rand.bytes(w * h * n)
      File.write!(path, file(w, h, kind, n, rows))
      assert Png.read(path) == {w, h, for(<<p::binary-size(^n) <- rows>>, into: <<>>, do: color.(p))}
    end
    File.write!(path, file(2, 1, 3, 1, <<1, 0>>, [{"PLTE", <<1, 2, 3, 4, 5, 6>>}, {"tRNS", <<9>>}]))
    assert Png.read(path) == {2, 1, <<4, 5, 6, 255, 1, 2, 3, 9>>}
    pixels = for i <- 1..12, into: <<>>, do: <<i, 0, i, 255>>
    Png.write(path, 4, pixels)
    assert Png.read(path) == {4, 3, pixels}
  end

  test "a wide picture that is read in strips, in more than one piece", %{path: path} do
    {w, h} = {1100, 130}
    rows = :rand.bytes(w * h * 3)
    File.write!(path, file(w, h, 2, 3, rows))
    assert Png.read(path) == {w, h, for(<<p::binary-3 <- rows>>, into: <<>>, do: <<p::binary, 255>>)}
    # One row, wider than a strip can be.
    rows = :rand.bytes(150_000)
    File.write!(path, file(150_000, 1, 0, 1, rows))
    assert Png.read(path) == {150_000, 1, for(<<g <- rows>>, into: <<>>, do: <<g, g, g, 255>>)}
  end

  test "a caller that traps exits gets no messages of the strips" do
    Process.flag(:trap_exit, true)
    assert {2000, 3, _} = Png.read("one", IO.iodata_to_binary(file(2000, 3, 0, 1, :rand.bytes(6000))))
    refute_receive _, 50
  end

  test "a part that a reader must know raises, and the others are left out", %{path: path} do
    File.write!(path, file(2, 1, 0, 1, <<1, 2>>, [{"abCD", "text"}]))
    assert Png.read(path) == {2, 1, <<1, 1, 1, 255, 2, 2, 2, 255>>}
    File.write!(path, file(2, 1, 0, 1, <<1, 2>>, [{"ABCD", "text"}]))
    assert_raise ArgumentError, ~r/is no PNG file, or it is broken/, fn -> Png.read(path) end
  end

  test "the turn of the Exif data, before the picture and behind it, and a broken one", %{path: path} do
    {w, h} = {37, 5}
    rows = for i <- 1..(w * h), into: <<>>, do: <<i>>
    exif = &<<"MM", 0, 42, 8::32, 1::16, 0x0112::16, 3::16, 1::32, &1::16, 0::16>>
    for turn <- 1..8 do
      file = IO.iodata_to_binary(file(w, h, 0, 1, rows, [{"eXIf", exif.(turn)}]))
      File.write!(path, file)
      {w2, h2, pixels} = Png.read(path)
      assert {w2, h2} == if(turn > 4, do: {h, w}, else: {w, h})
      # By the words of Exif: which side of the picture the first row and the first column are.
      want = for y2 <- 0..(h2 - 1), x2 <- 0..(w2 - 1), into: <<>> do
        {x, y} = Enum.at([{x2, y2}, {w - 1 - x2, y2}, {w - 1 - x2, h - 1 - y2}, {x2, h - 1 - y2}, {y2, x2}, {y2, h - 1 - x2}, {w - 1 - y2, h - 1 - x2}, {w - 1 - y2, x2}], turn - 1)
        <<:binary.at(rows, y * w + x)>>
      end
      assert for(<<g, _::24 <- pixels>>, into: <<>>, do: <<g>>) == want
      # The same part behind the picture, and one with a wrong sum.
      [head, <<exif::binary-30, rest::binary>>] = :binary.split(file, <<22::32>>)
      [data, tail] = :binary.split(rest, <<0::32, "IEND">>)
      assert Png.read(path, head <> data <> <<22::32>> <> exif <> <<0::32, "IEND">> <> tail) == {w2, h2, pixels}
      assert {^w, ^h, _} = Png.read(path, head <> <<22::32, binary_part(exif, 0, 26)::binary, 0::32>> <> rest)
    end
  end

  test "of a clear color only the bits count that a number of the file has", %{path: path} do
    File.write!(path, file(2, 1, 0, 1, <<255, 3>>, [{"tRNS", <<255, 255>>}]))
    assert Png.read(path) == {2, 1, <<255, 255, 255, 0, 3, 3, 3, 255>>}
    File.write!(path, file(2, 1, 2, 3, <<5, 6, 7, 5, 6, 8>>, [{"tRNS", <<1, 5, 1, 6, 1, 7>>}]))
    assert Png.read(path) == {2, 1, <<5, 6, 7, 0, 5, 6, 8, 255>>}
  end

  # The files are made from a formula with libpng, and `png.txt` has the SHA-256 of the pixels that libpng reads from them.
  test "each kind and depth, with a clear color and interlaced, is what libpng reads" do
    lines = File.stream!("#{@images}/png.txt") |> Enum.map(&String.split/1)
    assert length(lines) == 52
    for [name, sum] <- lines do
      {33, 21, pixels} = Png.read("#{@images}/#{name}.png")
      assert {name, Base.encode16(:crypto.hash(:sha256, pixels), case: :lower)} == {name, sum}
    end
  end

  test "an interlaced file can be smaller than its steps", %{path: path} do
    # 3 x 2 pixels: only the passes 1, 4, 6 and 7 have some. The filter 0 stands before each of their rows.
    part = fn name, data -> [<<byte_size(data)::32>>, name, data, <<:erlang.crc32([name, data])::32>>] end
    File.write!(path, [<<137, "PNG\r\n", 26, 10>>, part.("IHDR", <<3::32, 2::32, 8, 0, 0, 0, 1>>), part.("IDAT", :zlib.compress(<<0, 1, 0, 3, 0, 2, 0, 4, 5, 6>>)), part.("IEND", "")])
    assert {3, 2, pixels} = Png.read(path)
    assert for(<<g, _, _, 255 <- pixels>>, do: g) == [1, 2, 3, 4, 5, 6]
  end

  test "a file with changed bytes raises or loads, and one that ends too early raises", %{path: path} do
    :rand.seed(:exsss, {1, 2, 3})
    files = Path.wildcard("#{@images}/*.png")
    for i <- 1..300 do
      good = File.read!(Enum.at(files, rem(i, length(files))))
      # Half of them get the right sums for their parts, so the wrong bytes come further into the reader.
      File.write!(path, Vole.TestSetup.changed(good) |> then(&if(rem(i, 2) == 0, do: summed(&1), else: &1)))
      {time, _} = :timer.tc(fn -> try do {_, _, _} = Png.read(path) rescue e in ArgumentError -> assert Exception.message(e) =~ path end end)
      assert time < 5_000_000
    end
    good = File.read!("#{@images}/color-8.png")
    for n <- 0..(byte_size(good) - 9) do
      File.write!(path, binary_part(good, 0, n))
      assert_raise ArgumentError, ~r/is no PNG file, or it is broken/, fn -> Png.read(path) end
    end
  end
  defp summed(<<head::binary-8, parts::binary>>), do: IO.iodata_to_binary([head | sums(parts)])
  defp sums(<<n::32, name::binary-4, data::binary-size(n), _::32, rest::binary>>), do: [<<n::32>>, name, data, <<:erlang.crc32([name, data])::32>> | sums(rest)]
  defp sums(rest), do: [rest]

  test "a broken file raises, also one that holds more than it says", %{path: path} do
    good = IO.iodata_to_binary(file(4, 4, 6, 4, <<0::512>>))
    for bad <- ["", "text", binary_part(good, 0, 60), IO.iodata_to_binary(file(4, 4, 6, 4, <<0::512>>)) |> String.replace(<<4::32, 4::32>>, <<4::32, 3::32>>)] do
      File.write!(path, bad)
      assert_raise ArgumentError, ~r/is no PNG file/, fn -> Png.read(path) end
    end
  end

  test "a file that says it has more than 100 million pixels raises before it takes their memory", %{path: path} do
    good = IO.iodata_to_binary(file(4, 4, 6, 4, <<0::512>>))
    for {w, h, says} <- [{65_535, 65_535, ~r/65535 x 65535 pixels, and Vole reads a PNG file of at most 100000000 pixels/}, {10_000, 10_001, ~r/at most 100000000/}, {10_000, 10_000, ~r/is no PNG file/}] do
      File.write!(path, String.replace(good, <<4::32, 4::32>>, <<w::32, h::32>>))
      assert_raise ArgumentError, says, fn -> Png.read(path) end
    end
  end

  test "a width that does not fit to the pixels raises, and 0 cuts no rows with no end" do
    for width <- [0, -1, 3, nil, 2.0], do: assert_raise(ArgumentError, ~r/^the (width|pixels) of a picture/, fn -> Vole.Png.pack(width, <<0::64>>) end)
    assert_raise ArgumentError, ~r/and not nil$/, fn -> Png.write(Vole.TestSetup.out("wrong.png"), 2, nil) end
  end
end
