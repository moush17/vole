defmodule Vole.PassesTest do
  use ExUnit.Case, async: true
  alias Vole.Card.{Buffer, Image, Passes, Sampler}
  alias Vole.Paint
  alias Vole.Vk.Call

  # A shader for the check is its entry point only.
  @vertex <<0x07230203::little-32, 0::128, 15::little-16, 3::little-16, 0::little-32, 0::32>>
  @fragment <<0x07230203::little-32, 0::128, 15::little-16, 3::little-16, 4::little-32, 0::32>>
  @compute <<0x07230203::little-32, 0::128, 15::little-16, 3::little-16, 5::little-32, 0::32>>
  @a %Image{id: 1, slot: 7, format: :rgba8, name: "a"}
  @b %Image{id: 2, slot: 8, format: :rgba8, name: "b"}
  @data %Buffer{id: 3, name: "data"}
  @depth %Image{id: 4, slot: 9, format: :depth, name: "depth"}

  defp row(%Buffer{}), do: %{size: 64, address: 0x1000}
  defp row(%Image{format: f}), do: %{format: f, written: true, mipmaps: false}
  defp check(passes, place \\ :scene), do: Passes.check!(passes, place, &row/1)
  defp barriers(passes), do: passes |> check() |> Passes.uses(fn _ -> {8, 8} end) |> Passes.barriers()
  defp draw(push \\ [], more \\ []), do: {:draw, @vertex, @fragment, [count: 3, push: push] ++ more}

  @color :VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT
  @shader :VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT
  @pixels :VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT

  test "a pass waits for what it reads, and a pass that shares nothing waits for nothing" do
    assert barriers([{:render, [draw()]}]) == [nil]
    [first, second, third] = barriers([{:render, [draw()], [to: @a]}, {:render, [draw([@a])]}, {:compute, @compute, [groups: {1, 1, 1}, writes: [@data]]}])
    # The frame before this one can still read the image.
    assert {from, _, [@color], _} = first
    assert @pixels in from
    assert {[@color], [_, :VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT], to, [:VK_ACCESS_2_SHADER_READ_BIT]} = second
    assert @pixels in to
    # Only its own writes of the last frame.
    assert {[@shader], _, [@shader], _} = third
  end

  test "two readers of one write need one barrier, and the bytes of push: stand as in a struct" do
    [_, second, third] = barriers([{:render, [draw()], [to: @a]}, {:render, [draw([@a])], [to: @b]}, {:render, [draw([@a])]}])
    assert second
    assert third == nil
    bytes = Passes.bytes([1.0, @data, {2.0, 3}, @a, %Sampler{slot: 5}, :time, :live, :size], %{time: 0x2000, size: {8, 4}, objects: &row/1})
    assert bytes == <<1.0::float-little-32, 0::32, 0x1000::little-64, 2.0::float-little-32, 3::little-32, 7::little-32, 5::little-32, 0x2000::little-64, 0x2040::little-64, 8.0::float-little-32, 4.0::float-little-32>>
  end

  defp counted(opts), do: {:render, [{:draw, @vertex, @fragment, opts}]}
  test "a draw with counts: waits for the shader that wrote its command" do
    passes = [{:compute, @compute, [groups: {1, 1, 1}, writes: [@data]]}, counted(counts: {@data, 2}, indices: @data)]
    assert [_, {[@shader], _, to, access}] = barriers(passes)
    assert :VK_PIPELINE_STAGE_2_DRAW_INDIRECT_BIT in to and :VK_ACCESS_2_INDIRECT_COMMAND_READ_BIT in access
  end

  test "a scene and run/1 share no target of Vole, because they run at the same time" do
    own = fn place -> [{:render, [draw()], [to: @a, depth: true, samples: 4]}, {:render, [draw()], [to: @a, depth: true]}] |> then(&if(place == :scene, do: &1 ++ [{:render, [draw()]}], else: &1)) |> check(place) |> Passes.own(fn _ -> {8, 8} end) end
    assert length(own.(:scene)) == 3 and own.(:scene) -- own.(:run) == own.(:scene)
  end

  test "a wrong list says what to do" do
    for {text, passes} <- [
          {"no pass draws to :screen", [{:render, [draw()], [to: @a]}]}, {"needs a vertex shader", [{:render, [{:draw, @fragment, @vertex, count: 3}]}]},
          {"needs writes:", [{:compute, @compute, [groups: {1, 1, 1}]}]}, {"draws into the image \"a\" and reads it", [{:render, [draw([@a])], [to: @a, name: "glow"]}]},
          {"has no option too:. It has to:", [{:render, [], [too: 1]}]}, {"room for 256", [{:render, [draw([<<0::size(257 * 8)>>])]}]}, {"Give the image \"depth\" as depth:", [{:render, [], [to: @depth]}]},
          {"Give the pass depth: true", [{:render, [draw([], depth: :less)]}]}, {"mipmaps: true", [{:mipmaps, @a}]},
          {"clear_depth: is a number from 0.0 to 1.0", [{:render, [draw()], [depth: true, clear_depth: 2]}]}, {"has clear_depth: and no depth:", [{:render, [draw()], [clear_depth: 0]}]},
          {"first: is the number", [{:render, [draw([], first: -1)]}]}, {"first: and count: are 14 and 3, and the buffer \"data\" has only 16 indices", [{:render, [draw([], first: 14, indices: @data)]}]},
          {"with counts: has no count:", [{:render, [draw([], indices: @data, counts: {@data, 0})]}]}, {"with counts: has no instances:", [counted(counts: {@data, 0}, indices: @data, instances: 2)]},
          {"with counts: has no first:", [counted(counts: {@data, 0}, indices: @data, first: 0)]}, {"with counts: needs indices:", [counted(counts: {@data, 0})]},
          {"the command 3, counted from 0, and the buffer \"data\" has only 3 commands", [counted(counts: {@data, 3}, indices: @data)]},
          {"counts: is {buffer, n}", [counted(counts: @data, indices: @data)]}, {"counts: is {buffer, n}", [counted(counts: {@data, -1}, indices: @data)]}] do
      assert_raise ArgumentError, ~r/#{Regex.escape(text)}/, fn -> check(passes) end
    end
    assert_raise ArgumentError, ~r/run\/1 has no :screen/, fn -> check([{:render, [draw()]}], :run) end
    assert_raise ArgumentError, ~r/"a" has \{8, 8\}, .*"b" \{4, 4\}/, fn -> Passes.sizes!(check([{:render, [], [to: [@a, @b]]}, {:render, []}]), fn @b -> {4, 4}; _ -> {8, 8} end) end
  end

  test "with an image in place of the screen, a second target still needs the size of the screen" do
    list = Passes.onto(check([{:render, [], [to: [:screen, @b]]}]), @a, {8, 8})
    # The image itself can be larger.
    size = fn b -> fn @a -> {256, 256}; @b -> b end end
    assert Passes.sizes!(list, size.({8, 8})) == [{8, 8}]
    assert_raise ArgumentError, ~r/one size/, fn -> Passes.sizes!(list, size.({4, 4})) end
  end

  test "the image of groups: belongs to its pass" do
    list = check([{:compute, @compute, [groups: {:each, @b, 8}, writes: [@data]]}, {:render, []}])
    assert Enum.sort(Passes.ids(list)) == [2, 3]
  end

  test "an image two times in to:" do
    for to <- [[@a, @b, @a], [:screen, :screen]], do: assert_raise(ArgumentError, ~r/two times/, fn -> check([{:render, [], [to: to]}, {:render, []}]) end)
  end

  defmodule Structs do
    use Vole.Shader
    defgpustruct One, image: texture2d, weight: f32
    defgpustruct Push, count: u32, data: address(f32), size: vec2, list: array(One, 2), smooth: sampler, half: f16, time: address(u32)
    defgpustruct Outer, weight: f32, one: One, data: address(f32), size: vec2, more: One, count: u32
    defshader :vertex, corner(p :: push(Push)), do: vec4(p.size, p.data[0], 1.0)
    defshader :fragment, paint(p :: push(Push)), do: vec4(p.list[1].weight)
  end

  test "a struct of defgpustruct in push:" do
    push = %Structs.Push{count: 3, data: @data, size: :size, list: [%Structs.One{image: @a, weight: 1}, %Structs.One{image: @b, weight: 0.5}], smooth: %Sampler{slot: 5}, half: 0.5, time: :time}
    pass = &{:render, [{:draw, Structs.corner(), Structs.paint(), count: 3, push: &1}]}
    [%{draws: [d]}] = checked = check([pass.(push)])
    bytes = Passes.bytes(d.push, %{time: 0x2000, size: {8, 6}, objects: &row/1})
    # The same bytes as those of a struct with the numbers of these handles.
    numbers = %{push | data: 0x1000, size: {8.0, 6.0}, list: [%Structs.One{image: 7, weight: 1.0}, %Structs.One{image: 8, weight: 0.5}], smooth: 5, time: 0x2000}
    assert bytes == Vole.Shader.pack(numbers)
    # The list holds the buffer and both images, as with a list of values.
    assert Enum.sort(Passes.ids(checked)) == [1, 2, 3]
    for {wrong, text} <- [
      {%{push | data: @a}, ~r/data: of %Vole.PassesTest.Structs.Push\{\} is a address.f32., and not %Vole.Card.Image/},
      {%{push | count: 1.5}, ~r/count: of .* is a u32, and not 1.5/},
      {%{push | list: [1]}, ~r/list: of/},
      {%Structs.One{image: @a}, ~r/has only 8 bytes, and the field data: of Vole.PassesTest.Structs.corner\(\) begins at the byte 8/},
      {%URI{}, ~r/push: is a list of values or a struct of defgpustruct/}
    ], do: assert_raise(ArgumentError, text, fn -> check([pass.(wrong)]) end)
    assert_raise ArgumentError, ~r/reads it. Draw into a second image/, fn -> check([{:render, [{:draw, Structs.corner(), Structs.paint(), count: 3, push: push}], to: @a}, {:render, []}]) end
    assert_raise ArgumentError, ~r/a shader is one of defshader/, fn -> check([{:compute, Structs, groups: {1, 1, 1}, writes: [@data]}]) end
  end

  test "a struct with handles in its structs, and what the draws of a pass share" do
    outer = %Structs.Outer{weight: 1, one: %Structs.One{image: @a, weight: 2}, data: @data, size: :size, more: %Structs.One{image: 5, weight: 3}, count: 4}
    draw = &{:draw, @vertex, @fragment, [count: 3, push: &1] ++ &2}
    [%{draws: [d]}] = checked = check([{:render, [draw.(outer, [])]}])
    numbers = %{outer | one: %{outer.one | image: 7}, data: 0x1000, size: {8, 6}}
    assert Passes.bytes(d.push, %{time: 0, size: {8, 6}, objects: &row/1}) == Vole.Shader.pack(numbers)
    assert Enum.sort(Passes.ids(checked)) == [1, 3]
    assert_raise ArgumentError, ~r/image: of .*One\{\} is a texture/, fn -> check([{:render, [draw.(%{outer | one: %{outer.one | image: @data}}, [])]}]) end
    # An object that went after the check, and the list from the table.
    assert Passes.here!(checked, &row/1) == checked
    assert_raise RuntimeError, "gone", fn -> Passes.here!(checked, fn h -> if(h == @a, do: raise("gone"), else: row(h)) end) end
    assert checked |> Passes.small() |> Passes.large() == checked
    # The same shaders with fewer bytes are looked at again.
    two = fn push -> {:draw, Structs.corner(), Structs.paint(), count: 3, push: push} end
    assert_raise ArgumentError, ~r/push: has only 8 bytes/, fn -> check([{:render, [two.([<<0::1024>>]), two.([<<0::64>>])]}]) end
    # A pipeline and a buffer of indices are taken again only when they change, and each pass begins with none.
    list = check([{:render, [draw.([], indices: @data), draw.([], []), draw.([], indices: @data), draw.([], indices: @data, cull: :back), draw.([], indices: %{@data | id: 5}), draw.([], indices: @data)]}, {:render, [draw.([], indices: @data)]}])
    pipes = Map.new(Enum.with_index(Passes.pipelines(list)))
    calls = Passes.calls(list, %{list: 1, layout: 2, set: 3, view: 4, pipes: pipes, own: %{}, objects: &%{vk: &1.id, at: 0}, size: fn :screen -> {8, 6} end, time: 0})
    assert for({name, args} <- calls, name in [:vkCmdBindPipeline, :vkCmdBindIndexBuffer, :vkCmdDraw, :vkCmdDrawIndexed], do: {name, if(name == :vkCmdBindPipeline, do: List.last(args), else: Enum.at(args, 1))}) ==
      [vkCmdBindPipeline: 0, vkCmdBindIndexBuffer: 3, vkCmdDrawIndexed: 3, vkCmdDraw: 3, vkCmdDrawIndexed: 3, vkCmdBindPipeline: 1, vkCmdDrawIndexed: 3, vkCmdBindPipeline: 0, vkCmdBindIndexBuffer: 5, vkCmdDrawIndexed: 3,
       vkCmdBindIndexBuffer: 3, vkCmdDrawIndexed: 3, vkCmdBindPipeline: 0, vkCmdBindIndexBuffer: 3, vkCmdDrawIndexed: 3]
  end

  test "the calls: a part of the target, and times for the first passes only" do
    pass = {:render, [{:draw, Structs.corner(), Structs.paint(), count: 3, push: [<<0::1024>>]}]}
    assert_raise ArgumentError, ~r/has no option area:/, fn -> check([{:render, [], area: {0, 0, 1, 1}}]) end
    [one, two] = check([pass, pass])
    [key] = Passes.pipelines([one])
    calls = Passes.calls([one, Map.put(two, :area, {2, 1, 4, 3})], %{list: 1, layout: 2, set: 3, view: 4, pipes: %{key => 5}, own: %{}, objects: &row/1, size: fn :screen -> {8, 6} end, time: 0, pool: 6, timed: 1, first: 10})
    all = fn name -> for({^name, args} <- calls, do: args) end
    assert all.(:vkCmdResetQueryPool) == [[1, 6, 10, 2]]
    assert for([_, _, 6, n] <- all.(:vkCmdWriteTimestamp2), do: n) == [10, 11]
    whole = %{offset: %{x: 0, y: 0}, extent: %{width: 8, height: 6}}
    part = %{offset: %{x: 2, y: 1}, extent: %{width: 4, height: 3}}
    assert for([_, %{renderArea: a}] <- all.(:vkCmdBeginRendering), do: a) == [whole, part]
    assert for([_, 0, 1, [a]] <- all.(:vkCmdSetScissor), do: a) == [whole, part]
    assert for([_, 0, 1, [%{width: w, height: h}]] <- all.(:vkCmdSetViewport), do: {w, h}) == [{8, 6}, {8, 6}]
  end

  test "the draws of a picture: their bytes are those of the structs of the shaders, and one step packs them as the three calls" do
    alias Vole.ItemShaders.{Push, SumPush}
    paint = %{letters: @a, sums: @a, edge: %Sampler{slot: 5}}
    d = %{way: :sum, items: 16, places: 32, clips: 48, paints: 56, stops: 64, table: 80, moves: 1, first: 9, edges: 96, sums: 112, grid: 4, many: %{data: 128, pieces: 3, group: 2, shift: {1.5, 2}, limit: 7, each: 3}}
    head = Passes.bytes(Paint.head(paint, @data, 0x9000, d), %{time: 0x2000, size: {8, 6}, objects: &row/1})
    push = %Push{items: 0x9010, places: 0x9020, clips: 0x9030, paints: 0x9038, stops: 0x9040, table: 0x9050, shapes: 0x1000, curves: 0x1000, rows: 0x1000, entries: 0x1000, time: 0x2000, size: {8, 6}, letters: 7, edge: 5,
      first: 9, moves: 1, many: 0x9080, shift: {1.5, 2}, group: 2, pieces: 3, limit: 7, each: 3}
    assert head <> Paint.tail(paint, 0x9000, d) == Vole.Shader.pack(%SumPush{all: push, edges: 0x9060, sums: 0x9070, image: 7, grid: 4})
    assert head <> Paint.tail(paint, 0x9000, %{d | way: :area}) == Vole.Shader.pack(push)
    draws = [{21, 4, <<1::64>>}, {22, 5, <<2::128>>}]
    calls = for {pipe, n, tail} <- draws, call <- [{:vkCmdBindPipeline, [1, :VK_PIPELINE_BIND_POINT_GRAPHICS, pipe]}, {:vkCmdPushConstants, [1, 2, :VK_SHADER_STAGE_ALL, 0, byte_size(head <> tail), head <> tail]}, {:vkCmdDraw, [1, 6, n, 0, 0]}], do: call
    last = {:vkCmdEndRendering, [1]}
    assert commands([{:draws, [1, 2, head, draws]}, last]) == commands(calls ++ [last])
    {_, bytes, _, reads} = Call.pack([{:draws, [1, 2, head, draws]}, {:vkEndCommandBuffer, [1]}])
    assert Call.unpack([{:draws, []}, {:vkEndCommandBuffer, [1]}], <<0::384, -1::little-64>>, bytes, reads) == [{nil, []}, {:VK_ERROR_OUT_OF_HOST_MEMORY, []}]
  end
  # What `Call.pack/1` makes of each call alone, one after the other.
  defp apart(calls) do
    {heads, bytes, places, _} = for call <- calls, reduce: {[], <<>>, [], 0} do
      {heads, bytes, places, at} ->
        {h, b, p, _} = Call.pack([call])
        {heads ++ for({n, pattern, a} <- h, do: {n, pattern, at + a}), bytes <> b, for(<<a::little-32, to::little-32 <- p>>, <<v::64>> = <<at + a::little-32, at + to::little-32>>, do: v) ++ places, at + byte_size(b)}
    end
    {heads, bytes, Enum.sort(places)}
  end
  # The name of each call, its whole arguments, and the bytes that they point to.
  defp commands(calls) do
    {heads, bytes, places, _} = Call.pack(calls)
    to = for <<at::little-32, target::little-32 <- places>>, into: %{}, do: {at, target}
    for {name, pattern, at} <- heads do
      args = for <<v::little-64 <- binary_part(bytes, at, Bitwise.band(pattern, 0xFF) * 8)>>, do: v
      {name, args, if(name == :vkCmdPushConstants, do: binary_part(bytes, to[at + 40], Enum.at(args, 4)))}
    end
  end

  test "the calls for all images at once have the bytes of those for each image alone" do
    passes = check([{:compute, @compute, [groups: {1, 1, 1}, writes: [@data], push: [:time]]}, {:render, [draw([:live, :size, 5]), draw([2.0])], [to: :screen, name: "a", depth: true, samples: 4, reads: [@a]]}, {:render, [], [to: :screen, clear: :keep]}])
    passes = List.update_at(passes, -1, &Map.put(&1, :runs, [{[:time, :size], [{21, 4, <<1::64>>}, {22, 5, <<2::128>>}]}, {[7, 8], [{21, 4, <<1::64>>}]}]))
    size = fn _ -> {8, 8} end
    f = %{layout: 70, set: 71, pipes: Map.new(Enum.with_index(Passes.pipelines(passes), 80)), objects: &row/1, own: Map.new(Enum.with_index(Passes.own(passes, size), 90)), size: size, pool: 72, timed: 2}
    one = for i <- 0..2, do: Map.merge(f, %{list: 1000 + i, view: 1100 + i, time: 0x2000 + i * 64, first: i * 4})
    all = fn key, bits -> {:each, one |> Enum.map(&<<&1[key]::little-size(bits)>>) |> List.to_tuple()} end
    each = Map.merge(f, %{list: {:each, :list}, view: all.(:view, 64), time: all.(:time, 64), first: all.(:first, 32)})
    calls = &Passes.calls(&1, each)
    {heads, bytes, places, kept} = Call.pack_each(calls.(passes), [1000, 1001, 1002])
    for {f, bytes} <- Enum.zip(one, bytes), do: assert({heads, bytes, Enum.sort(for <<p::64 <- places>>, do: p)} == apart(Passes.calls(passes, f)))
    # The next picture has the bytes of its own calls, also with another list, a new call and one less. What it did not use is gone.
    next = calls.([hd(passes), %{List.last(passes) | clear: {1.0, 0.0, 0.0, 1.0}}])
    {_, _, _, now} = made = Call.pack_each(next, [7], kept)
    assert made == Call.pack_each(next, [7]) and Enum.map(now, &elem(&1, 0)) == next and length(now) < length(kept)
    assert_raise ArgumentError, ~r/has 4 bytes/, fn -> Call.pack([{:vkCmdSetDepthBias, [1, {:each, {<<1>>}}, 0.0, 0.0]}]) end
  end

  test "the work for kept calls grows with the count of the calls and not with its square" do
    calls = fn from, count -> for i <- 1..count, do: {:vkCmdSetScissor, [{:each, :list}, from + i, 1, [%{extent: %{width: 5}}]]} end
    work = fn count ->
      {_, _, _, kept} = Call.pack_each(calls.(0, count), [1])
      {:reductions, a} = Process.info(self(), :reductions)
      # Nothing is there again.
      Call.pack_each(calls.(count, count), [1], kept)
      {:reductions, b} = Process.info(self(), :reductions)
      b - a
    end
    assert work.(4000) < 8 * work.(1000)
  end

  test "equal calls with a struct share their bytes, but not when Vulkan fills something" do
    area = &{:vkCmdSetScissor, [1, 0, 1, [%{extent: %{width: &1}}]]}
    {[{_, _, a}, {_, _, b}, {_, _, a}], _, _, _} = Call.pack([area.(1), area.(2), area.(1)])
    assert a != b
    ask = {:vkGetPhysicalDeviceFeatures2, [1, %{}]}
    {[{_, _, a}, {_, _, b}], _, _, _} = Call.pack([ask, ask])
    assert a != b
  end
end
