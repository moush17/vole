# This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)

defmodule GroupsTest do
  use ExUnit.Case
  alias Vole.Drawing

  @skip Vole.TestSetup.skip()
  @dot {:circle, 0, 0, 9, fill: "ffffff"}
  @far {:rect, 40, 0, 9, 9, fill: "ffffff"}
  # Most of these drawings are made with no Vole, so a text names its font.
  defp font, do: Vole.Text.font!(Path.join(__DIR__, "fonts/DejaVuSans.ttf"))
  defp ways(items), do: for(piece <- Drawing.make(items).pieces, do: elem(piece, 0))
  defp nest(0, _, items), do: items
  defp nest(n, opts, items), do: [{:group, opts, nest(n - 1, opts, items)}]

  test "a group that only moves makes no place, and one that turns makes one for all of its items" do
    places = fn items -> div(byte_size(Drawing.make(items).places), 64) end
    assert places.([{:group, [at: {5, 5}], [@dot, {:group, [at: {1, 1}], [@far, {:text, 0, 0, 9, "000000", "a", font: font()}]}]}]) == 1
    assert places.([{:group, [turn: 1], for(i <- 1..50, do: {:circle, i * 20, 0, 9, fill: "ffffff"})}]) == 2
    # A circle that keeps its form is a formula also in a group, and any other one is a path.
    assert ways([{:group, [scale: 2, turn: 1], [@dot, {:line, {0, 0}, {9, 9}, 1, "ffffff"}]}]) == [:plain]
    assert ways([{:group, [scale: {2, 1}], [@dot, {:line, {0, 0}, {9, 9}, 1, "ffffff"}]}]) == [:area]
    assert ways([@dot, {:group, [clip: {:rect, 0, 0, 5, 5}], [@dot, {:group, [scale: {2, 1}], [@dot]}]}, @dot]) == [:plain, :full, :plain]
    # Nothing is left of a group with no inverse.
    assert ways([{:group, [scale: {1, 0}], [@dot]}, {:group, [matrix: {1, 2, 2, 4, 0, 0}], [@dot]}, {:group, [opacity: 0], [@dot]}]) == []
  end

  test "a wrong group raises, and so does one over a limit" do
    for {why, opts} <- [{~r/6 numbers/, [matrix: {1, 2}]}, {~r/in place of/, [matrix: {1, 0, 0, 1, 0, 0}, at: {1, 1}]}, {~r/from 0 to 1/, [opacity: 1.1]}, {~r/clip: is/, [clip: {:circle, 0, 0, 1}]}, {~r/not under 0/, [clip: {:rect, 0, 0, -1, 1}]},
                        {~r/unknown keys/, [size: 1]}, {~r/not a number/, [at: {0, nil}]}, {~r/blend: is one of/, [blend: :wrong]}, {~r/clip: is/, [clip: {:path, nil, []}]}] do
      assert_raise ArgumentError, why, fn -> Drawing.make([{:group, opts, [@dot]}]) end
    end
    # A wrong item raises also where nothing is drawn.
    assert_raise ArgumentError, ~r/not an item/, fn -> Drawing.make([{:group, [scale: 0], [:wrong]}]) end
    assert Drawing.make(nest(64, [turn: 1], [@dot]))
    assert_raise ArgumentError, ~r/at most 64 groups/, fn -> Drawing.make(nest(65, [turn: 1], [@dot])) end
    clip = [clip: {:rect, 0, 0, 5, 5}]
    assert byte_size(Drawing.make(nest(4, clip, [@dot])).clips) == 5 * 64
    assert_raise ArgumentError, ~r/at most 4 clips/, fn -> Drawing.make(nest(5, clip, [@dot])) end
    assert_raise ArgumentError, ~r/1048576/, fn -> Drawing.make(nest(3, [scale: 1000], [@dot])) end
    assert_raise ArgumentError, ~r/1048576/, fn -> Drawing.make(nest(2, [scale: 1000], [{:rect, 0, 0, 1, 1, fill: "ffffff", turn: 1, scale: 1000}])) end
    assert_raise ArgumentError, ~r/two scales/, fn -> Drawing.make([{:group, [scale: {2, 1}], [{:move, {0, 0, 1}, Vole.now(), 1000, [@dot]}]}]) end
    # The scale of the groups counts in the guess of the work.
    assert_raise ArgumentError, ~r/asks too much/, fn -> Drawing.make([{:group, [scale: 1000], List.duplicate(@dot, 10_100)}], size: {1000, 1000}) end
    # So do the letters, and the clips.
    letters = &[{:group, [scale: 1000], List.duplicate({:text, -3, 1, 20, "ffffff", "MM", font: font()}, &1)}]
    assert Drawing.make(letters.(100), size: {1000, 1000})
    assert_raise ArgumentError, ~r/asks too much/, fn -> Drawing.make(letters.(20_000), size: {1000, 1000}) end
    page = {:rect, 0, 0, 1000, 1000, fill: "ffffff"}
    assert_raise ArgumentError, ~r/asks too much/, fn -> Drawing.make(nest(4, clip, List.duplicate(page, 3000)), size: {1000, 1000}) end
    # Only the part of an item inside of the picture counts, with a group and without one.
    full = &List.duplicate({:circle, 500, 500, 2000, fill: "ffffff"}, &1)
    for wrap <- [& &1, &[{:group, [turn: 1.0e-9], &1}]] do
      assert Drawing.make(wrap.(full.(10_000)), size: {1000, 1000})
      assert_raise ArgumentError, ~r/about 10001000000 in/, fn -> Drawing.make(wrap.(full.(10_001)), size: {1000, 1000}) end
    end
  end

  test "a link changes nothing in a picture, and a wrong one raises there too" do
    items = &[@dot, {:group, &1 ++ [turn: 1, opacity: 0.5, mask: [@dot]], [@dot, @dot]}, @dot]
    [plain, linked] = for opts <- [[], [link: "HTTPS://example.org/"]], do: Drawing.make(items.(opts), now: 0) |> Map.take([:pieces, :places, :clips])
    assert plain == linked
    link = &{:group, [link: "https://example.org/"], &1}
    # Beside each other, and beside a mask, they are right.
    assert Drawing.make([link.([@dot]), {:group, [mask: [@dot], clip: {:path, [from: {0, 0}, line: {9, 0}, line: {0, 9}], []}], [link.([@dot])]}, link.([])])
    flat = List.to_tuple(for i <- 0..15, do: if(rem(i, 5) == 0, do: 1, else: 0))
    for more <- [[], [scale: 0], [opacity: 0], [filter: [blur: 1]], [matrix: flat], [clip: {:path, [from: {0, 0}, line: {9, 0}, line: {0, 9}], []}]] do
      assert_raise ArgumentError, ~r/cannot stand in another link/, fn -> Drawing.make([{:group, [link: "https://example.org/"] ++ more, [[{:group, [], [link.([@dot])]}]]}]) end
      assert_raise ArgumentError, ~r/cannot stand in a mask/, fn -> Drawing.make([{:group, [mask: [{:group, [], [link.([@dot])]}]] ++ more, [@dot]}]) end
    end
    for wrong <- ["javascript:alert(1)", " https://a", "https://a b", "https://a\n", "https://é", <<"https://", 255>>, "https://a\x7F", "//a", "", false, {"javascript:x", {0, 0, 1, 1}}, {"https://a", {0, 0, -1, 1}}, {"https://a", 5}] do
      assert_raise ArgumentError, fn -> Drawing.make([{:group, [link: wrong], [@dot]}]) end
    end
  end

  test "a color has 6 or 8 digits, large or small, and else the error shows it" do
    color = fn hex -> [{:plain, bytes}] = Drawing.make([{:circle, 9, 9, 9, fill: hex}]).pieces; binary_part(bytes, 32, 16) end
    assert color.("0aF19c") == color.("0AF19CFF") and color.("0aF19c80") == for(v <- [0x0A * 0x80 / 65025, 0xF1 * 0x80 / 65025, 0x9C * 0x80 / 65025, 0x80 / 255], into: <<>>, do: <<v::float-little-32>>)
    for wrong <- ["", "fff", "0aF19", "0aF19g", "0aF19c8 ", "+aF19c", "0aF19c800", "é0000", :red, nil, 0x0AF19C], do: assert_raise(ArgumentError, if(wrong, do: ~r/not a color: #{Regex.escape(inspect(wrong))}/, else: ~r/needs fill:/), fn -> color.(wrong) end)
  end

  test "a # before the digits changes nothing, in an item, a gradient, a shadow, a span and a file" do
    text = fn color -> Vole.Text.layout("ab", font: font(), size: 9, spans: [{0, 1, color: color, back: color}]) end
    items = fn hash -> [{:rect, 0, 0, 9, 9, fill: hash <> "0af19c80", shadow: [{{1, 1}, 0, hash <> "0a0b0c"}], stroke: {1, hash <> "0a0b0c"}}, {:circle, 9, 9, 9, fill: {:gradient, {:line, {0, 0}, {9, 0}}, [{0, hash <> "0af19c"}, {1, hash <> "0af19c00"}], []}},
      {:layout, 0, 0, %{text.(hash <> "ff000080") | ref: nil}, hash <> "000000", []}] end
    bytes = fn drawing -> {for(piece <- drawing.pieces, is_binary(elem(piece, 1)), do: elem(piece, 1)), drawing.paints, drawing.stops, drawing.places} end
    assert bytes.(Drawing.make(items.(""))) == bytes.(Drawing.make(items.("#")))
    assert Vole.svg(items.(""), {40, 40}) == Vole.svg(items.("#"), {40, 40})
    for wrong <- ["#", "#fff", "#0aF19g", "##0aF19", "0aF19c#", "#0aF19c8", "#0aF19c80#"], do: assert_raise(ArgumentError, ~r/not a color: #{inspect(wrong)}\. .*with or without a #/, fn -> items.("") && Drawing.make([{:rect, 0, 0, 9, 9, fill: wrong}]) end)
    assert_raise ArgumentError, ~r/not a color: "#00000g80"/, fn -> Drawing.make([{:rect, 0, 0, 9, 9, fill: {:gradient, {:line, {0, 0}, {9, 0}}, [{0, "#00000g80"}], []}}]) end
  end

  test "opacity: goes into the colors when no two items can touch, and else it needs a layer" do
    fade = &Drawing.make([{:group, [opacity: 0.5], &1}])
    for items <- [[@dot], [@dot, @far], [{:text, 0, 0, 9, "000000", "a", font: font()}], [{:group, [opacity: 0.5, turn: 1], [@dot]}], [{:move, {9, 0}, Vole.now(), 1000, [@dot, @far]}], [{:triangles, [{{0, 0}, "ffffff"}, {{9, 0}, "ffffff"}, {{0, 9}, "ffffff"}], []}]], do: assert(fade.(items).layers == [])
    for items <- [[@dot, @dot], [{:circle, 0, 0, 9, fill: "ffffff", stroke: {1, "000000"}}], [@dot, {:text, 90, 0, 9, "000000", "a", font: font()}], [@dot, {:move, {9, 0}, Vole.now(), 1000, [@far]}], [{:move, {9, 0, 1}, Vole.now(), 1000, [@dot, {:rect, 0, 0, 9, 9, fill: "ffffff", at: {40, 0}}]}],
                  [{:many, @dot, [{0, 0}, {5, 0}], []}]], do: assert([%{alpha: 0.5}] = fade.(items).layers)
  end

  @tag skip: @skip
  test "the card draws groups at the right place, in a motion and with clips" do
    Vole.TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: GroupsTest.S)
    {:ok, _} = Vole.open(supervisor: GroupsTest.S, window: false, size: {16, 16}, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{reg: Path.join(__DIR__, "fonts/DejaVuSans.ttf")})
    size = {300, 200}
    draw = &Vole.picture(&1, size)
    same = fn a, b -> assert(Enum.zip_reduce(:binary.bin_to_list(draw.(a)), :binary.bin_to_list(draw.(b)), 0, fn a, b, m -> max(m, abs(a - b)) end) <= 3) end
    # It starts in 60 s, so it stands at its start in each picture. test/shapes_test.exs looks at other times.
    move = fn from, items -> {:move, from, Vole.now() + 60_000_000, 1000, items} end
    star = Vole.Path.points(for i <- 0..4, do: {30 + 30 * :math.sin(i * 2.5133), 30 - 30 * :math.cos(i * 2.5133)})
    items = [{:rect, 0, 0, 60, 40, fill: "c0392b", shadow: [{{5, 9}, 3, "ffffff80"}]}, {:circle, 60, 40, 20, fill: "2f80ed", stroke: {3, "ffffff"}}, {:path, star, fill: "f1c40f", turn: 0.3, scale: {1, 0.5}}, {:line, {0, 50}, {50, 45}, 5, "27ae60"}]
    log = ExUnit.CaptureLog.capture_log(fn ->
      {c, s} = {2 * :math.cos(0.3), 2 * :math.sin(0.3)}
      same.([{:group, [at: {90, 20}, turn: 0.3, scale: 2], items}], [{:group, [matrix: {c, s, -s, c, 90, 20}], items}])
      same.([{:group, [at: {90.5, 20}], [{:text, 0, 50, 30, "ffffff", "Vole", []}]}], [{:text, 90.5, 70, 30, "ffffff", "Vole", []}])
      # In a motion with a turn a group turns as one item, and its clips go with it.
      whole = fn turn, {dx, dy} -> {:group, [at: {100 + dx, 60 + dy}, around: {30, 20}, turn: 0.2 + turn, scale: 1.5, clip: {:rect, 10, 10, 50, 40, radius: 12}], [{:group, [at: {5, 5}, clip: {:rect, 0, 0, 40, 60}, turn: 0.4], items}]} end
      same.([move.({40, -20, 2}, [whole.(0, {0, 0})])], [whole.(2, {40, -20})])
      # A motion inside goes in the directions of its group, also when the group turns the picture over.
      for scale <- [2, {-2, 2}], opts = [at: {120, 60}, turn: 0.5, scale: scale] do
        same.([{:group, opts, [move.({20, 10, 0.7}, [{:rect, 0, 0, 30, 20, fill: "ffffff"}])]}], [{:group, opts, [{:rect, 0, 0, 30, 20, fill: "ffffff", at: {20, 10}, turn: 0.7}]}])
      end
      # The clip has a soft edge at half of a pixel, and the clip around it still cuts.
      cut = draw.([{:group, [clip: {:rect, 10.5, 0, 100, 50}], [{:group, [clip: {:rect, 0, 0, 40, 100}], [{:rect, 0, 0, 300, 200, fill: "ffffff"}]}]}])
      assert [0, half, 255, 255, 0, 0] = for({x, y} <- [{9, 9}, {10, 9}, {11, 9}, {39, 49}, {40, 9}, {20, 50}], do: :binary.at(cut, (y * 300 + x) * 4))
      # Half a pixel is 127.5, and a card can round it to each side.
      assert half in 127..128
      half = draw.([{:group, [opacity: 0.5], [{:rect, 0, 0, 20, 20, fill: "ffffff"}, {:group, [opacity: 0.5, scale: 2], [{:rect, 20, 0, 20, 20, fill: "ffffff"}]}]}])
      assert [one, 64] = for(x <- [9, 50], do: :binary.at(half, (9 * 300 + x) * 4))
      assert one in 127..128
    end)
    refute log =~ "Vulkan's test layer"
    Vole.close()
  end
end
