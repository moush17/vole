# This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)

defmodule ManyTest.Places do
  use Vole.Shader
  defgpustruct Push, places: address(vec4), time: address(u32)

  # Four places in a row, which shake by up to 3 pixels with the clock. The third one is not a number.
  defshader :compute, shake(p :: push(Push)), size: 4 do
    i = global_id().x
    x = f32(i) * 25 + 10 + f32(p.time[0] &&& 3)
    store(p.places[i], vec4(if(i == 2, do: bitcast(u32(0x7FC00000), f32), else: x), 50, 0, 1))
  end
end

defmodule ManyTest do
  use ExUnit.Case
  alias Vole.{Card, Drawing}

  @skip Vole.TestSetup.skip()
  @dot {:circle, 0, 0, 9, fill: "ffffff"}
  defp floats(list), do: for(v <- list, into: <<>>, do: <<v::float-little-32>>)
  @nan <<0x7FC00000::little-32>>
  @endless <<0x7F800000::little-32>>

  test "all places are one draw, in one way" do
    places = for i <- 1..5, do: {i, i}
    assert [{:area, bytes, %{n: 5, pieces: 2}}] = Drawing.make([{:many, {:circle, 0, 0, 9, fill: "ffffff", stroke: {1, "000000"}}, places, []}]).pieces
    assert byte_size(bytes) == 160
    assert [{:full, _, %{pieces: 2}}] = Drawing.make([{:many, {:rect, 0, 0, 9, 9, fill: "ffffff", shadow: [{{0, 1}, 1, "000000"}]}, places, []}]).pieces
    assert [{:full, _, _}, {:plain, _}] = Drawing.make([{:group, [clip: {:rect, 0, 0, 5, 5}], [{:many, @dot, places, []}]}, @dot]).pieces
    assert [_, _] = Drawing.make([{:many, @dot, places, []}, {:many, @dot, places, []}]).pieces
    # Items beside it with the same way stay on their own.
    star = {:path, Vole.Path.points([{0, 0}, {9, 0}, {4, 9}]), fill: "ffffff"}
    assert [{:area, _}, {:area, _, %{n: 5}}, {:area, _}] = Drawing.make([star, {:many, @dot, places, []}, star, star]).pieces
    assert [{:full, _}, {:full, _, %{n: 5}}] = Drawing.make([{:group, [clip: {:rect, 0, 0, 5, 5}], [{:rect, 0, 0, 5, 5, fill: "000000"}, {:many, @dot, places, []}]}]).pieces
    assert Drawing.make([{:many, @dot, [], []}, {:many, @dot, "", []}, {:many, {:rect, 0, 0, 0, 9, fill: "ffffff"}, places, []}]).pieces == []
    # The path is exact up to the largest scale of a list and of bytes.
    step = fn places, opts -> [{_, <<_::binary-16, n::little-32, _::binary>>}] = Drawing.make([{:many, @dot, places, opts}]).shapes; n end
    assert step.([{0, 0, 0, 1}, {0, 0, 0, 50}], []) == step.(floats([0, 0, 0, 1, 0, 0, 0, -50]), [])
    assert step.([{0, 0, 0, 50}], []) == step.(floats([0, 0, 0, 1]), scale: 50) and step.([{0, 0}], []) < step.([{0, 0, 0, 50}], [])
  end

  test "a wrong :many raises, and so does one over a limit" do
    for {item, places, opts} <- [{:wrong, [], []}, {{:many, @dot, [], []}, [], []}, {{:group, [], [@dot]}, [], []}, {@dot, [{1}], []}, {@dot, [{0, nil}], []}, {@dot, [{0, 2_000_000}], []}, {@dot, [{0, 0, 0, 2_000_000}], []},
                                 {@dot, "short", []}, {@dot, {nil, 4}, []}, {@dot, [], [scale: -1]}, {@dot, [], [at: {0, 0}]}] do
      assert_raise ArgumentError, fn -> Drawing.make([{:many, item, places, opts}]) end
    end
    assert_raise ArgumentError, ~r/at most 1048576/, fn -> Drawing.make([{:many, @dot, :binary.copy(<<0>>, 1_048_577 * 16), []}]) end
    # Each place counts as many times as the shape has items.
    assert_raise ArgumentError, ~r/at most 1048576 items/, fn -> Drawing.make([{:many, {:circle, 0, 0, 0.1, fill: "ffffff", stroke: {0.1, "000000"}}, :binary.copy(floats([0, 0, 0, 1]), 600_000), []}]) end
    assert_raise ArgumentError, ~r/asks too much/, fn -> Drawing.make([{:many, @dot, :binary.copy(floats([0, 0, 0, 1000]), 10_000), []}], size: {1000, 1000}) end
    # A group that pulls the places flat makes the room of a pixel around each one as long as the picture, and a tiny place reads all curves of its path.
    many = :binary.copy(floats([0, 0, 0, 1]), 1_000_000)
    flat = &[{:group, [scale: {1, &1}], [{:many, {:rect, 0, 0, 1, 1, fill: "ffffff", turn: 0.785}, many, []}]}]
    assert_raise ArgumentError, ~r/asks too much/, fn -> Drawing.make(flat.(0.0002), size: {2560, 1440}) end
    assert Drawing.make(flat.(0.5), size: {2560, 1440})
    star = Vole.Path.points(for i <- 0..999, do: {50 + rem(i, 2) * 40 * :math.sin(i), 50 + 40 * :math.cos(i)})
    assert_raise ArgumentError, ~r/asks too much/, fn -> Drawing.make([{:many, {:path, star, fill: "ffffff"}, many, [scale: 0.001]}], size: {2560, 1440}) end
    # The same without a :many.
    column = Vole.Path.new(for y <- 0..495//5, step <- [from: {0, y}, line: {4, y}, line: {4, y + 4}, line: {0, y + 4}], do: step)
    flat = &Drawing.make([{:group, [scale: {1, &1}], List.duplicate({:path, column, fill: "ffffff", turn: 0.785}, 4000)}], size: {2560, 1440})
    assert_raise ArgumentError, ~r/asks too much/, fn -> flat.(0.0002) end
    assert flat.(0.5)
  end

  test "places with a part and a color of their own" do
    # One such place in a list, and all have 48 bytes. The color stands beside the alpha.
    assert [{:area, _, %{each: 3, n: 2, data: data}}] = Drawing.make([{:many, @dot, [{1, 2}, {3, 4, 5, 6, nil, "ff000080"}], []}]).pieces
    assert data == floats([1, 2, 0, 1, 0, 0, 0, 0, 1, 1, 1, 1, 3, 4, 5, 6, 0, 0, 0, 0, 1, 0, 0, 128 / 255])
    assert [{:area, _, %{each: 3, data: ^data, limit: 6.0}}] = Drawing.make([{:many, @dot, data, own: true}]).pieces
    assert [{:area, _, %{each: 1, n: 6}}] = Drawing.make([{:many, @dot, data, []}]).pieces
    assert [{:area, _, %{each: 3, n: 1}}] = Drawing.make([{:many, @dot, [{1, 2}], own: true}]).pieces
    for {places, opts, sentence} <- [{[{0, 0, 0, 1, {0, 0, 1, 1}, nil}], [], ~r/only an image has parts/}, {[{0, 0, 0, 1, nil, "red"}], [], ~r/not a color/}, {[{0, 0, 0, nil, nil, nil}], [], ~r/number/}, {[{0, 0, 0, 1, nil}], [], ~r/a place of :many is/},
                                     {binary_part(data, 0, 64), [own: true], ~r/48 for each place with own: true/}, {data, [own: 1], ~r/true or false/}] do
      assert_raise ArgumentError, sentence, fn -> Drawing.make([{:many, @dot, places, opts}]) end
    end
    # In a file: its own color for a shape.
    svg = Vole.svg([{:many, @dot, [{20, 20, 0, 1, nil, "ff0000"}, {50, 20, 0, 1, nil, "00ff0080"}, {80, 20, 0, 1, nil, "00000000"}], []}], {100, 40})
    assert svg =~ "ff0000" and svg =~ "00ff00" and length(String.split(svg, "00ff00")) == 2
    assert <<"%PDF", _::binary>> = Vole.pdf([{[{:many, @dot, data, own: true}], {100, 40}}])
    sky = {:rect, 0, 0, 9, 9, fill: {:gradient, {:line, {0, 0}, {9, 0}}, [{0, "ff0000"}, {1, "0000ff"}], []}}
    assert_raise ArgumentError, ~r/color of its own on an image, an emoji, a gradient/, fn -> Vole.svg([{:many, sky, [{0, 0, 0, 1, nil, "ff0000"}], []}], {100, 40}) end
  end

  test "a text and a shape in a file take the color of a place, and nothing of its part" do
    font = Vole.Text.font!(Path.join(__DIR__, "fonts/DejaVuSans.ttf"))
    svg = &Vole.svg([{:many, &1, &2, &3}], {100, 40})
    # Letters take the color, and the words for search have none.
    text = fn color, places -> svg.({:text, 0, 0, 18, color, "a", font: font}, places, []) end
    assert text.("ffffff", [{20, 20, 0, 1, nil, "ff0000"}]) == text.("ff0000", [{20, 20}])
    assert "%PDF" <> _ = Vole.pdf([{[{:many, {:text, 0, 0, 18, "ffffff", "a", font: font}, [{20, 20, 0, 1, nil, "ff0000"}], []}], {100, 40}}])
    # Nobody reads the part of a shape.
    assert svg.(@dot, floats([20, 20, 0, 1]) <> @nan <> @endless <> floats([0, 0, 1, 0, 0, 1]), own: true) == svg.(@dot, [{20, 20, 0, 1, nil, "ff0000"}], [])
  end

  @tag skip: @skip
  test "the card draws each place with its part and its color, as an item of its own" do
    Vole.TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: ManyTest.S)
    {:ok, _} = Vole.open(supervisor: ManyTest.S, window: false, size: {100, 100}, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{})
    log = ExUnit.CaptureLog.capture_log(fn ->
      # Four squares of 8 x 8 in one image, with other pixels in each of them.
      pixels = for y <- 0..15, x <- 0..15, into: <<>>, do: <<if(x < 8, do: 255, else: 90), if(y < 8, do: 255, else: 90), rem(x * 7 + y * 3, 8) * 30, 255>>
      parts = for y <- [0, 8], x <- [0, 8], do: {x, y, 8, 8}
      far = fn a, b -> Enum.zip_reduce(:binary.bin_to_list(a), :binary.bin_to_list(b), 0, fn a, b, m -> max(m, abs(a - b)) end) end
      places = for i <- 0..8, do: {15 + rem(i, 3) * 30, 15 + div(i, 3) * 30, i * 0.7, 0.8 + i * 0.2, Enum.at(parts ++ [nil], rem(i, 5)), if(i != 4, do: Enum.at(["ffffff", "ffffff80", "ffffff40"], rem(i, 3)))}
      bytes = fn places -> [{_, _, %{data: data}}] = Drawing.make([{:many, {:image, -8, -8, 16, 16, hd(places) |> elem(6), []}, Enum.map(places, &Tuple.delete_at(&1, 6)), []}]).pieces; data end
      for mipmaps <- [false, true], filter <- [:linear, :nearest, :cubic], clip <- [[], [clip: {:rect, 5, 5, 90, 90, radius: 20}]] do
        image = Card.image({16, 16, pixels}, mipmaps: mipmaps)
        item = &{:image, -8, -8, 16, 16, image, [filter: filter, alpha: 0.9 * &2] ++ if(&1, do: [part: &1], else: [])}
        one = for {x, y, turn, scale, part, color} <- places, do: {:group, [at: {x, y}, turn: turn, scale: scale], [item.(part, case color do "ffffff80" -> 128 / 255; "ffffff40" -> 64 / 255; _ -> 1 end)]}
        one = Vole.picture([{:group, clip, one}], {100, 100})
        many = &Vole.picture([{:group, clip, [{:many, item.(nil, 1), &1, &2}]}], {100, 100})
        assert far.(one, many.(places, [])) <= 3
        data = bytes.(for p <- places, do: Tuple.insert_at(p, 6, image))
        assert many.(data, own: true) == many.(places, [])
        # The third to the fifth place of a buffer.
        buffer = Card.buffer(data)
        [a, b] = for places <- [{buffer, 2, 3}, binary_part(data, 96, 144)] do
          :ok = Vole.show([{:group, clip, [{:many, item.(nil, 1), places, own: true, scale: 3}]}])
          Vole.read()
        end
        assert a == b
        assert_raise ArgumentError, ~r/no 8 places of :many after the first 2\. Each one has 48 bytes/, fn -> Vole.show([{:many, item.(nil, 1), {buffer, 2, 8}, own: true}]) end
        # Wrong numbers in the bytes: no such place is there, and a part outside of the image is none.
        good = [50, 50, 0, 1, 0, 0, 8, 8, 1, 1, 1, 1]
        bad = for i <- 0..11, wrong <- [@nan, @endless, floats([1.0e8]), floats([-3.0e38])], into: <<>>, do: floats(Enum.take(good, i)) <> wrong <> floats(Enum.drop(good, i + 1))
        assert many.(bad <> floats([50, 50, 0, 1, 9, 0, 8, 8, 1, 1, 1, 1]) <> data, own: true, scale: 3) == many.(data, own: true, scale: 3)
      end
      # Tiles beside each other show what is below them when the camera is between two pixels, and with one pixel over each other they do not.
      red = for y <- 0..31, x <- 0..31, into: <<>>, do: if(x in 8..23 and y in 8..23, do: <<255, 255, 255, 255>>, else: <<255, 0, 0, 255>>)
      tiles = for y <- 0..9, x <- 0..9, into: <<>>, do: floats([x * 16, y * 16, 0, 1, 8, 8, 16, 16, 1, 1, 1, 1])
      clean? = fn more, camera ->
        tile = {:image, -more / 2, -more / 2, 16 + more, 16 + more, Card.image({32, 32, red}), []}
        Vole.picture([{:group, camera, [{:many, tile, tiles, own: true}]}], {100, 100}) == :binary.copy(<<255>>, 40_000)
      end
      assert clean?.(0, at: {-16, -9}) and not clean?.(0, at: {-16.4, -9.7})
      for camera <- [[at: {-16.4, -9.7}], [at: {-16.5, -9.5}], [at: {-9.1, -8.2}, scale: 1.37], [at: {-30.2, -30.4}, turn: 0.3, around: {80, 80}]], do: assert(clean?.(1, camera))
      # A color of its own on a shape, below the opacity of a group.
      image = Card.image({16, 16, pixels})
      red = Vole.picture([{:group, [opacity: 0.5], [{:many, @dot, [{20, 20, 0, 1, nil, "ff0000"}, {60, 20, 0, 2, nil, "00ff0080"}], []}]}], {100, 100})
      assert far.(red, Vole.picture([{:many, {:circle, 0, 0, 9, fill: "ff000080"}, [{20, 20}], []}, {:many, {:circle, 0, 0, 9, fill: "00ff0040"}, [{60, 20, 0, 2}], []}], {100, 100})) <= 5
      assert_raise ArgumentError, ~r/inside of the image with 16 x 16/, fn -> Vole.show([{:many, {:image, 0, 0, 8, 8, image, []}, [{0, 0, 0, 1, {9, 0, 8, 8}, nil}], []}]) end
      # Files have the parts and an alpha, and no color on an image.
      svg = Vole.svg([{:many, {:image, 0, 0, 8, 8, image, []}, [{0, 0, 0, 1, {0, 0, 8, 8}, nil}, {9, 0, 0, 1, {8, 0, 8, 8}, "ffffff80"}, {18, 0, 0, 1, {8, 0, 8, 8}, nil}], []}], {100, 40})
      assert length(String.split(svg, "data:image/png")) == 3
      # As floats of 32 bits, 0.7 and 15.3 are a little more than 16, and the card adds them with 32 bits too. A part over the edge or with no number shows nothing.
      file = fn places, opts -> Vole.svg([{:many, {:image, 0, 0, 8, 8, image, []}, places, opts}], {100, 40}) =~ "data:image/png" end
      assert file.([{0, 0, 0, 1, {0.7, 0, 15.3, 8}, nil}], [])
      refute file.(floats([0, 0, 0, 1, 1, 0, 16, 8, 1, 1, 1, 1]), own: true) or file.(floats([0, 0, 0, 1, 0, 0]) <> @nan <> floats([8, 1, 1, 1, 1]), own: true)
      assert_raise ArgumentError, ~r/color of its own on an image/, fn -> Vole.pdf([{[{:many, {:image, 0, 0, 8, 8, image, []}, [{0, 0, 0, 1, nil, "ff0000"}], []}], {100, 40}}]) end
    end)
    refute log =~ "Vulkan's test layer"
    Vole.close()
  end

  @tag skip: @skip
  test "the card draws each place as an item of its own, and nothing at a place that is not a number" do
    Vole.TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: ManyTest.S)
    {:ok, _} = Vole.open(supervisor: ManyTest.S, window: false, size: {100, 100}, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{})
    size = {100, 100}
    log = ExUnit.CaptureLog.capture_log(fn ->
      places = for i <- 0..8, do: {15 + rem(i, 3) * 30, 15 + div(i, 3) * 30, i * 0.7, 0.4 + i * 0.2}
      item = {:rect, -10, -5, 20, 10, fill: "2f80ed80", stroke: {2, "ffffff"}, turn: 0.3, at: {2, 1}}
      outer = [at: {50, 50}, turn: 0.2, scale: 0.8, around: {50, 50}, clip: {:rect, 5, 5, 90, 90, radius: 20}]
      one = Vole.picture([{:group, outer, for({x, y, turn, scale} <- places, do: {:group, [at: {x, y}, turn: turn, scale: scale], [item]})}], size)
      many = &Vole.picture([{:group, outer, [{:many, item, &1, []}]}], size)
      bytes = floats(Enum.flat_map(places, &Tuple.to_list/1))
      assert many.(places) == many.(bytes)
      assert Enum.zip_reduce(:binary.bin_to_list(one), :binary.bin_to_list(many.(bytes)), 0, fn a, b, m -> max(m, abs(a - b)) end) <= 3
      # A text at each place is the same as in a group that turns, also with a gradient.
      word = {:text, -10, 5, 14, {:gradient, {:line, {-10, 0}, {10, 0}}, [{0, "ff0000"}, {1, "0000ff"}], []}, "Vole", [font: Vole.Text.font!(Path.join(__DIR__, "fonts/DejaVuSans.ttf"))]}
      text = Vole.picture([{:group, outer, for({x, y, turn, scale} <- places, do: {:group, [at: {x, y}, turn: turn, scale: scale], [word]})}], size)
      moved = Vole.picture([{:group, outer, [{:many, word, places, []}]}], size)
      assert text != :binary.copy(<<0, 0, 0, 0>>, 10_000)
      assert Enum.zip_reduce(:binary.bin_to_list(text), :binary.bin_to_list(moved), 0, fn a, b, m -> max(m, abs(a - b)) end) <= 3
      # A white text takes the color of its place.
      word = fn color -> {:text, -10, 5, 14, color, "Vole", [font: Vole.Text.font!(Path.join(__DIR__, "fonts/DejaVuSans.ttf"))]} end
      colors = Enum.zip(places, Stream.cycle(["ff0000", "00ff0080", "2f80ed"]))
      text = Vole.picture([{:group, outer, for({{x, y, turn, scale}, color} <- colors, do: {:group, [at: {x, y}, turn: turn, scale: scale], [word.(color)]})}], size)
      moved = Vole.picture([{:group, outer, [{:many, word.("ffffff"), for({{x, y, turn, scale}, color} <- colors, do: {x, y, turn, scale, nil, color}), []}]}], size)
      assert Enum.zip_reduce(:binary.bin_to_list(text), :binary.bin_to_list(moved), 0, fn a, b, m -> max(m, abs(a - b)) end) <= 3
      # Any numbers in the bytes.
      bad = for i <- 0..3, wrong <- [@nan, @endless, floats([1.0e8]), floats([-3.0e38])], into: <<>>, do: binary_part(floats([50, 50, 0, 1]), 0, i * 4) <> wrong <> binary_part(floats([50, 50, 0, 1]), i * 4, 12 - i * 4)
      assert many.(bad <> bytes <> bad <> floats([50, 50, 0, 0])) == many.(bytes)
      for <<b::binary-1600 <- :rand.seed_s(:exsss, 1) |> then(&:rand.bytes_s(8000, &1)) |> elem(0)>>, do: Vole.picture([{:many, {:circle, 0, 0, 3, fill: "ffffff", stroke: {1, "ff0000"}}, b, [scale: 1]}], size)

      # A compute pass of the scene writes the places in each frame.
      buffer = Card.buffer(64)
      :ok = Vole.scene([{:compute, ManyTest.Places.shake(), groups: {1, 1, 1}, push: %ManyTest.Places.Push{places: buffer, time: :time}, writes: [buffer]}, {:render, []}])
      :ok = Vole.show([{:many, @dot, {buffer, 4}, []}])
      row = fn -> with({_, _, bytes} <- Vole.read(), do: for(x <- [12, 37, 62, 87], do: :binary.at(bytes, (50 * 100 + x) * 4))) end
      assert row.() == [255, 255, 0, 255]
      image = Card.image({4, 4}, format: :rgba8)
      assert_raise ArgumentError, ~r/are in a buffer/, fn -> Vole.show([{:many, @dot, {%Card.Buffer{id: image.id}, 1}, []}]) end
      assert_raise ArgumentError, ~r/no 5 places/, fn -> Vole.show([{:many, @dot, {buffer, 5}, []}]) end
      # The old frames keep a buffer that is free, and the next one leaves the item out.
      :ok = Vole.scene(nil)
      :ok = Card.free(buffer)
      assert row.() == [0, 0, 0, 0]
      assert_raise ArgumentError, ~r/is free already/, fn -> Vole.show([{:many, @dot, {buffer, 4}, []}]) end
    end)
    refute log =~ "Vulkan's test layer"
    assert log =~ "a picture has a :many with the buffer"
    Vole.close()
  end
end
