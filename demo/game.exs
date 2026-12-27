# A game: mix run demo/game.exs
#
# A small submarine at night in a sea of 200 x 200 tiles, with 50,000 fish that swim to its lamp. Take the pearls, and keep away from the sharks.
#   arrows or W A S D, the left stick   swim
#   space, the button :south            a wave of sound that drives sharks and fish away
#   P or Escape, the button :start      pause. Q in the pause ends the game
#
# Elixir moves the submarine, the sharks and the bubbles, and the card moves the fish. All pictures are drawn by the program at its start.

defmodule Game.Fish do
  use Vole.Shader
  @world 6400.0
  @moment 8333.0

  defgpustruct Fish, place: vec2, turn: f32, step: u32
  defgpustruct Live, ship: vec2, wave: vec2, reach: f32, step: u32, at: u32
  # A place of a `:many` with `own: true`.
  defgpustruct Sprite, place: vec4, part: vec4, color: vec4
  defgpustruct Push, fish: address(Fish), sprites: address(Sprite), live: address(Live), time: address(u32), count: u32

  # Each fish does the steps of the game that it has not done yet, so it swims at the same speed on each screen.
  # What it shows is a part of a step further, so it also moves smoothly on a screen that is faster than the steps.
  defshader :compute, swim(p :: push(Push)), size: 64 do
    i = global_id().x
    if i < p.count do
      fish = p.fish[i]
      live = p.live[0]
      own = fract(f32(i) * 0.618034)
      now = for _ <- 0..(min(live.step - fish.step, 12) - 1), reduce: vec3(fish.place, fish.turn) do at -> next(at, own, live.ship, live.wave, live.reach) end
      store(p.fish[i], %Fish{place: now.xy, turn: now.z, step: live.step})
      part = min(f32(p.time[0] - live.at) / @moment, 1.0)
      place = vec4(now.xy + vec2(cos(now.z), sin(now.z)) * speed(own) * part, now.z, 0.7 + own * 0.6)
      # The tail goes from one side to the other: the pictures 0, 1, 2, 1 of the kind of this fish.
      tail = rem(div(live.step, 10) + div(i, 4), 4)
      store(p.sprites[i], %Sprite{place: place, part: vec4(f32(rem(i, 4) * 48 + min(tail, 4 - tail) * 16), 80, 16, 8), color: vec4(vec3(0.6 + own * 0.4), 1)})
    end
  end

  defgpup speed(own :: f32), do: 0.5 + own * 0.9
  defgpup next(at :: vec3, own :: f32, ship :: vec2, wave :: vec2, reach :: f32) do
    drift = vec2(sin(at.y * 0.004 + own * 5), cos(at.x * 0.0035 + own * 3))
    to = ship - at.xy
    far = max(length(to), 1.0)
    # Around the lamp they swim in a ring.
    ring = (vec2(-to.y, to.x) * 1.5 + to * (far - 120 - own * 200) / 80) / far
    away = at.xy - wave
    fear = if length(away) < reach, do: away / max(length(away), 1.0) * 9, else: vec2(0.0)
    want = drift + ring * smoothstep(-700.0, -350.0, -far) + fear
    more = atan2(want.y, want.x) - at.z
    turn = at.z + clamp(atan2(sin(more), cos(more)), -0.06, 0.06)
    vec3(mod(at.xy + vec2(cos(turn), sin(turn)) * speed(own) * select(reach > 0 and length(away) < reach, 4.0, 1.0), @world), turn)
  end
end

defmodule Game.Art do
  # One image for all sprites, drawn with the items of Vole. `part/1` says where each one is.
  @parts %{sand: {0, 0, 32, 32}, ripple: {32, 0, 32, 32}, weed: {64, 0, 32, 32}, shell: {96, 0, 32, 32}, rock: {128, 0, 32, 32},
    ship: {0, 32, 64, 48}, shark: {64, 32, 96, 48}, bubble: {160, 32, 16, 16}, pearl: {176, 32, 16, 16},
    fish: {0, 80, 192, 8}}

  def part(name), do: @parts[name]
  def atlas do
    items = for {name, {x, y, w, h}} <- @parts, do: {:group, [at: {x, y}, clip: {:rect, 0, 0, w, h}], draw(name)}
    Vole.Card.image({256, 96, Vole.picture(items, {256, 96})}, format: :bgra8, name: "atlas")
  end

  defp draw(:sand), do: [{:rect, 0, 0, 32, 32, fill: "c9b07c"}, for({x, y} <- [{5, 7}, {20, 12}, {11, 24}, {27, 27}], do: {:circle, x, y, 1, fill: "b39a68"})]
  defp draw(:ripple), do: [draw(:sand), for(y <- [9, 19, 29], do: {:wave, 4, y, 24, "b39a68", height: 3, length: 12, width: 1.5})]
  defp draw(:weed), do: [draw(:sand), for({x, h} <- [{6, 20}, {12, 26}, {19, 18}, {25, 24}], do: {:path, [from: {x, 30}, curve: {{x + 8, 30 - h / 2}, {x, 30 - h}}], stroke: {4, "3f7d4e", cap: :round}})]
  defp draw(:shell), do: [draw(:sand), {:ellipse, 16, 18, 8, 6, fill: "f3d9d0"}, for(x <- [11, 16, 21], do: {:line, {16, 23}, {x, 13}, 1, "c98f86"})]
  defp draw(:rock), do: [{:rect, 0, 0, 32, 32, fill: "4c5660"}, {:path, Vole.Path.points([{2, 20}, {9, 4}, {23, 3}, {30, 14}, {24, 27}]), fill: "66727d"}, {:path, Vole.Path.points([{9, 4}, {23, 3}, {17, 13}]), fill: "8593a0"}]
  defp draw(:ship), do: [{:rect, 0, 19, 8, 10, fill: "8a5a1c"}, {:ellipse, 34, 24, 28, 15, fill: "f2b632", stroke: {2, "8a5a1c"}}, {:rect, 22, 4, 16, 10, fill: "d8952a", radius: 3}, {:circle, 46, 24, 8, fill: "bfeaf5", stroke: {2, "8a5a1c"}}]
  defp draw(:shark), do: [{:path, Vole.Path.points([{22, 24}, {0, 6}, {8, 24}, {0, 42}]), fill: "5d7184"}, {:path, Vole.Path.points([{44, 24}, {30, 2}, {58, 14}, {58, 34}, {30, 46}]), fill: "5d7184"}, {:ellipse, 56, 24, 38, 12, fill: "7e93a6"}, {:circle, 82, 20, 2, fill: "ff3020"}, {:circle, 82, 28, 2, fill: "ff3020"}]
  defp draw(:bubble), do: [{:circle, 8, 8, 6, fill: "bfeaf540", stroke: {1.5, "dff6ff"}}, {:circle, 6, 6, 1.5, fill: "ffffff"}]
  defp draw(:pearl), do: [{:circle, 8, 8, 7, fill: {:gradient, {:circle, {6, 6}, 9}, [{0, "ffffff"}, {1, "e3b7d8"}], []}}]
  # Four kinds of fish with three pictures each, and the shader of the fish counts on their places.
  defp draw(:fish) do
    for {color, kind} <- Enum.with_index(["ff8c42", "5ad1e6", "f7e463", "ff6b9d"]), n <- 0..2 do
      tail = 4 + (n - 1) * 1.6
      {:group, [at: {kind * 48 + n * 16, 0}], [{:path, Vole.Path.points([{6, 4}, {0, tail - 2.4}, {0, tail + 2.4}]), fill: color}, {:ellipse, 9, 4, 6, 3, fill: color}, {:circle, 12, 3, 1, fill: "10202c"}]}
    end
  end
end

defmodule Game do
  alias Game.{Art, Fish}

  @tiles 200
  @tile 32
  @world @tiles * @tile
  @fish 50_000
  # A step of the game is 1/120 second, on each computer.
  @moment 8333
  @kinds {:sand, :ripple, :weed, :shell, :rock}

  defstruct [:map, :art, :pads, size: {1280, 720}, state: :play, keys: MapSet.new(), wave?: false, at: 0, step: 0, ship: {3200.0, 3200.0}, old: {3200.0, 3200.0},
    speed: {0.0, 0.0}, turn: 0.0, lives: 3, safe: 0, score: 0, wave: {0.0, 0.0, 0.0}, sharks: [], pearls: [], bubbles: []]

  def main(opts \\ []) do
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Game.Supervisor)
    {:ok, _} = Vole.open([supervisor: Game.Supervisor, title: "Night sea", size: {1280, 720}] ++ opts)
    {:ok, pads} = Vole.Pad.start_link(self())
    Vole.beat()
    loop(%{new() | pads: pads})
  end

  # Events come at any time. With the beat, the screen is ready for the next picture: the game goes on and shows one.
  defp loop(game) do
    receive do
      {:vole, {:beat, _, _}} ->
        now = Vole.now()
        game = advance(game, now)
        Vole.Card.live(live(game))
        Vole.show(picture(game, min((now - game.at) / @moment, 1)))
        Vole.beat()
        loop(game)
      {:vole, :lost} -> :ok
      {:vole, event} -> if game = event(game, event), do: loop(game), else: Vole.close()
    end
  end

  @doc "A new game, with the scene of the fish on the card."
  def new do
    map = for y <- 0..(@tiles - 1), x <- 0..(@tiles - 1), into: <<>>, do: <<kind(x, y)>>
    tiles = for y <- 0..(@tiles - 1), x <- 0..(@tiles - 1), into: <<>> do
      floats([x * @tile, y * @tile, 0, 1] ++ Tuple.to_list(Art.part(elem(@kinds, :binary.at(map, y * @tiles + x)))) ++ [1, 1, 1, 1])
    end
    {fish, sprites} = {Vole.Card.buffer(fn -> school(@fish) end), Vole.Card.buffer(@fish * 48)}
    game = fresh(%__MODULE__{map: map, at: Vole.now(), art: %{atlas: Art.atlas(), tiles: Vole.Card.buffer(tiles), fish: sprites}})
    :ok = Vole.scene([{:compute, Fish.swim(), groups: {div(@fish + 63, 64), 1, 1}, writes: [fish, sprites], push: %Fish.Push{fish: fish, sprites: sprites, live: :live, time: :time, count: @fish}, name: "fish"},
      {:render, [], clear: {0, 0, 0, 1}}], live: live(game))
    game
  end

  defp fresh(game) do
    sharks = for _ <- 1..40, at = free(game.map, 900), do: %{at: at, old: at, turn: 0.0, fear: 0}
    %{game | sharks: sharks, pearls: for(_ <- 1..80, do: free(game.map, 200)), ship: {3200.0, 3200.0}, old: {3200.0, 3200.0}, speed: {0.0, 0.0}, lives: 3, safe: 0, score: 0, wave: {0.0, 0.0, 0.0}, bubbles: [], state: :play}
  end

  defp school(count), do: for(_ <- 1..count, into: <<>>, do: floats([:rand.uniform() * @world, :rand.uniform() * @world, :rand.uniform() * 6.28]) <> <<0::32>>)
  defp floats(list), do: for(x <- list, into: <<>>, do: <<x::float-little-32>>)

  defp kind(x, y) when x in [0, @tiles - 1] or y in [0, @tiles - 1], do: 4
  defp kind(x, y) do
    hill = :math.sin(x * 0.31) * :math.cos(y * 0.27) + :math.sin((x + y) * 0.13) * 0.8 + :math.cos(x * 0.07 - y * 0.11) * 0.5
    chance = :erlang.phash2({x, y}, 100)
    cond do
      hill > 1.15 and max(abs(x - 100), abs(y - 100)) > 5 -> 4
      hill < -0.8 and chance < 60 -> 2
      chance < 3 -> 3
      chance < 20 -> 1
      true -> 0
    end
  end

  defp rock?(map, {x, y}), do: :binary.at(map, trunc(y / @tile) * @tiles + trunc(x / @tile)) == 4
  # A place with no rock, and at least `far` pixels away from the start.
  defp free(map, far) do
    at = {40 + :rand.uniform() * (@world - 80), 40 + :rand.uniform() * (@world - 80)}
    if rock?(map, at) or distance(at, {3200, 3200}) < far, do: free(map, far), else: at
  end

  ## Events

  def event(_, :close), do: nil
  def event(game, {:size, w, h}) when w > 0, do: %{game | size: {w, h}}
  def event(game, {:focus, false}), do: %{game | keys: MapSet.new(), state: if(game.state == :play, do: :pause, else: game.state)}
  def event(%{state: :pause}, {:key, :down, "Q"}), do: nil
  def event(game, {:key, :down, key}) when key in ["P", :escape], do: turn_over(game)
  def event(game, {:pad, _, :down, :start}), do: turn_over(game)
  def event(game, {:key, :down, :space}), do: %{game | wave?: true}
  def event(game, {:pad, _, :down, :south}), do: %{game | wave?: true}
  def event(game, {:key_at, :down, key}), do: %{game | keys: MapSet.put(game.keys, key)}
  def event(game, {:key_at, :up, key}), do: %{game | keys: MapSet.delete(game.keys, key)}
  def event(game, _), do: game
  defp turn_over(%{state: :over} = game), do: fresh(game)
  defp turn_over(game), do: %{game | state: if(game.state == :play, do: :pause, else: :play)}

  ## The rules, in steps of one length

  @doc "Does the steps that are due at `now`. After a long stop it does not try to do all of them."
  def advance(%{state: :play} = game, now) when now - game.at > 12 * @moment, do: advance(%{game | at: now - @moment}, now)
  def advance(%{state: :play} = game, now) do
    {n, want} = {div(now - game.at, @moment), wanted(game)}
    game = Enum.reduce(1..n//1, game, fn _, game -> step(game, want) end)
    %{game | at: game.at + n * @moment}
  end
  def advance(game, now), do: %{game | at: max(game.at, now - @moment), wave?: false}

  defp wanted(game) do
    key = fn names -> if Enum.any?(names, &(&1 in game.keys)), do: 1.0, else: 0.0 end
    {x, y} = {key.([:right, "D"]) - key.([:left, "A"]), key.([:down, "S"]) - key.([:up, "W"])}
    pads = if game.pads, do: Map.values(Vole.Pad.state(game.pads)), else: []
    {x, y} = Enum.reduce(pads, {x, y}, fn pad, {x, y} -> {x + pad.axes.left_x, y + pad.axes.left_y} end)
    long = max(distance({x, y}, {0, 0}), 1.0)
    {x / long, y / long}
  end

  defp step(game, {x, y}) do
    speed = {elem(game.speed, 0) * 0.97 + x * 0.12, elem(game.speed, 1) * 0.97 + y * 0.12}
    ship = slide(game.map, game.ship, speed)
    turn = if x != 0 or y != 0, do: toward(game.turn, :math.atan2(y, x), 0.07), else: game.turn
    {wx, wy, reach} = game.wave
    wave = cond do
      game.wave? and reach == 0 -> {elem(ship, 0), elem(ship, 1), 20.0}
      reach == 0 or reach > 420 -> {0.0, 0.0, 0.0}
      true -> {wx, wy, reach + 4.0}
    end
    game = %{game | step: game.step + 1, old: game.ship, ship: ship, speed: speed, turn: turn, wave: wave, wave?: false, safe: max(game.safe - 1, 0)}
    game = %{game | sharks: Enum.map(game.sharks, &hunt(&1, game)), bubbles: for({bx, by, life} <- game.bubbles, life > 0, do: {bx + :math.sin(life * 0.1) * 0.4, by - 0.5, life - 1})}
    {taken, pearls} = Enum.split_with(game.pearls, &(distance(&1, ship) < 34))
    game = %{game | pearls: for(_ <- taken, do: free(game.map, 0)) ++ pearls, score: game.score + length(taken)}
    game = Enum.reduce(if(rem(game.step, 6) == 0, do: [{tail(game), 1}], else: []) ++ for(at <- taken, do: {at, 12}), game, fn {at, n}, game -> burst(game, at, n) end)
    if game.safe == 0 and Enum.any?(game.sharks, &(distance(&1.at, ship) < 38)), do: bitten(game), else: game
  end

  defp bitten(game), do: burst(%{game | lives: game.lives - 1, safe: 240, state: if(game.lives == 1, do: :over, else: :play)}, game.ship, 40)
  defp tail(%{ship: {x, y}, turn: turn}), do: {x - 30 * :math.cos(turn), y - 30 * :math.sin(turn)}
  defp burst(game, {x, y}, n), do: %{game | bubbles: for(_ <- 1..n, do: {x + :rand.normal() * n / 2, y + :rand.normal() * n / 2, 60 + :rand.uniform(90)}) ++ game.bubbles}

  # A shark swims to the submarine when it is near, away from a wave, and else straight on. It turns at a rock.
  defp hunt(%{at: {x, y} = at} = shark, game) do
    {{sx, sy}, {wx, wy, reach}} = {game.ship, game.wave}
    fear = if reach > 0 and distance(at, {wx, wy}) < reach, do: 240, else: max(shark.fear - 1, 0)
    {turn, speed} = cond do
      fear > 0 -> {toward(shark.turn, :math.atan2(y - sy, x - sx), 0.08), 3.0}
      distance(at, game.ship) < 480 -> {toward(shark.turn, :math.atan2(sy - y, sx - x), 0.02), 1.7}
      true -> {shark.turn, 1.7}
    end
    to = {x + speed * :math.cos(turn), y + speed * :math.sin(turn)}
    if rock?(game.map, to), do: %{shark | turn: turn + 0.5, old: at, fear: fear}, else: %{shark | at: to, old: at, turn: turn, fear: fear}
  end

  # Along a rock the submarine slides: each direction counts by itself.
  defp slide(map, {x, y}, {vx, vy}) do
    x = if rock?(map, {x + vx + 20 * sign(vx), y}), do: x, else: x + vx
    {x, if(rock?(map, {x, y + vy + 20 * sign(vy)}), do: y, else: y + vy)}
  end

  defp sign(v), do: if(v < 0, do: -1, else: 1)
  defp distance({ax, ay}, {bx, by}), do: :math.sqrt((ax - bx) * (ax - bx) + (ay - by) * (ay - by))
  defp toward(turn, want, most), do: turn + min(max(:math.atan2(:math.sin(want - turn), :math.cos(want - turn)), -most), most)

  ## The picture

  def live(%{ship: {x, y}, wave: {wx, wy, reach}} = game), do: %Fish.Live{ship: {x, y}, wave: {wx, wy}, reach: reach, step: game.step, at: Bitwise.band(game.at, 0xFFFFFFFF)}

  @doc "The items of a picture, `part` of a step after the last one."
  def picture(%{size: {w, h}, art: art} = game, part) do
    between = fn {ax, ay}, {bx, by} -> {ax + (bx - ax) * part, ay + (by - ay) * part} end
    {x, y} = between.(game.old, game.ship)
    camera = {min(max(w / 2 - x, w - @world), 0), min(max(h / 2 - y, h - @world), 0)}
    many = fn name, places -> {_, _, pw, ph} = part = Art.part(name); {:many, {:image, -pw / 2, -ph / 2, pw, ph, art.atlas, part: part}, places, []} end
    [
      {:group, [at: camera], [
        # A tile is a pixel larger than its place, or lines show between the tiles while the camera moves.
        {:many, {:image, -0.5, -0.5, @tile + 1, @tile + 1, art.atlas, part: Art.part(:sand)}, {art.tiles, @tiles * @tiles}, own: true},
        many.(:pearl, game.pearls),
        {:many, {:image, -8, -4, 16, 8, art.atlas, part: {0, 80, 16, 8}}, {art.fish, @fish}, own: true, scale: 1.3},
        many.(:shark, for(s <- game.sharks, {sx, sy} = between.(s.old, s.at), do: {sx, sy, s.turn, 1})),
        many.(:bubble, for({bx, by, life} <- game.bubbles, do: {bx, by, 0, min(life / 60, 1)})),
        if(rem(game.safe, 40) < 20, do: many.(:ship, [{x, y, game.turn, 1}]), else: [])
      ]},
      night({x + elem(camera, 0), y + elem(camera, 1)}, game, camera),
      {:text, 24, 44, 26, "ffffff", "Pearls #{game.score}", font: :bold},
      for(n <- 1..game.lives//1, do: {:circle, w - 30 * n, 34, 10, fill: "ff6b6b", stroke: {2, "ffffff"}}),
      menu(game)
    ]
  end

  # The dark, with a hole for the lamp, and the things that give light.
  defp night({x, y}, %{size: {w, h}} = game, camera) do
    {wx, wy, reach} = game.wave
    beam = {:gradient, {:line, {30, 0}, {420, 0}}, [{0, "fff2b0a0"}, {1, "fff2b000"}], []}
    [
      {:rect, 0, 0, w, h, fill: {:gradient, {:circle, {x, y}, 620}, [{0, "03122600"}, {0.25, "03122630"}, {1, "031226e8"}], []}},
      {:group, [blend: :add], [
        {:group, [at: {x, y}, turn: game.turn, filter: [blur: 10]], [{:path, [from: {30, -6}, line: {420, -110}, line: {420, 110}, line: {30, 6}], fill: beam}]},
        {:group, [at: camera], [
          {:many, {:circle, 0, 0, 40, fill: {:gradient, {:circle, {0, 0}, 40}, [{0, "ffd0f090"}, {1, "ffd0f000"}], []}}, game.pearls, []},
          if(reach > 0, do: {:group, [filter: [blur: 6], opacity: 1 - reach / 430], [{:circle, wx, wy, reach, stroke: {14, "7fe7ff"}}]}, else: [])
        ]}
      ]}
    ]
  end

  defp menu(%{state: :play}), do: []
  defp menu(%{size: {w, h}} = game) do
    {title, line} = if game.state == :pause, do: {"Pause", "P goes on, Q ends the game"}, else: {"The sharks got you", "#{game.score} pearls. P starts again"}
    {x, y} = {w / 2 - 220, h / 2 - 90}
    {:group, [behind: {:blur, 12}, clip: {:rect, x, y, 440, 180, radius: 20}], [
      {:rect, x, y, 440, 180, fill: "0a2a4080", radius: 20, stroke: {2, "ffffff60"}},
      {:text, x + 36, y + 80, 40, "ffffff", title, font: :bold}, {:text, x + 36, y + 124, 20, "d0e8f0", line, []}
    ]}
  end
end

# With the word "load" the file only gives its modules, for a test.
if "load" not in System.argv(), do: Game.main()
