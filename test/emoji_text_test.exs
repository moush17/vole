# Emoji in color inside of a text. The two parts of Noto Color Emoji have U+1F600, and DejaVu Sans has it without color. This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)
Code.ensure_loaded?(Vole.Test.Fonts) || Code.require_file("support/fonts.ex", __DIR__)

defmodule EmojiTextTest do
  use ExUnit.Case
  import ExUnit.CaptureLog
  alias Vole.{Card, Drawing, Font, Text}
  alias Vole.Text.Runs
  alias Vole.Test.Fonts
  @moduletag skip: Vole.TestSetup.skip()
  @size {200, 100}
  @paints "NotoColorEmoji-paints.ttf"

  setup do
    Vole.TestSetup.no_demo()
    start_supervised!(%{id: Demo, start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: Demo]]}, type: :supervisor})
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: @size, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{})
    :ok
  end

  defp file(name), do: Path.join([__DIR__, "fonts", name])
  defp font(name \\ @paints), do: Text.font!([file("DejaVuSans.ttf"), file(name)])
  defp quiet(work) do
    log = capture_log(fn -> work.(); Card.stats() end)
    refute log =~ "Vulkan's test layer", log
    log
  end
  defp draw(items), do: Vole.picture([{:rect, 0, 0, 200, 100, fill: "ffffff"} | items], @size)
  defp text(string, size \\ 32, color \\ "000000", font \\ font()), do: {:text, 10, 60, size, color, string, font: font}
  defp images, do: Card.stats().images
  # The pixels with a color, and the box of them.
  defp colored(bytes, w \\ 200) do
    for {<<b, g, r, _>>, i} <- Enum.with_index(for(<<p::binary-4 <- bytes>>, do: p)), max(max(r, g), b) - min(min(r, g), b) > 60, do: {rem(i, w), div(i, w)}
  end
  defp apart(a, b), do: Enum.zip_reduce(:binary.bin_to_list(a), :binary.bin_to_list(b), 0, &max(abs(&1 - &2), &3))
  defp until(check, n \\ 5000), do: check.() || (n > 0 || flunk("it takes too long"); Process.sleep(2); until(check, n - 1))

  test "an emoji between letters has the pixels of its picture, at its place" do
    quiet(fn ->
      color = Font.load!(file(@paints))
      {:items, _, items} = Font.Color.read(color, Font.gid(color, 0x1F600), 32, "000000")
      layout = Text.layout("Ab\u{1F600}cd", font: font(), size: 32)
      [{x, _, wide, _}] = Text.boxes(layout, 2, 6)
      at = {round(10 + x), 60}
      alone = draw([{:group, [at: at], items}])
      right = draw([{:group, [at: at], items}, text("Ab", 32), {:text, 10 + x + wide, 60, 32, "000000", "cd", font: font()}])
      ours = draw([text("Ab\u{1F600}cd")])
      # The letters behind the emoji can start at another quarter of a pixel.
      assert length(colored(alone)) > 300 and colored(ours) == colored(alone)
      part = fn bytes -> for y <- 0..99, into: "", do: binary_part(bytes, (y * 200 + floor(10 + x)) * 4, floor(wide) * 4) end
      assert apart(part.(ours), part.(right)) <= 2
      # The item with a layout is the same.
      assert draw([{:layout, 10, 60 - elem(layout.rows, 0).baseline, layout, "000000", []}]) == ours
      # The picture of a PNG font has its place too.
      {{l, r}, {l2, r2}} = {ours |> colored() |> Enum.map(&elem(&1, 0)) |> Enum.min_max(), [text("Ab\u{1F600}cd", 32, "000000", font("NotoColorEmoji-pictures.ttf"))] |> draw() |> colored() |> Enum.map(&elem(&1, 0)) |> Enum.min_max()}
      assert abs(l - l2) <= 1 and abs(r - r2) <= 1
    end)
  end

  test "opacity, a turn, a scale, a gradient, and U+FE0E and U+FE0F" do
    quiet(fn ->
      full = draw([text("\u{1F600}")])
      half = draw([text("\u{1F600}", 32, "00000080")])
      mixed = for <<v <- full>>, into: "", do: <<round(255 - (255 - v) * 128 / 255)>>
      assert apart(half, mixed) <= 2
      assert apart(draw([{:group, [opacity: 0.5], [text("a\u{1F600}")]}]), draw([text("a\u{1F600}", 32, "00000080")])) <= 60
      gradient = {:gradient, {:line, {0, 0}, {200, 0}}, [{0, "ff0000"}, {1, "0000ff"}], []}
      assert apart(draw([text("\u{1F600}", 32, gradient)]), full) <= 1
      n = length(colored(full))
      assert_in_delta length(colored(draw([{:group, [at: {60, 0}, turn: 0.7], [text("\u{1F600}")]}]))), n, n * 0.1
      before = images()
      assert_in_delta length(colored(draw([{:group, [scale: 2], [{:text, 5, 30, 16, "000000", "\u{1F600}", font: font()}]}]))), n, n * 0.05
      # It takes the image of its size on the screen.
      assert images() == before
      assert colored(draw([text("\u{1F600}\uFE0E")])) == []
      assert colored(draw([text("\u{1F600}\uFE0E", 60)])) == []
      assert length(colored(draw([text("\u{1F600}\uFE0F")]))) == n
      # The color of a text counts in a picture only when the font asks for it.
      draw([text("\u{1F600}", 32, "ff0000")])
      assert images() == before
      move = {:move, {40, 0, 1.0}, Vole.now() + 10_000_000, 1000, [text("a\u{1F600}")]}
      assert_in_delta length(colored(draw([move]))), n, n * 0.1
    end)
  end

  test "a text that grows makes few images, and many images that no picture has go" do
    quiet(fn ->
      for i <- 0..99, do: :ok = Vole.show([text("\u{1F600}", 16 + i * 0.16)])
      assert images() == 17
      # A PNG has one for all sizes.
      for i <- 0..99, do: :ok = Vole.show([text("\u{1F600}", 16 + i * 0.16, "000000", font("NotoColorEmoji-pictures.ttf"))])
      assert images() == 18
      fonts = for i <- 1..300, do: font() |> Map.put(:faces, [Runs.own(%{Font.load!(file(@paints)) | name: "font #{i}"}).faces |> hd()])
      many = for {font, i} <- Enum.with_index(fonts), do: {:text, rem(i, 20) * 10, 10 + div(i, 20) * 6, 8, "000000", "\u{1F600}", font: font}
      :ok = Vole.show(many)
      assert images() == 300
      :ok = Vole.show(many)
      assert images() == 300
      :ok = Vole.show([])
      until(fn -> images() == 0 end)
    end)
  end

  test "a lost card, a crash, a new start, and a process that ended" do
    quiet(fn ->
      items = [text("a\u{1F600}b")]
      :ok = Vole.show(items)
      {_, _, right} = Vole.read()
      assert length(colored(right)) > 300
      id = :sys.get_state(Vole).screen.id
      send(Vole, {:frame, :stopped, :sys.get_state(Vole).id, :VK_ERROR_DEVICE_LOST})
      until(fn -> with(st <- :sys.get_state(Vole), do: st.card != nil and st.card.making == 0 and st.screen.id != id) end)
      assert {_, _, ^right} = Vole.read()
      old = Process.whereis(Vole)
      Process.exit(old, :kill)
      until(fn -> Process.whereis(Vole) not in [nil, old] and :sys.get_state(Vole).card.making == 0 end)
      assert {_, _, ^right} = Vole.read()
      # Another process has its own image, and it goes with the process.
      Task.await(Task.async(fn -> draw(items); assert images() == 2 end))
      until(fn -> images() == 1 end)
      Vole.close()
      {:ok, _} = Vole.open(supervisor: Demo, window: false, size: @size, fonts: %{})
      :ok = Vole.show(items)
      assert {_, _, ^right} = Vole.read()
    end)
  end

  test "a second picture of the process keeps the emoji of the first one, and a window that grows has the emoji below" do
    quiet(fn ->
      # The pictures of `picture/3` do not take the images of `show/2`, also when there are too many.
      :ok = Vole.show([text("\u{1F600}")])
      for i <- 1..300, do: draw([text("\u{1F600}", 8, "000000", %{font() | faces: Runs.own(%{Font.load!(file(@paints)) | name: "other #{i}"}).faces})])
      assert images() < 300
      {_, _, pixels} = Vole.read()
      assert length(colored(pixels)) > 300
      layout = Text.layout("a\n\n\n\n\n\u{1F600}", font: font(), size: 20)
      drawing = Drawing.make([{:layout, 0, 0, layout, "000000", []}], keep: {:show, :main}, size: {200, 40})
      assert length(drawing.images) == 1 and drawing == Drawing.grown(drawing, 200) |> Map.merge(Map.take(drawing, [:high, :pieces, :letters]))
    end)
  end

  test "two windows of a process share an image, and one of them keeps what it shows" do
    quiet(fn ->
      # `Vole.window/2` needs a window of the system, so this puts what it makes into the state.
      w = %{owner: self(), came: 1, opts: %{Vole.Names.start() | size: {200, 100}}}
      :sys.replace_state(Vole, fn st -> put_in(st.windows[:b], Map.merge(%{st.windows.main | chain: nil, orders: %{}, pics: %{}, scene: nil, to: MapSet.new([self()])}, w)) end)
      Vole.Names.put(:b, w)
      :ok = Vole.scene(fn _ -> [] end, window: :b)
      :ok = Vole.scene(nil, window: :b)
      for name <- [:main, :b], do: :ok = Vole.show([text("\u{1F600}")], window: name)
      assert images() == 1
      for i <- 1..300, do: :ok = Vole.show([text("\u{1F600}", 8, "000000", %{font() | faces: Runs.own(%{Font.load!(file(@paints)) | name: "window #{i}"}).faces})])
      :ok = Vole.show([])
      assert images() < 300
      {_, _, pixels} = Vole.read(window: :b)
      assert length(colored(pixels)) > 300
    end)
  end

  test "a broken picture leaves the letter without color, and one that is too large too" do
    color = Font.load!(file(@paints))
    broken = %{color | tables: Map.update!(color.tables, "CPAL", fn <<head::binary-2, _::16, rest::binary>> -> <<head::binary, 0::16, rest::binary>> end)}
    items = [text("a\u{1F600}b", 32, "000000", Runs.own(broken))]
    log = quiet(fn -> assert colored(draw(items)) == [] end)
    assert log =~ "is wrong, so it is left out"
    # The next picture does not try again, also when it comes after a cleaning and with another emoji.
    assert quiet(fn -> draw(items) end) == ""
    quiet(fn -> draw([text("\u{1F600}") | items]) end)
    Process.put(Vole.Emoji, %{Process.get(Vole.Emoji) | most: 0})
    draw([text("\u{1F600}") | items])
    assert quiet(fn -> draw([text("\u{1F600}") | items]) end) == ""
    huge = %{color | upm: 1}
    log = quiet(fn -> assert {:exit, _} = {:exit, draw([text("\u{1F600}", 32, "000000", Runs.own(huge))])} end)
    assert log =~ "left out"
    assert images() == 1
    # A PNG that stands 32,767 times its size to the right, as a font of a stranger can say.
    plain = Font.load!(file("DejaVuSans.ttf"))
    g = Font.gid(plain, 0x1F600)
    part = <<32_767::16, 0::16, "png ", Vole.Png.pack(1, <<9, 8, 7, 255>>)::binary>>
    at = 4 + 4 * (plain.glyphs + 1)
    strike = <<1::16, 72::16, for(i <- 0..plain.glyphs, into: <<>>, do: <<at + if(i > g, do: byte_size(part), else: 0)::32>>)::binary, part::binary>>
    far = %{plain | tables: Map.put(plain.tables, "sbix", <<1::16, 1::16, 1::32, 12::32, strike::binary>>)}
    assert quiet(fn -> draw([text("\u{1F600}", 40, "000000", Runs.own(far))]) end) =~ "as far away"
  end

  # DejaVu Sans with a picture for U+1F600 that has the color of the text.
  defp inked do
    plain = Font.load!(file("DejaVuSans.ttf"))
    g = Font.gid(plain, 0x1F600)
    colr = <<0::16, 1::16, 14::32, 20::32, 1::16, g::16, 0::16, 1::16, g::16, 0xFFFF::16>>
    Runs.own(%{plain | tables: Map.merge(plain.tables, %{"COLR" => colr, "CPAL" => <<0::16, 1::16, 1::16, 1::16, 14::32, 0::16, 0::32>>})})
  end

  test "an emoji with the color of the text stays one image after a cleaning, and 10,000 colors take no long time" do
    quiet(fn ->
      many = for i <- 1..300, do: text("\u{1F600}", 8, "000000", %{font() | faces: Runs.own(%{Font.load!(file(@paints)) | name: "ink #{i}"}).faces})
      items = [text("\u{1F600}", 32, "ff0000", inked()) | many]
      :ok = Vole.show(items)
      :ok = Vole.show(items)
      assert images() == 301
    end)
    n = 10_000
    spans = for i <- 1..n, do: {(i - 1) * 4, i * 4, color: {:srgb, i / n, 0, 0, 1}}
    layout = Text.layout(String.duplicate("\u{1F600}", n), font: font(), size: 8, width: 190, spans: spans)
    {us, _} = :timer.tc(fn -> Drawing.make([{:layout, 0, 0, layout, "000000", rows: 0..(tuple_size(layout.rows) - 1)}], size: {200, 100_000}) end)
    assert us < 2_000_000, "#{us} us"
  end

  test "a close that is refused: the pictures in the window of another process keep their emoji" do
    quiet(fn ->
      many = for i <- 1..300, do: text("\u{1F600}", 8, "000000", %{font() | faces: Runs.own(%{Font.load!(file(@paints)) | name: "door #{i}"}).faces})
      w = %{owner: Process.whereis(Vole), came: 1, opts: %{Vole.Names.start() | size: {200, 100}}}
      :sys.replace_state(Vole, fn st -> put_in(st.windows[:b], Map.merge(%{st.windows.main | chain: nil, orders: %{}, pics: %{}, scene: nil, to: MapSet.new([self()])}, w)) end)
      Vole.Names.put(:b, w)
      Process.put(Vole.Emoji, %Vole.Emoji{})
      drawing = Drawing.make(many, keep: {:show, :b}, size: @size)
      Vole.Emoji.keep({:show, :b}, drawing.images)
      assert_raise ArgumentError, fn -> Vole.close(:b) end
      assert images() == 300
    end)
  end

  test "the first picture waits for the fonts of the system, and shows their emoji" do
    Fonts.system([{"emoji", File.read!(file(@paints))}])
    quiet(fn -> assert length(colored(draw([text("a\u{1F600}", 32, "000000", Text.font!(file("DejaVuSans.ttf")))]))) > 300 end)
  end

  test "U+FE0F asks the system for an emoji: a heart, a keycap and a flag are one picture each" do
    chars = [?1, 0x20E3, 0x2764, 0xFE0F, 0x200D, 0x1F308, 0x1F3F3]
    # The first family that the system has for emoji.
    name = if match?({:win32, _}, :os.type()), do: "Segoe UI Emoji", else: "Noto Color Emoji"
    made = Fonts.font(name, chars)
    # 1 to 7 are the glyphs in the order of the characters. The keycap and the flag become 1 and 7.
    pair = fn first, rest -> <<1::16, 8::16, 1::16, 14::16, 1::16, 1::16, first::16, 1::16, 4::16, first::16, length(rest) + 1::16, for(g <- rest, into: <<>>, do: <<g::16>>)::binary>> end
    glyph = chars |> Enum.sort() |> Enum.with_index(1) |> Map.new()
    rules = Fonts.rules("ccmp", [{4, 0, [pair.(glyph[?1], [glyph[0xFE0F], glyph[0x20E3]])]}, {4, 0, [pair.(glyph[0x1F3F3], [glyph[0xFE0F], glyph[0x200D], glyph[0x1F308]])]}])
    Fonts.system([{"color", Fonts.change(made, %{"GSUB" => rules, "COLR" => <<0::112>>, "CPAL" => <<0::96>>})}, {"plain", Fonts.font("Noto Sans", chars)}])
    {:ok, %{faces: [face]}} = Text.font(name)
    own = Text.font!(file("DejaVuSans.ttf"))
    for text <- ["\u2764\uFE0F", "1\uFE0F\u20E3", "\u{1F3F3}\uFE0F\u200D\u{1F308}"] do
      parts = for {_, _, _, _, _, face, _, glyphs} <- elem(Text.layout(text, font: own).rows, 0).parts, glyphs != "", do: {face, div(byte_size(glyphs), 10)}
      assert {text, parts} == {text, [{face, 1}]}
    end
    for {_, _, _, _, _, one, _, _} <- elem(Text.layout("\u2764\uFE0E \u{1F3F3}\uFE0E", font: own).rows, 0).parts, do: assert(one != face)
  end

  test "pictures that take minutes to read cost the time that a picture has, one time" do
    # Each emoji is 20,000 glyphs, and each of them 1,000 parts with nothing in them.
    n = 40_010
    parts = <<-1::16, 0::64, for(i <- 1..1000, into: <<>>, do: <<if(i < 1000, do: 34, else: 2)::16, 1::16, 0::16>>)::binary>>
    # Each second glyph is empty.
    loca = for i <- 0..n, into: <<>>, do: <<if(rem(i, 2) == 1, do: byte_size(parts), else: 0)::32>>
    layers = for i <- 1..20_000, into: <<>>, do: <<i * 2::16, 0::16>>
    chars = [0x1F600, 0x1F601, 0x1F602]
    colr = <<0::16, 3::16, 14::32, 32::32, 20_000::16, for(g <- 1..3, into: <<>>, do: <<g::16, 0::16, 20_000::16>>)::binary, layers::binary>>
    slow = Fonts.font("Slow", chars) |> Fonts.change(%{"maxp" => <<0::32, n::16>>, "head" => <<0::144, 1000::16, 0::240, 1::16, 0::16>>, "loca" => loca, "glyf" => parts, "COLR" => colr, "CPAL" => <<0::16, 1::16, 1::16, 1::16, 14::32, 0::16, 0::32>>, "hmtx" => <<500::16, 0::16, 0::size(n * 16)>>})
    items = [text(List.to_string(chars), 32, "000000", Runs.own(Font.load!({:bytes, slow})))]
    {us, log} = :timer.tc(fn -> quiet(fn -> draw(items) end) end)
    assert log =~ "takes too long" and us < 13_000_000, "#{us} us: #{log}"
    {us, log} = :timer.tc(fn -> quiet(fn -> draw(items) end) end)
    assert log == "" and us < 1_000_000, "#{us} us: #{log}"
  end
end
