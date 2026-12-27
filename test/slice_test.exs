# An image in nine parts, `slice:` of `Vole.Items`. The formulas are held against the pictures of Skia in another place. This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)

defmodule SliceTest do
  use ExUnit.Case
  import ExUnit.CaptureLog

  @skip Vole.TestSetup.skip()
  @moduletag skip: @skip
  @slice [slice: {4, 4, 4, 4}]
  @red {255, 0, 0, 255}
  @green {0, 255, 0, 255}
  @blue {0, 0, 255, 255}
  @white {255, 255, 255, 255}

  setup do
    Vole.TestSetup.no_demo()
    {:ok, _} = start_supervised(%{id: S, start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: SliceTest.S]]}, type: :supervisor})
    if !@skip, do: {:ok, _} = Vole.open(supervisor: SliceTest.S, window: false, size: {80, 60}, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{})
    :ok
  end

  # 12 x 12 pixels: the corners of 4 x 4 are red with one white pixel, the sides are green, and the middle is blue.
  defp frame(opts \\ []), do: Vole.Card.image({12, 12, for(y <- 0..11, x <- 0..11, into: <<>>, do: color(x, y))}, opts)
  defp color(x, y) when x in [1, 10] and y in [1, 10], do: <<255, 255, 255, 255>>
  defp color(x, y) when x in 4..7 and y in 4..7, do: <<0, 0, 255, 255>>
  defp color(x, y) when x in 4..7 or y in 4..7, do: <<0, 255, 0, 255>>
  defp color(_, _), do: <<255, 0, 0, 255>>
  defp picture(items, size) do
    log = capture_log(fn -> send(self(), {:bytes, Vole.picture(List.wrap(items), size)}); Vole.Card.stats() end)
    refute log =~ "Vulkan's test layer", log
    receive do {:bytes, bytes} -> bytes end
  end
  defp see(items, {wide, _} = size, wants) do
    bytes = picture(items, size)
    for {x, y, want} <- wants, <<b, g, r, a>> <- [binary_part(bytes, (y * wide + x) * 4, 4)], do: assert({x, y, {r, g, b, a}} == {x, y, want})
  end

  test "the corners keep their size, and the sides and the middle grow" do
    for opts <- [[], [mipmaps: true]], a = frame(opts), filter <- [:linear, :nearest], own = [{:filter, filter} | @slice] do
      see({:image, 10, 10, 60, 40, a, own}, {80, 60}, [{10, 10, @red}, {11, 11, @white}, {68, 48, @white}, {13, 13, @red}, {14, 13, @green}, {65, 13, @green}, {66, 13, @red}, {13, 14, @green},
        {14, 14, @blue}, {65, 45, @blue}, {66, 45, @green}, {13, 45, @green}, {13, 46, @red}, {9, 20, {0, 0, 0, 0}}])
      # Two times as large, also through a :many.
      image = {:image, 0, 0, 40, 30, a, own}
      for item <- [{:group, [scale: 2], [image]}, {:many, image, [{0, 0, 0, 2}], []}],
        do: see(item, {80, 60}, [{7, 7, @red}, {8, 7, @green}, {71, 7, @green}, {72, 7, @red}, {8, 8, @blue}, {71, 51, @blue}, {72, 52, @red}])
    end
  end

  test "an item smaller than its corners, and sides of 0" do
    a = frame()
    # The corners meet, and nothing of the middle shows.
    see({:image, 0, 0, 4, 40, a, @slice}, {4, 40}, [{0, 3, @red}, {3, 3, @red}, {0, 4, @green}, {3, 35, @green}, {1, 36, @red}])
    for <<b, g, r, a <- picture({:image, 0, 0, 5, 5, a, @slice}, {5, 5})>>, do: assert({b == g, r, a} == {true, 255, 255})
    # With four zeros it is the image itself, and one side alone grows with the middle.
    pairs = Enum.zip(for(<<v <- picture({:image, 0, 0, 36, 36, a, slice: {0, 0, 0, 0}}, {36, 36})>>, do: v), for(<<v <- picture({:image, 0, 0, 36, 36, a, []}, {36, 36})>>, do: v))
    assert Enum.all?(pairs, fn {a, b} -> abs(a - b) <= 1 end)
    see({:image, 0, 0, 40, 12, a, part: {4, 0, 8, 12}, slice: {0, 4, 4, 4}}, {40, 12}, [{0, 0, @green}, {35, 0, @green}, {36, 0, @red}, {0, 6, @blue}, {39, 6, @green}])
  end

  test "a middle under one pixel does not show, and no color of it comes between two corners" do
    for opts <- [[], [mipmaps: true]], a = frame(opts) do
      see({:image, 0.5, 0, 8.01, 40, a, @slice}, {9, 40}, [{3, 0, @red}, {4, 0, @red}, {4, 3, @red}, {5, 0, @red}, {4, 20, @green}, {4, 39, @red}])
      see({:image, 0, 0.5, 40, 8.01, a, @slice}, {40, 9}, [{0, 3, @red}, {0, 4, @red}, {3, 4, @red}, {0, 5, @red}, {20, 4, @green}, {39, 4, @red}])
      # One of exactly one pixel shows, and one beside a side of 0 has no other color.
      see({:image, 0, 0, 9, 40, a, @slice}, {9, 40}, [{3, 0, @red}, {4, 0, @green}, {4, 20, @blue}, {5, 0, @red}])
      see({:image, 0, 0, 4.6, 40, a, part: {0, 0, 8, 12}, slice: {4, 4, 0, 4}}, {4, 40}, [{0, 0, @red}, {3, 0, @red}, {3, 20, @green}])
    end
  end

  test "an item that turns shows no line between its parts" do
    white = Vole.Card.image({12, 12, :binary.copy(<<255>>, 576)}, mipmaps: true)
    for turn <- [0.1, 0.7, 2.0], scale <- [0.5, 1, 2] do
      bytes = picture([{:rect, 0, 0, 200, 200, fill: "000000"}, {:image, -45.3, -35.2, 90.6, 70.4, white, [at: {100, 100}, around: {0, 0}, turn: turn, scale: scale] ++ @slice}], {200, 200})
      {c, s} = {:math.cos(turn), :math.sin(turn)}
      dark = for y <- 0..199, x <- 0..199, {p, q} = {x - 99.5, y - 99.5}, abs(p * c + q * s) < 45 * scale - 2, abs(q * c - p * s) < 35 * scale - 2, binary_part(bytes, (y * 200 + x) * 4, 4) != <<255, 255, 255, 255>>, do: {x, y}
      assert dark == []
    end
  end

  test "a wrong slice says what is wrong" do
    a = frame()
    make = fn opts -> Vole.picture([{:image, 0, 0, 40, 40, a, opts}], {40, 40}) end
    for {slice, why} <- [{{4, 4, 4}, ~r/slice: is {left, top, right, bottom} in pixels/}, {4, ~r/slice: is {left/}, {{6, 0, 6, 0}, ~r/at least one pixel between them.*12 x 12 pixels/}, {{-1, 0, 0, 0}, ~r/no number under 0/}, {{:a, 0, 0, 0}, ~r/number/}],
      do: assert_raise(ArgumentError, why, fn -> make.(slice: slice) end)
    assert_raise ArgumentError, ~r/8 x 8 pixels/, fn -> make.(part: {0, 0, 8, 8}, slice: {4, 4, 4, 4}) end
    assert_raise ArgumentError, ~r/slice: cannot stand at places of :many/, fn -> Vole.picture([{:many, {:image, 0, 0, 40, 40, a, @slice}, [{0, 0, 0, 1, nil, "ff0000"}], []}], {40, 40}) end
  end

  test "a file has up to nine images for it" do
    a = frame()
    parts = fn box, opts -> with({x, y, w, h} <- box, do: Vole.Pages.file(fn -> for({:image, _, box, part, _, _, _} <- Vole.Pages.calls([{:image, x, y, w, h, a, opts}], {100, 100}), do: {box, part}) end)) end
    all = parts.({5, 5, 60, 40}, @slice)
    assert length(all) == 9
    for {{x, y, w, h}, {u, v, s, t}} <- [{{5, 5, 4, 4}, {0, 0, 4, 4}}, {{9, 5, 52, 4}, {4, 0, 4, 4}}, {{9, 9, 52, 32}, {4, 4, 4, 4}}, {{61, 41, 4, 4}, {8, 8, 4, 4}}], do: assert(Enum.any?(all, &(&1 == {{x, y, w, h}, {u, v, s, t}})))
    # A side of 0 has no image, and so has a middle with no room. Two corners share this room.
    assert length(parts.({5, 5, 60, 40}, slice: {0, 4, 0, 4})) == 3
    assert [{{5, 5, 3.0, 4}, {0, 0, 4, 4}}, {{8.0, 5, 3.0, 4}, {8, 0, 4, 4}} | rest] = parts.({5, 5, 6, 40}, @slice)
    assert length(rest) == 4
    # The nine images count at each place, also when more than one :many has them.
    places = fn n -> :binary.copy(<<1.0::float-little-32, 1.0::float-little-32, 0.0::float-little-32, 1.0::float-little-32>>, n) end
    many = fn n -> {:many, {:image, 5, 5, 60, 40, a, @slice}, places.(n), []} end
    for items <- [[many.(120_000)], [many.(100), many.(116_500)]], write <- [&Vole.svg(&1, {100, 100}), &Vole.pdf([{&1, {100, 100}}])],
      do: assert_raise(ArgumentError, ~r/at most 1048576 .*nine/, fn -> write.(items) end)
    assert length(parts.({5, 5, 60, 40}, [])) == 1
    assert Vole.svg([{:image, 5, 5, 60, 40, a, @slice}], {100, 100}) =~ "<image "
    assert Vole.pdf([{[{:image, 5, 5, 60, 40, a, @slice}], {100, 100}}]) =~ "%PDF"
  end
end
