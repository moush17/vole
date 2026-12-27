# The filters of a group: blur, shadow and colors. They are held against the pictures of Skia in another place. This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)

# The example of `Vole.Filter`.
{:docs_v1, _, _, _, %{"en" => guide}, _, _} = Code.fetch_docs(Vole.Filter)
[example] = Regex.run(~r/^    defmodule Wave.*?^    end$/ms, guide)
Code.eval_string(example)

defmodule FiltersTest.Own do
  use Vole.Shader
  alias Vole.Filter
  defgpustruct Other, position: vec4, p: vec2, more: vec4
  defgpustruct OtherPush, at: u64

  defshader :fragment, same(at :: Filter.At, values :: push(Filter.Values)), do: Filter.color(at, values, at.p)
  defshader :fragment, moved(at :: Filter.At, values :: push(Filter.Values)), do: Filter.color(at, values, at.p - vec2(Filter.value(values, 0), Filter.value(values, 63)))
  # A square by the point alone, with soft edges as those of a rectangle.
  defshader :fragment, square(at :: Filter.At, values :: push(Filter.Values)) do
    n = Filter.value(values, 0)
    e = min(min(at.p.x, at.p.y), min(n - at.p.x, n - at.p.y))
    vec4(clamp(e / length(vec2(ddx(at.p.x), ddy(at.p.x))) + 0.5, 0, 1))
  end
  defshader :fragment, red(), do: vec4(1, 0, 0, 1)
  defshader :fragment, input(at :: Other), do: at.more
  defshader :fragment, pushed(p :: push(OtherPush)), do: vec4(f32(u32(p.at)))
  defshader :vertex, corner(), do: vec4(0.0)
end

defmodule FiltersTest do
  use ExUnit.Case
  import ExUnit.CaptureLog
  alias Vole.Drawing
  alias FiltersTest.Own

  @skip Vole.TestSetup.skip()
  @size {240, 160}
  @wide 240
  @card {:rect, 60, 50, 80, 60, fill: "c0392b"}
  @star for({n, i} <- Enum.with_index([0, 2, 4, 1, 3]), do: {if(i == 0, do: :from, else: :line), {60 + 55 * :math.sin(n * 1.2566), 62 - 55 * :math.cos(n * 1.2566)}})
  # Red and blue change places.
  @swap [0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0]
  @flat {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}

  setup do
    Vole.TestSetup.no_demo()
    {:ok, _} = start_supervised(%{id: S, start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: FiltersTest.S]]}, type: :supervisor})
    if !@skip, do: {:ok, _} = Vole.open(supervisor: FiltersTest.S, window: false, size: @size, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{})
    :ok
  end

  defp quiet(work) do
    log = capture_log(fn -> work.(); Vole.Card.stats() end)
    refute log =~ "Vulkan's test layer", log
  end
  defp look(items, size \\ @size), do: items |> List.wrap() |> Vole.picture(size)
  defp group(filter, items, opts \\ []), do: {:group, [{:filter, List.wrap(filter)} | opts], List.wrap(items)}
  # Red, green, blue and alpha of a pixel.
  defp at(bytes, x, y, wide \\ @wide), do: with(<<b, g, r, a>> <- binary_part(bytes, (y * wide + x) * 4, 4), do: {r, g, b, a})
  defp alpha(bytes, x, y), do: bytes |> at(x, y) |> elem(3)
  # The largest difference of two pictures, and where it is.
  defp far(a, b, wide \\ @wide) do
    {n, i} = for({<<v>>, <<w>>, i} <- Enum.zip([for(<<v::binary-1 <- a>>, do: v), for(<<v::binary-1 <- b>>, do: v), 0..(byte_size(a) - 1)]), do: {abs(v - w), i}) |> Enum.max()
    {n, {rem(div(i, 4), wide), div(div(i, 4), wide)}}
  end
  defp same(a, b, most \\ 1), do: with({n, spot} <- far(look(a), look(b)), do: assert(n <= most, "#{n} away at #{inspect(spot)}: #{inspect(a, limit: 30)}"))
  # How much of a sharp edge is left of a point `d` pixels inside of it.
  defp edge(d, s), do: (1 + :math.erf(d / s / :math.sqrt(2))) / 2
  defp sized(name, {w, h} = size) do
    {keep, at} = Vole.Vk.Door.hold(56 + w)
    :sys.replace_state(Vole, &put_in(&1.opts[:size], size))
    :ok = Vole.scene(fn _ -> [] end, window: name, input: {keep, at, 56 + w})
    :ok = Vole.scene(nil, window: name)
    assert :sys.get_state(Vole).windows[name].chain.size == {w, h}
  end
  # What `Vole.window/2` makes. That call needs a window of the system.
  defp window(name, size) do
    w = %{owner: self(), came: System.unique_integer([:monotonic]), opts: %{Vole.Names.start() | size: size}}
    :sys.replace_state(Vole, fn st -> put_in(st.windows[name], Map.merge(%{st.windows.main | chain: nil, orders: %{}, pics: %{}, scene: nil, to: MapSet.new([self()])}, w)) end)
    Vole.Names.put(name, w)
    :ets.insert(Vole, {{:to, name, self()}})
    sized(name, size)
  end

  @tag skip: @skip
  test "a blur is the bell curve in each direction, with two scales, a turn and a shear too" do
    quiet(fn ->
      a = look(group({:blur, 6}, {:rect, 60, 40, 120, 80, fill: "ffffff"}))
      for x <- [45, 55, 59, 60, 66, 75, 120], do: assert_in_delta(alpha(a, x, 80) / 255, edge(x + 0.5 - 60, 6), 0.008)
      for y <- [30, 39, 44], do: assert_in_delta(alpha(a, 120, y) / 255, edge(y + 0.5 - 40, 6), 0.008)
      # The form of a blurred dot: its mean squares in x and y are those of the matrix.
      for {opts, {a, b, c, d}} <- [{[scale: {3, 1}], {3, 0, 0, 1}}, {[scale: {1, 3}], {1, 0, 0, 3}}, {[scale: 2, turn: 0.6], {2, 0, 0, 2}}, {[matrix: {0, 3, -1, 0, 120, 80}], {0, 3, -1, 0}}, {[matrix: {2, 1, -1, 1, 120, 80}], {2, 1, -1, 1}}, {[matrix: {1, 0.5, 1.5, -1, 120, 80}], {1, 0.5, 1.5, -1}}] do
        opts = if(opts[:matrix], do: opts, else: [{:at, {120, 80}} | opts])
        dot = fn s -> form(look({:group, opts, [group({:blur, s}, {:rect, -6, -6, 12, 12, fill: "ffffff"})]})) end
        {{xx, xy, yy}, {x0, z0, y0}} = {dot.(6), dot.(0)}
        for {found, want} <- [{xx - x0, 36 * (a * a + c * c)}, {xy - z0, 36 * (a * b + c * d)}, {yy - y0, 36 * (b * b + d * d)}],
          do: assert(abs(found - want) <= 0.06 * 36 * (a * a + b * b + c * c + d * d), "#{inspect(opts)}: #{found}, and not #{want}")
      end
      # With one scale, a blur inside of the matrix is the same as one outside with a larger number.
      same({:group, [at: {120, 20}, turn: 0.5, scale: 2], [group({:blur, 4}, {:rect, 0, 0, 40, 30, fill: "ffffff"})]}, group({:blur, 8}, {:group, [at: {120, 20}, turn: 0.5, scale: 2], [{:rect, 0, 0, 40, 30, fill: "ffffff"}]}), 2)
    end)
  end
  # The mean squares around the middle, weighed by the alpha.
  defp form(bytes) do
    all = for {<<_::24, a>>, i} when a > 0 <- Enum.with_index(for(<<p::binary-4 <- bytes>>, do: p)), do: {rem(i, @wide), div(i, @wide), a}
    n = Enum.sum_by(all, &elem(&1, 2))
    {x, y} = {Enum.sum_by(all, fn {x, _, a} -> x * a end) / n, Enum.sum_by(all, fn {_, y, a} -> y * a end) / n}
    {Enum.sum_by(all, fn {u, _, a} -> (u - x) ** 2 * a end) / n, Enum.sum_by(all, fn {u, v, a} -> (u - x) * (v - y) * a end) / n, Enum.sum_by(all, fn {_, v, a} -> (v - y) ** 2 * a end) / n}
  end

  @tag skip: @skip
  test "at the edge of the picture a filter reads what stands outside of it" do
    out = [{:rect, -100, 20, 104, 50, fill: "c0392b"}, {:circle, 236, 150, 30, fill: "2f80ed"}]
    path = {:path, @star, fill: "2f80ed", at: {-40, 60}}
    clip = {:rect, -50, 10, 200, 120, radius: 20}
    cases = [
      group({:blur, 8}, out), group({:shadow, {30, -20}, 5, "000000"}, out), group([{:blur, 3}, {:shadow, {-9, 4}, 3, "00ff00"}], out),
      # The items of `out` alone do not show here.
      group({:blur, 12}, {:rect, -60, 20, 58, 50, fill: "ffffff"}), group({:shadow, {60, 0}, 4, "ffffff80"}, {:rect, -60, 20, 40, 50, fill: "ffffff"}),
      # A path with lists of steps, a group with a layer, a clip, a mask and a blend in it.
      group({:blur, 6}, [path, out]), group({:blur, 6}, {:group, [opacity: 0.5], [out, path]}), group({:blur, 6}, {:group, [clip: clip], [out, path]}),
      group({:blur, 6}, {:group, [mask: [{:rect, -50, 0, 200, 60, fill: "ffffff"}]], [out, path]}), group({:blur, 6}, [out, {:group, [blend: :difference], [path]}]),
      group({:blur, 6}, {:group, [clip: {:path, @star, []}, at: {-50, 0}], out}), group({:blur, 6}, {:group, [clip: {:path, Vole.Path.new(@star), []}, at: {-50, 0}], out}),
      # What stands around a filter.
      group({:blur, 6}, out, clip: clip), group({:blur, 6}, out, mask: [path]), group({:blur, 6}, out, blend: :difference), group({:blur, 6}, out, clip: {:path, @star, []}, blend: :xor), group({:blur, 6}, out, opacity: 0.5, turn: 0.1),
      # A filter in a filter, a motion and a `:many`.
      group({:blur, 4}, [group({:shadow, {-30, 10}, 5, "000000"}, out), path]), group({:blur, 4}, {:group, [clip: clip], [group({:blur, 5}, out)]}),
      {:move, {-30, 0}, Vole.now() + 60_000_000, 1000, [group({:blur, 5}, [out, {:move, {20, 9}, Vole.now() + 60_000_000, 1000, [path]}])]},
      # The mask makes the group around smaller than what the filter in it gives.
      group({:blur, 4}, group({:blur, 6}, out, mask: [{:rect, 20, 20, 210, 130, fill: "ffffff"}])),
      group({:blur, 5}, {:many, {:circle, 0, 0, 9, fill: "ffffff"}, [{-8, 40}, {2, 80, 0, 2}, {238, 100}], []})
    ]
    quiet(fn ->
      for items <- cases do
        below = [{:rect, 0, 0, 120, 160, fill: "dfe6e9"}]
        {a, b} = {look([below, items]), look({:group, [at: {200, 150}], [below, items]}, {700, 500})}
        b = for y <- 150..309, into: <<>>, do: binary_part(b, (y * 700 + 200) * 4, 960)
        {n, spot} = far(a, b)
        # The ground of a blend has the same bytes, but a rest of half a step can go the other way.
        assert n <= 2, "#{n} away at #{inspect(spot)}: #{inspect(items, limit: 40)}"
      end
    end)
  end

  @tag skip: @skip
  test "all else of a group comes after its filter" do
    quiet(fn ->
      soft = look(group({:blur, 8}, @card))
      cut = look(group({:blur, 8}, @card, clip: {:rect, 0, 0, 62, 160}))
      # Beside the clip the blur is as with no clip.
      for x <- [40, 55, 61], do: assert(at(cut, x, 80) == at(soft, x, 80))
      assert alpha(cut, 62, 80) == 0 and alpha(soft, 62, 80) > 100
      same(group({:blur, 8}, @card, clip: {:rect, 0, 0, 62, 160}), group({:blur, 8}, @card, mask: [{:rect, 0, 0, 62, 160, fill: "000000"}]))
      same(group({:blur, 8}, @card, clip: {:rect, 0, 0, 62, 160}), {:group, [clip: {:rect, 0, 0, 62, 160}], [group({:blur, 8}, @card)]}, 0)
      for x <- [40, 61, 100], do: assert_in_delta(alpha(look(group({:blur, 8}, @card, opacity: 0.5)), x, 80), alpha(soft, x, 80) / 2, 1)
      below = {:rect, 0, 0, 240, 160, fill: "808080"}
      {r, _, _, _} = at(look([below, group({:blur, 8}, @card, blend: :add)]), 61, 80)
      assert_in_delta r, 128 + elem(at(soft, 61, 80), 0), 1
      # The filters go in their order, and one with nothing to do is none.
      same(group([{:blur, 3}, {:colors, @swap}], @card), group({:blur, 3}, put_elem(@card, 5, fill: "2b39c0")))
      same(group([{:blur, 0}], @card), @card, 0)
      assert Drawing.make([group([blur: 0], @card)]).layers == []
      # A shadow of a shadow holds the image of the group for its second pass.
      same(group([{:shadow, {20, 0}, 2, "0000ff"}, {:shadow, {0, 20}, 2, "00ff00"}], @card), group({:shadow, {0, 20}, 2, "00ff00"}, group({:shadow, {20, 0}, 2, "0000ff"}, @card)))
      # A motion with a turn turns the way of the shadow and the two sides of a blur.
      long = group([{:blur, 3}, {:shadow, {20, 5}, 2, "0000ff"}], {:rect, 0, 0, 40, 20, fill: "c0392b"}, scale: {2, 1})
      same({:group, [at: {100, 60}], [{:move, {0, 0, 0.7}, Vole.now() + 60_000_000, 1000, [long]}]}, {:group, [at: {100, 60}, turn: 0.7], [long]}, 3)
    end)
  end

  @tag skip: @skip
  test "a filter in a depth is as wide as the sheet makes it" do
    quiet(fn ->
      for filter <- [{:blur, 5}, {:shadow, {12, -8}, 4, "0000ff"}, {:colors, @swap}], items <- [@card, {:rect, -60, 40, 100, 60, fill: "c0392b"}] do
        # The world of a depth has other pixels than the screen, so a soft edge can be a little different.
        # A sharp corner can be 0.2 wrong there, so a blur stands before each filter.
        filter = [{:blur, 3}, filter]
        same(group(filter, items, matrix: @flat), group(filter, items), 6)
        # The edge of a clip can be 0.1 wrong there, with no filter too, so lines hide it.
        clip = {:rect, 20, 0, 100, 90}
        lines = [{:rect, 18, 0, 4, 160, fill: "ffffff"}, {:rect, 118, 0, 4, 160, fill: "ffffff"}, {:rect, 0, 88, 240, 4, fill: "ffffff"}]
        same([{:group, [clip: clip, matrix: @flat], [group(filter, items)]}, lines], [group(filter, items, clip: clip), lines], 6)
      end
      # A sheet that is larger than the picture shows only a part of itself, and a filter on it reads more than that.
      far = {:rect, -500, -500, 498, 1000, fill: "ffffff"}
      same({:group, [matrix: @flat], [group({:blur, 12}, [far, {:rect, 230, 0, 900, 90, fill: "c0392b"}])]}, group({:blur, 12}, [far, {:rect, 230, 0, 900, 90, fill: "c0392b"}]), 6)
      # A depth in a filter.
      same(group({:blur, 6}, {:group, [matrix: @flat], [{:rect, -60, 40, 58, 60, fill: "ffffff"}]}), group({:blur, 6}, {:rect, -60, 40, 58, 60, fill: "ffffff"}), 4)
    end)
  end

  @tag skip: @skip
  test "no group reads the pixels of another one" do
    :rand.seed(:exsss, {1, 2, 3})
    spot = fn -> {:rand.uniform(260) - 40, :rand.uniform(180) - 40} end
    one = fn i ->
      {x, y} = spot.()
      filter = Enum.at([[blur: 2 + rem(i, 9)], [{:shadow, {5, 5}, 3, "0000ff"}], [{:colors, @swap}], [{:blur, 3}, {:shadow, {-9, 2}, 4, "00ff0080"}]], rem(i, 4))
      group(filter, [{:rect, x, y, 30, 40, fill: "ff8040"}, {:circle, x + 30, y + 20, 18, fill: "4080ffc0"}])
    end
    quiet(fn ->
      for _ <- 1..4 do
        all = for i <- 1..14, do: one.(i)
        # Each one alone, and then one over the other by hand.
        want = Enum.reduce(all, List.duplicate(0.0, 240 * 160 * 4), fn item, below ->
          Enum.zip_with(Enum.chunk_every(below, 4), for(<<p::binary-4 <- look(item)>>, do: p), fn d, <<_::24, a>> = s -> Enum.zip_with(d, :binary.bin_to_list(s), &(&2 + &1 * (1 - a / 255))) end) |> Enum.concat()
        end)
        {n, spot} = far(look(all), for(v <- want, into: <<>>, do: <<v |> round() |> min(255)>>))
        assert n <= 5, "#{n} away at #{inspect(spot)}"
      end
    end)
  end

  @tag skip: @skip
  test "colors count without the alpha in them, and can fill what is clear" do
    quiet(fn ->
      a = look(group({:colors, @swap}, {:rect, 60, 50, 80, 60, fill: "ff804080"}))
      assert at(a, 100, 80) == {32, 64, 128, 128} and at(a, 10, 10) == {0, 0, 0, 0}
      # Half of green, everywhere in the clip, also where the group has nothing and with no item at all.
      fill = [0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0.5]
      for items <- [[], [@card]] do
        a = look(group({:colors, fill}, items, clip: {:rect, 0, 0, 200, 100}))
        for {x, y} <- [{0, 0}, {100, 80}, {199, 99}], do: assert(elem(at(a, x, y), 1) in 127..128 and alpha(a, x, y) in 127..128)
        assert at(a, 200, 50) == {0, 0, 0, 0} and at(a, 50, 100) == {0, 0, 0, 0}
      end
      # The numbers end at 0 and 1.
      assert at(look(group({:colors, List.duplicate(1.0e6, 20)}, @card)), 100, 80) == {255, 255, 255, 255}
      assert at(look(group({:colors, List.duplicate(-1.0e6, 20)}, @card)), 100, 80) == {0, 0, 0, 0}
    end)
  end

  # What `behind:` of a group with this matrix must be: the same items as a group with a filter, over themselves.
  defp glass({a, b, c, d, e, f} = m, s, opts, items) do
    k = a * d - b * c
    back = {d / k, -b / k, -c / k, a / k, (c * f - d * e) / k, (b * e - a * f) / k}
    {{:group, [{:matrix, m}, {:behind, {:blur, s}} | opts], items}, &{:group, [{:matrix, m} | opts], [group([blur: s], [{:group, [matrix: back], &1}]), items]}}
  end

  @tag skip: @skip
  test "behind: is the blur of all that is below the group, cut as the group is" do
    below = [{:rect, -100, -100, 500, 400, fill: "dfe6e9"}, {:rect, 40, 30, 100, 20, fill: "2b2118"}, {:circle, 120, 90, 40, fill: "c0392b"}, {:path, @star, fill: "2f80edc0", at: {60, 10}}]
    # With clear parts below.
    some = tl(below)
    still = {1, 0, 0, 1, 0, 0}
    clip = {:rect, 50, 20, 130, 100, radius: 20}
    path = {:path, @star, []}
    tint = [{:rect, 60, 40, 60, 40, fill: "ffffff80"}, {:circle, 150, 90, 14, fill: "27ae60"}]
    mask = [{:rect, 50, 30, 60, 90, fill: "ffffff80"}, {:circle, 150, 80, 30, fill: "ffffff"}]
    # With an opacity the group on the other side is a layer too. Else its items are cut one by one, and a soft edge has more of what is below.
    cases = [
      {still, 6, [clip: clip], tint}, {still, 1, [clip: clip], []}, {still, 6, [], tint}, {still, 40, [clip: clip], tint}, {{1, 0, 0, 1, 12.5, 7.25}, 6, [clip: clip, opacity: 0.5], tint},
      {{1.5, 0.5, -0.4, 0.8, 20, 0}, 5, [clip: clip], tint}, {{0.8, 0.6, -0.6, 0.8, 60, -40}, 5, [clip: path, opacity: 0.7], tint}, {still, 6, [clip: {:path, Vole.Path.new(@star), []}, opacity: 0.7], tint},
      {still, 6, [mask: mask], tint}, {still, 6, [mask: mask, clip: path], tint}, {still, 6, [clip: clip, mask: mask, opacity: 0.5], []}, {still, 6, [clip: clip, blend: :multiply], tint}, {still, 6, [clip: path, blend: :difference], []},
      {still, 6, [clip: clip], [group([blur: 3], tint)]}, {still, 6, [clip: {:rect, 300, 300, 10, 10}], tint}
    ]
    quiet(fn ->
      # The picture itself, a group with an opacity, a filter, a mask, and a filter around a group with an opacity.
      for {m, s, opts, items} <- cases, {n, below} <- [{0, below}, {0, some}, {1, some}, {2, some}, {3, some}, {4, some}] do
        {glass, want} = glass(m, s, opts, items)
        around = fn items -> case n do
          0 -> items
          1 -> [{:rect, 0, 0, 90, 160, fill: "f1c40f"}, {:group, [opacity: 0.5], items}]
          2 -> [{:rect, 0, 0, 90, 160, fill: "f1c40f"}, group([{:shadow, {5, 5}, 3, "000000"}], items)]
          3 -> [{:group, [mask: items], [{:rect, 0, 0, 240, 160, fill: "ffffff"}]}]
          4 -> [group([blur: 2], [{:rect, 0, 0, 90, 160, fill: "f1c40f"}, {:group, [opacity: 0.5], items}])]
        end end
        {n, spot} = far(look(around.([below, glass])), look(around.([below, want.(below)])))
        assert n <= 3, "#{n} away at #{inspect(spot)}: #{inspect({m, s, opts, items, around.([])}, limit: 60)}"
      end
      # In a sheet it is the same, but the edges are softer. So this looks at pixels beside them.
      for {m, s, opts, items} <- cases, opts[:clip] == clip do
        [a, b] = for wrap <- [&{:group, [matrix: @flat], &1}, & &1], do: look([wrap.([below, elem(glass(m, s, opts, items), 0)])])
        for {x, y} <- [{100, 100}, {90, 60}, {20, 40}, {200, 140}], {v, w} <- Enum.zip(Tuple.to_list(at(a, x, y)), Tuple.to_list(at(b, x, y))), do: assert(abs(v - w) <= 6, "#{inspect({x, y, at(a, x, y), at(b, x, y)})}: #{inspect({m, s, opts})}")
      end
      # A blur of 0 leaves what is below as it is.
      same([some, {:group, [behind: {:blur, 0}, clip: clip], tint}], [some, {:group, [clip: clip], tint}], 0)
      # One glass over the other one.
      twice = fn all -> Enum.reduce([{60, 30, 90, 80}, {90, 60, 100, 70}], below, fn {x, y, w, h}, below -> with({glass, want} <- glass(still, 4, [clip: {:rect, x, y, w, h}], []), do: [below, if(all, do: glass, else: want.(below))]) end) end
      same(twice.(true), twice.(false), 3)
    end)
  end

  @tag skip: @skip
  test "behind: repeats the edge of the window, and reads nothing outside of the group around it" do
    white = {:rect, 0, 0, 240, 160, fill: "ffffff"}
    ball = group([blur: 30], {:circle, 230, 150, 20, fill: "00000000"})
    glass = fn opts, s -> {:group, [{:behind, {:blur, s}} | opts], []} end
    quiet(fn ->
      # The second one has images that are larger than the picture.
      for items <- [[white, glass.([], 20)], [white, ball, glass.([], 20)], [white, ball, glass.([clip: {:rect, -50, -50, 100, 100}], 20)], [{:rect, 0, 0, 240, 160, fill: "000000"}, ball, {:group, [opacity: 1], [white, glass.([], 20)]}]] do
        {n, spot} = far(look(items), look(white))
        assert n <= 1, "#{n} away at #{inspect(spot)}: #{inspect(items)}"
      end
      # What was in the images before does not come in, also not after a smaller picture.
      soft = [{:group, [opacity: 0.5], [{:rect, 80, 50, 60, 60, fill: "ffffff"}, {:circle, 90, 60, 9, fill: "000000"}, glass.([clip: {:rect, 70, 40, 60, 60}], 9)]}]
      :ok = Vole.show(soft)
      want = Vole.read()
      :ok = Vole.show([{:group, [opacity: 0.5], [white, white, glass.([], 3)]}, group([blur: 3], white)])
      Vole.read()
      :ok = Vole.show(soft)
      assert Vole.read() == want
    end)
  end

  @tag skip: @skip
  test "behind: reads pictures and a scene below, and over a scene that is a function it raises" do
    {me, away} = {self(), group([blur: 6], [{:rect, 0, 0, 120, 400, fill: "ff0000"}, {:rect, 120, 0, 300, 400, fill: "0000ff"}])}
    glass = [{:group, [behind: {:blur, 6}, clip: {:rect, 60, 40, 120, 60}], []}]
    row = fn bytes -> for x <- 0..239//5, do: at(bytes, x, 70) end
    read = fn -> with({240, 160, bytes} <- Vole.read(), do: for({r, g, b, a} <- row.(bytes), do: {b, g, r, a})) end
    near = fn a, b -> Enum.zip_with(a, b, fn a, b -> Enum.zip_with(Tuple.to_list(a), Tuple.to_list(b), &abs(&1 - &2)) |> Enum.max() end) |> Enum.max() end
    half = [{:rect, 0, 0, 120, 160, fill: "ff0000"}, {:rect, 120, 0, 120, 160, fill: "0000ff"}]
    want = row.(look([half, {:group, [clip: {:rect, 60, 40, 120, 60}], [away]}]))
    quiet(fn ->
      other = spawn_link(fn -> :ok = Vole.show(half, layer: -1); send(me, :shown); Process.sleep(:infinity) end)
      receive do: (:shown -> :ok)
      :ok = Vole.show(glass)
      assert near.(read.(), want) <= 2
      Process.unlink(other)
      Process.exit(other, :kill)
      :ok = Vole.scene([{:render, [], clear: {0.0, 1.0, 0.0, 1.0}}])
      assert Enum.uniq(read.()) == [{0, 255, 0, 255}]
      :ok = Vole.scene(nil)
    end)
    # The glass shows already, so the log has a line and the scene plays.
    assert capture_log(fn -> :ok = Vole.scene(fn _ -> [] end) end) =~ "no behind:"
    assert_raise ArgumentError, ~r/a scene that is a function/, fn -> Vole.show(glass) end
    # In a layer of its own it reads only that one.
    :ok = Vole.show([{:group, [opacity: 0.5], [half, glass]}])
    :ok = Vole.scene(nil)
  end

  @tag skip: @skip
  test "two windows of different size, a new size, a lost card and keep: show the same group" do
    :ok = Vole.subscribe(self())
    items = [group([{:blur, 5}, {:shadow, {9, 9}, 4, "000000"}], [{:rect, -30, 40, 90, 60, fill: "c0392b"}, {:circle, 100, 80, 30, fill: "2f80ed"}])]
    want = look(items)
    part = fn {w, _, bytes} -> for(y <- 0..159, into: <<>>, do: binary_part(bytes, y * w * 4, 960)) end
    # `Vole.read/1` has red first.
    want = for(<<b, g, r, a <- want>>, into: <<>>, do: <<r, g, b, a>>)
    all = fn names -> for(n <- names, do: assert({n, true} == {n, elem(far(part.(Vole.read(window: n)), want), 0) <= 1})) end
    quiet(fn ->
      window(:b, {600, 300})
      for n <- [:main, :b], do: :ok = Vole.show(items, window: n)
      all.([:main, :b])
      send(Vole, {:frame, :stopped, :sys.get_state(Vole).windows.main.id, :VK_ERROR_DEVICE_LOST})
      assert_receive {:vole, :new_card}, 10_000
      all.([:main, :b])
      # A smaller window shows its part of the picture that it has.
      sized(:b, {240, 160})
      all.([:main, :b])
      :ok = Vole.close(:b)
      for _ <- 1..3, do: assert(elem(far(look(items), look(items)), 0) == 0)
    end)
    a = Drawing.make(items, size: @size, keep: :a)
    b = Drawing.make(items, size: @size, keep: :a)
    assert {a.pieces, a.places, a.layers} == {b.pieces, b.places, b.layers}
    Drawing.forget(:a)
  end

  test "what a stranger sends raises, or has a bound" do
    make = fn filter -> Drawing.make([group(filter, @card)], size: @size) end
    for {filter, text} <- [{[blur: -1], ~r/a blur is not under 0/}, {[blur: "4"], ~r/not a number/}, {[blur: 1.0e9], ~r/not a number|number .* larger|larger one/}, {[blur: 257], ~r/reach at most 768 pixels/}, {[{:shadow, {700, 0}, 30, "000000"}], ~r/reach at most 768/},
        {[{:shadow, {0, 1}, 3, "wrong"}], ~r/not a color/}, {[{:shadow, 4, 3, "000000"}], ~r/a filter is/}, {[{:colors, [1, 2]}], ~r/20 numbers/}, {[{:colors, List.duplicate(:a, 20)}], ~r/not a number/}, {[:blur], ~r/a filter is/}, {[blur: 200, blur: 60], ~r/reach at most 768/}],
      do: assert_raise(ArgumentError, text, fn -> make.(filter) end)
    assert_raise ArgumentError, ~r/filter: is a list/, fn -> Drawing.make([{:group, [filter: {:blur, 4}], [@card]}]) end
    assert_raise ArgumentError, ~r/reach at most 768/, fn -> Drawing.make([{:group, [scale: 100], [group([blur: 3], @card)]}]) end
    for {opts, text} <- [{[behind: {:blur, -1}], ~r/a blur is not under 0/}, {[behind: {:blur, 257}], ~r/reach at most 768/}, {[behind: {:blur, 9}, scale: 100], ~r/reach at most 768/}, {[behind: [blur: 4]], ~r/behind: is a blur/}, {[behind: {:shadow, {1, 1}, 2, "000000"}], ~r/behind: is a blur/}, {[behind: {:blur, "4"}, opacity: 0], ~r/not a number/}, {[behind: {:blur, 4}, matrix: @flat], ~r/a depth/}],
      do: assert_raise(ArgumentError, text, fn -> Drawing.make([{:group, opts, []}], size: @size) end)
    glass = fn n -> List.duplicate({:group, [behind: {:blur, 1}, clip: {:rect, 0, 0, 4, 4}], []}, n) end
    assert length(Drawing.make(glass.(341), size: @size).layers) == 341
    assert_raise ArgumentError, ~r/need 1026 layers/, fn -> Drawing.make(glass.(342), size: @size) end
    assert_raise ArgumentError, ~r/asks too much/, fn -> Drawing.make([{:group, [behind: {:blur, 256}], []}], size: {4096, 4096}) end
    # A wrong filter raises in a group that shows nothing too.
    for opts <- [[opacity: 0], [scale: 0], [clip: {:path, [], []}]], do: assert_raise(ArgumentError, ~r/a blur is not under 0/, fn -> Drawing.make([group([blur: -1], @card, opts)]) end)
    nest = fn n -> Enum.reduce(1..n, @card, fn _, items -> group([blur: 0.1], items) end) end
    assert length(Drawing.make([nest.(64)], size: @size).layers) == 64
    assert_raise ArgumentError, ~r/at most 64 groups/, fn -> Drawing.make([nest.(1000)], size: @size) end
    # A blur counts as three layers.
    many = fn n -> for(i <- 1..n, do: group([blur: 2], {:rect, rem(i, 200), 0, 8, 8, fill: "ffffff"})) end
    assert length(Drawing.make(many.(341), size: @size).layers) == 341
    assert_raise ArgumentError, ~r/need 1026 layers/, fn -> Drawing.make(many.(342), size: @size) end
    assert_raise ArgumentError, ~r/need 1025 layers/, fn -> make.(List.duplicate({:colors, @swap}, 1024)) end
    # The work: 2 passes with about 769 pixels for one, over 4,096 x 4,096 and more.
    assert_raise ArgumentError, ~r/asks too much/, fn -> Drawing.make([group([blur: 256], {:rect, 0, 0, 4096, 4096, fill: "ffffff"})], size: {4096, 4096}) end
    # The sums of the second list of steps start again while each group is open, so each one has an image then. One of 4,096 x 4,096 pixels has 64 MB.
    steps = {:path, [from: {0, 0}, line: {4096, 0}, line: {4096, 4096}], fill: "c0392b"}
    full = fn n -> Enum.reduce(1..n, [steps, steps], fn _, items -> [@card, group([colors: @swap], items)] end) end
    assert Drawing.make(full.(2), size: {4096, 4096})
    assert_raise ArgumentError, ~r/need 5 layers.*256 MB/, fn -> Drawing.make(full.(4), size: {4096, 4096}) end
  end

  test "items that stand outside of the picture count when a filter reads them" do
    size = {1920, 1080}
    far = fn n, m -> [group([{:shadow, {760, 0}, 0, "000000"}], [{:rect, -762, 0, 10, 10, fill: "ffffff"}, List.duplicate({:rect, 1170, 0, 740, 1080, fill: "ffffff"}, n), List.duplicate({:path, [from: {1170, 0}, line: {1910, 0}, line: {1910, 1080}, line: {1170, 1080}], fill: "ffffff"}, m)])] end
    assert Drawing.make(far.(100, 9), size: size)
    assert_raise ArgumentError, ~r/asks too much/, fn -> Drawing.make(far.(20_000, 0), size: size) end
    assert_raise ArgumentError, ~r/lists of steps are too large/, fn -> Drawing.make(far.(1, 200), size: size) end
  end

  @tag skip: @skip
  test "behind: with a blur of 0, an empty mask or a mask and a path is cut as without it" do
    quiet(fn ->
      red = [{:rect, 0, 0, 200, 140, fill: "ff0000"}]
      clip = {:rect, 0, 0, 50, 50}
      assert look({:group, [behind: {:blur, 0}, clip: clip], red}) == look({:group, [clip: clip], red})
      below = [{:rect, 0, 0, 240, 160, fill: "ffffff"}, {:circle, 60, 60, 20, fill: "000000"}]
      for clip <- [{:path, @star, []}, {:rect, 9, 9, 90, 90}], do: assert(look([below, {:group, [behind: {:blur, 6}, mask: [], clip: clip], red}]) == look(below))
      assert_raise ArgumentError, ~r/cannot have this clip/, fn -> look([below, {:group, [behind: {:blur, 6}, mask: red, clip: {:path, @star, []}, blend: :src], red}]) end
      # In a sheet, the mask of a group does not cut what its filter reads.
      soft = fn mask -> group([blur: 8], group([blur: 4], {:rect, 60, 50, 80, 60, fill: "ffffff"}), mask) end
      sheet = &look({:group, [matrix: @flat], [&1]})
      {cut, all} = {sheet.(soft.(mask: [{:rect, 90, 0, 60, 160, fill: "ffffff"}])), sheet.(soft.([]))}
      for x <- [92, 100, 130], do: assert(abs(alpha(cut, x, 80) - alpha(all, x, 80)) <= 6, "#{x}: #{alpha(cut, x, 80)} and #{alpha(all, x, 80)}")
    end)
  end

  @tag skip: @skip
  test "the count of the images is the one that the card needs" do
    paint = fn -> :sys.get_state(Vole).paint end
    nest = fn n, filter -> Enum.reduce(1..n, @card, fn _, items -> [@card, group(filter, items)] end) end
    quiet(fn ->
      for {items, n} <- [{group([blur: 4], @card), 2}, {group({:shadow, {4, 4}, 4, "000000"}, @card), 3}, {group({:colors, @swap}, @card), 2}, {nest.(9, [blur: 1]), 11}, {nest.(9, {:shadow, {1, 1}, 1, "000000"}), 12}, {for(_ <- 1..30, do: group([blur: 4], @card)), 4},
          {[@card, {:group, [behind: {:blur, 4}], [@card]}], 4}, {[@card, {:group, [opacity: 0.5], [@card, {:group, [behind: {:blur, 4}, mask: [@card], blend: :multiply], [@card]}]}], 6}] do
        :ok = Vole.show(List.wrap(items))
        count = elem(paint.().layers_size, 1)
        assert count <= n and count >= min(n, 2), "#{count} images, and not #{n}"
        assert is_binary(look(items))
      end
    end)
  end

  @tag skip: @skip
  test "a shader of the program gets the point and the color of the group, turned, moved, cut, in a chain and in a depth" do
    items = [@card, {:circle, 120, 90, 24, fill: "2f80ed80"}]
    same = {:shader, Own.same(), []}
    quiet(fn ->
      # No pixel changes, also when a filter around it reads outside of the picture. A clip cuts a layer and not each item, so the group without the shader has a layer too.
      # Its filter fills as a shader does, because that makes the world of a depth larger and its picture less sharp.
      still = {:colors, [1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 1.0e-6]}
      for opts <- [[], [at: {-70, 20}, turn: 0.4, scale: 1.3], [scale: {0.7, 1.4}, clip: {:rect, 60, 40, 80, 80, radius: 40}], [opacity: 0.5, mask: [@card]], [blend: :difference], [matrix: @flat]] do
        same([@card, group(same, items, opts)], [@card, group(still, items, opts)], 2)
        same(group([blur: 4], [group([same, same], items, opts)]), group([blur: 4], [group(still, items, opts)]), 2)
        same(group([same, {:blur, 4}, same], items, opts), group([still, {:blur, 4}, still], items, opts), 2)
      end
      # The point turns and grows with the group, also far from it, and in the last picture of a motion.
      square = {:shader, Own.square(), [40]}
      for {opts, move} <- [{[at: {90, 60}], & &1}, {[at: {90, 60}, turn: 0.5, scale: 1.5], & &1}, {[at: {90, 60}, turn: 0.3], &{:move, {30, 10, 0.8}, Vole.now() + 1_000_000, 1000, [&1]}}],
        do: assert(elem(far(blurred(move.(group([square], [], opts))), blurred(move.({:group, opts, [{:rect, 0, 0, 40, 40, fill: "ffffff"}]}))), 0) <= 3)
      # It reads what the clip of its group cuts, and nothing outside of the picture.
      same(group({:shader, Own.moved(), [70]}, @card, clip: {:rect, 130, 0, 110, 160}), {:group, [clip: {:rect, 130, 0, 110, 160}], [{:rect, 130, 50, 80, 60, fill: "c0392b"}]})
      same(group({:shader, Own.moved(), [70 | List.duplicate(0, 62)] ++ [10]}, {:rect, -40, 50, 80, 60, fill: "c0392b"}), {:rect, 70, 60, 40, 60, fill: "c0392b"})
      # It fills what it shows, and nothing in a flat group.
      red = look(group({:shader, Own.red(), []}, [], clip: {:rect, 10, 10, 20, 20}))
      assert {at(red, 20, 20), at(red, 40, 20)} == {{255, 0, 0, 255}, {0, 0, 0, 0}}
      same(group({:shader, Own.square(), [40]}, @card, scale: {1, 0}), [])
      # The example of the docs.
      wave = look({:group, [at: {20, 20}, clip: {:rect, 0, 0, 220, 120}, filter: [{:shader, Wave.wave(), [6, 40]}]], [{:rect, 20, 20, 160, 80, fill: "2f80ed"}]})
      assert {alpha(wave, 37, 50), alpha(wave, 43, 50), alpha(wave, 37, 70), alpha(wave, 43, 70)} == {0, 0, 255, 255}
    end)
  end
  defp blurred(items), do: look(group([blur: 2], items))

  test "the code of a shader comes from its module, and not from the item" do
    [a, b] = for shader <- [Own.red(), %{Own.red() | code: "no code"}], do: Drawing.make([group([{:shader, %{Own.same() | code: shader.code}, []}], @card)], size: @size).shaders
    assert a == b and inspect(a, limit: :infinity) =~ inspect(Own.same().code, limit: :infinity)
  end

  @tag skip: @skip
  test "a wrong shader and wrong values raise in the caller" do
    make = fn shader, values -> Drawing.make([group({:shader, shader, values}, @card)], size: @size) end
    file = Own.same().code
    for shader <- [Own.corner(), Own.input(), Own.pushed(), Vole.Filters.colors(), Vole.Shader.new(file), file, "no shader", nil, :same], do: assert_raise(ArgumentError, ~r/a shader in filter: is a defshader :fragment/, fn -> make.(shader, []) end)
    for values <- [List.duplicate(1, 65), :none, 4], do: assert_raise(ArgumentError, ~r/at most 64 numbers/, fn -> make.(Own.same(), values) end)
    for values <- [[:a], ["1"], [1.0e300]], do: assert_raise(ArgumentError, fn -> make.(Own.same(), values) end)
    assert_raise UndefinedFunctionError, fn -> make.(%{Own.same() | from: {FiltersTest.Gone, :same}}, []) end
    assert [_] = make.(Own.same(), List.duplicate(1, 64)).shaders
    # The guess of the work counts it.
    assert_raise ArgumentError, ~r/asks too much/, fn -> Drawing.make([group(List.duplicate({:shader, Own.same(), []}, 20), @card)], size: {4096, 4096}) end
  end

  # A pixel of a window. `Vole.read/1` has red first.
  defp shown(x, name \\ :main), do: with({w, _, bytes} <- Vole.read(window: name), {b, g, r, a} <- at(bytes, x, 20, w), do: {r, g, b, a})
  # A call of a process of its own, whose compiler stops. The function lets it go on.
  defp compiling(message) do
    me = self()
    pid = spawn(fn -> receive(do: ({:reply, answer} -> send(me, {:answer, self(), answer}))); Process.sleep(:infinity) end)
    # Only the process that stopped another one can let it go on, and the graphics process waits for this one when the card goes.
    brake = spawn_link(fn ->
      receive(do: ({job, from} -> (:erlang.suspend_process(job); send(from, :stopped); receive(do: (:go -> :erlang.resume_process(job))))))
    end)
    :sys.replace_state(Vole, fn st ->
      {:noreply, new} = Vole.handle_call({System.monotonic_time(:millisecond) + 60_000, nil, message}, {pid, :reply}, st)
      [job] = Map.keys(new.card.jobs) -- Map.keys(st.card.jobs)
      send(brake, {job, self()})
      receive(do: (:stopped -> new))
    end)
    {pid, fn -> send(brake, :go) end}
  end

  @tag skip: @skip
  test "while the card compiles a shader the old picture stays and all else goes on, and the caller, the window or the card can go" do
    :ok = Vole.subscribe(self())
    vole = Process.whereis(Vole)
    [red, blue] = for color <- ["ff0000", "0000ff"], do: [{:rect, 0, 0, 240, 160, fill: color}]
    show = fn shader, values, name, layer -> {:show, name, Drawing.make([group({:shader, shader, values}, blue)], size: @size), layer} end
    quiet(fn ->
      window(:b, {240, 160})
      :ok = Vole.show(blue)
      {pid, go} = compiling(show.(Own.red(), [], :main, 1))
      :ok = Vole.show(red, window: :b)
      assert {shown(20), shown(20, :b), at(look(red), 20, 20)} == {{0, 0, 255, 255}, {255, 0, 0, 255}, {255, 0, 0, 255}}
      refute_received {:answer, ^pid, _}
      go.()
      assert_receive {:answer, ^pid, :ok}, 10_000
      assert shown(20) == {255, 0, 0, 255}
      Process.exit(pid, :kill)
      # The window goes.
      {pid, go} = compiling(show.(Own.same(), [], :b, 0))
      :ok = Vole.close(:b)
      go.()
      # `Vole.show/2` raises then, or gives :ok when the process heard of the end.
      assert_receive {:answer, ^pid, {:error, :no_window}}, 10_000
      Process.exit(pid, :kill)
      # The caller goes.
      {pid, go} = compiling({:picture, Drawing.make([group({:shader, Own.moved(), [1]}, blue)], size: @size), @size, {:bgra8, {0, 0, 0, 0}}})
      Process.exit(pid, :kill)
      go.()
      assert at(look(blue), 20, 20) == {0, 0, 255, 255}
      # The card goes. Its end waits for the compiler.
      {pid, go} = compiling(show.(Own.square(), [100], :main, 2))
      send(Vole, {:frame, :stopped, :sys.get_state(Vole).windows.main.id, :VK_ERROR_DEVICE_LOST})
      go.()
      assert_receive {:vole, :new_card}, 20_000
      assert_receive {:answer, ^pid, :ok}, 10_000
      assert shown(20) == {255, 255, 255, 255}
      Process.exit(pid, :kill)
    end)
    assert Process.whereis(Vole) == vole
  end

  @tag skip: @skip
  test "a picture with a shader is there again after a lost card and after a crash" do
    :ok = Vole.subscribe(self())
    shows = fn -> {shown(20), shown(60)} end
    :ok = Vole.show([{:rect, 0, 0, 240, 160, fill: "0000ff"}, group({:shader, Own.square(), [40]}, [])])
    want = {{255, 255, 255, 255}, {0, 0, 255, 255}}
    assert shows.() == want
    send(Vole, {:frame, :stopped, :sys.get_state(Vole).windows.main.id, :VK_ERROR_DEVICE_LOST})
    assert_receive {:vole, :new_card}, 10_000
    until(fn -> :sys.get_state(Vole).card.making == 0 end)
    assert shows.() == want
    old = Process.whereis(Vole)
    capture_log(fn ->
      Process.exit(old, :kill)
      until(fn -> Process.whereis(Vole) not in [nil, old] and :sys.get_state(Vole).card.making == 0 end)
      assert shows.() == want
    end)
  end
  defp until(done, n \\ 1000), do: done.() || (n > 0 || flunk("it never came"); Process.sleep(10); until(done, n - 1))
end
