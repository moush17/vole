# This file also runs without mix. `VOLE_KHRONOS` is a folder with the sample files of Khronos, for the test of the fox.
Process.whereis(ExUnit.Server) || ExUnit.start()
for file <- ["setup", "gltf", "pose"], do: Code.require_file("support/#{file}.ex", __DIR__)
Code.require_file("../demo/demo.ex", __DIR__)

# `play:` of `Vole.World`: where the shaders put each corner, against `Vole.Test.Pose`, and how the pictures move.
defmodule PlayTest do
  use ExUnit.Case
  alias Vole.{Card, Gltf, Model, Orbit, Shader, TestSetup, World}
  alias Vole.World.Shaders.Head
  alias Vole.Test.Gltf, as: File3d
  alias Vole.Test.Pose
  @moduletag skip: TestSetup.skip()

  @screen [skip: System.get_env("VOLE_SCREEN") == nil && "needs VOLE_SCREEN, a place for windows"]

  # From the front: a meter is 16 pixels, and {0, 0} is the pixel {64, 32}.
  @front %{from: {0, 0, 5}, to: {0, 0, 0}, flat: 4}

  setup do
    test = self()
    :ok = :logger.add_handler(:play_test, __MODULE__, %{config: %{to: test}})
    TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: {128, 64}, layer: System.get_env("VOLE_LAYER") == "1")
    on_exit(fn -> :logger.remove_handler(:play_test); TestSetup.no_demo() end)
  end
  def log(%{msg: {:string, text}}, %{config: %{to: test}}), do: with(text = IO.chardata_to_string(text), true <- text =~ "Vulkan's test layer", do: send(test, {:layer, text}))
  def log(_, _), do: :ok
  defp close do
    Vole.close()
    refute_received {:layer, _}
  end

  defp reals(kind, all), do: {5126, kind, for(v <- List.flatten(all), into: <<>>, do: <<v::float-little-32>>)}
  defp turn({x, y, z}, angle), do: [x * :math.sin(angle / 2), y * :math.sin(angle / 2), z * :math.sin(angle / 2), :math.cos(angle / 2)]

  # A box from -1 to 1 with a skin of two joints, one at -1 and one at 0, and with two targets. Beside it stand the same box with its targets and no skin, and one that only its node moves.
  # The clip "Bend" has all three kinds of key, "Shake" moves other things and also the weights, and "Turn" is 45 degrees around the up axis at each time.
  # Each corner has its joints in two sets with other weights. `one: true` leaves it with the second joint alone.
  defp arm(name, opts \\ []) do
    {box, bytes} = File3d.box()
    [places, normals, indices] = for {%{type: type, componentType: kind}, view} <- Enum.zip(box.accessors, box.bufferViews), do: {kind, type, binary_part(bytes, view.byteOffset, view.byteLength)}
    n = 24
    weights = for i <- 0..(n - 1), do: if(opts[:one], do: [0, 1, 0, 0, 0, 0, 0, 0], else: for(j <- 0..7, do: rem(i * 7 + j * 5, 11) / 1))
    zero = [0, 0, 0]
    lists = [places, normals, indices,
      {5121, "VEC4", for(_ <- 1..n, into: <<>>, do: <<0, 1, 0, 0>>)}, reals("VEC4", Enum.map(weights, &Enum.take(&1, 4))),
      {5121, "VEC4", for(_ <- 1..n, into: <<>>, do: <<1, 0, 1, 1>>)}, reals("VEC4", Enum.map(weights, &Enum.drop(&1, 4))),
      reals("MAT4", [[1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 1, 0, 1], [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]]),
      reals("VEC3", for(i <- 0..(n - 1), do: [0.1 * rem(i, 3), 0.05 * rem(i, 5), 0])), reals("VEC3", for(i <- 0..(n - 1), do: [0, 0, 0.2 * rem(i, 4)])),
      reals("SCALAR", [0.25, 1, 2]), reals("VEC4", [turn({0, 0, 1}, 0.2), turn({1, 0, 0}, 1.5), Enum.map(turn({0, 1, 0}, 2.0), &-/1)]),
      reals("VEC3", [zero, zero, [1, 0, 0], [0, 1, 0], [0.5, 0, 0.5], [0, -1, 0], [1, 1, 0], [0, 1, 1], zero]), reals("VEC3", [[1, 1, 1], [1, 2, 1], [0.5, 0.5, 2]]),
      reals("SCALAR", [0, 1.5]), reals("VEC4", [turn({0, 0, 1}, -1), turn({0, 1, 1}, 0.7)]), reals("SCALAR", [0, 1, 1, 0.25]),
      reals("VEC4", [zero ++ [0], turn({1, 0, 0}, 0.3), [1, 0, 0, 0], [0, 1, 0, 0], turn({1, 0, 0}, 2.8), zero ++ [0]]),
      reals("SCALAR", [0]), reals("VEC4", [turn({0, 1, 0}, :math.pi() / 4)])]
    clip = fn name, all -> %{name: name, samplers: for({times, values, kind, _, _} <- all, do: %{input: times, output: values, interpolation: kind}),
      channels: for({{_, _, _, node, path}, i} <- Enum.with_index(all), do: %{sampler: i, target: %{node: node, path: path}})} end
    solid = %{attributes: %{POSITION: 0, NORMAL: 1}, indices: 2, material: 0}
    shaped = Map.put(solid, :targets, [%{POSITION: 8}, %{POSITION: 9, NORMAL: 8}])
    skinned = if(opts[:one], do: solid, else: shaped) |> put_in([:attributes], %{POSITION: 0, NORMAL: 1, JOINTS_0: 3, WEIGHTS_0: 4, JOINTS_1: 5, WEIGHTS_1: 6})
    File3d.new(lists, %{
      materials: [%{pbrMetallicRoughness: %{baseColorFactor: [0.5, 0.25, 0.8, 1], metallicFactor: 0, roughnessFactor: 1}}],
      meshes: [%{primitives: [skinned]}, %{primitives: [shaped]}, %{primitives: [solid]}],
      nodes: [%{children: [1], translation: [0, -1, 0]}, %{translation: [0, 1, 0]}, %{mesh: 0, skin: 0}, %{mesh: 1, translation: [4, 0, 0], weights: [0.5, 0]}, %{mesh: 2, translation: [-4, 0, 0], children: [3]}],
      scenes: [%{nodes: if(opts[:one], do: [0, 2], else: [0, 2, 4])}], skins: [%{joints: [0, 1], inverseBindMatrices: 7}],
      animations: if(opts[:one], do: [clip.("Turn", [{18, 19, "LINEAR", 1, "rotation"}])], else: [
        clip.("Bend", [{10, 11, "LINEAR", 1, "rotation"}, {10, 12, "CUBICSPLINE", 0, "translation"}, {10, 13, "STEP", 1, "scale"}, {10, 13, "LINEAR", 4, "scale"}]),
        clip.("Shake", [{14, 15, "LINEAR", 0, "rotation"}, {14, 16, "LINEAR", 3, "weights"}, {14, 17, "CUBICSPLINE", 4, "rotation"}])])
    }) |> File3d.write("play-#{name}.glb")
  end

  # The largest distance of a corner on the card from the one of `Vole.Test.Pose`, through the size of the model. `clips` are as those of `Pose.at/2`.
  defp apart(path, model, read, clips) do
    {passes, live} = World.passes([{:model, model, play: for({name, at, weight} <- clips, do: {name, weight, at: at})}], camera: @front)
    if Process.put(:shown, path) == path, do: :ok = Card.live(live), else: :ok = Vole.scene(passes, live: live)
    Vole.read()
    apart(passes, live, model, read, clips)
  end
  defp apart(passes, live, model, read, clips) do
    {:render, draws, _} = List.last(passes)
    pushes = for {:draw, _, _, opts} <- draws, do: opts[:push]
    bytes = Map.new([model.buffer | for({:compute, _, opts} <- passes, b <- opts[:writes], do: b)] |> Enum.uniq(), &{&1, Card.read(&1)}) |> Map.put(:live, live)
    pose = Pose.at(read, clips)
    {{a, b, c}, {d, e, f}} = model.box
    size = Enum.max([d - a, e - b, f - c])
    far = for {part, push} <- Enum.zip(read.parts, pushes), i <- 0..(part.corners - 1)//max(div(part.corners, 300), 1) do
      at = Pose.floats(bytes[push.corners], push.places + 3 * i, 3) ++ [1.0]
      at = for row <- Enum.chunk_every(Pose.floats(bytes[push.rows], 4 * push.row, 12), 4), do: Enum.zip_with(row, at, &*/2) |> Enum.sum()
      Enum.zip_with(at, Tuple.to_list(Pose.corner(read, part, pose, i)), &abs(&1 - &2)) |> Enum.max()
    end
    Enum.max(far) / size
  end
  defp both(path), do: with({:ok, read} <- Gltf.read(path, 1024 * 1024 * 1024), do: {Model.load!(path), read})

  test "the card puts each corner where Elixir does: three kinds of key, two sets of joints, targets, a node, and a mix" do
    path = arm("arm")
    {model, read} = both(path)
    assert model.clips == %{"Bend" => 2.0, "Shake" => 1.5}
    for i <- 0..19, t = i * 0.12 do
      for clips <- [[{"Bend", t, 1}], [{"Shake", t, 1}], [{"Bend", t, 0.3}, {"Shake", 2 - t / 2, 0.7}]], do: assert(apart(path, model, read, clips) < 1.0e-4, inspect(clips))
    end
    assert apart(path, model, read, []) < 1.0e-4
    close()
  end

  test "the same for the fox of Khronos" do
    case Path.join(System.get_env("VOLE_KHRONOS", "/none"), "Fox.glb") do
      path -> if File.exists?(path) do
        {model, read} = both(path)
        for i <- 0..19, t = i * 0.06, clips <- [[{"Run", t, 1}], [{"Walk", t / 2, 2}, {"Survey", 3 * t, 1}]], do: assert(apart(path, model, read, clips) < 1.0e-4, inspect(clips))
      else
        IO.puts("no Fox.glb in the folder VOLE_KHRONOS, so this test is left out")
      end
    end
    close()
  end

  defp picture(things, opts \\ []), do: (assert(World.show(things, Keyword.merge([camera: @front, tone: :none], opts)) == :ok); Vole.read())
  defp at({w, _, pixels}, x, y), do: with(<<r, g, b, _>> <- binary_part(pixels, 4 * (y * w + x), 4), do: {r, g, b})
  defp near({a, b, c} = color, {d, e, f}), do: assert(Enum.max([abs(a - d), abs(b - e), abs(c - f)]) <= 3, "#{inspect(color)} is not #{inspect({d, e, f})}")

  # The joint turns the box 45 degrees, so its edge is in the middle of the picture, and the normals of the two sides are {0.7071, 0, 0.7071} and {-0.7071, 0, 0.7071}.
  # The sun comes along the first one: NL = 1, NV = 0.7071, VH = cos 22.5 = 0.92388, F = 0.04. a2 = 1, so pi D = 1 and V = 0.5 / (NV + NL) = 0.292893.
  # With NV = 0.7071 the formulas of `lib/vole/world/shaders.ex` say e = 0.368108 and b = 0.003292, so the clear layer gives k = 0.018909 of the sky back, and the specular light of the sun grows by 1 + 0.04 (1 / e - 1) = 1.068664.
  # c = 0.96 base + 0.04 x 0.292893 x 1.068664 + (0.981091 base + 0.018909) sky, with the sky {0.15, 0.155, 0.165} of the horizon: 0.568938 -> 198.7, 0.293468 -> 147.4, 0.913143 -> 245.0.
  # The other side has NL = 0, so the sky alone: 0.076418 -> 78.1, 0.040948 -> 57.0, 0.132624 -> 101.9. At rest NV = 1, and it is 77.9, 56.5, 101.8.
  test "a normal turns with its corner" do
    model = Model.load!(arm("turn", one: true))
    picture = picture([{:model, model, play: "Turn"}, {:sun, {-1, 0, -1}}])
    near(at(picture, 74, 32), {199, 147, 245})
    near(at(picture, 54, 32), {78, 57, 102})
    # At rest, the front of the box looks at the camera, up to 16 pixels from the middle.
    picture = picture([{:model, model}, {:sun, {0, 0, 1}}])
    near(at(picture, 74, 32), {78, 57, 102})
    assert at(picture, 82, 32) == {0, 0, 0}
    close()
  end

  defp until(check), do: check.() || (Process.sleep(2); until(check))
  defp lost?(device), do: with(st <- :sys.get_state(Vole), do: st.card != nil and st.card.making == 0 and st.screen.id != device)
  defp lose do
    st = :sys.get_state(Vole)
    send(Vole, {:frame, :stopped, st.id, :VK_ERROR_DEVICE_LOST})
    until(fn -> lost?(st.screen.id) end)
  end
  # The clock in the buffer that the passes write.
  defp clock(passes), do: with({:compute, _, opts} <- hd(passes), <<_::32, now::little-64, _::binary>> = Card.read(hd(opts[:writes])), do: now)
  defp phase(now, start, long, speed), do: rem(now - start, round(long / speed * 1_000_000)) * speed / 1_000_000

  test "a clip plays on the clock of the card, with no new call" do
    path = arm("arm")
    {model, read} = both(path)
    start = Vole.now() - 700_000
    {passes, live} = World.passes([{:model, model, play: [{"Bend", 1, start: start}, {"Shake", 3, speed: 2, start: start}]}], camera: @front)
    :ok = Vole.scene(passes, live: live)
    clocks = for _ <- 1..6 do
      Process.sleep(60)
      Vole.read()
      now = clock(passes)
      assert abs(Vole.now() - now) < 2_000_000
      assert apart(passes, live, model, read, [{"Bend", phase(now, start, 2.0, 1), 1}, {"Shake", phase(now, start, 1.5, 2), 3}]) < 1.0e-4
      now
    end
    assert clocks == Enum.sort(clocks) and List.last(clocks) - hd(clocks) >= 300_000
    # The same in a window of `show/2`: the picture changes with no call, and with `at:` it does not.
    moves = fn play -> [first | more] = [picture([{:model, model, play: play}, {:sun, {0, 0, -1}}]) | for(_ <- 1..3, do: (Process.sleep(70); Vole.read()))]; Enum.any?(more, &(&1 != first)) end
    assert moves.("Shake")
    refute moves.({"Bend", at: 0.5})
    assert moves.({"Bend", start: Vole.now() - 300_000})
    refute moves.({"Bend", start: Vole.now() + 60_000_000})
    close()
  end

  # Six nodes, each 1.0e12 times as large as the one above and 1.0e12 away: the clip makes them so, and the file is a plain one at rest.
  test "numbers near the limits in a chain of nodes stay numbers" do
    big = 1.0e12
    {box, bytes} = File3d.box()
    [places, normals, indices] = for {%{type: type, componentType: kind}, view} <- Enum.zip(box.accessors, box.bufferViews), do: {kind, type, binary_part(bytes, view.byteOffset, view.byteLength)}
    lists = [places, normals, indices, {5121, "VEC4", for(_ <- 1..24, into: <<>>, do: <<0, 1, 0, 0>>)}, reals("VEC4", for(_ <- 1..24, do: [0.5, 0.5, 0, 0])),
      reals("SCALAR", [0, 1]), reals("VEC3", [[1, 1, 1], [big, -big, big]]), reals("VEC3", [[0, 0, 0], [-big, big, big]])]
    path = File3d.new(lists, %{
      meshes: [%{primitives: [%{attributes: %{POSITION: 0, NORMAL: 1, JOINTS_0: 3, WEIGHTS_0: 4}, indices: 2}]}, %{primitives: [%{attributes: %{POSITION: 0, NORMAL: 1}, indices: 2}]}],
      nodes: [%{mesh: 0, skin: 0} | for(i <- 1..6, do: if(i < 6, do: %{children: [i + 1]}, else: %{mesh: 1}))], scenes: [%{nodes: [0, 1]}], skins: [%{joints: [6, 5]}],
      animations: [%{name: "Grow", samplers: [%{input: 5, output: 6}, %{input: 5, output: 7}], channels: for(i <- 1..6, {s, way} <- [{0, "scale"}, {1, "translation"}], do: %{sampler: s, target: %{node: i, path: way}})}]
    }) |> File3d.write("play-big.glb")
    model = Model.load!(path)
    for at <- [0, 0.001, 0.5, 1] do
      {passes, live} = World.passes([{:model, model, play: {"Grow", at: at}, scale: 1.0e6}], camera: @front)
      :ok = Vole.scene(passes, live: live)
      {_, _, _} = Vole.read()
      {:compute, _, opts} = hd(passes)
      <<_::binary-16, bytes::binary>> = Card.read(hd(opts[:writes]))
      # All bits of the exponent say that a number is endless or none.
      assert for(<<_::16, 1::1, _::7, _::1, 127::7 <- bytes>>, do: 1) == []
      if at == 1, do: assert(bytes |> Pose.floats(0, div(byte_size(bytes), 4)) |> Enum.max() > 1.0e17)
    end
    close()
  end

  # The clock of the card starts again after 2 ** 32 microseconds. Here buffers take the place of `live:` and of the clock, so each moment is possible.
  test "the time has 64 bits: over the end of the 32 bits, a start long ago, one that comes, and a long clip" do
    path = arm("arm")
    {model, read} = both(path)
    # A clip of 6,000 seconds has a period of more than 32 bits.
    long = %{model | clips: %{model.clips | "Shake" => 6000.0}}
    size = Shader.size(Head)
    time = Card.buffer(<<0::64>>)
    run = fn model, play, times ->
      {[{:compute, pose, opts} | _], <<head::binary-size(^size), rest::binary>>} = World.passes([{:model, model, play: play}], camera: @front)
      head = %{Shader.unpack(Head, head) | now: List.to_tuple(for(<<w::little-32 <- <<hd(times)::little-64>> >>, do: w))}
      live = Card.buffer(Shader.pack(struct!(Head, Map.delete(head, :__struct__))) <> rest)
      push = opts[:push] |> Map.from_struct() |> Map.new(fn {k, v} -> {k, case v do :live -> live; :time -> time; v -> v end} end)
      room = hd(opts[:writes])
      # The run before had the same first moment, and then the clock goes on.
      Card.write(room, <<0::128>>)
      for now <- times do
        Card.write(time, <<now::little-32>>)
        :ok = Card.run([{:compute, pose, Keyword.put(opts, :push, struct!(opts[:push].__struct__, push))}])
        bytes = Card.read(room)
        <<_::32, clock::little-64, _::binary>> = bytes
        assert clock == now
        {_, nodes} = model.move.nodes
        Pose.floats(bytes, 4, 12 * nodes)
      end |> tap(fn _ -> Card.free(live) end)
    end
    same = fn stands, clips -> for {stand, {name, at}} <- Enum.zip(stands, clips), do: assert(Enum.zip_with(stand, Pose.at(read, [{name, at, 1}]).nodes |> Tuple.to_list() |> List.flatten(), &abs(&1 - &2)) |> Enum.max() < 1.0e-3, "#{name} #{at}") end
    turn = 0x100000000
    now = 77 * turn - 1_000_000
    minutes = 60_000_000
    # From just before the end on, then steps of up to 70 minutes, so the clock starts again more than one time.
    times = Enum.map([0, 999_999, 1_000_000, 1_000_001, 1_700_000, 70 * minutes, 140 * minutes + 7, 209 * minutes, 209 * minutes + 300_000], &(now + &1))
    for start <- [0, now - 123_456, now - 3 * turn - 5, -turn * 1000, -0x3FFFFFFFFFFFFFFF], do: same.(run.(model, {"Bend", start: start}, times), for(t <- times, do: {"Bend", phase(t, start, 2.0, 1)}))
    # Before its start, a clip stands at its first moment.
    start = now + 1_500_000
    same.(run.(model, {"Bend", start: start}, times), for(t <- times, do: {"Bend", if(t < start, do: 0.0, else: phase(t, start, 2.0, 1))}))
    # The time is a bit after the first frame.
    same.(run.(model, "Shake", [now + 500, now + 700]), for(t <- [now + 500, now + 700], do: {"Shake", phase(t, 0, 1.5, 1)}))
    period = 6_000_000_000
    begin = period * 55
    times = Enum.map([0, 400_000, 1_400_000, 3_000_000, 60 * minutes, 100 * minutes - 2_000_000, 100 * minutes + 900_000], &(begin + &1))
    same.(run.(long, "Shake", times), for(t <- times, do: {"Shake", rem(t, period) / 1_000_000}))
    close()
  end

  test "a new clip, weight, time or camera makes no new scene, and a buffer goes when nothing needs it" do
    [arm, turn] = for {name, opts} <- [{"arm", []}, {"turn", [one: true]}], do: Model.load!(arm(name, opts))
    solid = Model.load!(File3d.write(File3d.box(), "play-solid.glb"))
    :ok = World.show([{:model, solid}], camera: @front)
    count = Card.stats().buffers
    :ok = World.show([{:model, arm, play: "Bend"}], camera: @front)
    assert Card.stats().buffers == count + 1
    input = Card.input(:main)
    for {play, camera} <- [{"Bend", Orbit.around(arm)}, {"Shake", @front}, {[{"Bend", 1}, {"Shake", 2, speed: 3}], @front}, {{"Bend", at: 1}, @front}, {{"Bend", start: 5}, @front}, {nil, @front}], do:
      (assert World.show([{:model, arm, play: play}], camera: camera) == :ok; assert Card.input(:main) == input)
    # More things, another model, and none that moves.
    for {things, more} <- [{[{:model, arm}, {:model, arm, play: "Bend"}], 1}, {[{:model, turn}], 1}, {[{:model, solid}], 0}, {[{:model, turn}], 1}, {[], 0}] do
      assert World.show(things, camera: @front) == :ok
      assert Card.stats().buffers == count + more
    end
    # A scene of the program in between, and the world again.
    still = picture([{:model, arm, play: {"Bend", at: 1}}])
    :ok = Vole.scene([{:render, [], clear: {0.0, 0.0, 0.0, 1.0}}])
    assert Vole.read() != still
    assert picture([{:model, arm, play: {"Bend", at: 1}}]) == still
    assert Card.stats().buffers == count + 1
    # `passes/2` has a buffer of its own, so the window keeps its corners.
    {passes, live} = World.passes([{:model, arm, play: {"Bend", at: 0.3}}], camera: @front, tone: :none)
    assert Card.stats().buffers == count + 2
    assert Vole.read() == still
    :ok = Vole.scene(passes, live: live)
    other = Vole.read()
    assert other != still
    assert picture([{:model, arm, play: {"Bend", at: 0.3}}]) == other
    World.passes([])
    assert Card.stats().buffers == count + 1
    close()
  end

  test "the end of the process that shows a world, and a model that goes while it plays" do
    path = arm("arm")
    arm = Model.load!(path)
    solid = Model.load!(File3d.write(File3d.box(), "play-solid.glb"))
    before = picture([{:model, solid}])
    count = Card.stats().buffers
    # Another process loads the model and shows it, and ends.
    Vole.scene(nil)
    task = Task.async(fn -> World.show([{:model, Model.load!(path), play: "Bend"}, {:model, arm, play: "Shake"}]); {Vole.read() != before, Card.stats().buffers} end)
    assert Task.await(task) == {true, count + 2}
    until(fn -> Card.stats().buffers == count end)
    assert {_, _, _} = Vole.read()
    # The frames keep the memory of a model until another scene is there.
    picture = picture([{:model, arm, play: {"Bend", at: 1}}])
    used = Card.stats().used
    :ok = Model.free(arm)
    assert Vole.read() == picture
    assert Card.stats().used == used
    assert World.show([{:model, arm, play: {"Bend", at: 0.2}}], camera: @front, tone: :none) == :ok
    assert Vole.read() != picture
    # A new scene with it can not be, and the old one stays.
    assert_raise ArgumentError, ~r/is free already/, fn -> World.show([{:model, arm}, {:model, arm, play: "Bend"}], camera: @front) end
    assert {_, _, _} = Vole.read()
    assert picture([{:model, solid}]) == before
    until(fn -> Card.stats().used < used end)
    assert Card.stats().buffers == count - 1
    close()
  end

  @tag @screen
  test "two windows of one process, and one closes" do
    :ok = Vole.close()
    {:ok, _} = Vole.open(supervisor: Demo, size: {128, 64}, layer: System.get_env("VOLE_LAYER") == "1")
    {:ok, :two, _} = Vole.window(:two, size: {128, 64})
    arm = Model.load!(arm("arm"))
    count = Card.stats().buffers
    [a, b] = for {at, window} <- [{0.3, :main}, {1, :two}], do: (:ok = World.show([{:model, arm, play: {"Bend", at: at}}], camera: @front, window: window); Vole.read(window: window))
    assert a != b and Vole.read() == a
    assert Card.stats().buffers == count + 2
    :ok = World.show([{:model, arm, play: "Shake"}], camera: @front, window: :two)
    first = Vole.read(window: :two)
    Process.sleep(200)
    assert Vole.read(window: :two) != first and Vole.read() == a
    :ok = Vole.close(:two)
    assert Vole.read() == a
    close()
  end

  test "a lost card: the same picture again, and no message about the buffer" do
    arm = Model.load!(arm("arm"))
    things = [{:model, arm, play: {"Bend", at: 1}}]
    before = picture(things)
    lose()
    assert Vole.read() == before
    assert picture([{:model, arm, play: {"Bend", at: 0.2}}]) != before
    assert picture(things) == before
    # It goes on after a loss too.
    :ok = World.show([{:model, arm, play: "Shake"}], camera: @front)
    lose()
    first = Vole.read()
    Process.sleep(200)
    assert Vole.read() != first
    refute_received {:vole, {:reset, _}}
    close()
  end

  test "a card that goes while a world that moves is made: the next call shows it, and no buffer is left" do
    arm = Model.load!(arm("arm"))
    solid = Model.load!(File3d.write(File3d.box(), "play-solid.glb"))
    :ok = World.show([{:model, solid}], camera: @front)
    count = Card.stats().buffers
    device = :sys.get_state(Vole).screen.id
    # The message of the loss comes right behind the call that shows the world, so before its new shaders can be there.
    id = :sys.get_state(Vole).id
    lose = fn once, event, _ ->
      call = with({:in, {:"$gen_call", _, call}} <- event, do: with({_, _, inner} <- call, do: inner))
      if(match?({:scene, _, _, _}, call), do: (send(Vole, {:frame, :stopped, id, :VK_ERROR_DEVICE_LOST}); :done), else: once)
    end
    :ok = :sys.install(Vole, {lose, nil})
    answer = World.show([{:model, arm, play: "Shake"}], camera: @front)
    until(fn -> lost?(device) end)
    assert answer in [:ok, {:error, :new_card}]
    assert Card.stats().buffers == if(answer == :ok, do: count + 1, else: count)
    first = picture([{:model, arm, play: "Shake"}])
    assert Card.stats().buffers == count + 1
    Process.sleep(200)
    assert Vole.read() != first
    close()
  end

  test "one model with all of its parts and with some of them: each has its own corners" do
    [arm, other] = for name <- ["arm", "other"], do: Model.load!(arm(name))
    [_ | some] = arm.parts
    for play <- [nil, {"Bend", at: 0.7}], {a, b} <- [{arm.parts, some}, {some, arm.parts}, {arm.parts, Enum.reverse(arm.parts)}] do
      things = fn second -> [{:model, %{arm | parts: a}, at: {0, 1, 0}, play: play}, {:model, %{second | parts: b}, at: {0, -1, 0}, play: play}, {:sun, {0, 0, -1}}] end
      assert picture(things.(arm)) == picture(things.(other))
    end
    close()
  end

  test "a clip that moves nothing here plays, and the model stands still" do
    {json, bytes} = File3d.triangle()
    path = File3d.write({Map.merge(json, %{animations: [%{name: "Camera", samplers: [], channels: []}]}), bytes}, "play-camera.glb")
    model = Model.load!(path)
    assert model.clips == %{"Camera" => 0.0} and model.move == nil
    for play <- ["Camera", {"Camera", at: 1}, [{"Camera", 1}, {"Camera", 0.5}]], do: assert(picture([{:model, model, play: play}]) == picture([{:model, model}]))
    assert_raise ArgumentError, ~r/no clip "Run"/, fn -> World.show([{:model, model, play: "Run"}]) end
    close()
  end

  test "each mistake of play: has a sentence" do
    arm = Model.load!(arm("arm"))
    [part | parts] = arm.parts
    many = %{arm | parts: [%{part | corners: 30_000_000} | parts]}
    busy = %{arm | move: %{arm.move | clips: %{"Bend" => {0, 40_000}, "Shake" => {0, 40_000}}}}
    for {model, play, text} <- [
      {arm, "Fly", ~r/no clip "Fly". It has "Bend", "Shake"/},
      {arm, List.duplicate({"Bend", 1}, 5), ~r/at most 4 clips, and here are 5/},
      {arm, 5, ~r/play: is a name, \{name, options\}, or a list/},
      {arm, ["Bend"], ~r/play: is a name/},
      {arm, [{"Bend", 1} | {"Shake", 1}], ~r/play: is a list of clips/},
      {arm, {"Bend", 0.5}, ~r/play: is a name/},
      {arm, {"Bend", at: -1}, ~r/at: of play: is a number of seconds from 0 on, and not -1/},
      {arm, {"Bend", at: "1"}, ~r/at: of play:/},
      {arm, {"Bend", start: 1.5}, ~r/start: of play: is a time of Vole.now/},
      {arm, {"Bend", start: 0x4000000000000000}, ~r/start: of play:/},
      {arm, {"Bend", speed: 0}, ~r/speed: of play: is a number from 0.001 to 1000, and not 0/},
      {arm, {"Bend", again: false}, ~r/unknown keys \[:again\]/},
      {arm, [{"Bend", -1}], ~r/the weight of a clip is a number from 0 to 1,000,000, and not -1/},
      {arm, [{"Bend", :much}], ~r/the weight of a clip/},
      {many, "Bend", ~r/move 90000\d+ corners with their targets, nodes and joints, and the most is 67108864/},
      {busy, [{"Bend", 1}, {"Shake", 1}], ~r/move 80000 things of one model, and the most is 65536/}
    ], do: assert_raise(ArgumentError, text, fn -> World.show([{:model, model, play: play}]) end)
    # A sum of 0 is the pose at rest.
    assert picture([{:model, arm, play: [{"Bend", 0}, {"Shake", 0}]}]) == picture([{:model, arm}])
    close()
  end
end
