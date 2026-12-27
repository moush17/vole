Code.require_file("support/setup.ex", __DIR__)

defmodule Vole.WebpTest do
  use ExUnit.Case, async: true
  import Bitwise
  alias Vole.Webp
  @images Path.join(__DIR__, "images")
  # The files are a picture from a formula, written with libwebp. Beside each file are the pixels that libwebp reads from it.
  @files ~w(lossy lossy-low lossy-high lossy-simple lossy-alpha lossy-alpha-plain lossy-row lossy-column lossless lossless-alpha lossless-2 lossless-4 lossless-16 lossless-40 moves)

  defp file(name), do: File.read!("#{@images}/#{name}.webp")

  test "each kind of file is to the byte what libwebp reads" do
    for name <- @files do
      size = case name do "lossy-row" -> {61, 1}; "lossy-column" -> {1, 45}; _ -> {61, 45} end
      {w, h, pixels} = Webp.read("#{@images}/#{name}.webp")
      assert {name, w, h} == {name, elem(size, 0), elem(size, 1)}
      assert pixels == :zlib.gunzip(File.read!("#{@images}/#{name}.rgba.gz")), name
    end
  end

  test "a file that is no WebP file, or too large, raises and names the path" do
    <<head::binary-26, _::32, rest::binary>> = file("lossy")
    for {bad, says} <- [{"text", ~r/is no WebP file/}, {"", ~r/is no WebP file/}, {"RIFF1234WEBP", ~r/ends too early/}, {<<"RIFF", 12::32, "WEBPVP8L", 5::little-32, 0x2F, 0xFFFFFFF::little-32>>, ~r/16384 x 16384 pixels, and Vole reads a WebP file of at most 100000000 pixels/},
          {<<head::binary, 10_000::little-16, 10_000::little-16, rest::binary>>, ~r/ends too early/}] do
      assert_raise ArgumentError, ~r/^the path .*#{says.source}/, fn -> Webp.read("the path", bad) end
    end
  end

  test "a file that ends too early raises" do
    for name <- ["lossy", "lossy-alpha", "lossless"], good = file(name), n <- 0..(byte_size(good) - 2)//7 do
      assert_raise ArgumentError, fn -> Webp.read(name, binary_part(good, 0, n)) end
    end
    # With a size that fits to the cut, the data itself is too short.
    for name <- ["lossy", "lossless"], <<head::binary-16, n::little-32, data::binary>> = file(name), cut <- [4, 20, 100] do
      assert_raise ArgumentError, ~r/ends too early/, fn -> Webp.read(name, <<head::binary, n - cut::little-32, binary_part(data, 0, n - cut)::binary>>) end
    end
  end

  # A lossless file from `{number, count of bits}`, each from its lowest bit up.
  defp lossless(w, h, bits) do
    bits = for({v, n} <- [{0x2F, 8}, {w - 1, 14}, {h - 1, 14}, {0, 4} | List.flatten(bits)], i <- 0..(n - 1), do: v >>> i &&& 1) |> Enum.chunk_every(8, 8, List.duplicate(0, 8))
    data = for eight <- bits, into: <<>>, do: <<eight |> Enum.with_index() |> Enum.sum_by(fn {bit, i} -> bit <<< i end)>>
    <<"RIFF", 0::32, "WEBPVP8L", byte_size(data)::little-32, data::binary, 0>>
  end
  # A code with one symbol under 256. A pixel of such codes needs no bits.
  defp only(symbol), do: [{1, 1}, {0, 1}, {1, 1}, {symbol, 8}]

  test "a group of codes that no tile names is read and not kept" do
    # No change, no cache of colors, tiles of 4 x 4 whose picture has one pixel with the number 16,383. The last group has the green 7.
    head = [{0, 1}, {0, 1}, {1, 1}, {0, 3}, {0, 1}, only(255), only(63), only(0), only(0), only(0)]
    groups = for i <- 0..16_383, do: [only(if(i == 16_383, do: 7, else: 9)), only(1), only(2), only(3), only(0)]
    assert Webp.read("one", lossless(1, 1, [head, groups])) == {1, 1, <<1, 7, 2, 3>>}
    assert_raise ArgumentError, ~r/^one is a broken WebP file/, fn -> Webp.read("one", lossless(1, 1, [head, tl(groups)])) end
    head = List.replace_at(head, 6, only(64))
    assert_raise ArgumentError, ~r/^one is a WebP file with 16640 groups of codes, and Vole reads at most 16384/, fn -> Webp.read("one", lossless(1, 1, [head, groups])) end
  end

  test "the turn of the Exif data, which stand behind the picture" do
    tiff = <<"II", 42, 0, 8::little-32, 1::little-16, 0x0112::little-16, 3::little-16, 1::little-32, 6::little-16, 0::16>>
    for name <- ["lossy", "moves"], good = file(name), {61, 45, pixels} = Webp.read(name, good), data <- [tiff, "Exif\0\0" <> tiff] do
      # Another part with an odd size stands between them.
      all = good <> <<"XMP ", 3::little-32, 1, 2, 3, 0, "EXIF", byte_size(data)::little-32, data::binary>>
      {45, 61, turned} = Webp.read(name, all)
      # The first column from below is the first row.
      assert binary_part(turned, 0, 45 * 4) == for(y <- 44..0//-1, into: <<>>, do: binary_part(pixels, y * 61 * 4, 4))
      # A cut behind the picture takes the turn, and the picture stays.
      assert Webp.read(name, binary_part(all, 0, byte_size(all) - 1)) == {61, 45, pixels}
    end
  end

  test "more than 4,096 groups that the picture uses raise" do
    # All 256 symbols have 8 bits, and the lengths need none. Such a code is written from its highest bit down.
    all = [{0, 1}, {8, 4}, List.duplicate({0, 3}, 11), {1, 3}, {1, 1}, {3, 3}, {254, 8}]
    down = fn v -> for(i <- 7..0//-1, do: {v >>> i &&& 1, 1}) end
    tiles = for i <- 0..(65 * 65 - 1), do: [down.(i &&& 255), down.(i >>> 8)]
    assert_raise ArgumentError, ~r/^many is a WebP file with 4225 groups of codes, and Vole reads at most 4096/, fn ->
      Webp.read("many", lossless(260, 260, [{0, 1}, {0, 1}, {1, 1}, {0, 3}, {0, 1}, all, all, only(0), only(0), only(0), tiles]))
    end
  end

  test "a file with changed bytes raises or loads, and leaves nothing behind" do
    :rand.seed(:exsss, {1, 2, 3})
    for i <- 1..300 do
      bad = Vole.TestSetup.changed(file(Enum.at(@files, rem(i, length(@files)))))
      {time, _} = :timer.tc(fn -> try do {w, h, p} = Webp.read("bad", bad); assert byte_size(p) == w * h * 4 rescue e in ArgumentError -> assert "bad " <> _ = Exception.message(e) end end)
      assert time < 5_000_000
    end
    assert Process.info(self(), [:message_queue_len, :monitors]) == [message_queue_len: 0, monitors: []]
  end
end
