Code.require_file("support/setup.ex", __DIR__)

defmodule Vole.JpegTest do
  use ExUnit.Case, async: true
  alias Vole.Jpeg
  @images Path.join(__DIR__, "images")
  # The files are a picture from a formula, written with libjpeg. Beside each file are the pixels that libjpeg reads from it, before the turn.
  @files ~w(444 422 420 440 411 gray rgb restart apart-turn-3 progressive progressive-restart progressive-turn-6)

  setup do
    path = Path.join(System.tmp_dir!(), "vole-jpeg-#{System.unique_integer([:positive])}.jpg")
    on_exit(fn -> File.rm(path) end)
    {:ok, path: path}
  end

  defp file(name), do: File.read!("#{@images}/#{name}.jpg")
  defp pixels(name), do: for(<<p::binary-3 <- :zlib.gunzip(File.read!("#{@images}/#{name}.rgb.gz"))>>, do: p)

  # Where the pixel `{x, y}` of a file with w x h pixels shows, by the words of Exif: which side of the picture the first row and the first column are.
  defp place(1, x, y, _, _), do: {x, y}
  defp place(2, x, y, w, _), do: {w - 1 - x, y}
  defp place(3, x, y, w, h), do: {w - 1 - x, h - 1 - y}
  defp place(4, x, y, _, h), do: {x, h - 1 - y}
  defp place(5, x, y, _, _), do: {y, x}
  defp place(6, x, y, _, h), do: {h - 1 - y, x}
  defp place(7, x, y, w, h), do: {h - 1 - y, w - 1 - x}
  defp place(8, x, y, w, _), do: {y, w - 1 - x}

  defp most({w, h, got}, name, turn) do
    {across, down} = if(turn > 4, do: {h, w}, else: {w, h})
    want = pixels(name)
    assert {byte_size(got), length(want)} == {w * h * 4, w * h}
    for {<<r, g, b>>, i} <- Enum.with_index(want), reduce: 0 do
      most ->
        {x, y} = place(turn, rem(i, across), div(i, across), across, down)
        <<r2, g2, b2, 255>> = binary_part(got, (y * w + x) * 4, 4)
        Enum.max([most, abs(r - r2), abs(g - g2), abs(b - b2)])
    end
  end

  test "each sampling and each kind of file is what libjpeg reads" do
    for name <- @files do
      turn = case String.split(name, "turn-") do [_, turn] -> String.to_integer(turn); _ -> 1 end
      most = name |> then(&Jpeg.read("#{@images}/#{&1}.jpg")) |> most(name, turn)
      assert most <= 3, "#{name} differs by #{most}"
    end
  end

  test "the eight turns of Exif, with both orders of bytes" do
    [head, tail] = String.split(file("progressive-turn-6"), <<"MM", 0, 42, 0, 0, 0, 8, 0, 2>>)
    # Two tags with 12 bytes each, and the second one is the turn.
    <<_::binary-24, tail::binary>> = tail
    for turn <- 1..8 do
      big = <<"MM", 0, 42, 8::32, 2::16, 0x0100::16, 4::16, 1::32, 9::32, 0x0112::16, 3::16, 1::32, turn::16, 0::16>>
      little = <<"II", 42, 0, 8::little-32, 2::little-16, 0x0100::little-16, 4::little-16, 1::little-32, 9::little-32, 0x0112::little-16, 3::little-16, 1::little-32, turn::little-16, 0::16>>
      for tiff <- [big, little] do
        {w, h, _} = read = Jpeg.read("turn", head <> tiff <> tail)
        assert {w, h} == if(turn > 4, do: {45, 61}, else: {61, 45})
        assert most(read, "progressive-turn-6", turn) <= 3
      end
    end
  end

  test "a second part of Exif keeps the turn" do
    [head | rest] = String.split(file("progressive-turn-6"), <<255, 0xDB>>)
    more = <<255, 0xE1, 12::16, "Exif", 0, 0, "more">>
    assert most(Jpeg.read("two", Enum.join([head <> more | rest], <<255, 0xDB>>)), "progressive-turn-6", 6) <= 3
  end

  # A gray file with one row of blocks. `scans` are `{limits, bits}`, and all numbers of the table are `q`. The codes are given as counts and symbols, as in the file.
  defp small(mark, blocks, q, dc, ac, scans) do
    part = fn m, data -> <<255, m, byte_size(data) + 2::16, data::binary>> end
    data = fn bits ->
      bytes = <<bits::bitstring, -1::size(rem(8 - rem(bit_size(bits), 8), 8))>>
      String.replace(bytes, <<255>>, <<255, 0>>)
    end
    scans = for {limits, bits} <- scans, into: <<>>, do: part.(0xDA, <<1, 1, 0, limits::binary>>) <> data.(bits)
    <<255, 0xD8>> <> part.(0xDB, <<0, :binary.copy(<<q>>, 64)::binary>>) <> part.(mark, <<8, 8::16, blocks * 8::16, 1, 1, 0x11, 0>>) <> part.(0xC4, <<0, dc::binary>>) <> part.(0xC4, <<0x10, ac::binary>>) <> scans <> <<255, 0xD9>>
  end

  test "a first number can take 27 bits" do
    # The codes: 00 for no step, 0100000000000000 for a step with 11 bits, and 0000 for the end of a block. The second block begins with 26 bits left, and the third one goes back to one step over the first one.
    {dc, ac} = {<<0, 1, 0::104, 1, 0, 11>>, <<0, 0, 0, 1, 0::96, 0>>}
    bits = <<0::2, 0::4, 0x4000::16, 1025::11, 0::4, 0x4000::16, 1023::11, 0::4>>
    {24, 8, pixels} = Jpeg.read("long", small(0xC0, 3, 8, dc, ac, [{<<0, 63, 0>>, bits}]))
    assert for(<<g, _::24, _::binary-28 <- binary_part(pixels, 0, 96)>>, do: g) == [128, 255, 129]
  end

  test "a scan can have the parts of the color in another order than the frame" do
    part = fn m, data -> <<255, m, byte_size(data) + 2::16, data::binary>> end
    # Y has 2 x 2 blocks in each group, and the scan has Cb first. The codes: 0 for no step, and 10 for a step with 1 bit. The first step is that of Cb, so all blocks have its 80.
    for w <- [24, 16] do
      file = <<255, 0xD8>> <> part.(0xDB, <<0, :binary.copy(<<80>>, 64)::binary>>) <> part.(0xC0, <<8, 16::16, w::16, 3, 1, 0x22, 0, 2, 0x11, 0, 3, 0x11, 0>>) <> part.(0xC4, <<0, 1, 1, 0::112, 0, 1>>) <> part.(0xC4, <<0x10, 1, 0::120, 0>>) <>
        part.(0xDA, <<3, 2, 0, 1, 0, 3, 0, 0, 63, 0>>) <> <<0b10100000, 0::20, 0xF::4, 255, 0xD9>>
      # In the fault that this test found the reader did not end.
      task = Task.async(fn -> try do Jpeg.read("order", file) catch _, why -> why end end)
      assert {:ok, {^w, 16, pixels}} = Task.yield(task, 10_000) || Task.shutdown(task, :brutal_kill)
      assert pixels == :binary.copy(<<128, 125, 146, 255>>, w * 16)
    end
  end

  test "a caller that traps exits gets no messages" do
    Process.flag(:trap_exit, true)
    assert {61, 45, _} = Jpeg.read("one", file("progressive"))
    assert_raise ArgumentError, fn -> Jpeg.read("one", binary_part(file("progressive"), 0, byte_size(file("progressive")) - 50) <> <<255, 0xD9>>) end
    refute_receive _, 50
  end

  test "a progressive file with a 0 in its table, or a number behind the end of a block, raises" do
    # The codes: 0 for no step, 0000 for 15 zeros and a new number, and 0001 for the end of a block.
    make = fn q, bits -> small(0xC2, 1, q, <<1, 0::120, 0>>, <<0, 0, 0, 2, 0::96, 0xF1, 0>>, [{<<0, 0, 0>>, <<0::1>>}, {<<1, 63, 1>>, <<1::4>>}, {<<1, 63, 0x10>>, bits}]) end
    three = <<1::5, 1::5, 1::5>>
    assert {8, 8, _} = Jpeg.read("good", make.(1, <<three::bitstring, 1::4>>))
    assert_raise ArgumentError, ~r/more than 64 numbers/, fn -> Jpeg.read("bad", make.(1, <<three::bitstring, 1::5>>)) end
    assert_raise ArgumentError, ~r/its table of numbers has a 0/, fn -> Jpeg.read("bad", make.(0, <<three::bitstring, 1::4>>)) end
  end

  test "what Vole does not read raises with its name", %{path: path} do
    good = file("420")
    # The frame of the file: its mark, its length, and then the bits, the height and the width.
    frame = <<255, 0xC0, 0, 17, 8, 45::16, 61::16>>
    assert good =~ frame
    for {bad, says} <- [
          {file("cmyk"), ~r/four colors \(CMYK\)/}, {file("arithmetic"), ~r/arithmetic coding/},
          {String.replace(good, frame, <<255, 0xC1, 0, 17, 12, 45::16, 61::16>>), ~r/12 bits for each number/},
          {String.replace(good, frame, <<255, 0xC3, 0, 17, 8, 45::16, 61::16>>), ~r/lossless/},
          {String.replace(good, frame, <<255, 0xC0, 0, 17, 8, 65_535::16, 65_535::16>>), ~r/65535 x 65535 pixels, and Vole reads a JPEG file of at most 100000000 pixels/},
          {String.replace(good, frame, <<255, 0xC0, 0, 17, 8, 10_000::16, 10_000::16>>), ~r/ends too early/},
          {"text", ~r/is no JPEG file/}, {"", ~r/is no JPEG file/}] do
      File.write!(path, bad)
      assert_raise ArgumentError, ~r/#{Regex.escape(path)}.*#{says.source}/, fn -> Jpeg.read(path) end
    end
  end

  test "a progressive file with very many scans raises" do
    good = file("progressive")
    # The scan with one more bit for the first number of each block fits behind itself again and again.
    [first, next | _] = :binary.matches(good, [<<255, 0xDA>>, <<255, 0xC4>>]) |> Enum.map(&elem(&1, 0)) |> Enum.drop_while(&(not match?(<<_::binary-size(^&1), 255, 0xDA, 12::16, 3, _::48, 0, 0, 0x10, _::binary>>, good)))
    scans = &(binary_part(good, 0, first) <> :binary.copy(binary_part(good, first, next - first), &1) <> <<255, 0xD9>>)
    assert {61, 45, _} = Jpeg.read("many", scans.(10))
    assert_raise ArgumentError, ~r/more than 64 scans/, fn -> Jpeg.read("many", scans.(65)) end
  end

  test "a file that ends too early raises" do
    for name <- ["420", "progressive", "restart"], good = file(name), n <- 0..(byte_size(good) - 1)//7 do
      assert_raise ArgumentError, fn -> Jpeg.read(name, binary_part(good, 0, n)) end
      # With the mark of the end behind the cut, the data itself is too short.
      if n > byte_size(good) - 200, do: assert_raise(ArgumentError, ~r/broken/, fn -> Jpeg.read(name, binary_part(good, 0, n - 4) <> <<255, 0xD9>>) end)
    end
  end

  test "a file with changed bytes raises or loads" do
    :rand.seed(:exsss, {1, 2, 3})
    for i <- 1..300 do
      bad = Vole.TestSetup.changed(file(Enum.at(@files, rem(i, length(@files)))))
      {time, _} = :timer.tc(fn -> try do {w, h, p} = Jpeg.read("bad", bad); assert byte_size(p) == w * h * 4 rescue e in ArgumentError -> assert "bad " <> _ = Exception.message(e) end end)
      assert time < 5_000_000
    end
  end
end
