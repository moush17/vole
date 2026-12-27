# Clips by a path: a clean one cuts in the shader, and each other one is the mask of a layer. This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)

defmodule ClipsTest do
  use ExUnit.Case
  import ExUnit.CaptureLog
  alias Vole.{Drawing, Path}

  @skip Vole.TestSetup.skip()
  @size {240, 160}
  @all {:rect, -400, -400, 1000, 1000, fill: "ffffff"}
  @drop [from: {60, 5}, curve: {{130, 40}, {90, 110}}, curve: {{60, 130}, {30, 105}}, curve: {{-10, 40}, {60, 5}}, close: true]
  # It crosses itself, and `Vole.Path` cleans it.
  @star for({n, i} <- Enum.with_index([0, 2, 4, 1, 3]), do: {if(i == 0, do: :from, else: :line), {60 + 55 * :math.sin(n * 1.2566), 62 - 55 * :math.cos(n * 1.2566)}})

  setup do
    Vole.TestSetup.no_demo()
    {:ok, _} = start_supervised(%{id: S, start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: ClipsTest.S]]}, type: :supervisor})
    if !@skip, do: {:ok, _} = Vole.open(supervisor: ClipsTest.S, window: false, size: @size, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{})
    :ok
  end

  defp quiet(work) do
    log = capture_log(fn -> work.(); Vole.Card.stats() end)
    refute log =~ "Vulkan's test layer", log
  end
  defp far(a, b), do: Enum.zip_reduce(:binary.bin_to_list(a), :binary.bin_to_list(b), 0, &max(abs(&1 - &2), &3))
  defp same(items, other, most) do
    {a, b} = {Vole.picture(items, @size), Vole.picture(other, @size)}
    assert Enum.uniq(for <<p::32 <- b>>, do: p) |> length() > 1
    assert far(a, b) <= most
  end
  defp cut(path, opts \\ [], own \\ []), do: {:group, [{:clip, {:path, path, own}} | opts], [@all]}
  defp shape(path, opts \\ [], own \\ []), do: {:group, opts, [{:path, path, [fill: "ffffff"] ++ own}]}

  test "a clean path is a clip, and each other one a layer with a mask" do
    [drop, star] = Enum.map([@drop, @star], &Path.new/1)
    a = Drawing.make([cut(drop), {:rect, 0, 0, 5, 5, fill: "ffffff"}])
    assert {[:full, :plain], [], 128, [_]} = {Enum.map(a.pieces, &elem(&1, 0)), a.layers, byte_size(a.clips), a.shapes}
    # The same path as an item, and in two groups, is one shape.
    assert [_] = Drawing.make([cut(star), cut(star, at: {9, 9}), {:path, star, fill: "ffffff"}]).shapes
    assert %{clips: "", layers: [%{mask: true}]} = Drawing.make([cut(@drop)])
    assert %{pieces: [], layers: []} = Drawing.make([cut(Path.new([]))])
    # A path kept from the last picture makes the same bytes.
    kept = fn -> Drawing.make([cut(drop), cut(@star), shape(star)], keep: :clips, now: 0) end
    assert kept.() == kept.()
    for {why, clip} <- [{~r/clip: is/, {:path, nil, []}}, {~r/clip: is/, {:path, drop, nil}}, {~r/unknown keys/, {:path, drop, at: {1, 1}}}, {~r/rule: is/, {:path, drop, rule: :odd}}, {~r/first step/, {:path, [line: {1, 1}], []}}],
      do: assert_raise(ArgumentError, why, fn -> Drawing.make([{:group, [clip: clip], [@all]}]) end)
    nest = fn n -> Enum.reduce(1..n, [@all], fn _, items -> [{:group, [clip: {:path, drop, []}], items}] end) end
    assert byte_size(Drawing.make(nest.(4)).clips) == 5 * 64
    assert_raise ArgumentError, ~r/at most 4 clips/, fn -> Drawing.make(nest.(5)) end
  end

  test "the guess of the work counts the curves of a clip" do
    comb = Path.new([{:from, {0, 0}} | for(i <- 1..7, x <- [i * 100 - 50, i * 100], do: {:line, {x, if(rem(x, 100) == 0, do: 0, else: 900)}})] ++ [line: {700, 1000}, line: {0, 1000}, close: true])
    items = fn n, clip -> [{:group, [clip: clip], List.duplicate({:rect, 0, 0, 1000, 1000, fill: "ffffff"}, n)}] end
    Drawing.make(items.(500, {:rect, 0, 0, 800, 1000}), size: {1000, 1000})
    assert_raise ArgumentError, ~r/asks too much/, fn -> Drawing.make(items.(500, {:path, comb, []}), size: {1000, 1000}) end
  end

  if @skip, do: @tag(skip: @skip)
  test "a clip leaves the area of its path, wherever it stands" do
    quiet(fn ->
      [drop, star] = Enum.map([@drop, @star], &Path.new/1)
      now = Vole.now()
      stands = [[], [at: {30.3, 12.6}, turn: 0.4], [scale: {1.6, -0.7}, at: {20, 120}], [matrix: {0.9, 0.3, -0.6, 1.1, 60, 5}], [opacity: 0.5], [mask: [{:circle, 60, 60, 45, fill: "ffffff80"}]], [clip: {:rect, 20, 20, 70, 70, radius: 9}]]
      for path <- [drop, star, @drop, @star], own <- [[], [rule: :even_odd]], opts <- stands do
        {more, opts} = Keyword.split(opts, [:clip])
        same([{:group, more, [cut(path, opts, own)]}], [{:group, more, [shape(path, opts, own)]}], 2)
      end
      for path <- [drop, @star] do
        # In a motion, in the middle of it and with a turn. It takes 15 minutes, so both pictures see nearly the same time.
        for by <- [{60, 40}, {30, 0, 1.2}], do: same([{:move, by, now - 450_000_000, 900_000, [cut(path, at: {40, 10})]}], [{:move, by, now - 450_000_000, 900_000, [shape(path, at: {40, 10})]}], 2)
        # In a mask, in a clip by another path, and in a depth.
        same([{:group, [mask: [cut(path)]], [@all]}], [shape(path)], 2)
        same([{:group, [clip: {:path, star, []}], [cut(path)]}], [{:group, [clip: {:path, path, []}], [shape(star)]}], 2)
        # The items stand inside of the box of the path, so the flat worlds of both pictures have the same size.
        depth = {0.95, 0, 0, 20, 0.1, 1, 0, 5, 0, 0, 1, 0, 0.001, 0, 0, 1}
        near = {:rect, 12, 12, 85, 90, fill: "ffffff"}
        masked = [{:group, [matrix: depth], [{:group, [mask: [{:path, path, fill: "ffffff"}]], [near]}]}]
        same([{:group, [matrix: depth], [{:group, [clip: {:path, path, []}], [near]}]}], masked, 3)
        same([{:group, [matrix: depth, clip: {:path, path, []}], [near]}], masked, 3)
      end
    end)
  end

  if @skip, do: @tag(skip: @skip)
  test "each way to draw is cut" do
    quiet(fn ->
      drop = Path.new(@drop)
      image = Vole.Card.image({2, 2, :binary.copy(<<200, 90, 30, 255>>, 4)})
      gradient = {:gradient, {:line, {0, 0}, {120, 0}}, [{0, "2f80ed"}, {1, "f1c40f"}], []}
      big = [from: {-10, -10}, line: {200, -10}, line: {200, 200}, line: {-10, 200}, close: true]
      for item <- [{:image, 0, 0, 120, 120, image, []}, {:path, big, fill: "c0392b"}, {:path, big, fill: gradient}, {:rect, 0, 0, 120, 120, fill: gradient}, {:line, {0, 0}, {120, 120}, 30, "27ae60"},
                   {:many, {:rect, 0, 0, 60, 60, fill: "8e6c1f"}, [{0, 0}, {60, 0}, {0, 60, 0.0, 1}, {60, 60}], []}, {:group, [opacity: 0.5], [{:rect, 0, 0, 80, 120, fill: "ffffff"}, {:rect, 40, 0, 80, 120, fill: "000000"}]},
                   {:group, [blend: :add], [{:rect, 0, 0, 120, 120, fill: "404040"}]}] do
        # The layer with the mask of the same path is the other way to draw this.
        same([{:group, [clip: {:path, drop, []}], [item]}], [{:group, [mask: [{:path, drop, fill: "ffffff"}]], [item]}], 3)
      end
    end)
  end
end
