# The color pictures of a font. The two parts of Noto Color Emoji are real, and the other tables are made here for the outlines of DejaVu Sans. This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)

defmodule EmojiTest do
  use ExUnit.Case
  import ExUnit.CaptureLog
  alias Vole.{Font, Png}
  alias Vole.Font.Color

  @skip Vole.TestSetup.skip()
  @fonts Path.join(__DIR__, "fonts")
  # A full block: it goes from x = -0.005 to 0.77 and from y = -0.24 to 0.77 of the size.
  @block 0x2588
  @red 0
  @green 1
  @blue 2
  @half 3
  @text 0xFFFF

  setup do
    Vole.TestSetup.no_demo()
    {:ok, _} = start_supervised(%{id: S, start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: EmojiTest.S]]}, type: :supervisor})
    if !@skip, do: {:ok, _} = Vole.open(supervisor: EmojiTest.S, window: false, size: {200, 200}, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{})
    :ok
  end

  defp font(name), do: Font.load!(Path.join(@fonts, name))
  defp quiet(work) do
    log = capture_log(fn -> work.(); Vole.Card.stats() end)
    refute log =~ "Vulkan's test layer", log
  end
  defp pixel(bytes, w, {x, y}), do: with(<<b, g, r, a>> <- binary_part(bytes, (y * w + x) * 4, 4), do: {r, g, b, a})
  defp near(a, b, most \\ 2), do: assert(Enum.zip_with(Tuple.to_list(a), Tuple.to_list(b), &abs(&1 - &2)) |> Enum.max() <= most, "#{inspect(a)} is not #{inspect(b)}")

  # ---- Tables made by hand. Each paint has its children behind it, so its offsets count from its own start.

  defp solid(color, alpha \\ 1), do: <<2, color::16, round(alpha * 16384)::16>>
  defp glyph(paint, g), do: <<10, 6::24, g::16, paint::binary>>
  defp mix(source, mode, below), do: <<32, 8::24, mode, 8 + byte_size(source)::24, source::binary, below::binary>>
  defp moved(paint, format, numbers), do: <<format, 4 + 2 * length(numbers)::24, for(n <- numbers, into: <<>>, do: <<n::16>>)::binary, paint::binary>>
  defp gradient(format, numbers, extend, stops) do
    <<format, 4 + 2 * length(numbers)::24, for(n <- numbers, into: <<>>, do: <<n::16>>)::binary, extend, length(stops)::16, for({t, color} <- stops, into: <<>>, do: <<round(t * 16384)::16, color::16, 16384::16>>)::binary>>
  end
  # The font with one picture, for the glyph of the block. `layers` are paints for `PaintColrLayers`.
  defp painted(font, paint, layers \\ [], clip \\ nil) do
    list = <<1::32, block(font)::16, 10::32, paint::binary>>
    {starts, _} = Enum.map_reduce(layers, 4 + 4 * length(layers), &{&2, &2 + byte_size(&1)})
    layered = <<length(layers)::32, for(o <- starts, into: <<>>, do: <<o::32>>)::binary, IO.iodata_to_binary(layers)::binary>>
    clips = with({l, t, r, b} <- clip, do: <<1, 1::32, block(font)::16, block(font)::16, 12::24, 1, l::16, t::16, r::16, b::16>>) || <<>>
    at = 34 + byte_size(list)
    with_tables(font, <<1::16, 0::80, 0::16, 34::32, at::32, if(clip, do: at + byte_size(layered), else: 0)::32, 0::64, list::binary, layered::binary, clips::binary>>)
  end
  defp with_tables(font, colr) do
    colors = <<0, 0, 255, 255, 0, 255, 0, 255, 255, 0, 0, 255, 0, 0, 255, 128>>
    %{font | tables: Map.merge(font.tables, %{"COLR" => colr, "CPAL" => <<0::16, 4::16, 1::16, 4::16, 14::32, 0::16, colors::binary>>})}
  end
  defp block(font), do: Font.gid(font, @block)
  # The picture at 100 pixels, with the line at y = 100. The block goes from 0 to 76 and from 23 to 124 there.
  defp draw(font, color \\ "000000") do
    {:items, _, items} = Color.read(font, block(font), 100, color)
    Vole.picture([{:group, [at: {0, 100}], items}], {200, 200})
  end
  # Units of the font for pixels of this picture.
  defp u(pixels), do: round(pixels * 2048 / 100)

  test "a font with no color, and a glyph with none" do
    font = font("DejaVuSans.ttf")
    refute Color.color?(font, block(font))
    assert Color.read(font, block(font), 40, "000000") == nil
    for name <- ["NotoColorEmoji-pictures.ttf", "NotoColorEmoji-paints.ttf"] do
      font = font(name)
      assert Color.color?(font, Font.gid(font, 0x1F600))
      for g <- [0, 60_000], do: assert({Color.color?(font, g), Color.read(font, g, 40, "000000")} == {false, nil})
    end
  end

  @tag skip: @skip
  test "CBDT and sbix: the pixels of the PNG, and its place" do
    font = font("NotoColorEmoji-pictures.ttf")
    <<_::binary-4, png::binary>> = data = font.tables["CBDT"]
    [{at, _} | _] = :binary.matches(data, <<137, "PNG">>)
    png = binary_part(png, at - 4, byte_size(data) - at)
    {136, 128, pixels} = Png.read("the emoji", png)
    {:image, box, {136, 128, ours} = image} = Color.read(font, Font.gid(font, 0x1F600), 109, "000000")
    assert ours == Png.multiply(pixels)
    assert box == {0.0, -101.0, 136.0, 27.0}
    assert {:image, {l, t, r, b}, _} = Color.read(font, Font.gid(font, 0x1F600), 218, "000000")
    assert {l, t, r, b} == {0.0, -202.0, 272.0, 54.0}
    quiet(fn ->
      drawn = Vole.picture([{:image, 0, 0, 136, 128, Vole.Card.image(image), []}], {136, 128})
      assert for(<<b, g, r, a <- drawn>>, into: <<>>, do: <<r, g, b, a>>) == ours
    end)

    # Two sizes. Glyph 1 has the picture in both, 2 is the same as 1, and 3 has it only in the small one.
    font = font("DejaVuSans.ttf")
    small = Png.pack(1, <<9, 8, 7, 255>>)
    strike = fn ppem, parts ->
      {starts, stop} = Enum.map_reduce(parts, 4 + 4 * (font.glyphs + 1), &{&2, &2 + byte_size(&1)})
      <<ppem::16, 72::16, for(o <- starts, into: <<>>, do: <<o::32>>)::binary, for(_ <- length(parts)..font.glyphs, into: <<>>, do: <<stop::32>>)::binary, IO.iodata_to_binary(parts)::binary>>
    end
    [one, two] = [strike.(20, [<<>>, <<3::16, -2::16, "png ", small::binary>>, <<0::32, "dupe", 1::16>>, <<0::32, "png ", small::binary>>]), strike.(40, [<<>>, <<0::32, "png ", png::binary>>])]
    font = %{font | tables: Map.put(font.tables, "sbix", <<1::16, 1::16, 2::32, 16::32, 16 + byte_size(one)::32, one::binary, two::binary>>)}
    assert Color.read(font, 1, 10, "000000") == {:image, {1.5, 0.5, 2.0, 1.0}, {1, 1, <<9, 8, 7, 255>>}}
    assert Color.read(font, 2, 20, "000000") == {:image, {3.0, 1.0, 4.0, 2.0}, {1, 1, <<9, 8, 7, 255>>}}
    assert {:image, _, {136, 128, _}} = Color.read(font, 1, 21, "000000")
    assert {:image, _, {1, 1, _}} = Color.read(font, 3, 500, "000000")
    refute Color.color?(font, 4)

    # A turn and a profile in a picture of a glyph count for nothing: it is as large as the font says, and a font with many bad ones writes no lines.
    <<head::binary-33, rest::binary>> = png
    part = fn name, data -> <<byte_size(data)::32, name::binary, data::binary, :erlang.crc32([name, data])::32>> end
    more = head <> part.("eXIf", <<"MM", 0, 42, 8::32, 1::16, 0x0112::16, 3::16, 1::32, 6::16, 0::16>>) <> part.("iCCP", "bad") <> rest
    font = %{font | tables: Map.put(font.tables, "sbix", (one = strike.(20, [<<>>, <<0::32, "png ", more::binary>>]); <<1::16, 1::16, 1::32, 12::32, one::binary>>))}
    refute ExUnit.CaptureLog.capture_log(fn -> assert {:image, _, ^image} = Color.read(font, 1, 20, "000000") end) =~ "color profile"
  end

  @tag skip: @skip
  test "COLR 1: a face, and a flag with a gradient, src_in and soft light" do
    font = font("NotoColorEmoji-paints.ttf")
    quiet(fn ->
      pictures = for g <- [Font.gid(font, 0x1F600), 1] do
        {:items, {l, t, r, b}, items} = Color.read(font, g, 1024 / 10, "000000")
        assert {l >= 0, t > -100, r < 128, b < 30} == {true, true, true, true}
        Vole.picture([{:group, [at: {0, 95}], items}], {128, 128})
      end
      # These pictures are held against resvg in another place.
      for {p, right} <- Enum.zip(pictures, [[{{20, 60}, {248, 200, 44, 255}}, {{64, 60}, {253, 224, 48, 255}}, {{64, 125}, {0, 0, 0, 0}}], [{{20, 60}, {221, 47, 38, 255}}, {{64, 60}, {255, 255, 0, 255}}, {{110, 90}, {206, 25, 19, 255}}]]),
          {place, color} <- right, do: near(pixel(p, 128, place), color, 3)
    end)
  end

  @tag skip: @skip
  test "COLR 0, and the color of the text" do
    font = font("DejaVuSans.ttf")
    g = block(font)
    dot = Font.gid(font, ?.)
    font = with_tables(font, <<0::16, 2::16, 14::32, 26::32, 3::16, 1::16, 0::16, 1::16, g::16, 1::16, 2::16, g::16, @half::16, g::16, @green::16, dot::16, @text::16>>)
    quiet(fn ->
      picture = draw(font, "0000ff80")
      near(pixel(picture, 200, {40, 60}), {0, 255, 0, 255})
      near(pixel(picture, 200, {16, 95}), {0, 127, 128, 255})
      assert {:items, _, [{:path, _, fill: {:srgb, 1.0, +0.0, +0.0, half}}]} = Color.read(font, 1, 100, "000000")
      assert half == 128 / 255
    end)
  end

  @tag skip: @skip
  test "gradients: the third point of a line, both radii, angles, stops outside of 0 and 1, and the extend modes" do
    font = font("DejaVuSans.ttf")
    look = fn format, numbers, extend, stops -> font |> painted(glyph(gradient(format, numbers, extend, stops), block(font))) |> draw() end
    quiet(fn ->
      # From p0 to p1 is a diagonal, but p2 stands above p0. So the colors change from left to right only.
      p = look.(4, [0, 0, u(60), u(60), 0, u(60)], 0, [{0, @red}, {1, @blue}])
      for y <- [30, 60, 110], do: near(pixel(p, 200, {30, y}), {125, 0, 130, 255}, 3)
      assert Color.read(painted(font, glyph(gradient(4, [0, 0, u(9), 0, u(20), 0], 0, [{0, @red}, {1, @blue}]), block(font))), block(font), 100, "000000") == nil
      # The stops come in any order.
      p = look.(4, [0, 0, u(30), 0, 0, u(30)], 1, [{1, @blue}, {0, @red}])
      near(pixel(p, 200, {15, 60}), pixel(p, 200, {45, 60}))
      near(pixel(p, 200, {3, 60}), {225, 0, 30, 255}, 3)
      # A radius from 10 to 30 around {40, 40}: red up to 10, and blue from 30 on.
      p = look.(6, [u(40), u(40), u(10), u(40), u(40), u(30)], 0, [{0, @red}, {1, @blue}])
      for {x, color} <- [{45, {255, 0, 0, 255}}, {60, {121, 0, 134, 255}}, {73, {0, 0, 255, 255}}], do: near(pixel(p, 200, {x, 60}), color, 4)
      p = look.(6, [u(40), u(40), u(10), u(40), u(40), u(20)], 2, [{0, @red}, {1, @blue}])
      for {x, color} <- [{40, {0, 0, 255, 255}}, {50, {242, 0, 13, 255}}, {60, {13, 0, 242, 255}}, {70, {242, 0, 13, 255}}], do: near(pixel(p, 200, {x, 60}), color, 20)
      # From 0 to 180 degrees against the clock, so the middle is up. Below is the last color.
      p = look.(8, [u(40), u(40), -16384, 0], 0, [{0, @red}, {1, @blue}])
      for {place, color} <- [{{70, 58}, {250, 0, 5, 255}}, {{40, 30}, {127, 0, 128, 255}}, {{10, 58}, {5, 0, 250, 255}}, {{40, 90}, {0, 0, 255, 255}}], do: near(pixel(p, 200, place), color, 5)
    end)
  end

  @tag skip: @skip
  test "transforms, layers, a glyph in a glyph, and the clip" do
    font = font("DejaVuSans.ttf")
    g = block(font)
    quiet(fn ->
      # Half as large, a quarter turn against the clock around {0, 0}, then 100 pixels to the right.
      paint = solid(@red) |> glyph(g) |> moved(20, [8192]) |> moved(24, [8192]) |> moved(14, [u(100), 0])
      p = draw(painted(font, paint))
      for {place, alpha} <- [{{80, 90}, 255}, {{65, 70}, 255}, {{108, 70}, 255}, {{80, 55}, 0}, {{120, 90}, 0}, {{80, 104}, 0}], do: assert({place, elem(pixel(p, 200, place), 3)} == {place, alpha})
      # Three layers, the second one a glyph inside of a glyph, and the clip cuts all.
      inner = solid(@green) |> glyph(g) |> moved(14, [u(40), 0]) |> glyph(g)
      p = draw(painted(font, <<1, 2, 0::32>>, [glyph(solid(@red), g), inner], {0, 0, u(60), u(50)}))
      for {place, color} <- [{{20, 80}, {255, 0, 0, 255}}, {{50, 80}, {0, 255, 0, 255}}, {{65, 80}, {0, 0, 0, 0}}, {{20, 40}, {0, 0, 0, 0}}, {{20, 110}, {0, 0, 0, 0}}], do: near(pixel(p, 200, place), color)
    end)
  end

  @tag skip: @skip
  test "composites" do
    font = font("DejaVuSans.ttf")
    g = block(font)
    # Below is a red block, and the source a blue one, 40 pixels to the right. So there are three parts: only red, both, and only blue.
    {below, source} = {glyph(solid(@red), g), solid(@blue) |> glyph(g) |> moved(14, [u(40), 0])}
    {no, red, blue} = {{0, 0, 0, 0}, {255, 0, 0, 255}, {0, 0, 255, 255}}
    right = %{1 => {no, blue, blue}, 2 => {red, red, no}, 3 => {red, blue, blue}, 4 => {red, red, blue}, 5 => {no, blue, no}, 6 => {no, red, no}, 7 => {no, no, blue}, 8 => {red, no, no}, 9 => {red, blue, no}, 10 => {no, red, blue},
      11 => {red, no, blue}, 12 => {red, {255, 0, 255, 255}, blue}, 13 => {red, {255, 0, 255, 255}, blue}, 21 => {red, {255, 0, 255, 255}, blue}, 23 => {red, {0, 0, 0, 255}, blue}, 24 => {red, {54, 54, 255, 255}, blue}, 25 => {red, {255, 0, 0, 255}, blue}, 26 => {red, {54, 54, 255, 255}, blue}, 27 => {red, {94, 0, 0, 255}, blue}}
    quiet(fn ->
      for {mode, {a, b, c}} <- right do
        # A layer below all of it stays as it is.
        p = draw(painted(font, <<1, 2, 0::32>>, [solid(@green) |> glyph(g) |> moved(14, [0, u(-60)]), mix(source, mode, below)]))
        for {x, color} <- [{20, a}, {58, b}, {100, c}], do: near(pixel(p, 200, {x, 60}), color)
        near(pixel(p, 200, {20, 150}), {0, 255, 0, 255})
      end
      # A color with no end where something is.
      near(pixel(draw(painted(font, mix(solid(@half), 5, below))), 200, {40, 60}), {128, 0, 0, 128})
    end)
    assert Color.read(painted(font, mix(source, 0, below)), g, 100, "000000") == nil
  end

  test "a wrong picture gives nil and a line in the log, and none takes long" do
    font = font("DejaVuSans.ttf")
    g = block(font)
    one = glyph(solid(@red), g)
    deep = Enum.reduce(1..40, one, fn _, paint -> moved(paint, 14, [1, 1]) end)
    # Each layer has the next one 255 times.
    wide = for(i <- 1..9, do: <<1, 1, i::32>>) ++ [one]
    many = <<1, 255, 0::32>>
    wrong = [
      loop: painted(font, <<11, g::16>>), layers: painted(font, <<1, 1, 0::32>>, [<<1, 1, 0::32>>]), deep: painted(font, deep), format: painted(font, <<33, 0::88>>), no_glyph: painted(font, glyph(solid(@red), 65_000)),
      color: painted(font, glyph(solid(4), g)), child: painted(font, <<10, 0xFFFFFF::24, g::16>>), cut: painted(font, <<10, 6::24>>), layer: painted(font, <<1, 3, 0::32>>, [one, one]), stops: painted(font, glyph(<<4, 16::24, 0::96, 0, 0xFFFF::16>>, g)),
      large: painted(font, Enum.reduce(1..18, one, fn _, paint -> moved(paint, 20, [32767]) end)), mode: painted(font, mix(one, 28, one)), wide: painted(font, many, List.duplicate(<<1, 255, 0::32>>, 255)),
      count: with_tables(font, <<1::16, 0xFFFF::16, 14::32, 0::32, 0::16, 34::32, 0xFFFFFFFF::32, 0xFFFFFFFF::32, 0::64, 0xFFFFFFFF::32>>), short: with_tables(font, <<1::16>>)
    ]
    assert {:items, _, [_]} = Color.read(painted(font, <<1, 1, 0::32>>, wide), g, 100, "000000")
    for {name, font} <- wrong do
      {us, log} = :timer.tc(fn -> capture_log(fn -> assert {name, Color.read(font, g, 100, "000000")} == {name, nil} end) end)
      assert name == :short or log =~ "the color picture of the glyph #{g}", "#{name}: #{log}"
      assert us < 2_000_000, "#{name}: #{us} us"
    end
    # With changed bytes, there is a picture or nil.
    for file <- ["NotoColorEmoji-pictures.ttf", "NotoColorEmoji-paints.ttf"], font = font(file), _ <- 1..300 do
      tables = Map.new(font.tables, fn {tag, b} -> {tag, if(tag in ["COLR", "CPAL", "CBDT", "CBLC"], do: Vole.TestSetup.changed(b), else: b)} end)
      capture_log(fn ->
        for g <- 0..3, do: assert(Color.read(%{font | tables: tables}, g, 40, "000000") |> then(&(&1 == nil or elem(&1, 0) in [:items, :image])) and is_boolean(Color.color?(%{font | tables: tables}, g)))
      end)
    end
  end
end
