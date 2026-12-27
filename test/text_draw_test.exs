# This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)
Code.ensure_loaded?(Vole.Test.Fonts) || Code.require_file("support/fonts.ex", __DIR__)

defmodule Vole.TextDrawTest do
  use ExUnit.Case
  alias Vole.{Drawing, Items, Png, Text}
  @skip Vole.TestSetup.skip()
  @font Path.join(__DIR__, "fonts/DejaVuSans.ttf")
  @size {400, 320}

  defp font, do: Text.font!(@font)
  defp open do
    Vole.TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, vole} = Vole.open(supervisor: Demo, window: false, size: @size, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{reg: @font})
    vole
  end
  # The light of a picture on black, and the middle difference of two pictures.
  defp light(bytes), do: for(<<_, g, _, _ <- bytes>>, reduce: 0, do: (n -> n + g))
  defp apart(a, b), do: Enum.zip_reduce(:binary.bin_to_list(a), :binary.bin_to_list(b), 0, fn a, b, n -> n + abs(a - b) end) / byte_size(a)
  defp count(bytes, color), do: length(for(<<b, g, r, _ <- bytes>>, {r, g, b} == color, do: 1))
  # The rows of a drawing: `{key, place, bytes}`.
  defp rows(drawing), do: for({:row, _, _, key, at, bytes, _, _} <- drawing.pieces, do: {key, at, bytes})

  @tag skip: @skip
  test "Latin, Arabic, colors, lines, and a turned, a scaled and a cut layout" do
    open()
    text = "Vole draws سلام عليكم and שלום in one line. This part is important."
    note = Text.layout(text, font: font(), size: 20, width: 340, spans: [{0, 4, color: "ff0000"}, {5, 10, back: "0000ff", line: :under}, {byte_size(text) - 10, byte_size(text), line: :through, color: "00ff00"}])
    ground = {:rect, 0, 0, 400, 320, fill: "000000"}
    picture = Vole.picture([ground, {:layout, 20, 20, note, "ffffff", []}, {:group, [at: {60, 150}, turn: 0.4], [{:layout, 0, 0, note, "ffffff", rows: 0..1}]}, {:text, 20, 300, 48, "ffffff", "Large مرحبا", []}], @size)
    Png.write(Vole.TestSetup.out("text_draw.png"), 400, for(<<b, g, r, a <- picture>>, into: <<>>, do: <<r, g, b, a>>))
    for color <- [{255, 0, 0}, {0, 0, 255}, {0, 255, 0}, {255, 255, 255}], do: assert(count(picture, color) > 20)

    one = fn items -> Vole.picture([ground | items], @size) end
    straight = one.([{:text, 40, 160, 48, "ffffff", "Vole", []}])
    # The light stays in a turn, and a scale gives the letters of the larger size.
    for turn <- [1.5707963, 0.6], do: assert_in_delta(light(one.([{:group, [at: {200, 160}, turn: turn], [{:text, 0, 0, 48, "ffffff", "Vole", []}]}])), light(straight), light(straight) * 0.02)
    assert apart(one.([{:group, [at: {40, 160}, scale: 2], [{:text, 0, 0, 24, "ffffff", "Vole", []}]}]), straight) < 0.5
    # A clip, and a text alone in a group with opacity.
    assert light(one.([{:group, [clip: {:rect, 0, 0, 100, 320}], [{:text, 40, 160, 30, "ffffff", "Vole", []}]}])) < light(one.([{:text, 40, 160, 30, "ffffff", "Vole", []}]))
    for size <- [30, 60], do: assert_in_delta(light(one.([{:group, [opacity: 0.5], [{:text, 40, 160, size, "ffffff", "Vole", []}]}])) / light(one.([{:text, 40, 160, size, "ffffff", "Vole", []}])), 0.5, 0.02)
    # The colors behind the letters touch them, so this group needs a layer.
    note_alone = [{:layout, 20, 20, note, "ffffff", []}]
    assert_in_delta light(one.([{:group, [opacity: 0.5], note_alone}])) / light(one.(note_alone)), 0.5, 0.02
    assert_raise ArgumentError, ~r/rows: is a range/, fn -> one.([{:layout, 0, 0, note, "ffffff", rows: 3}]) end
    assert one.([{:layout, 0, 0, note, "ffffff", rows: 50..60}]) == one.([])
    Supervisor.stop(Demo)
  end

  test "align: puts the middle or the end of each row at x, in a picture, a PDF and an SVG" do
    open()
    # The first and the last column of a row of pixels that is not black.
    ends = fn items, {from, to} ->
      bytes = Vole.picture([{:rect, 0, 0, 400, 320, fill: "000000"} | items], @size)
      seen = for x <- 0..399, Enum.any?(from..to, &(:binary.at(bytes, (&1 * 400 + x) * 4) > 60)), do: x
      {hd(seen), List.last(seen)}
    end
    # The H has a straight side on the left and on the right.
    for size <- [20, 60], {align, low, high} <- [{:left, 200, nil}, {:center, 200, 200}, {:right, nil, 200}] do
      text = {:text, 200, 100, size, "ffffff", "HiHiH\nHH", [align: align]}
      for rows <- [{100 - size, 99}, {100 + div(size, 3), 100 + size}] do
        {a, b} = ends.([text], rows)
        cond do
          align == :center -> assert_in_delta (a + b) / 2, 200, 1.5
          low -> assert_in_delta a, low, size / 5
          high -> assert_in_delta b, high, size / 5
        end
      end
      # In a group and in a :many too.
      assert {a, b} = ends.([{:group, [at: {30, 0}], [text]}], {100 - size, 99})
      {c, d} = ends.([text], {100 - size, 99})
      assert {a, b} == {c + 30, d + 30}
      {c2, d2} = ends.([{:many, put_elem(text, 1, 0), [{200, 0}], []}], {100 - size, 99})
      assert abs(c2 - c) <= 1 and abs(d2 - d) <= 1
    end
    [font, text] = [font(), "Hi there"]
    {wide, _} = Text.size(Text.layout(text, font: font, size: 20))
    # A place left of the picture and above it stays there.
    assert ends.([{:text, -3, 100, 60, "ffffff", "MH", align: :left}], {60, 99}) == ends.([{:group, [at: {-10, 0}], [{:text, 7, 100, 60, "ffffff", "MH", []}]}], {60, 99})
    for {align, x} <- [left: 100, center: 100 - wide / 2, right: 100 - wide] do
      [own, plain] = [[{:text, 100, 40, 20, "000000", text, font: font, align: align}], [{:text, x, 40, 20, "000000", text, font: font}]]
      assert Vole.pdf([{own, {200, 100}}]) == Vole.pdf([{plain, {200, 100}}])
      assert Vole.svg(own, {200, 100}) == Vole.svg(plain, {200, 100})
    end
    assert_raise ArgumentError, ~r/align: of a :text is :left, :center or :right, and not :end/, fn -> Vole.svg([{:text, 0, 0, 9, "000000", "a", font: font, align: :end}], @size) end
    Supervisor.stop(Demo)
  end

  @tag skip: @skip
  test "the outlines of a layout as a path: filled, with a gradient, with a stroke, as a clip and as a hole" do
    open()
    one = fn items -> Vole.picture([{:rect, 0, 0, 400, 320, fill: "000000"} | items], @size) end
    note = Text.layout("Vole\nxi gj", font: font(), size: 70, width: 300, align: :center)
    path = Text.path(note)
    letters = one.([{:layout, 20, 20, note, "ffffff", []}])
    # Two rows, each at its place. A letter stands at a quarter of a pixel in a layout, so the edges differ a little.
    filled = one.([{:path, path, at: {20, 20}, fill: "ffffff"}])
    assert_in_delta light(filled), light(letters), light(letters) * 0.02
    assert apart(filled, letters) < 2
    white = {:rect, 0, 0, 300, 200, fill: "ffffff"}
    assert apart(one.([{:group, [at: {20, 20}, clip: {:path, path, []}], [white]}]), filled) < 0.5
    plate = Vole.Path.new(from: {0, 0}, line: {300, 0}, line: {300, 200}, line: {0, 200}, close: true)
    assert_in_delta light(one.([{:path, Vole.Path.difference(plate, path), at: {20, 20}, fill: "ffffff"}])) + light(filled), light(one.([put_elem(put_elem(white, 1, 20), 2, 20)])), light(filled) * 0.02
    # A stroke is around the letters, and a gradient goes over all of them.
    assert light(one.([{:path, path, at: {20, 20}, fill: "ffffff", stroke: {4, "ffffff"}}])) > light(filled) * 1.2
    half = {:gradient, {:line, {149, 0}, {151, 0}}, [{0, "ffffff"}, {1, "000000"}], []}
    left = one.([{:path, path, at: {20, 20}, fill: half}])
    assert light(left) > light(filled) * 0.3 and light(left) < light(filled) * 0.7
    items = [{:path, path, at: {20, 20}, fill: half, stroke: {2, "ff0000"}}, {:group, [clip: {:path, path, []}], [white]}]
    assert "%PDF-1." <> _ = Vole.pdf([{items, @size}])
    svg = Vole.svg(items, @size)
    assert svg =~ "<clipPath" and svg =~ ~s(stroke="#ff0000") and svg =~ "<linearGradient"
    Supervisor.stop(Demo)
  end

  test "the outlines of a layout have no emoji in color, no colors and no lines" do
    path = &Text.path(Text.layout(&1, [size: 40] ++ &2))
    emoji = Text.font!([@font, Path.join(__DIR__, "fonts/NotoColorEmoji-paints.ttf")])
    plain = path.("ab", font: font())
    assert path.("ab", font: font(), spans: [{0, 2, line: :under, color: "ff0000", back: "00ff00"}]).steps == plain.steps
    # The letter behind the emoji keeps its place.
    {_, _, right, _} = Vole.Path.box(path.("a\u{1F600}\uFE0Fb", font: emoji))
    assert right > elem(Vole.Path.box(plain), 2) + 30
    assert length(path.("a\u{1F600}\uFE0Fb", font: emoji).steps) == length(plain.steps)
    assert path.("", font: font()).steps == [] and path.(" ", font: font()).steps == []
    assert_raise ArgumentError, ~r/at most 65536 curves/, fn -> path.(String.duplicate("gB8", 4_000), font: font()) end
  end

  test "letters, joined letters and marks stand as in pictures of other programs" do
    # The pictures in text/ have the outlines of fontTools 4.69.1 at the places of HarfBuzz 15.0.0, on 16 x 16 points for each pixel. The font has no heights here, so no letter goes to
    # whole pixels, and letters of this gray have the weight 1. Letters of 60 pixels are paths.
    open()
    font = %{Vole.Font.load!(@font) | small: 0, capital: 0} |> Vole.Text.Runs.own()
    latin = "Příliš žluťoučký fjord, Việt AVA x\u0302"
    arabic = "السَّلامُ عليكم ورحمة الله"
    for {name, size, text} <- [{"latin", 24, latin}, {"greek", 14, "Ξεσκεπάζω την ψυχοφθόρα ΐ ᾧ"}, {"cyrillic", 24, "Съешь ещё этих мягких булок"}, {"hebrew", 24, "בְּרֵאשִׁית בָּרָא שלום עולם"}, {"arabic", 24, arabic}, {"arabic", 60, arabic}] do
      {w, h, right} = Png.read(Path.join(__DIR__, "text/#{name}-#{size}.png"))
      picture = Vole.picture([{:rect, 0, 0, w, h, fill: "000000"}, {:text, 10, 2 * size, size, "aaaaaa", text, font: font}], {w, h})
      Png.write(Vole.TestSetup.out("text-#{name}-#{size}.png"), w, for(<<_, g, _, _ <- picture>>, into: <<>>, do: <<g, g, g, 255>>))
      off = Enum.zip_with(for(<<_, g, _, _ <- picture>>, do: g * 255 / 170), for(<<g, _, _, _ <- right>>, do: g), fn a, b -> {a + b > 0, abs(a - b)} end)
      ink = for {true, n} <- off, do: n
      {middle, most} = {Enum.sum(ink) / length(ink), Enum.max(ink)}
      IO.puts("text: #{name} at #{size} differs by #{Float.round(middle, 2)} of 255 in the middle and #{round(most)} at most")
      assert middle <= 4 and most <= 32
    end
    Supervisor.stop(Demo)
  end

  test "an edit makes only its own row again, and a row that moves changes only its place" do
    texts = fn list, y -> for {text, i} <- Enum.with_index(list), do: {:text, 10, y + i * 20, 15, "000000", text, font: font()} end
    first = Drawing.make(texts.(["one", "two", "three"], 20), keep: :edit)
    [{a, {10, 20}, bytes}, {b, _, _}, {c, {10, 60}, _}] = rows(first)
    assert [{^a, {10, 21}, same}, {new, _, _}, {^c, {10, 61}, _}] = rows(Drawing.make(texts.(["one", "twos", "three"], 21), keep: :edit))
    assert :erts_debug.same(bytes, same) and new != b
    # The graphics process keeps the ready records too, and none of a row that is gone.
    {[{_, ready, _} | _], letters, st} = Items.build(first, Items.new(%{}), 0)
    assert {[{_, again, _}, _, _], [], still} = Items.build(first, st, 0)
    assert :erts_debug.same(ready, again) and letters != [] and still.places == first.places
    # From the first move on, a row has a place of its own, also when a group comes before it.
    {[{_, ready, _} | _], [], st} = Items.build(Drawing.make(texts.(["one", "two", "three"], 30), keep: :edit), st, 0)
    group = {:group, [at: {5, 5}, opacity: 0.5], [{:rect, 0, 0, 9, 9, fill: "ff0000"}, {:rect, 5, 5, 9, 9, fill: "ff0000"}]}
    assert {pieces, [], st} = Items.build(Drawing.make([group | texts.(["one", "two", "three"], 41)], keep: :edit), st, 0)
    assert [again, _, _] = for({_, again, {:row, _}} <- pieces, do: again)
    assert :erts_debug.same(ready, again) and map_size(st.rows) == 3
    # A full image gives all letters again.
    assert {_, more, _} = Items.build(first, Items.empty(st), 0)
    assert Enum.sort(more) == Enum.sort(letters)
  end

  @tag skip: @skip
  test "a page that moves has the same pixels as one that never moved" do
    open()
    page = Text.layout(Enum.map_join(1..60, "\n", &"row #{&1} of a page of text"), font: font(), size: 15, line: 18.6, spans: [{4, 9, color: "ff0000"}])
    note = Text.layout("the same text\ntwo times", font: font(), size: 14)
    dye = {:gradient, {:line, {200, 0}, {300, 0}}, [{0, "ff0000"}, {1, "0000ff"}], []}
    frame = fn n, y ->
      [{:rect, 0, 0, 400, 320, fill: "ffffff"}, {:text, 10, 20, 14, "000000", "this one stays", font: font()},
       if(n in 3..5, do: {:group, [at: {300, 10}, opacity: 0.5], [{:rect, 0, 0, 40, 40, fill: "00aa00"}, {:rect, 20, 20, 40, 40, fill: "0000aa"}]}, else: []),
       {:layout, 10, y, page, "000000", []},
       {:layout, 200, 40 + y, note, "000000", []}, {:layout, 200, 100 - y, note, "000000", []},
       {:layout, 200, 180 + y, note, dye, []},
       {:group, [at: {200, 60 + 2 * y}, opacity: 0.5, clip: {:rect, 0, 0, 150, 90}], [{:rect, 0, 0, 150, 60, fill: "ffcc00"}, {:layout, 5, 10 - y, page, "000000", []}]},
       {:group, [at: {280.3, 200.6 + y}, opacity: 0.7], [{:rect, 0, 0, 90, 60, fill: "cccccc"}, {:layout, 3, y, note, "000000", []}]},
       {:group, [at: {20, 200 + y}, scale: 1.3], [{:layout, 0, 0, note, "aa00aa", []}]},
       {:group, [at: {330, 60 + y}, turn: 0.4], [{:layout, 0, 0, note, "aa00aa", []}]}]
    end
    same = for {y, n} <- Enum.with_index([0, -1, -2, -5, -30, -31.5, -34, -34, -20, 7, 8.25]) do
      :ok = Vole.show(frame.(n, y))
      {400, 320, shown} = Vole.read()
      if n == 4, do: Png.write(Vole.TestSetup.out("text-moved.png"), 400, shown)
      shown == for(<<b, g, r, a <- Vole.picture(frame.(n, y), @size)>>, into: <<>>, do: <<r, g, b, a>>)
    end
    assert Enum.all?(same), inspect(same)
    # The rows have places of their own by now.
    pic = :sys.get_state(Vole).windows.main.pics[self()]
    assert byte_size(pic.places) > byte_size(pic.drawing.places)
    Supervisor.stop(Demo)
  end

  test "a layout of 100,000 rows makes only those that the picture can show" do
    make = fn n ->
      layout = Text.layout(String.duplicate("a line of text\n", n), font: font(), size: 14, line: 20)
      {time, drawing} = :timer.tc(fn -> Drawing.make([{:layout, 0, -(n - 60) * 20, layout, "000000", []}], keep: :picture, size: {400, 1200}) end)
      moves = for i <- 1..50, do: elem(:timer.tc(fn -> Drawing.make([{:layout, 0, -(n - 60) * 20 + i, layout, "000000", []}], keep: :picture, size: {400, 1200}) end), 0)
      IO.puts("text: #{n} rows, #{length(rows(drawing))} made in #{time} us, moved in #{Enum.at(Enum.sort(moves), 25)} us")
      length(rows(drawing))
    end
    assert make.(1000) in 60..63
    assert make.(100_000) in 60..63
  end

  @tag skip: @skip
  test "a larger window shows the rows below, which the picture did not make" do
    open()
    text = Text.layout(String.duplicate("a line of text\n", 60), font: font(), size: 14, line: 20, spans: [{300, 303, color: "ff0000"}])
    items = [{:rect, 0, 0, 400, 640, fill: "ffffff"}, {:layout, 10, 0, text, "000000", []}]
    :ok = Vole.show(items)
    drawing = fn -> with([{_, _, _, drawing}] <- :ets.lookup(Vole, {:pic, :main, self()}), do: Enum.split_with(rows(drawing), fn {_, _, bytes} -> is_binary(bytes) end)) end
    {made, later} = drawing.()
    assert length(made) in 16..18 and length(later) == 61 - length(made)
    # With no window the size does not change by itself. An input block of another size gives new images.
    :sys.replace_state(Vole, fn st -> put_in(st.opts[:size], {400, 640}) end)
    {keep, input} = Vole.Vk.Door.hold(300)
    :ok = Vole.scene(fn _ -> [] end, input: {keep, input, 300})
    :ok = Vole.scene(nil)
    # Not with `==` in the `assert`, because it writes the bytes of a miss.
    same = Vole.read() == {400, 640, for(<<b, g, r, a <- Vole.picture(items, {400, 640})>>, into: <<>>, do: <<r, g, b, a>>)}
    assert same
    assert length(elem(drawing.(), 0)) in 32..34
    Supervisor.stop(Demo)
  end

  test "a layout with rows that are too far away raises in its process" do
    for {layout, wrap} <- [{Text.layout("a", font: font(), width: 1.0e300, align: :end), & &1}, {Text.layout("a\nb", font: font(), line: 1.0e300), &{:group, [clip: {:rect, 0, 0, 90, 90}], [&1]}}] do
      assert_raise ArgumentError, fn -> Drawing.make([wrap.({:layout, 0, 0, layout, "000000", []})]) end
    end
  end

  test "a row that shows keeps its letters when the same text also stands below the picture" do
    many = for i <- 0..9, do: {:text, 10, 60 + i * 30, 20 + i, "000000", to_string(Enum.to_list(?!..?~)), font: font()}
    three = for y <- [20, 3000], do: {:text, 10, y, 14, "000000", "one\ntwo\nthree", font: font()}
    drawing = Drawing.make(many ++ three, keep: :twice, size: {1280, 800})
    assert {[_ | _], [_ | _], _} = Items.build(drawing, Items.new(%{}), 0)
  end

  # A process that shows this picture until the test ends, or until it gets a reason to end with.
  defp shows(items) do
    me = self()
    pid = spawn(fn -> :ok = Vole.show(items); send(me, {:shown, self()}); receive(do: ({:exit, why} -> exit(why))) end)
    receive do {:shown, ^pid} -> pid end
  end
  defp later(pid), do: with([{_, _, _, drawing}] <- :ets.lookup(Vole, {:pic, :main, pid}), do: Enum.count(rows(drawing), fn {_, _, bytes} -> not is_binary(bytes) end))
  # With no window the size does not change by itself. An input block of another size gives new images.
  defp size(size) do
    :sys.replace_state(Vole, fn st -> put_in(st.opts[:size], size) end)
    {keep, input} = Vole.Vk.Door.hold(300)
    :ok = Vole.scene(fn _ -> [] end, input: {keep, input, 300})
    :ok = Vole.scene(nil)
    Vole.read()
  end

  @tag skip: @skip
  test "a larger window shows the rows of all pictures, also when the image of the letters gets full" do
    open()
    # The rows below have letters that no other row has.
    all = for text <- ["abc", "def"], do: shows([{:layout, 10, 0, Text.layout(String.duplicate("one\n", 20) <> text, font: font(), size: 14, line: 20), "000000", []}])
    :sys.replace_state(Vole, fn st -> put_in(st.items.shelf, {1, 2040, 0}) end)
    size({400, 640})
    Process.sleep(100)
    assert Enum.map(all, &later/1) == [0, 0]
    Supervisor.stop(Demo)
  end

  @tag skip: @skip
  test "many pictures with slow rows hold up a larger window only one time" do
    open()
    # Each of the 1,000 letters below is another picture.
    text = Text.layout(String.duplicate("\n", 20) <> to_string(Enum.to_list(0x400..0x7FF)), font: font(), size: 30, line: 20)
    all = for _ <- 1..16, do: shows([{:layout, 10, 0, text, "000000", []}])
    {time, _} = :timer.tc(fn -> size({400, 640}) end)
    IO.puts("text: 16 pictures with slow rows took #{time} us in a larger window")
    # 16 waits of 30 ms are 480 ms.
    assert time < 400_000
    # The rows come later, one time for each picture.
    assert Enum.any?(1..100, fn _ -> Process.sleep(50); Enum.all?(all, &(later(&1) == 0)) end)
    Supervisor.stop(Demo)
  end

  @tag skip: @skip
  test "a process that ends as a helper of the graphics process does takes its picture along" do
    vole = open()
    pid = shows([{:rect, 0, 0, 9, 9, fill: "ffffff"}])
    send(pid, {:exit, {:grown, 1, 2, 3}})
    send(shows([{:rect, 0, 0, 9, 9, fill: "ffffff"}]), {:exit, {:grown, :main, pid, 3}})
    Process.sleep(50)
    assert :sys.get_state(vole).windows.main.pics == %{}
    Supervisor.stop(Demo)
  end

  test "letters of sizes that no text has any more go, also when they look the same" do
    for n <- 1..1500, do: Drawing.make([{:text, 10, 40, 20 + n * 1.0e-6, "000000", ". .", font: font()}], keep: :sizes)
    {_, kept} = Process.get({Vole.Letters, :sizes})
    assert map_size(kept.names) <= 512 and map_size(kept.pixels) < 10
  end

  test "letters that are much higher than their row show at the edges of the picture" do
    text = Text.layout(String.duplicate("Mg\n", 60), font: font(), size: 40, line: 8)
    # The g of the first row goes 8 pixels below its line, which is 2 pixels above the picture.
    assert [{{_, 0, _, _}, _, _} | _] = rows(Drawing.make([{:layout, 0, -20, text, "000000", []}], size: @size))
    drawing = Drawing.make([{:layout, 0, 0, text, "000000", []}], keep: :high, size: {400, 100})
    for high <- [100, 200], {_, {_, y}, bytes} <- rows(Drawing.grown(drawing, high)), y - 29 < high, do: assert(is_binary(bytes))
  end

  test "a text is laid out again when the index of the fonts was not ready" do
    texts = [{:text, 10, 20, 14, "000000", "one", font: font()}]
    ref = fn -> [{{ref, _, _, _}, _, _}] = rows(Drawing.make(texts, keep: :index)); ref end
    first = ref.()
    assert ref.() == first and Drawing.same?(Drawing.make(texts, keep: :index), :index)
    {layouts, kept} = Process.get({Vole.Letters, :index})
    Process.put({Vole.Letters, :index}, {Map.new(layouts, fn {key, l} -> {key, %{l | missing: [{0, 1, :indexing}]}} end), kept})
    # So Vole.show/2 does not skip it.
    refute Drawing.same?(%Drawing{}, :index)
    assert ref.() != first
  end

  test "a color behind the letters starts where they start" do
    text = Text.layout("one", font: font(), size: 14, spans: [{0, 3, back: "0000ff"}])
    assert [{:plain, <<10.75::float-little-32, _::binary>>} | _] = Drawing.make([{:layout, 10.75, 0, text, "000000", []}]).pieces
  end

  test "the text of cut: has the color of the text, and not that of a part that is cut away" do
    layout = &Text.layout("one two three four", [font: font(), size: 14, width: 60, rows: 1, cut: "…"] ++ &1)
    [{_, to, _, _, _, _}] = Text.rows(layout.([]))
    [{_, _, bytes}] = rows(Drawing.make([{:layout, 0, 20, layout.(spans: [{to, 18, color: "ff0000"}]), "000000", []}]))
    assert [_] = Enum.uniq(for <<_::binary-32, color::binary-16, _::binary-32 <- bytes>>, do: color)
  end

  @tag skip: @skip
  test "a letter of a hostile font does not hold up the graphics process" do
    vole = open()
    # 350 lines up and down over 330 pixels: just under the most work.
    file = Vole.Test.Fonts.change(File.read!(@font), %{"glyf" => wild(350), "loca" => for(i <- 0..6253, into: <<>>, do: <<if(i == 0, do: 0, else: byte_size(wild(350)))::32>>)})
    path = Path.join(System.tmp_dir!(), "vole-draw-#{System.unique_integer([:positive])}.ttf")
    File.write!(path, file)
    on_exit(fn -> File.rm(path) end)
    font = Text.font!(path)
    task = Task.async(fn -> :timer.tc(fn -> Vole.picture([{:text, 0, 200, 30, "ffffff", <<0xFFFD::utf8, 1::utf8>>, font: font}], @size) end) end)
    wait = fn wait, most ->
      {time, _} = :timer.tc(fn -> :sys.get_state(vole) end)
      case Task.yield(task, 5) do
        nil -> wait.(wait, max(most, time))
        {:ok, {needs, _}} -> {needs, max(most, time)}
      end
    end
    {needs, most} = wait.(wait, 0)
    IO.puts("text: a hostile letter took #{needs} us, and the graphics process answered in at most #{most} us")
    assert most < needs / 4
    Supervisor.stop(Demo)
  end
  test "a row for a file has the characters of each letter, and a check draws no letters" do
    letters = fn text, opts -> with({runs, _, _} <- text |> Text.layout([font: font()] ++ opts) |> Vole.Letters.text(0), do: for({:text, _, _, glyphs} <- runs, {_, _, characters} <- glyphs, do: characters)) end
    # A ligature, a letter of two glyphs, and a text that goes to the left.
    assert letters.("office x\u0302", []) == ["o", "ffi", "c", "e", " ", "x\u0302", nil]
    assert letters.("שלום", []) == ["ם", "ו", "ל", "ש"]
    # The words of `cut:` stand for no byte of the text.
    assert letters.("one two three four", width: 100, rows: 1, cut: "… or so") |> Enum.join() |> String.ends_with?("… or so")
    drawing = Vole.Drawing.make([{:text, 0, 20, 14, "000000", "Hi", font: font()}], letters: false)
    assert {[], letters, {_, texts}} = {drawing.pieces, drawing.letters, drawing.texts}
    assert {letters, map_size(texts)} == {%{}, 1}
    assert_raise ArgumentError, fn -> Vole.Drawing.make([{:text, 0, 20, 14, "red", "Hi", font: font()}], letters: false) end
  end

  test "a font can say that it must not go into a file" do
    font = Vole.Font.load!(@font)
    <<_::16, r::binary-6, _::16, more::binary>> = font.tables["OS/2"]
    closed = fn version, bits -> Vole.Font.closed(put_in(font.tables["OS/2"], <<version::16, r::binary, bits::16, more::binary>>)) end
    for {version, bits, no} <- [{4, 0, false}, {4, 4, false}, {4, 8, false}, {4, 2, true}, {1, 6, false}, {4, 0x100, true}, {4, 0x200, true}, {1, 0x300, false}], do: assert {bits, is_binary(closed.(version, bits))} == {bits, no}
    assert Vole.Font.title(font) == "DejaVuSans"
  end

  # A glyph with `n` points that go up and down.
  defp wild(n) do
    points = for i <- 1..n, do: {rem(i, 2), if(rem(i, 2) == 0, do: 22_000, else: -22_000)}
    <<1::16, 0::64, n - 1::16, 0::16, :binary.copy(<<1>>, n)::binary>> <> for({x, _} <- points, into: <<>>, do: <<x::16>>) <> for({_, y} <- points, into: <<>>, do: <<y::16>>) <> <<0::size(rem(n, 2) * 8)>>
  end
end
