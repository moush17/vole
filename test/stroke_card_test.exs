# This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)

# The long lines whose outline the card makes, against the outline of `Vole.Path.Stroke`.
defmodule StrokeCardTest do
  use ExUnit.Case
  import ExUnit.CaptureLog
  alias Vole.{Drawing, Sums}

  @skip Vole.TestSetup.skip()
  @size {300, 200}
  @red "c0392b"

  defp steps([first | rest]), do: [{:from, first} | for(p <- rest, do: {:line, p})]
  defp line(points, {width, opts}, more \\ []), do: {:path, steps(points), [stroke: {width, more[:color] || @red, opts}] ++ Keyword.delete(more, :color)}
  # The same line from Elixir. It is 16 times larger with a scale of 1/16, so its curves are 16 times nearer to a circle. A second part outside of the picture keeps it off the card.
  defp elixir(points, {width, opts}, more) do
    steps = steps(for {x, y} <- points, do: {16 * x, 16 * y}) ++ [from: {-90_000, -90_000}, line: {-90_000, -89_999}]
    {sx, sy} = with(s when is_number(s) <- more[:scale] || 1, do: {s, s})
    {:path, steps, [stroke: {16 * width, more[:color] || @red, opts}, scale: {sx / 16, sy / 16}] ++ Keyword.drop(more, [:color, :scale])}
  end
  defp on_card?({:path, steps, opts}), do: with({width, _, more} <- opts[:stroke], do: Sums.line(steps, {width, more}, 1) != nil)
  defp far(a, b), do: Enum.zip_reduce(:binary.bin_to_list(a), :binary.bin_to_list(b), 0, &max(abs(&1 - &2), &3))
  defp same(points, stroke, more \\ [], around \\ & &1, other \\ []) do
    {card, other} = {line(points, stroke, more), elixir(points, stroke, Keyword.merge(more, other))}
    assert on_card?(card) and not on_card?(other)
    {a, b} = {Vole.picture(around.([card]), @size), Vole.picture(around.([other]), @size)}
    assert Enum.uniq(for <<p::32 <- b>>, do: p) |> length() > 2
    far(a, b) <= 2 || flunk("#{far(a, b)} away with #{inspect(stroke)} #{inspect(more)}")
  end

  # The validation layer must say nothing.
  defp quiet(work) do
    log = capture_log(fn -> work.(); Vole.Card.stats() end)
    refute log =~ "Vulkan's test layer", log
  end

  defp wave(n), do: for(i <- 0..(n - 1), do: {10 + 280 * i / (n - 1), 100 + 60 * :math.sin(i / 9) + 20 * :math.sin(i * 1.7)})
  # Lines from side to side with sharp and flat turns, to the left and to the right.
  defp wild(n), do: (:rand.seed(:exsss, {1, 2, 3}); for(_ <- 1..n, do: {300 * :rand.uniform(), 200 * :rand.uniform()}))
  # Many points that are near to each other for a wide line.
  defp curl(n), do: for(i <- 0..(n - 1), a = i / 8, do: {150 + (20 + i / 3) * :math.cos(a), 100 + (10 + i / 4) * :math.sin(a)})
  # A few sharp turns, and the last line in parts, so there are enough points.
  defp corners, do: [{40, 160}, {90, 40}, {120, 150}, {200, 30}, {190, 120}] ++ for(i <- 1..14, do: {190 + 5 * i, 120 + 2.5 * i})

  setup_all do
    if !@skip do
      Vole.TestSetup.no_demo()
      {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: StrokeCardTest.S)
      {:ok, _} = Vole.open(supervisor: StrokeCardTest.S, window: false, size: @size, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{})
      # Before the next file opens it.
      on_exit(fn -> try do Supervisor.stop(StrokeCardTest.S) catch :exit, _ -> :ok end end)
    end
    :ok
  end

  @tag skip: @skip
  test "thin and wide lines with all joins and caps are the same as from Elixir" do
    quiet(fn ->
      for points <- [wave(200), curl(100), corners()], width <- [0.4, 1, 3, 14, 40], {join, cap} <- [round: :round, miter: :square, bevel: :butt], do: same(points, {width, join: join, cap: cap})
      for join <- [:round, :miter, :bevel], do: same(wild(70), {3, join: join})
      same(corners(), {20, miter: 1.5, start_cap: :round, end_cap: :square})
      same(corners(), {20, miter: 20})
    end)
  end

  @tag skip: @skip
  test "transparent, with a gradient, in a place with a turn and a scale, and in a clip" do
    quiet(fn ->
      for {width, more} <- [{14, color: "c0392b80"}, {14, color: {:gradient, {:line, {0, 0}, {0, 200}}, [{0, "2f80ed"}, {1, "f1c40f80"}], []}}, {5, at: {30, -40}, turn: 0.4, scale: 0.8}, {5, at: {-50, -70}, turn: 0.1, scale: 1.7}, {9, at: {300, 20}, scale: {-1, 0.7}}] do
        # A gradient stands in the numbers of the item, which are 16 times larger there.
        other = if(is_tuple(more[:color]), do: [color: {:gradient, {:line, {0, 0}, {0, 3200}}, [{0, "2f80ed"}, {1, "f1c40f80"}], []}], else: [])
        for points <- [wave(100), corners()], do: same(points, {width, join: :round, cap: :round}, more, & &1, other)
      end
      same(corners(), {14, cap: :square}, [], &[{:group, [clip: {:rect, 90, 30, 120, 120, radius: 60}], &1}])
      # Two lines with other items between them, each over the ones before.
      items = fn make -> [{:rect, 20, 20, 200, 90, fill: "2f80ed"}, make.(wave(80), {9, []}, color: "c0392b80"), {:path, [from: {0, 0}, line: {290, 20}, line: {40, 190}], fill: "0a5a6180"}, make.(wave(65), {5, join: :round}, color: "f1c40f80")] end
      assert far(Vole.picture(items.(&line/3), @size), Vole.picture(items.(&elixir/3), @size)) <= 2
    end)
  end

  @tag skip: @skip
  test "a turn of 180 degrees has one soft edge, as the end of a line has" do
    there = for(i <- 0..70, do: {60 + 2 * i, 100})
    # The way back lies on the way there, and so do their soft edges. So only the turn counts.
    turn = fn item -> for(<<_::binary-800, right::binary-400 <- Vole.picture([item], @size)>>, into: <<>>, do: right) end
    quiet(fn ->
      for {join, cap} <- [round: :round, miter: :butt, bevel: :butt], do: assert(far(turn.(line(there ++ [{70, 100}], {40.5, join: join})), turn.(elixir(there, {40.5, cap: cap}, []))) <= 2)
    end)
  end

  test "only a long line with right numbers goes to the card, and a wrong one raises" do
    make = fn item -> [{way, _}] = Drawing.make([item]).pieces; {way, on_card?(item)} end
    assert make.(line(wave(16), {3, []})) == {:sum, true}
    for item <- [line(wave(15), {3, []}), line(wave(80), {3, dash: [4, 2]}), {:path, steps(wave(80)) ++ [close: true], stroke: {3, @red, []}}, line([{70_000, 0} | wave(80)], {3, []})], do: assert(make.(item) == {:sum, false})
    refute on_card?(line(wave(80), {30_000, []}))
    # No wrong step or number of the old way comes through.
    for bad <- [{:nan, 1}, {1, nil}, {1.0e300, 1}, {1, -10 ** 400}, 5], do: assert_raise(ArgumentError, fn -> make.({:path, [{:from, {0, 0}} | for(p <- wave(80) ++ [bad], do: {:line, p})], stroke: {3, @red}}) end)
    for {width, opts} <- [{-1, []}, {:a, []}, {10 ** 400, []}, {3, join: :no}, {3, cap: :no, start_cap: :butt, end_cap: :butt}, {3, end_cap: nil}, {3, miter: 0.5}, {3, miter: 1.0e300}, {3, dash: :no}, {3, offset: :no}, {3, no: 1}], do: assert_raise(ArgumentError, fn -> make.(line(wave(80), {width, opts})) end)
    # At each corner of this line the card has work for a large part of the picture, also when the line itself is thin.
    around = for _ <- 1..5000, p <- [{0, 0}, {1920, 0}, {1920, 1080}, {0, 1080}], do: p
    assert_raise ArgumentError, ~r/this picture asks too much of the card/, fn -> Drawing.make([line(around, {1, join: :bevel})], size: {1920, 1080}) end
    # So near to each other that they are equal in 32 bits.
    refute on_card?(line(for(i <- 1..80, do: {60_000 + i / 100_000, 60_000}), {30, []}))
    assert_raise ArgumentError, ~r/lists of steps of a picture have at most/, fn -> make.(line(for(i <- 1..200_000, do: {rem(i, 300), rem(i, 7)}), {3, join: :round})) end
  end

  @tag skip: @skip
  test "hostile points and widths draw" do
    drawn = fn item -> assert on_card?(item); [item] |> Vole.picture(@size) |> :binary.bin_to_list() |> Enum.sum() end
    blank = [] |> Vole.picture(@size) |> :binary.bin_to_list() |> Enum.sum()
    quiet(fn ->
      far = for(i <- 1..80, do: {if(rem(i, 2) == 0, do: 65_536, else: -65_536), if(rem(i, 3) == 0, do: 65_536, else: -65_536)})
      for width <- [0, 1.0e-300, 3, 4000], {join, cap} <- [round: :round, miter: :square], points <- [far, wave(80), for(i <- 1..80, do: {60_000 + i / 10, 60_000}), for(i <- 1..80, do: {100, 100 + rem(i, 2)})], do: drawn.(line(points, {width, join: join, cap: cap}))
      assert drawn.(line(wave(80), {0, join: :round})) == blank
      assert drawn.(line(wave(80), {4000, join: :round})) > 50 * 60_000
      # A line that is out of the picture, and one in a place without a size.
      assert drawn.(line(wave(80), {3, []}, at: {5000, 0})) == blank
      assert drawn.(line(wave(80), {3, []}, scale: {1, 0})) == blank
      assert drawn.(line(wave(100_000), {2, join: :round})) > blank
      # One and two points are lines too, and equal points are one.
      for points <- [[{50, 50}], [{50, 50}, {60, 70}], List.duplicate({50, 50}, 100_000)], item = line(points, {9, cap: :round}) do
        refute on_card?(item)
        assert [item] |> Vole.picture(@size) |> :binary.bin_to_list() |> Enum.sum() > blank
      end
      equal = Enum.flat_map(corners(), &[&1, &1, &1])
      assert Vole.picture([line(equal, {9, join: :round})], @size) == Vole.picture([line(corners(), {9, join: :round})], @size)
    end)
  end

  @tag skip: @skip
  test "a line that is new in each picture, and one that is there again after a lost card" do
    :ok = Vole.subscribe(self())
    quiet(fn ->
      for i <- 1..5, do: (:ok = Vole.show([line(wave(100 + i), {3 + i, join: :round})]); Vole.read())
      :ok = Vole.show([line(wave(101), {9, join: :round})])
      before = Vole.read()
      assert Enum.uniq(for <<p::32 <- elem(before, 2)>>, do: p) |> length() > 2
      ref = :sys.get_state(Vole).windows.main.id
      send(Vole, {:frame, :stopped, ref, :VK_ERROR_DEVICE_LOST})
      assert_receive {:vole, :new_card}, 10_000
      assert Vole.read() == before
    end)
  end
end
