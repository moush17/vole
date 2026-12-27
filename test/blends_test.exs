# The blends of a group that read what is below it. The formulas are held against the pictures of Skia in another place. This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)

defmodule BlendsTest.Ground do
  use Vole.Shader
  defshader :vertex, all(), do: vec4(vec2(vertex_index() &&& 1, vertex_index() >>> 1) * 4 - 1, 0.5, 1)
  # The left half in the pixels of the window, for a target that can be larger.
  defshader :fragment, left(size :: push(vec2)), do: if(frag_coord().x < size.x / 2, do: vec4(0, 1, 0, 1), else: vec4(0, 0, 1, 1))
end

defmodule BlendsTest do
  use ExUnit.Case
  import ExUnit.CaptureLog
  alias Vole.{Blends, Drawing}
  alias BlendsTest.Ground

  @skip Vole.TestSetup.skip()
  @size {240, 160}
  @below [{:rect, 0, 0, 120, 160, fill: "ff8040"}, {:rect, 120, 0, 60, 160, fill: "ff804080"}]
  @star for({n, i} <- Enum.with_index([0, 2, 4, 1, 3]), do: {if(i == 0, do: :from, else: :line), {60 + 55 * :math.sin(n * 1.2566), 62 - 55 * :math.cos(n * 1.2566)}})

  setup do
    Vole.TestSetup.no_demo()
    {:ok, _} = start_supervised(%{id: S, start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: BlendsTest.S]]}, type: :supervisor})
    if !@skip, do: {:ok, _} = Vole.open(supervisor: BlendsTest.S, window: false, size: @size, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{})
    :ok
  end

  defp quiet(work) do
    log = capture_log(fn -> work.(); Vole.Card.stats() end)
    refute log =~ "Vulkan's test layer", log
    log
  end
  # Red, green, blue and alpha of a pixel.
  defp at(bytes, x, y, wide \\ 240), do: with(<<b, g, r, a>> <- binary_part(bytes, (y * wide + x) * 4, 4), do: {r, g, b, a})
  defp near(a, b), do: Enum.zip(Tuple.to_list(a), Tuple.to_list(b)) |> Enum.all?(fn {a, b} -> abs(a - b) <= 1 end)
  defp group(blend, opts \\ [], items \\ [{:rect, 0, 0, 240, 80, fill: "4080ffc0"}]), do: {:group, [{:blend, blend} | opts], items}

  @tag skip: @skip
  test "each blend is its formula where the group is and beside it, also with nothing below" do
    quiet(fn ->
      for {blend, n} <- Enum.with_index(Blends.all(), 1) do
        a = Vole.picture([@below, group(blend, opacity: 0.5, clip: {:rect, 0, 0, 240, 120})], @size)
        under = Vole.picture([@below], @size)
        s = {0x40 / 255 * 0.753 / 2, 0x80 / 255 * 0.753 / 2, 0.753 / 2, 0.753 / 2}
        for x <- [60, 150, 210], {y, s} <- [{40, s}, {100, {0.0, 0.0, 0.0, 0.0}}] do
          d = under |> at(x, y) |> Tuple.to_list() |> Enum.map(&(&1 / 255)) |> List.to_tuple()
          want = Blends.mixed(n, s, d) |> Tuple.to_list() |> Enum.map(&(&1 |> max(0) |> min(1) |> Kernel.*(255) |> round())) |> List.to_tuple()
          assert near(at(a, x, y), want), "#{blend} at #{x}, #{y}: #{inspect(at(a, x, y))}, and not #{inspect(want)}"
          assert Blends.beside?(blend) or y == 40 or at(a, x, y) == at(under, x, y)
        end
        # Nothing changes outside of the clip.
        assert for(x <- [60, 150, 210], do: at(a, x, 140)) == for(x <- [60, 150, 210], do: at(under, x, 140))
      end
    end)
  end

  # Counted by hand with the formulas of the W3C.
  test "hue, saturation, color and luminosity mix the three colors together" do
    {none, green} = {{0.0, 0.0, 0.0, 0.0}, {0.2, 0.9, 0.3, 1.0}}
    for {s, d, wants} <- [
          {{0.0, 0.0, 1.0, 1.0}, {1.0, 0.0, 0.0, 1.0}, [{54, 54, 255}, {255, 0, 0}, {54, 54, 255}, {94, 0, 0}]},
          {{0.25, 0.5, 1.0, 1.0}, {1.0, 0.5, 0.25, 1.0}, [{116, 162, 255}, {255, 128, 64}, {116, 162, 255}, {219, 91, 27}]},
          {green, {0.5, 0.5, 0.5, 1.0}, [{128, 128, 128}, {128, 128, 128}, {19, 198, 45}, {159, 159, 159}]}], {{r, g, b}, n} <- Enum.with_index(wants, 22) do
      full = Blends.mixed(n, s, d)
      assert near(bytes(full), {r, g, b, 255}), "#{n}: #{inspect(bytes(full))}"
      # A group that covers half: half of the result, and half of what is below.
      [half, want] = [Blends.mixed(n, scaled(s, 0.5), d), added(scaled(full, 0.5), scaled(d, 0.5))]
      assert near(bytes(half), bytes(want))
      assert near(bytes(Blends.mixed(n, s, none)), bytes(s)) and near(bytes(Blends.mixed(n, none, d)), bytes(d))
    end
    # A half float can be under 0 and over 1.
    for n <- 22..25, s <- [{60_000.0, -3.0, 0.5, 1.0}, {-2.0, -2.0, -2.0, 0.5}, {9.0, 9.0, 9.0, 1.0}], d <- [{4.0, 9.0, -60_000.0, 1.0}, {-1.0, -1.0, -1.0, 1.0}, green], v <- Tuple.to_list(Blends.mixed(n, s, d)),
        do: assert(abs(v) <= 120_001)
  end
  defp scaled({a, b, c, d}, k), do: {a * k, b * k, c * k, d * k}
  defp added({a, b, c, d}, {e, f, g, h}), do: {a + e, b + f, c + g, d + h}
  defp bytes(color), do: color |> Tuple.to_list() |> Enum.map(&round(&1 * 255)) |> List.to_tuple()

  @tag skip: @skip
  test "a blend changes only the inside of its clip, and in a layer only this layer" do
    quiet(fn ->
      look = fn items, points -> with(a <- Vole.picture([@below | List.wrap(items)], @size), do: for({x, y} <- points, do: at(a, x, y))) end
      [red, half] = look.([], [{60, 40}, {150, 40}])
      none = {0, 0, 0, 0}
      # The middle of the star is inside, and the corner is not. A list of steps is a mask, and a clean path cuts in the shader.
      for path <- [@star, Vole.Path.new(@star)], {items, inside} <- [{[], none}, {[{:rect, 0, 0, 240, 160, fill: "00ff00"}], {0, 255, 0, 255}}],
        do: assert(look.(group(:src, [clip: {:path, path, []}], items), [{60, 62}, {5, 5}, {150, 40}]) == [inside, red, half])
      # A group with no items, no opacity, or a sheet behind the eye still clears. A flat one and one with no clip draw nothing.
      clip = {:rect, 0, 0, 100, 160}
      for {opts, items} <- [{[clip: clip], []}, {[clip: clip, opacity: 0], [{:circle, 50, 50, 20, fill: "ffffff"}]}, {[clip: clip, mask: []], [{:circle, 50, 50, 20, fill: "ffffff"}]}],
        do: assert(look.(group(:src, opts, items), [{50, 50}, {110, 50}]) == [none, red])
      behind = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, -1}
      assert look.({:group, [clip: clip], [group(:src, matrix: behind)]}, [{50, 50}, {110, 50}]) == [none, red]
      for opts <- [[scale: 0], [clip: {:path, Vole.Path.new([]), []}]], do: assert(look.(group(:src, opts), [{60, 40}]) == [red])
      # In a group with an opacity, the blend clears only this group, so half of a white one is left beside it.
      inner = {:group, [opacity: 0.5], [{:rect, 0, 0, 100, 100, fill: "ffffff"}, group(:clear, [], [{:rect, 0, 0, 50, 100, fill: "ffffff"}])]}
      assert look.(inner, [{20, 20}, {70, 20}, {150, 40}]) == [red, red, half]
      cut = {:group, [opacity: 0.5], [{:rect, 0, 0, 100, 100, fill: "00ff00"}, group(:dst_out, [], [{:rect, 0, 0, 50, 100, fill: "ffffff"}])]}
      [a, {r, g, _, 255}, b] = look.(cut, [{20, 20}, {70, 20}, {150, 40}])
      assert {a, b, r in 126..129, g in 190..193} == {red, half, true, true}
      # In a sheet with a depth too, and over the sheet of another one.
      flat = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}
      assert look.({:group, [matrix: flat], [{:rect, 0, 0, 100, 100, fill: "00ff00"}, group(:multiply, [matrix: flat], [{:rect, 0, 0, 50, 100, fill: "ffff00"}, {:rect, 20, 0, 30, 100, fill: "ff0000"}])]}, [{10, 20}, {35, 20}, {70, 20}, {60, 130}]) == [{0, 255, 0, 255}, {0, 0, 0, 255}, {0, 255, 0, 255}, red]
    end)
  end

  # The docs of `Vole.Items` say this.
  @tag skip: @skip
  test "the six blends also clear beside a sheet and outside of a mask, up to a clip around, and a blend reads the pictures below" do
    quiet(fn ->
      flat = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}
      white = [{:rect, 0, 0, 240, 160, fill: "ffffff"}]
      for blend <- Blends.all(), opts <- [[matrix: flat, clip: {:rect, 0, 0, 50, 50}], [mask: [{:rect, 0, 0, 50, 50, fill: "000000"}]]] do
        a = Vole.picture([@below, {:group, [clip: {:rect, 0, 0, 80, 160}], [group(blend, opts, white)]}], @size)
        assert {blend, at(a, 60, 40) != {255, 128, 64, 255}, at(a, 100, 40)} == {blend, Blends.beside?(blend), {255, 128, 64, 255}}, inspect(opts)
      end
      # The picture of another process below this one.
      me = self()
      other = spawn_link(fn -> :ok = Vole.show([{:rect, 0, 0, 120, 160, fill: "00ff00"}]); send(me, :shown); Process.sleep(:infinity) end)
      assert_receive :shown, 5000
      :ok = Vole.show([group(:difference, [], white)], layer: 1)
      {240, 160, a} = Vole.read()
      assert {at(a, 60, 40), at(a, 180, 40)} == {{255, 0, 255, 255}, {255, 255, 255, 255}}
      Process.unlink(other)
      Process.exit(other, :kill)
    end)
  end

  @tag skip: @skip
  test "a blend mixes with a scene that is a list, and over one that is a function it raises" do
    ground = fn clear -> [{:render, [], clear: {0.0, 0.0, 0.0, 1.0}}, {:render, [{:draw, Ground.all(), Ground.left(), count: 3, push: [:size]}], [depth: true, clear: clear]}] end
    under = [{:rect, 0, 100, 240, 60, fill: "ffffff"}]
    items = under ++ [group(:difference, [], [{:rect, 0, 0, 240, 160, fill: "ffffff"}])]
    points = [{60, 40}, {180, 40}, {60, 130}]
    # `Vole.read/1` has red first.
    look = fn -> with({240, 160, a} <- Vole.read(), do: for({x, y} <- points, do: with({b, g, r, a} <- at(a, x, y), do: {r, g, b, a}))) end
    mixed = [{255, 0, 255, 255}, {255, 255, 0, 255}, {0, 0, 0, 255}]
    quiet(fn ->
      for clear <- [:keep, {0.0, 0.0, 0.0, 1.0}] do
        :ok = Vole.scene(ground.(clear))
        :ok = Vole.show(under)
        plain = look.()
        # A layer with no such blend leaves the scene as it is.
        :ok = Vole.show([{:group, [mask: under], under}])
        assert look.() == plain
        assert plain == [{0, 255, 0, 255}, {0, 0, 255, 255}, {255, 255, 255, 255}]
        :ok = Vole.show(items)
        assert look.() == mixed
        :ok = Vole.show(under)
        assert look.() == plain
      end
    end)
    clear = fn f -> [{:vkCmdBeginRendering, [f.list, %{renderArea: %{extent: %{width: 240, height: 160}}, layerCount: 1, pColorAttachments: [%{imageView: f.view, imageLayout: :VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
      loadOp: :VK_ATTACHMENT_LOAD_OP_CLEAR, storeOp: :VK_ATTACHMENT_STORE_OP_STORE, clearValue: %{color: %{float32: [0.0, 1.0, 0.0, 1.0]}}}]}]}, {:vkCmdEndRendering, [f.list]}] end
    :ok = Vole.show(items)
    log = quiet(fn -> :ok = Vole.scene(clear) end)
    assert log =~ "drawn with :over"
    assert look.() == List.duplicate({255, 255, 255, 255}, 3)
    pid = Process.whereis(Vole)
    assert_raise ArgumentError, ~r/a scene that is a function/, fn -> Vole.show(items) end
    # A blend in a group with an opacity does not read the scene.
    :ok = Vole.show([{:group, [opacity: 0.5], [{:rect, 0, 0, 240, 160, fill: "ffffff"}, group(:dst_out, [], [{:rect, 0, 0, 120, 160, fill: "ffffff"}])]}])
    assert [{0, 255, 0, 255}, {r, 255, r, 255}, _] = look.()
    assert r in 127..128 and Process.whereis(Vole) == pid
    :ok = Vole.scene(nil)
    :ok = Vole.show(items)
    assert look.() == [{255, 255, 255, 255}, {255, 255, 255, 255}, {0, 0, 0, 255}]
  end

  test "a blend counts as three layers" do
    many = fn blend, n -> List.duplicate(group(blend, [], [{:rect, 0, 0, 8, 8, fill: "ffffff"}]), n) end
    assert length(Drawing.make(many.(:multiply, 341), size: @size).layers) == 341
    assert_raise ArgumentError, ~r/need 1026 layers/, fn -> Drawing.make(many.(:multiply, 342), size: @size) end
  end

  test "a clip around a depth keeps the box of the six small" do
    sheet = group(:src, [matrix: {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}], [{:rect, 0, 0, 20, 20, fill: "ffffff"}])
    %{layers: [%{box: {l, t, r, b}}]} = Drawing.make([{:group, [clip: {:rect, 40, 30, 60, 50}], [sheet]}], size: {1920, 1080})
    assert l >= 38 and t >= 28 and r <= 102 and b <= 82
  end

  @tag skip: @skip
  test "the count of the images and the guess of the work have the blends" do
    paint = fn -> :sys.get_state(Vole).paint end
    small = {:rect, 0, 0, 50, 50, fill: "ffffff"}
    nest = fn n, blend -> Enum.reduce(1..n, [small], fn _, items -> [small, group(blend, [], items)] end) end
    quiet(fn ->
      # The ground, the group and the result.
      for {items, n} <- [{[group(:multiply)], 3}, {List.duplicate(group(:xor), 9), 3}, {[{:group, [opacity: 0.5], [small, group(:clear)]}], 3}, {nest.(2, :multiply), 4}, {nest.(12, :multiply), 4}] do
        :ok = Vole.show(items)
        assert {n, elem(paint.().layers_size, 1)} == {n, n}
        assert is_binary(Vole.picture(items, @size))
      end
    end)
    # The sums of the second list of steps start again while each group is open, so each one has an image then.
    steps = {:path, [from: {0, 0}, line: {1920, 0}, line: {1920, 1080}], fill: "c0392b"}
    full = fn n -> Enum.reduce(1..n, [steps, steps], fn _, items -> [small, group(:multiply, [], items)] end) end
    :ok = Vole.show(full.(12))
    assert elem(paint.().layers_size, 1) == 14
    # An image of 2048 x 1280 pixels has 10 MB, so 25 of them have room.
    assert Drawing.make(full.(23), size: {1920, 1080})
    assert_raise ArgumentError, ~r/its groups need 26 layers/, fn -> Drawing.make(full.(24), size: {1920, 1080}) end
    # One pixel of a blend is that of its item, 5 for a layer and 3 more, and one of the ground is 2.
    many = fn n -> List.duplicate(group(:multiply, [], [{:rect, 0, 0, 4096, 4096, fill: "ffffff"}]), n) end
    assert Drawing.make(many.(66), size: {4096, 4096})
    assert_raise ArgumentError, ~r/asks too much/, fn -> Drawing.make(many.(67), size: {4096, 4096}) end
  end

  test "a wrong blend raises, and each other one makes a layer" do
    for blend <- [:wrong, "multiply", nil], do: assert_raise(ArgumentError, ~r/blend: is one of/, fn -> Drawing.make([group(blend)]) end)
    for blend <- Blends.all(), do: assert([%{blend: ^blend, top: true}] = Drawing.make([group(blend)]).layers)
    assert_raise ArgumentError, ~r/not an item/, fn -> Drawing.make([group(:src, [opacity: 0], [:wrong])]) end
  end
end
