defmodule Vole.ProfileTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog
  alias Vole.{Jpeg, Png, Profile, Webp}
  @images Path.join(__DIR__, "images")

  # The files are from a formula. Beside each file are the colors that littlecms gives for it (relative colorimetric, without its short way).
  test "Display P3 and Adobe RGB become sRGB, within one step of littlecms" do
    for name <- ["p3", "adobe"] do
      {30, 35, pixels} = Png.read("#{@images}/profile-#{name}.png")
      {30, 35, plain} = Png.read("#{@images}/profile-#{name}.png", nil, profile: false)
      right = :zlib.gunzip(File.read!("#{@images}/profile-#{name}.rgb.gz"))
      assert far(pixels, right) <= 1
      assert far(plain, right) > 50
      assert {30, 35, ^plain} = Vole.Card.load({:file, "#{@images}/profile-#{name}.png"}, :rgba8, false, false)
    end
  end
  test "gray files with a curve, and a palette with alpha, become sRGB, within one step of littlecms" do
    for name <- ["gray", "gray-lab", "palette"] do
      {30, 35, pixels} = Png.read("#{@images}/profile-#{name}.png")
      {30, 35, plain} = Png.read("#{@images}/profile-#{name}.png", nil, profile: false)
      right = :zlib.gunzip(File.read!("#{@images}/profile-#{name}.rgb.gz"))
      assert far(pixels, right) <= 1
      assert far(plain, right) > 5
      alphas = for <<_::24, a <- pixels>>, do: a
      assert alphas == for(<<_::24, a <- plain>>, do: a)
      assert length(Enum.uniq(alphas)) == if(name == "palette", do: 16, else: 1)
    end
  end
  defp far(pixels, right), do: Enum.zip_with(for(<<rgb::binary-3, _ <- pixels>>, <<v <- rgb>>, do: v), :binary.bin_to_list(right), &abs(&1 - &2)) |> Enum.max()

  # The profile of a PNG file.
  defp icc(name) do
    png = File.read!("#{@images}/profile-#{name}.png")
    {at, 4} = :binary.match(png, "iCCP")
    <<_::binary-size(^at - 4), n::32, "iCCP", data::binary-size(n), _::binary>> = png
    [_, <<0, data::binary>>] = :binary.split(data, <<0>>)
    :zlib.uncompress(data)
  end

  test "a JPEG file has its profile in parts, and a WebP file before its picture" do
    icc = icc("p3")
    <<one::binary-100, two::binary>> = icc
    part = fn i, data -> <<255, 0xE2, byte_size(data) + 16::16, "ICC_PROFILE", 0, i, 2, data::binary>> end
    <<start::binary-2, rest::binary>> = File.read!("#{@images}/444.jpg")
    {w, h, plain} = Jpeg.read("one", start <> rest)
    want = Profile.srgb(plain, icc, false, "one")
    assert want != plain
    # The parts can come in any order.
    file = IO.iodata_to_binary([start, part.(2, two), part.(1, one), rest])
    assert Jpeg.read("one", file) == {w, h, want}
    assert Jpeg.read("one", file, profile: false) == {w, h, plain}
    assert capture_log(fn -> assert Jpeg.read("one", IO.iodata_to_binary([start, part.(2, two), rest])) == {w, h, plain} end) =~ "one has a color profile that Vole does not use (it is broken)"

    <<head::binary-12, rest::binary>> = File.read!("#{@images}/lossless.webp")
    {w, h, plain} = Webp.read("two", head <> rest)
    file = <<head::binary, "VP8X", 10::little-32, 0::32, w - 1::little-24, h - 1::little-24, "ICCP", byte_size(icc)::little-32, icc::binary, rest::binary>>
    assert Webp.read("two", file) == {w, h, Profile.srgb(plain, icc, false, "two")}
    assert Webp.read("two", file, profile: false) == {w, h, plain}
  end

  test "a gray JPEG file with a profile for color takes it, because its pixels have three equal numbers" do
    icc = icc("adobe")
    <<start::binary-2, rest::binary>> = File.read!("#{@images}/gray.jpg")
    {w, h, plain} = Jpeg.read("one", start <> rest)
    want = Profile.srgb(plain, icc, false, "one")
    assert want != plain
    refute capture_log(fn -> assert Jpeg.read("one", <<start::binary, 255, 0xE2, byte_size(icc) + 16::16, "ICC_PROFILE", 0, 1, 1, icc::binary, rest::binary>>) == {w, h, want} end) =~ "color profile"
  end

  test "a profile with a wrong sum, and one that is too large, are broken" do
    {:ok, png} = File.read("#{@images}/profile-p3.png")
    {at, 4} = :binary.match(png, "iCCP")
    <<head::binary-size(^at - 4), n::32, "iCCP", data::binary-size(n), sum::32, rest::binary>> = png
    {30, 35, plain} = Png.read("one", png, profile: false)
    large = "x" <> <<0, 0>> <> :zlib.compress(icc("p3") <> <<0::40_000_000>>)
    for {data, sum} <- [{data, sum + 1}, {large, :erlang.crc32(["iCCP", large])}] do
      log = capture_log(fn -> assert Png.read("one", <<head::binary, byte_size(data)::32, "iCCP", data::binary, sum::32, rest::binary>>) == {30, 35, plain} end)
      assert log =~ "one has a color profile that Vole does not use (it is broken)"
    end
  end

  test "two equal rows of the matrix are two colors" do
    # These lights give the same red and green, to the last bit.
    xyz = fn x, y, z -> <<"XYZ ", 0::32, x::32, y::32, z::32>> end
    parts = [{"rXYZ", xyz.(29_800, 33_906, 5278)}, {"gXYZ", xyz.(14_900, 16_953, 2639)}, {"bXYZ", xyz.(0, 0, 0)}] ++ for(name <- ["rTRC", "gTRC", "bTRC"], do: {name, <<"curv", 0::64>>})
    {list, _} = Enum.map_reduce(parts, 132 + 12 * length(parts), fn {name, data}, at -> {<<name::binary, at::32, byte_size(data)::32>>, at + byte_size(data)} end)
    icc = IO.iodata_to_binary([<<0::128, "RGB XYZ ", 0::96, "acsp", 0::704, length(parts)::32>>, list, Enum.map(parts, &elem(&1, 1))])
    <<r, g, _, 255>> = Profile.srgb(<<200, 100, 50, 255>>, icc, false, "a.png")
    assert r == g and r > 100
  end

  test "a profile that Vole cannot use leaves the pixels and writes one line" do
    icc = icc("p3")
    pixels = :rand.bytes(400)
    for {bad, gray, says} <- [{"text", false, "it is broken"}, {icc, true, "for other pixels"}, {binary_part(icc, 0, 200), false, "no matrix and no curves"}, {String.replace(icc, "rTRC", "A2B0"), false, "no matrix and no curves"}, {String.replace(icc, "para", "sf32"), false, "a curve is wrong"}] do
      log = capture_log(fn -> assert Profile.srgb(pixels, bad, gray, "a.png") == pixels end)
      assert log =~ "a.png has a color profile that Vole does not use" and log =~ says
      assert length(String.split(log, "a.png")) == 2
    end
    # Any other bytes give pixels too.
    capture_log(fn -> for(i <- 0..(byte_size(icc) - 1), v <- [0, 127, 255], do: assert(byte_size(Profile.srgb(pixels, binary_part(icc, 0, i) <> <<v>> <> binary_part(icc, i + 1, byte_size(icc) - i - 1), false, "a.png")) == 400)) end)
  end
end
