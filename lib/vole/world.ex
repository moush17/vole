defmodule Vole.World do
  @moduledoc """
  Models in 3D with real light. A world is a list, as a picture of `Vole.show/2` is, and the program gives the whole list again when something changed.

      alias Vole.{Model, Orbit, World}
      helmet = Model.load!("helmet.glb")
      World.show([{:model, helmet}, {:sun, {-1, -2, -1}}], camera: Orbit.around(helmet))

  `Vole.show/2` lies on top of the world. A length is in meters, y is up, and an angle is in radians.

  ## Things

  - `{:model, model}` or `{:model, model, options}`: a model of `Vole.Model`. A part that is far away is behind the near ones, in each order of the list
    - `at: {x, y, z}`, `scale: 2`
    - `turn: 0.3` turns it around the up axis, and `turn: {{x, y, z}, 0.3}` around another one
    - `matrix:` 16 numbers in a tuple, column after column as in glTF, so the place is in the numbers 13 to 15. The other options come after it
    - `play: "Run"` plays a clip of the file again and again, with no more calls. `model.clips` has the names. All that play the same clip move in step
    - `play: {"Run", start: Vole.now()}` begins it at that moment (later calls take the same number), `speed: 2` plays it in half the time, and `at: 0.5` stands still at that second of the clip
    - `play: [{"Walk", 0.3}, {"Run", 0.7, speed: 2}]` mixes up to four clips by their weights. Without `play:`, a model stands as its file says
    - `lights: true` turns on the lamps and the sun of the file, which `model.lights` has. `lights: [light: 0.01, shadow: true]` gives all of them that part of their light, and shadows.
      Without `shadow:`, the sun throws shadows and the lamps throw none. A file with more than four lamps to all sides has too many for `shadow: true`: then put those of `model.lights` in the list by hand
      Many programs write very bright lights, so begin with a small part. A `scale:` moves the lamps, and their light stays the same
  - `{:many, model, places}` or `{:many, model, places, options}`: one model at up to millions of places, see "Many of one model". The options are those of `:model`, and they move the whole group
  - `{:sun, direction}` or `{:sun, direction, options}`: the light goes along `direction`, so `{0, -1, 0}` comes from above. A world has one sun, or none
    - `light: 1.0`: with it, a white sheet that faces the sun is white. `color: "ffffff"`
    - It throws shadows. `shadow: false` turns them off, and `{:sun, {-1, -2, -1}, shadow: [to: 50, size: 1024]}` sets them
    - `to:` is how far from the camera they go, in meters. Without it they go over the whole world, and with a buffer of places up to 100 meters. A smaller `to:` gives finer edges
    - `size: 2048` is how fine they are, from 256 to 8192. They take four images of that many pixels on each side, 64 MB of the card for a window with 2048
    - Glass throws none, and a part that needs no light gets none
    - In a window that gets more than twice as wide as high, they can miss the sides until the next call
  - `{:lamp, {x, y, z}}` or `{:lamp, {x, y, z}, options}`: a light at a place. A world has at most 64, and one that moves, changes, comes or goes costs almost nothing
    - `light: 1.0`: with it, a white sheet that faces the lamp from one meter away is white. At two meters it gets a quarter of that light. `color: "ffffff"`
    - `reach: 5` is where its light ends softly, in meters. Without it, it ends where a white sheet is nearly black. With a smaller one, the picture takes less time
    - `toward: {0, -1, 0}` makes a cone in that direction, and `angle: 0.8` is the whole angle of it. Its edge is soft
    - `shadow: true` makes it throw shadows, and without it the light also goes through a wall. `shadow: [size: 1024]` is how fine they are, from 128 to 4096 (512)
    - A shadow takes one image of that many pixels on each side with a cone up to `angle: 2.4`, and six without one. A world has at most 24 of them
    - The card draws the world one more time for each image, so give a lamp a cone where you can. With a smaller `reach:`, fewer places of a `:many` are drawn
    - Glass throws none. What is around the lamp, such as its bulb, hides the light when it is no glass
  - `{:sky, {above, below}}`: the two colors of the soft light from all sides, such as `{:sky, {"1a2238", "0c0a08"}}` for a night. `light: 1.0` is how strong it is. A world has one sky, and `back:` stays the color behind all

  Without `:sky`, the soft light is nearly white, so no side is black. A surface has its color, metal, roughness and glow from the file, as numbers and as textures. A normal texture bends the light on it.

  Glass and other clear parts are drawn after all others, from far to near by the middle of their box. So two that go through each other can be in the wrong order.
  A clear part with two sides shows its back sides first, and a part that needs no light (`KHR_materials_unlit`) has the color of the file with each `tone:`.

  ## Many of one model

      trees = for x <- 1..100, z <- 1..100, do: {3 * x, 0, -3 * z, :rand.uniform() * 6.28, 0.5 + :rand.uniform()}
      World.show([{:many, tree, trees}, {:sun, {-1, -2, -1}}], camera: camera)

  A place is `{x, y, z}` or `{x, y, z, turn, scale}`, and the card draws only those in view. The same list in the next call costs nothing, and a new one goes to the card in that call.
  A program with shaders of its own can give a `Vole.Card.Buffer` as `places`. A place there is a matrix of 48 bytes: 3 rows of 4 floats, with x, y and z at the end of the rows.

  - Clear parts are drawn in the order of the places. Against other clear parts, the group stands as one, by the middle of all places
  - With `play:`, all places have the same pose, and what a clip can move is also drawn out of view
  - A buffer needs `camera:`. With `flat:`, its places show up to 1000 times the height of the view from `to:`
  - The corners of the model times its places are at most 268,435,456 in a world
  - The memory for the places grows with the list, and it gets smaller again when the list needs less than a quarter of it

  ## The camera

  `camera:` is a `Vole.Orbit`, or a map such as `%{from: {0, 1, 5}, to: {0, 1, 0}, angle: 0.8}`. Without it, the whole world is in view.

  - `angle:` is what the shorter side of the window sees (0.8). What is nearer than `near:` (0.01) is cut off, and nothing is too far away
  - `flat: 10` in place of `angle:` has no perspective. The shorter side of the window is 10 meters then
  """
  import Bitwise, only: [>>>: 2]
  alias Vole.{Card, Drawing, Gltf, Model, Options, Orbit, Paints, Shader}
  alias Vole.Card.Desk
  alias Vole.World.{CullShaders, MoveShaders, Shaders}

  @opts [:camera, samples: 4, back: "000000", tone: :neutral]
  # The light of the sky from above and from below, without `:sky`.
  @sky {{0.20, 0.22, 0.25}, {0.10, 0.09, 0.08}}
  @lamps 64
  # The images for the shadows of all lamps. The head has room for so many of each kind, see `bits` in `Shaders.Head`.
  @images 24
  @none 0xFFFFFFFF
  # `live:` has room for 1 MB (`Vole.Card.Passes.live/3`): 144 bytes for `Shaders.Head`, four more of these for the views of the sun with shadows and one for each image of a lamp, 48 for each part, then 176 for each thing that moves, less than four parts, and 64 with 32 for each part for `{:many, _, _}`, less than two parts and one for each. A lamp has 48.
  @most div(1_048_520 - 144, 48)
  # The steps of 16 bytes in one head.
  @head 9
  @here {1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0}
  # What the clips of one thing move at one time. One run of a shader works through them, and more could take seconds.
  @channels 65_536

  @doc """
  Shows a world in a window, behind the picture of `Vole.show/2`.

      World.show([{:model, helmet, at: {0, 1, 0}, turn: 0.5}, {:sun, {-1, -2, -1}}], camera: orbit, back: "202428")

  The answer is `:ok`, or `{:error, :new_card}` when the card was lost in this call: then call it again. The world stays until this process shows another one or ends, and `Vole.scene(nil)` takes it away. `World.show([])` also gives back its memory. A new size of the window needs no call.
  A new camera, place, sun, lamp, sky, clip or weight costs almost nothing. Other models make a new scene, and so does a new order of clear parts. A lamp that gets or loses its shadow, or another `size:` of one, can also make one.
  New places of a `:many` make one only when they need more or much less memory, or when the first scale under 0 comes or the last one goes.

  - `camera:` see above. `window: :main`. `back: "000000"` is the color behind all. `samples: 4` makes smooth edges, and 1 does not
  - `tone: :neutral` keeps bright light from being cut, so a white sheet in the sun is about 240 of 255. `:none` leaves the colors as they are
  """
  def show(things, opts \\ []) do
    o = Options.check!(opts, [{:window, :main} | @opts])
    name = o[:window]
    old = Process.get({__MODULE__, name})
    # Equal lists of places are most often the same one in the memory, and then this looks at none of them.
    world = if(old && old.things == things && Enum.all?(old.world.fields, &(&1.list == nil or Desk.here?(&1.buffer))), do: old.world, else: world!(things, {:places, name}))
    {order, heads} = heads!(world, o, name)
    key = key(world, order, o)
    if old && old.input && old.key == key && Card.input(name) == old.input do
      case written(world, {:places, name}) do
        {:ok, world} -> Process.put({__MODULE__, name}, %{old | things: things, world: world}); Card.put_live(old.input, live(world, heads, for(kind <- [:shadow, :lamps], {_, images} <- [Process.get({__MODULE__, {kind, name}})], image <- images, do: image)))
        error -> Process.delete({__MODULE__, name}); error
      end
    else
      for {{__MODULE__, {kind, window}}, _} <- Process.get(), kind in [:places, :room, :shadow, :lamps], window not in [name, :passes], Card.input(window) == nil, do: (forget(kind, window); Process.delete({__MODULE__, {kind, window}}); Process.delete({__MODULE__, window}))
      with_places({:places, name}, world, fn world ->
        answer = with_made(name, world, fn room, images -> Vole.scene(passes!(world, order, o, room, images), live: live(world, heads, images), window: name) end)
        # After `{:error, :new_card}` the scene from before is there again, with memory of another size. So the next call makes a new one.
        if answer == :ok, do: Process.put({__MODULE__, name}, %{things: things, world: world, key: key(world, order, o), input: Card.input(name)}), else: Process.delete({__MODULE__, name})
        answer
      end)
    end
  end
  # A window that closed, or whose scene is another one now, needs nothing of its last world.
  defp forget(:places, window), do: with_places({:places, window}, %{fields: []}, fn _ -> :ok end)
  defp forget(kind, window), do: with_made({kind, window}, nil, nil, fn _ -> :ok end)
  defp key(world, order, o), do: {world.sets, for(f <- world.fields, do: {f.buffer, f.room, f.sides}), world.size, world.sizes, order, o[:samples], o[:back]}

  @doc """
  The world as `{passes, live}`, for a program that adds passes of its own.

      {passes, live} = World.passes([{:model, helmet}, {:sun, {-1, -2, -1}}], camera: orbit)
      :ok = Vole.scene(passes ++ mine, live: live)

  It takes the options of `show/2` without `window:`. The pass draws to `:screen`. With the same models, the `live` of a later call goes to `Vole.Card.live/2`.
  The order of clear parts is in the passes, so with more than one of them a camera on another side needs its own passes.
  With shadows, models that move or a `:many`, the passes before the last one work for it, so keep all passes in their order. They are good until the next call with other models, other lamps with a shadow, another `size:` of the shadows or another room for places, and two windows need `show/2` or two processes.
  """
  def passes(things, opts \\ []) do
    o = Options.check!(opts, @opts)
    world = world!(things, {:places, :passes})
    {order, heads} = heads!(world, o, :main)
    world = with({:ok, world} <- written(world, {:places, :passes}), do: world, else: (_ -> world))
    with_places({:places, :passes}, world, fn world -> with_made(:passes, world, &{passes!(world, order, o, &1, &2), live(world, heads, &2)}) end)
  end

  # The lists of places that changed go into the buffers from before, where they fit. While that goes on, no list counts as known, because a lost card can leave the old places or the new ones there.
  defp written(world, key) do
    key = {__MODULE__, key}
    old = Process.get(key, [])
    if Enum.any?(world.fields, &(&1.bytes && &1.buffer)), do: Process.put(key, for(f <- old, do: %{f | list: f.list && :unknown}))
    fields = Enum.reduce_while(world.fields, [], fn f, done ->
      case f.bytes && f.buffer && Card.write(f.buffer, f.bytes) do
        nil -> {:cont, [f | done]}
        :ok -> {:cont, [%{f | bytes: nil} | done]}
        error -> {:halt, error}
      end
    end)
    if is_list(fields) do
      fields = Enum.reverse(fields)
      Process.put(key, for(f <- old, do: Enum.find(fields, f, &(&1.buffer == f.buffer))))
      {:ok, %{world | fields: fields}}
    else
      fields
    end
  end

  # Makes a buffer for each list of places that is not on the card, and gives back what the world before had. As in `with_room/3`, those from before stay when `fun` fails.
  defp with_places(key, world, fun) do
    key = {__MODULE__, key}
    old = Process.get(key, [])
    result = try do
      fields = for f <- world.fields do
        if f.bytes do
          f = %{f | bytes: nil, buffer: Card.buffer(f.bytes <> <<0::size(8 * (48 * f.room - byte_size(f.bytes)))>>, name: Desk.quiet())}
          Process.put(key, [f | Process.get(key, [])])
          f
        else
          f
        end
      end
      answer = fun.(%{world | fields: fields})
      {:ok, answer, if(answer == {:error, :new_card}, do: old, else: fields)}
    catch
      kind, why -> {kind, why, __STACKTRACE__}
    end
    kept = with({:ok, _, fields} <- result, do: fields, else: (_ -> old))
    for f <- Process.get(key, []), f.list != nil and f.buffer not in for(f <- kept, do: f.buffer) and Desk.here?(f.buffer), do: Card.free(f.buffer)
    Process.put(key, kept)
    with {kind, why, trace} when kind != :ok <- result, do: :erlang.raise(kind, why, trace), else: ({:ok, answer, _} -> answer)
  end

  # What the passes of one window write: `fun` gets the buffer for the poses, the moved corners and the lists of places in view, and the images for the shadows, the four of the sun and then those of the lamps. The buffer is nil when no pass needs it.
  # They stay when the next world needs those of the same size.
  defp with_made(window, world, fun) do
    with_made({:room, window}, if(world.room > 0, do: world.room), fn -> Card.buffer(world.room, name: Desk.quiet()) end, fn room ->
      with_made({:shadow, window}, world.size, fn -> images(List.duplicate(world.size, 4)) end, fn sun ->
        with_made({:lamps, window}, if(world.sizes != [], do: world.sizes), fn -> images(world.sizes) end, &fun.(room, (sun || []) ++ (&1 || [])))
      end)
    end)
  end
  # When `fun` fails, what was there before stays, because its scene is there again.
  defp with_made(key, size, make, fun) do
    old = Process.get({__MODULE__, key})
    same = with({^size, made} <- old, true <- Enum.all?(List.wrap(made), &Desk.here?/1), do: old, else: (_ -> nil))
    new = same || if(size, do: {size, make.()})
    try do
      answer = fun.(new && elem(new, 1))
      if answer != {:error, :new_card}, do: Process.put({__MODULE__, key}, new)
      answer
    after
      kept = Process.get({__MODULE__, key})
      for {_, made} = one <- Enum.uniq([old, new]), one != kept, object <- List.wrap(made), Desk.here?(object), do: Card.free(object)
    end
  end
  defp images([]), do: []
  defp images([size | sizes]) do
    image = Card.image({size, size}, format: :depth, name: "shadow")
    # The card can have no memory for the next one.
    try do [image | images(sizes)] catch kind, why -> Card.free(image); :erlang.raise(kind, why, __STACKTRACE__) end
  end

  # ---- The things

  # `sets` is what the passes come from, see `sets/2`. `groups` and `room` are those of `groups/2`. `rows` are the bytes of all parts, set after set,
  # `places` the box and the matrix of each thing for `box/1`, and `clear` the number and the middle of each clear part.
  # `shadow` is `{to, size}` or nil, `size` the pixels of a shadow image or nil, and `box` the box around all with shadows. `first` is the first row of the parts in `live:`, in steps of 16 bytes.
  # `lamps` is what `Shaders.Head` has of them in `bits`. Those that are not there have rows of 0 where there is room, so another count makes no new scene. `views` are the views of those with a shadow, and `sizes` the pixels of their images.
  # A field is one `{:many, _, _, _}`, see `field!/5`. For the other tables its model is one that stands at `@here`. `free` says that nobody knows where the places of one are.
  defp world!(things, key) do
    things = things |> Options.proper!("a world is a list of things such as {:model, model}") |> Enum.flat_map(&things!/1)
    suns = for {:sun, toward, light, shadow} <- things, do: {toward, light, shadow}
    match?([_, _ | _], suns) && bad("a world has one sun, and here are #{length(suns)}")
    skies = for {:sky, high, low} <- things, do: {high, low}
    match?([_, _ | _], skies) && bad("a world has one sky, and here are #{length(skies)}")
    # First those with six images, then those with one, then all others.
    lamps = for({:lamp, bytes, size, views} <- things, do: {bytes, size, views}) |> Enum.sort_by(fn {_, _, views} -> -length(views) end)
    lit = length(lamps)
    lit <= @lamps || bad("a world has at most #{@lamps} lamps, and here are #{lit}")
    {cubes, cones} = {Enum.count(lamps, &match?({_, _, [_, _ | _]}, &1)), Enum.count(lamps, &match?({_, _, [_]}, &1))}
    6 * cubes + cones <= @images || bad("the shadows of all lamps in a world take at most #{@images} images, and here are #{6 * cubes + cones}. A lamp with a cone (toward: with an angle: up to 2.4) takes one, and each other lamp takes six. So give a cone to some lamps, or a shadow to fewer of them")
    before = Process.get({__MODULE__, key}, [])
    {models, fields} = Enum.reduce(for({:model, _, _, _, _} = one <- things, do: one), {[], []}, fn
      {_, model, m, play, nil}, {models, fields} -> {[{model, m, play, nil} | models], fields}
      {_, model, m, play, places}, {models, fields} -> {[{model, @here, play, length(fields)} | models], [field!(model, m, play, places, Enum.at(before, length(fields))) | fields]}
    end)
    {models, fields} = {Enum.reverse(models), Enum.reverse(fields)}
    {all, count} = sets(models, fields)
    sets = Enum.map(all, &elem(&1, 0))
    moving = for(s <- sets, s.moves, do: s.count) |> Enum.sum()
    {toward, sun, shadow} = List.first(suns, {{0.0, 1.0, 0.0}, {0.0, 0.0, 0.0}, nil})
    shadow = if(sets != [] and sun != {0.0, 0.0, 0.0}, do: shadow)
    {cubes, cones, sizes, views} = if(sets == [], do: {0, 0, [], []}, else: {cubes, cones, for({_, size, views} <- lamps, _ <- views, do: size), Enum.flat_map(lamps, &elem(&1, 2))})
    heads = if(shadow, do: 5, else: 1) + length(sizes)
    most = @most - div(16 * @head * (heads - 1), 48)
    free = most - count - 4 * moving - Enum.sum(for(f <- fields, do: 2 + length(f.model.parts)))
    lit <= free ||
      bad("a world has room for #{most} parts of models, and here are #{count}#{if moving > 0, do: ", and #{moving} models that move and take the room of four parts more"}#{if lit > 0, do: ", and #{lit} lamp#{if lit > 1, do: "s"} with the room of one part each"}#{if fields != [], do: ". Those of {:many, model, places} take the room of two"}")
    # As in `Vole.Card.Passes`: more would take seconds, and then the system takes the card away from all programs.
    corners = for(s <- sets, part <- s.model.parts, do: part.count * if(s.field, do: Enum.at(fields, s.field).count, else: s.count)) |> Enum.sum()
    corners <= Gltf.corners() || bad("a world has at most #{Gltf.corners()} corners of triangles, and here are #{corners}")
    work = for(s <- sets, s.moves, do: s.count * work(s.model)) |> Enum.sum()
    work <= Gltf.moves() || bad("the models of this world move #{work} corners with their targets, nodes and joints, and the most is #{Gltf.moves()}")
    first = @head * heads
    {groups, room} = groups(sets, first + 3 * count)
    {fields, room} = fields(fields, room, first + 3 * count + 11 * moving, heads)
    things = Map.new(all, fn {set, things} -> {set.first, things} end)
    places = for({model, m, _, nil} <- models, do: {model, m}) ++ for(%{box: {_, _}} = f <- fields, do: {f, f.m})
    rows = for({_, things} <- all, {{model, m, _, _}, _} <- things, part <- model.parts, into: <<>>, do: if(part.skin, do: @here, else: times(m, part.matrix)) |> row()) <>
      for(group <- groups, {first, _} <- group.sets, {{_, m, play, _}, _} <- things[first], into: <<>>, do: row(m) <> play) <> for(f <- fields, into: <<>>, do: f.table)
    %{sets: sets, groups: groups, fields: fields, room: room, clear: clear(all, fields), sun: {toward, sun}, shadow: shadow, size: shadow && elem(shadow, 1), first: first,
      places: places, box: if(shadow, do: whole(places)), free: Enum.any?(fields, &(&1.list == nil)), sky: List.first(skies, @sky), lamps: 2 * lit + 256 * (first + div(byte_size(rows), 16)) + 0x1000000 * (cubes + 8 * cones), sizes: sizes, views: views,
      rows: IO.iodata_to_binary([rows, for({bytes, _, _} <- lamps, do: bytes), <<0::size(384 * (min(@lamps, free) - lit))>>])}
  end

  # The things that share their draws: `[{set, [{thing, its number in the list}]}]` and the count of all parts. They have the same model and move or not, all or none are mirrors, and a field stands alone.
  # The parts of a set have the numbers from `first` on, thing after thing, and that is their order in `live:`. A program can change `parts` of a model, for example a color, so these are compared too.
  defp sets(models, fields) do
    for({{%{parts: [_ | _]}, _, _, _}, _} = one <- Enum.with_index(models), do: one)
    |> Enum.group_by(fn {{model, m, play, i}, _} -> {model.buffer, mirrored?(if(i, do: Enum.at(fields, i).m, else: m)), play != nil, i} end)
    |> Enum.flat_map(fn {key, things} -> for(same <- same(things), do: {key, same}) end) |> Enum.sort_by(fn {_, [{_, n} | _]} -> n end)
    |> Enum.map_reduce(0, fn {{_, mirrored, moves, i}, [{{model, _, _, _}, _} | _] = things}, first ->
      n = length(things)
      parts = length(model.parts)
      {{%{model: model, mirrored: mirrored, moves: moves, field: i, first: first, count: n, parts: parts}, things}, first + n * parts}
    end)
  end
  # The number of the part `k` of the thing `t`.
  defp number(set, t, k), do: set.first + t * set.parts + k
  defp same([]), do: []
  defp same([{{%{parts: parts}, _, _, _}, _} | _] = things), do: with({same, others} <- Enum.split_with(things, fn {{model, _, _, _}, _} -> model.parts == parts end), do: [same | same(others)])

  # One model at many places, with the matrix `m` around all of them. `list` is the list of the program, or nil for a buffer of the program, whose places nobody knows here.
  # `buffer` has the places, with `room` for so many, and `count` of them are there. `bytes` are those that are not in the buffer yet. `sides` is true when a place can be a mirror. `box` is around all places, or nil.
  defp field!(model, m, play, %Card.Buffer{} = buffer, _) do
    size = Desk.object(buffer).size
    rem(size, 48) == 0 || bad("the buffer of {:many, model, places} has 12 floats of 32 bits for each place, 48 bytes, and #{size} bytes are no whole number of places")
    filled(%{list: nil, buffer: buffer, room: div(size, 48), count: div(size, 48), bytes: nil, sides: true, reach: nil, box: nil}, model, m, play)
  end
  defp field!(model, m, play, places, before) do
    f = if before && before.list == places && Desk.here?(before.buffer) do
      before
    else
      {bytes, count, reach} = pack(places)
      {_, _, {s, _}, _} = reach
      # The lists in view have the same room for each part of the model, so a much larger one is not kept.
      fits = before && before.list && before.room >= count && before.room <= 4 * larger(256, count) && Desk.here?(before.buffer)
      %{list: places, count: count, bytes: if(count == 0, do: <<0::384>>, else: bytes), sides: s < 0, reach: reach, box: nil, buffer: if(fits, do: before.buffer), room: if(fits, do: before.room, else: larger(256, count))}
    end
    filled(%{f | box: if(f.count > 0, do: around(f.reach, model.box))}, model, m, play)
  end
  defp larger(n, count), do: if(n >= count, do: n, else: larger(2 * n, count))

  # `table` is what the shaders read of a field, see `Vole.World.CullShaders`. A clip can move a part out of its box, so such a part is always in view.
  # shortcut: with `play:` those parts have no test against the view. A ball around the moved corners changes that.
  defp filled(f, model, m, play) do
    size = fn m -> m |> Tuple.to_list() |> Enum.reduce(1.0, &max(abs(&1), &2)) end
    far = if(f.reach && f.count > 0, do: with({{a, b, c}, {d, e, f}, {s, t}, _} <- f.reach, do: size.({a, b, c, d, e, f, s, t})), else: 1.0)
    row = row(m)
    balls = for part <- model.parts, into: <<>> do
      9 * size.(m) * far * size.(part.matrix) <= 1.0e37 || bad("a model of this world is too large or too far away")
      {least, most} = part.box
      {{x, y, z}, {a, b, c}} = {times(0.5, plus(least, most)), times(0.5, minus(most, least))}
      r = if(play not in [nil, <<0::1024>>] and (part.node || part.skin || part.targets), do: -1.0, else: :math.sqrt(a * a + b * b + c * c))
      <<x::float-little-32, y::float-little-32, z::float-little-32, r::float-little-32, part.count::little-32, part.first::little-32, 0::64>>
    end
    Map.merge(f, %{model: model, m: m, table: row <> <<f.count::little-32, 0::96>> <> balls})
  end

  # `{bytes, count, {least, most, {least scale, most scale}, turned}}` of a list of places. The numbers are checked in the head: all other terms are larger than a number.
  defp pack(places), do: pack(places, <<>>, 1.0e30, 1.0e30, 1.0e30, -1.0e30, -1.0e30, -1.0e30, 1.0e30, -1.0e30, false)
  defguardp ok(x) when x >= -1.0e30 and x <= 1.0e30
  @one <<1.0::float-little-32>>
  defp pack([{x, y, z} | rest], all, a, b, c, d, e, f, s, t, turned) when ok(x) and ok(y) and ok(z) do
    all = <<all::binary, @one, 0::64, x::float-little-32, 0::32, @one, 0::32, y::float-little-32, 0::64, @one, z::float-little-32>>
    pack(rest, all, min(x, a), min(y, b), min(z, c), max(x, d), max(y, e), max(z, f), min(1, s), max(1, t), turned)
  end
  defp pack([{x, y, z, turn, k} | rest], all, a, b, c, d, e, f, s, t, _) when ok(x) and ok(y) and ok(z) and ok(turn) and ok(k) do
    {i, j} = {k * :math.sin(turn), k * :math.cos(turn)}
    all = <<all::binary, j::float-little-32, 0::32, i::float-little-32, x::float-little-32, 0::32, k::float-little-32, 0::32, y::float-little-32, -i::float-little-32, 0::32, j::float-little-32, z::float-little-32>>
    pack(rest, all, min(x, a), min(y, b), min(z, c), max(x, d), max(y, e), max(z, f), min(k, s), max(k, t), true)
  end
  defp pack([], all, a, b, c, d, e, f, s, t, turned), do: {all, div(byte_size(all), 48), {{a, b, c}, {d, e, f}, {s, t}, turned}}
  defp pack([other | _], all, _, _, _, _, _, _, _, _, _),
    do: bad("a place of {:many, model, places} is {x, y, z} or {x, y, z, turn, scale}, with numbers of at most 1.0e30. The place #{div(byte_size(all), 48)}, counted from 0, is #{inspect(other, limit: 5, printable_limit: 40)}")
  defp pack(_, _, _, _, _, _, _, _, _, _, _), do: bad("the places of {:many, model, places} are a list, and this one has no end: its last part is not []")

  # The box around a model at all places. A turn goes around the up axis, so to the sides it is as wide as the farthest corner is from there.
  defp around({least, most, _, false}, {low, high}), do: {plus(least, low), plus(most, high)}
  defp around({least, most, {s, t}, true}, {{a, b, c}, {d, e, f}}) do
    wide = max(abs(s), abs(t)) * :math.sqrt(max(a * a, d * d) + max(c * c, f * f))
    up = for k <- [s, t], y <- [b, e], do: k * y
    {plus(least, {-wide, Enum.min(up), -wide}), plus(most, {wide, Enum.max(up), wide})}
  end

  # Where the lists of each field are in the buffer of the window, in words, see `Vole.World.CullShaders.See`: `views` has `{commands, blocks, list}` for the camera and each view that has shadows.
  # `at` is its first row in `live:`. A command has 5 words, and a draw counts the commands from the start of the buffer.
  defp fields(fields, room, row, views) do
    {fields, {to, _}} = Enum.map_reduce(fields, {div(room, 4), row}, fn %{room: room, model: %{parts: parts}} = f, {to, row} ->
      parts = length(parts)
      {views, to} = Enum.map_reduce(1..views, to, fn _, to ->
        commands = 5 * div(to + 4, 5)
        blocks = commands + 5 * parts
        list = blocks + 9 * div(room + 255, 256) * parts
        {{commands, blocks, list}, list + room * parts}
      end)
      {Map.merge(f, %{at: row, views: views}), {to, row + 4 + 2 * parts}}
    end)
    {fields, 4 * to}
  end

  # The corners that move are counted one time more for each target.
  defp work(%{move: %{nodes: {_, nodes}, joints: {_, joints}, weights: {_, weights}}} = model) do
    corners = for(part <- model.parts, part.skin || part.targets, do: part.corners * (1 + if(part.targets, do: part.targets.count, else: 0))) |> Enum.sum()
    corners + nodes + joints + weights
  end

  # The things that move, one group for each model with the same parts, and the bytes of their buffer. It has `count` things: `sets` has the `first` of each set with the number of its first thing. Their matrices and clips are in `live:` from `live` on.
  # The first pose is at `first` in the buffer, and the next ones follow in steps of `stride`, all in steps of 16 bytes (see `Vole.World.MoveShaders`).
  # `parts` has `{into, size}` for each part whose corners move: a thing has `size` floats there, the first one from the float `into` on.
  defp groups(sets, live) do
    # A program can leave out a part of a model, and then its corners have other places here.
    corners = fn part -> Map.take(part, [:places, :corners, :normals, :tangents, :skin, :targets]) end
    all = sets |> Enum.filter(& &1.moves) |> Enum.group_by(&{&1.model.buffer, Enum.map(&1.model.parts, corners)}) |> Map.values()
    {groups, {to, _}} = Enum.map_reduce(all, {0, live}, fn [%{model: model} | _] = all, {first, live} ->
      %{nodes: {_, nodes}, joints: {_, joints}, weights: {_, weights}} = model.move
      {sets, n} = Enum.map_reduce(all, 0, &{{&1.first, &2}, &2 + &1.count})
      stride = 1 + 3 * (nodes + joints) + div(weights + 3, 4)
      {parts, to} = Enum.map_reduce(model.parts, 4 * (first + stride * n), fn part, to ->
        size = part.corners * (3 + if(part.normals, do: 3, else: 0) + if(part.tangents, do: 4, else: 0))
        if(part.skin || part.targets, do: {{to, size}, to + size * n}, else: {nil, to})
      end)
      {%{model: model, sets: sets, count: n, live: live, first: first, stride: stride, parts: parts}, {div(to + 3, 4), live + 11 * n}}
    end)
    {groups, 16 * to}
  end

  # Two glass balls, one in the other, have the same middle up to the last digit. Their order must not change with each camera, so the places have steps.
  # The parts of a field all have the middle of its places. Those with the same middle stay in the order of the list of things.
  defp clear(all, fields) do
    all = for {set, things} <- all, Enum.any?(set.model.parts, &(&1.material.alpha == :blend)), {{{model, m, _, i}, n}, t} <- Enum.with_index(things), {%{material: %{alpha: :blend}, box: box}, k} <- Enum.with_index(model.parts) do
      f = i && Enum.at(fields, i)
      {least, most} = if(f, do: f.box || {{0.0, 0.0, 0.0}, {0.0, 0.0, 0.0}}, else: box)
      {n, number(set, t, k), times(if(f, do: f.m, else: m), times(0.5, plus(least, most)))}
    end
    all = for {_, i, middle} <- Enum.sort_by(all, &elem(&1, 0)), do: {i, middle}
    step = 1.0e-5 * Enum.reduce(all, 1.0e-20, fn {_, {x, y, z}}, k -> Enum.max([k, abs(x), abs(y), abs(z)]) end)
    for {i, {x, y, z}} <- all, do: {i, {round(x / step) * step, round(y / step) * step, round(z / step) * step}}
  end

  # A model with `lights:`, and its lights after it.
  defp things!({:model, %Model{} = model, opts} = thing) do
    {:model, _, m, _, _} = one = thing!(thing)
    # What `lights:` changes: the part of the light, and the shadow of each kind.
    {part, shadow} = case opts[:lights] do
      off when off in [nil, false] -> {nil, []}
      true -> {1.0, []}
      more when is_list(more) ->
        o = Options.check!(more, [:shadow, light: 1.0])
        o[:shadow] in [nil, true, false] || bad("shadow: of lights: is true or false, and not #{inspect(o[:shadow], limit: 5, printable_limit: 40)}. For a size, put the lamps of model.lights in the list by hand")
        {number!(o[:light], "light: of lights:"), if(o[:shadow] == nil, do: [], else: [shadow: o[:shadow]])}
      other -> bad("lights: is true, false, or options such as [light: 0.01, shadow: true], and not #{inspect(other, limit: 5, printable_limit: 40)}")
    end
    # A model with the scale 0 has no directions, and then its lights keep those of the file.
    along = fn way ->
      {x, y, z} = to = times(m |> put_elem(3, 0.0) |> put_elem(7, 0.0) |> put_elem(11, 0.0), way)
      if(Enum.max([abs(x), abs(y), abs(z)]) > 1.0e-30, do: to, else: way)
    end
    # A program can put lights of its own there, also with no options.
    lights = for light <- if(part, do: model.lights, else: []) do
      {kind, at, opts} = if(tuple_size(light) == 2, do: Tuple.insert_at(light, 2, []), else: light)
      opts = opts |> Keyword.update(:light, part, &(&1 * part)) |> Keyword.merge(shadow)
      case {kind, opts[:toward]} do
        {:sun, _} -> {:sun, along.(at), opts}
        {:lamp, nil} -> {:lamp, times(m, at), opts}
        {:lamp, toward} -> {:lamp, times(m, at), Keyword.put(opts, :toward, along.(toward))}
      end
    end
    [one | Enum.map(lights, &thing!/1)]
  end
  defp things!(thing), do: [thing!(thing)]

  defp thing!({:model, model}), do: thing!({:model, model, []})
  defp thing!({:model, %Model{} = model, opts}), do: thing!(model, opts, nil)
  defp thing!({:model, other, _}), do: model!(other)
  defp thing!({:many, model, places}), do: thing!({:many, model, places, []})
  defp thing!({:many, %Model{} = model, places, opts}) when is_list(places) or is_struct(places, Card.Buffer), do: thing!(model, opts, places)
  defp thing!({:many, %Model{}, other, _}), do: bad("the places of {:many, model, places} are a list of {x, y, z} and {x, y, z, turn, scale}, or a buffer of Vole.Card, and not #{inspect(other, limit: 5, printable_limit: 40)}")
  defp thing!({:many, other, _, _}), do: model!(other)
  defp thing!({:sun, direction}), do: thing!({:sun, direction, []})
  defp thing!({:sun, direction, opts}) do
    o = Options.check!(opts, light: 1.0, color: "ffffff", shadow: true)
    {x, y, z} = one!(point!(direction, "the direction of a sun"), "the direction of a sun has a length, and {0, 0, 0} has none")
    # A white sheet sends back light / pi.
    {:sun, {-x, -y, -z}, light!(o[:light], o[:color], :math.pi(), "a sun"), shadow!(o[:shadow])}
  end
  defp thing!({:lamp, place}), do: thing!({:lamp, place, []})
  defp thing!({:lamp, place, opts}) do
    o = Options.check!(opts, [:reach, :toward, :angle, light: 1.0, color: "ffffff", shadow: false])
    {{x, y, z}, reach, angle} = {point!(place, "the place of a lamp"), o[:reach], o[:angle]}
    {r, g, b} = light!(o[:light], o[:color], :math.pi(), "a lamp")
    reach == nil or (is_number(reach) and reach >= 1.0e-10 and reach <= 1.0e15) || bad("reach: of a lamp is how far its light goes in meters, a number from 1.0e-10 to 1.0e15, and not #{inspect(reach, limit: 5)}")
    angle == nil or (is_number(angle) and angle >= 0.001 and angle <= 2 * :math.pi()) || bad("angle: of a lamp is the whole angle of its cone, a number from 0.001 to 2 pi, and not #{inspect(angle, limit: 5)}")
    angle == nil or o[:toward] != nil || bad("angle: of a lamp needs toward:, the direction of its cone")
    # Without `reach:`, a white sheet at the end has half a step of 255 in sRGB.
    reach = reach || max(:math.sqrt(Enum.max([r, g, b]) / :math.pi() / Paints.light(0.5 / 255)), 0.001)
    {{u, v, w}, edge, soft} = case o[:toward] do
      nil -> {{0.0, 0.0, 0.0}, 2.0, 1.0}
      toward ->
        # The square of the distance between two directions of the length 1 is 4 sin(angle / 2)^2. The light is whole up to 0.8 of the cone.
        [edge, whole] = for k <- [0.25, 0.2], do: 4 * :math.sin(k * (angle || 0.8)) ** 2
        {one!(point!(toward, "toward: of a lamp"), "toward: of a lamp has a length, and {0, 0, 0} has none"), edge, 1 / (edge - whole)}
    end
    size = lamp_shadow!(o[:shadow])
    # A wide cone in one image has few pixels in its middle, so it gets the six sides of a cube. Their order is that of `facing` in `Vole.World.Shaders`.
    views = cond do
      size == nil -> []
      o[:toward] && (angle || 0.8) <= 2.4 -> [view({x, y, z}, {-u, -v, -w}, angle || 0.8, reach, size)]
      true -> for back <- [{-1.0, 0.0, 0.0}, {1.0, 0.0, 0.0}, {0.0, -1.0, 0.0}, {0.0, 1.0, 0.0}, {0.0, 0.0, -1.0}, {0.0, 0.0, 1.0}], do: view({x, y, z}, back, :math.pi() / 2, reach, size)
    end
    {:lamp, for(v <- [x, y, z, 1 / (reach * reach), r, g, b, edge, u, v, w, soft], into: <<>>, do: <<v::float-little-32>>), size, views}
  end
  defp thing!({:sky, colors}) when is_tuple(colors), do: thing!({:sky, colors, []})
  defp thing!({:sky, {above, below}, opts}) do
    o = Options.check!(opts, light: 1.0)
    {:sky, light!(o[:light], above, 1, "a sky"), light!(o[:light], below, 1, "a sky")}
  end
  defp thing!({:sky, other, _}), do: bad("the colors of a sky are {above, below}, such as {\"1a2238\", \"0c0a08\"}, and not #{inspect(other, limit: 5, printable_limit: 40)}")
  defp thing!(other), do: bad("a world has {:model, model}, {:many, model, places}, {:lamp, {x, y, z}}, {:sky, {above, below}} and {:sun, direction} now, each also with options at its end, and not #{inspect(other, limit: 5, printable_limit: 40)}")
  defp light!(light, color, times, what) do
    is_number(light) and light >= 0 and light <= 1.0e6 || bad("light: of #{what} is a number from 0 to 1,000,000, and not #{inspect(light, limit: 5)}")
    {r, g, b, _} = Drawing.color(color)
    times(light * times, {Paints.light(r), Paints.light(g), Paints.light(b)})
  end
  defp shadow!(false), do: nil
  defp shadow!(true), do: shadow!([])
  defp shadow!([]), do: {nil, 2048}
  defp shadow!([_ | _] = opts) do
    o = Options.check!(opts, to: nil, size: 2048)
    {to, size} = {o[:to], o[:size]}
    to == nil or (is_number(to) and to >= 1.0e-10 and to <= 1.0e25) || bad("to: of shadow: is how far the shadows go in meters, a number over 0, and not #{inspect(to, limit: 5)}")
    is_integer(size) and size in 256..8192 || bad("size: of shadow: is a whole number from 256 to 8192, and not #{inspect(size, limit: 5)}")
    {to && to * 1.0, size}
  end
  defp shadow!(other), do: bad("shadow: of a sun is false, or options such as [to: 50, size: 1024], and not #{inspect(other, limit: 5, printable_limit: 40)}")
  defp lamp_shadow!(false), do: nil
  defp lamp_shadow!(true), do: 512
  defp lamp_shadow!(opts) when is_list(opts) do
    size = Options.check!(opts, size: 512)[:size]
    is_integer(size) and size in 128..4096 || bad("size: of shadow: of a lamp is a whole number from 128 to 4096, and not #{inspect(size, limit: 5)}")
    size
  end
  defp lamp_shadow!(other), do: bad("shadow: of a lamp is true, false, or options such as [size: 1024], and not #{inspect(other, limit: 5, printable_limit: 40)}")
  # What a lamp at `eye` sees against `back`. The image shows a bit more than `angle`, for what the shader looks at beside a place. As for the camera, the depth is 1 near the lamp and 0 at `reach`.
  # `near` can be so small, because a float has the same small steps at each distance then. A lamp with a long reach keeps the shadows of what is a tenth of a millimeter from it.
  defp view({x, y, z} = eye, back, angle, reach, size) do
    {{right, up}, near, wide} = {axes(back), 1.0e-6 * min(reach, 100.0), :math.tan(angle / 2)}
    %Shaders.Head{right: right, scale: (size - 16) / size / wide, up: up, bits: 0, back: back, eye: eye, lens: {near / (reach - near), near * reach / (reach - near), -1.0, 0.0}, toward: back, sun: {0.0, 0.0, 0.0}, high: {0.0, 0.0, 0.0}, low: {0.0, 0.0, 0.0}, now: {0, 0},
      shadow: {2 * wide / (size - 16), 1.0e-6 * Enum.max([abs(x), abs(y), abs(z)])}, image: 0, sampler: 0}
  end
  # `places` is nil for one model at one place.
  defp thing!(model, opts, places) do
    o = Options.check!(opts, at: {0, 0, 0}, turn: 0, scale: 1, matrix: nil, play: nil, lights: false)
    places == nil or o[:lights] in [nil, false] || bad("lights: is for {:model, model}, and not for {:many, model, places}. Put the lamps of model.lights in the list by hand")
    {x, y, z} = point!(o[:at], "at:")
    s = number!(o[:scale], "scale:")
    {a, b, c, d, e, f, g, h, i} = turn!(o[:turn])
    m = {a * s, b * s, c * s, x, d * s, e * s, f * s, y, g * s, h * s, i * s, z}
    {:model, model, if(o[:matrix] == nil, do: m, else: times(m, matrix!(o[:matrix]))), play!(model, o[:play]), places}
  end
  defp model!(other), do: bad("a model is one of Vole.Model.load/2 or new/2, and not #{inspect(other, limit: 5, printable_limit: 40)}")

  # The bytes of the clips of a thing, always four, or nil for one that never moves. A skin and targets need the shaders also at rest.
  defp play!(model, nil), do: if(Enum.any?(model.parts, &(&1.skin || &1.targets)), do: clips!(model, []))
  defp play!(model, clips) when is_list(clips), do: clips!(model, Enum.map(Options.proper!(clips, "play: is a list of clips with their weights"), &clip!(model, &1)))
  defp play!(model, clip) when is_binary(clip), do: play!(model, {clip, []})
  defp play!(model, {name, opts}) when is_list(opts), do: clips!(model, [clip!(model, {name, 1, opts})])
  defp play!(_, other), do: play!(other)
  defp play!(other), do: bad("play: is a name, {name, options}, or a list of {name, weight} and {name, weight, options}, and not #{inspect(other, limit: 5, printable_limit: 40)}")

  defp clips!(model, clips) do
    length(clips) <= 4 || bad("play: mixes at most 4 clips, and here are #{length(clips)}")
    count = for({_, {_, count}, _} <- clips, do: count) |> Enum.sum()
    count <= @channels || bad("the clips of play: move #{count} things of one model, and the most is #{@channels}")
    all = for({weight, _, _} <- clips, do: weight) |> Enum.sum()
    bytes = for {weight, {first, count}, {period, shift, start, rate}} <- clips, into: <<>>,
      do: <<first::little-32, count::little-32, period::little-32, shift::little-32, start::little-64, if(all > 0, do: weight / all, else: 0.0)::float-little-32, rate::float-little-32>>
    # A clip can move only things that the scene does not have, such as a camera.
    if model.move, do: bytes <> <<0::size(8 * (128 - byte_size(bytes)))>>
  end

  # `{weight, {first, count}, {period, shift, start, rate}}`. The time in the clip is the rest of (now - start) >>> shift through `period`, times `rate`. So `period` has 31 bits also for a very long clip.
  # With the period 0 the time is `rate`.
  defp clip!(model, {name, weight}), do: clip!(model, {name, weight, []})
  defp clip!(model, {name, weight, opts}) when is_binary(name) do
    long = model.clips[name] || bad("this model has no clip #{inspect(name, printable_limit: 40)}. #{names(Map.keys(model.clips))}")
    is_number(weight) and weight >= 0 and weight <= 1.0e6 || bad("the weight of a clip is a number from 0 to 1,000,000, and not #{inspect(weight, limit: 5)}")
    o = Options.check!(opts, [:at, start: 0, speed: 1])
    {at, start, speed} = {o[:at], o[:start], o[:speed]}
    at == nil or (is_number(at) and at >= 0 and at <= 1.0e9) || bad("at: of play: is a number of seconds from 0 on, and not #{inspect(at, limit: 5)}")
    is_integer(start) and abs(start) < 0x4000000000000000 || bad("start: of play: is a time of Vole.now/0, a whole number, and not #{inspect(start, limit: 5)}")
    is_number(speed) and speed >= 0.001 and speed <= 1000 || bad("speed: of play: is a number from 0.001 to 1000, and not #{inspect(speed, limit: 5)}")
    period = max(round(long / speed * 1_000_000), 1)
    shift = Enum.find(0..63, &(period >>> &1 < 0x80000000))
    {weight, if(model.move, do: model.move.clips[name], else: {0, 0}), if(at, do: {0, 0, 0, at * 1.0}, else: {period >>> shift, shift, start, long / (period >>> shift)})}
  end
  defp clip!(_, other), do: play!(other)
  defp names([]), do: "It has no clips"
  defp names(all), do: "It has #{all |> Enum.sort() |> Enum.take(20) |> Enum.map_join(", ", &inspect(&1, printable_limit: 40))}#{if length(all) > 20, do: " and #{length(all) - 20} more"}"

  defp turn!({axis, angle}) do
    {x, y, z} = one!(point!(axis, "the axis of turn:"), "the axis of turn: has a length, and {0, 0, 0} has none")
    angle = number!(angle, "the angle of turn:")
    {s, c} = {:math.sin(angle), :math.cos(angle)}
    k = 1 - c
    {x * x * k + c, x * y * k - z * s, x * z * k + y * s, x * y * k + z * s, y * y * k + c, y * z * k - x * s, x * z * k - y * s, y * z * k + x * s, z * z * k + c}
  end
  # The same around the up axis, for a world with many models that turn.
  defp turn!(angle) do
    angle = number!(angle, "the angle of turn:")
    {s, c} = {:math.sin(angle), :math.cos(angle)}
    {c, 0.0, s, 0.0, 1.0, 0.0, -s, 0.0, c}
  end

  defp matrix!({a, d, g, k, b, e, h, l, c, f, i, m, x, y, z, w} = all) do
    Enum.each(Tuple.to_list(all), &number!(&1, "each number of matrix:"))
    {k, l, m, w} == {0, 0, 0, 1} ||
      bad("matrix: goes column after column, so the numbers 4, 8, 12 and 16 are 0, 0, 0 and 1, and not #{inspect({k, l, m, w})}. In a matrix with row after row they are 13 to 16")
    {a, b, c, x, d, e, f, y, g, h, i, z}
  end
  defp matrix!(other), do: bad("matrix: is a tuple with 16 numbers, and not #{inspect(other, limit: 5, printable_limit: 40)}")

  # ---- The passes and the bytes

  # `order` has the numbers of the clear parts, from far to near, `room` is the buffer of what moves, and `images` are those of the shadows. All passes read the same moved corners.
  # A part that is not clear is one draw for all things of its set. A clear one is a draw for each thing `t`, because the order is over all sets.
  defp passes!(%{sets: sets, groups: groups, fields: fields, first: rows, size: size}, order, o, room, images) do
    moved = for group <- groups, {first, t} <- group.sets, into: %{}, do: {first, {group, t}}
    draws = fn {set, part, k}, t, n, view ->
      moved = with({group, first} <- moved[set.first], do: {group, first + t})
      draws({set.model.buffer, part, part.mirrored != set.mirrored, moved(moved, part, k, room), set.field && many(Enum.at(fields, set.field), part, k, room, view)}, rows + 3 * number(set, t, k), 3 * set.parts, n, view)
    end
    {clear, others} = for(set <- sets, {part, k} <- Enum.with_index(set.model.parts), do: {set, part, k}) |> Enum.split_with(fn {_, part, _} -> part.material.alpha == :blend end)
    clear = for {set, _, k} = one <- clear, t <- 0..(set.count - 1), into: %{}, do: {number(set, t, k), {one, t}}
    [seen | shadows] = for view <- 0..length(images), do: Enum.flat_map(others, fn {set, _, _} = one -> draws.(one, 0, set.count, view) end)
    seen = seen ++ Enum.flat_map(order, &with({one, t} <- clear[&1], do: draws.(one, t, 1, 0)))
    Enum.flat_map(groups, &move(&1, room)) ++ Enum.flat_map(fields, &cull(&1, room, images)) ++
      for({{draws, image}, i} <- shadows |> Enum.zip(images) |> Enum.with_index(), do: thrown(draws, image, size != nil and i < 4)) ++
      [{:render, seen, depth: true, clear_depth: 0.0, samples: o[:samples], clear: Drawing.color(o[:back]), reads: images, name: "world"}]
  end
  # The depth is 0 near the sun, and 1 near a lamp.
  defp thrown(draws, image, true), do: {:render, draws, to: [], depth: image, name: "world shadow"}
  defp thrown(draws, image, false), do: {:render, for({:draw, vertex, fragment, o} <- draws, do: {:draw, vertex, fragment, [depth: :greater] ++ o}), to: [], depth: image, clear_depth: 0.0, name: "world lamp shadow"}

  # The two passes of the things of one model: the poses, and the corners of each part that has joints or targets.
  defp move(%{model: %{buffer: buffer, move: move} = model, count: n, first: first, stride: stride} = group, room) do
    {_, nodes} = move.nodes
    {_, joints} = move.joints
    # A driver can load the first run of a loop that has none. With no joints it finds the third and fourth word of the first node there: a node and a place that are real ones.
    joint = if(joints == 0, do: {elem(move.nodes, 0) + 2, 0}, else: move.joints)
    pose = %MoveShaders.Pose{floats: buffer, words: buffer, head: :live, rows: :live, clips: :live, clock: room, out: room, weights: room, time: :time,
      first: first, stride: stride, things: group.live, nodes: move.nodes, joints: joint, shapes: move.weights}
    [{:compute, MoveShaders.pose(), groups: {n, 1, 1}, push: pose, writes: [room], name: "world pose"}] ++
      for {part, {into, size}} <- Enum.zip(model.parts, group.parts) do
        {skin, targets, bones} = {part.skin || %{first: 0, joints: 0, sets: 0}, part.targets || %{first: 0, count: 0, weights: 0}, first + 1 + 3 * nodes}
        push = %MoveShaders.Bend{floats: buffer, words: buffer, rows: room, weights: room, out: room, corners: part.corners, places: part.places, normals: part.normals || @none, tangents: part.tangents || @none,
          skin: skin.first, sets: skin.sets, targets: targets.first, count: targets.count, joints: bones + 3 * skin.joints, shapes: if(part.targets, do: 4 * (bones + 3 * joints) + targets.weights, else: 0), stride: stride, into: into, size: size}
        x = div(part.corners + 63, 64)
        {:compute, MoveShaders.bend(), groups: {min(x, 65_535), n, div(x + 65_534, 65_535)}, push: push, writes: [room], name: "world corners"}
      end
  end

  # The passes that find the places in view of the camera, and in each view of the sun and the lamps.
  defp cull(_, nil, _), do: []
  defp cull(f, room, images) do
    parts = length(f.model.parts)
    groups = {div(f.room + 256 * 64 - 1, 256 * 64), parts, 1}
    for {{commands, blocks, list}, view} <- Enum.with_index(f.views), {shader, groups, name} <- [{CullShaders.see(), groups, "world see"}, {CullShaders.sum(), {parts, 1, 1}, "world sum"}, {CullShaders.list(), groups, "world list"}] do
      size = if(view == 0, do: :size, else: Desk.object(Enum.at(images, view - 1)).size)
      push = %CullShaders.See{places: f.buffer, rows: :live, words: :live, head: :live, out: room, size: size, view: view, at: f.at, room: f.room, commands: commands, blocks: blocks, list: list}
      {:compute, shader, groups: groups, push: push, writes: [room], name: name}
    end
  end

  # What is other in the draw of a part at many places. The shader finds the mirrors among the places, so `mirrored` is that of the part alone.
  defp many(f, part, k, room, view) do
    {commands, _, list} = Enum.at(f.views, view)
    push = %{mirrored: bit(part.mirrored), many: %Shaders.Many{places: f.buffer, places_of: room, live: :live, first: list + f.room * k, group: f.at}}
    {f.sides, push, {room, div(commands, 5) + k}}
  end

  # What is other in the draw of a part that moves, for the thing `thing` of its group and those after it. With a skin its corners are in the world already, and without one the row of its node is its matrix.
  defp moved(nil, _, _, _), do: %{}
  defp moved({group, thing}, part, k, room) do
    row = if(part.node && !part.skin, do: %{rows: room, row: group.first + group.stride * thing + 1 + 3 * part.node, next_row: group.stride}, else: %{})
    case Enum.at(group.parts, k) do
      nil -> row
      {into, size} ->
        {at, n} = {into + size * thing, part.corners}
        Map.merge(row, %{corners: room, next_corners: size, places: at, normals: if(part.normals, do: at + 3 * n, else: @none), tangents: if(part.tangents, do: at + if(part.normals, do: 6, else: 3) * n, else: @none)})
    end
  end

  # The part whose matrix is at `row` in `live:`, for `n` things. The one of the next thing is `next` rows after it.
  defp draws({buffer, part, mirrored, moved, many}, row, next, n, view) do
    material = part.material
    push = %Shaders.Push{floats: buffer, words: buffer, head: :live, rows: :live, corners: buffer, size: :size, row: row, next_row: next, next_corners: 0, places: part.places, normals: part.normals || @none, colors: part.colors || @none,
      uv0: part.uv0 || @none, uv1: part.uv1 || @none, tangents: part.tangents || @none, moves: part.moves || @none, bend: material.normal_scale, shade: material.occlusion_strength,
      color_map: texture(material, :color), metal_map: texture(material, :metallic_roughness), normal_map: texture(material, :normal), shade_map: texture(material, :occlusion), glow_map: texture(material, :emissive),
      mirrored: bit(mirrored), sides: bit(material.double_sided), color: material.color, metallic: material.metallic, emissive: material.emissive, roughness: material.roughness,
      unlit: bit(material.unlit), cutoff: if(material.alpha == :mask, do: material.cutoff, else: 0.0), view: view,
      many: %Shaders.Many{places: :live, places_of: :live, live: :live, first: 0, group: 0}} |> Map.merge(moved)
    {shaders, push, mirrored, count} = case many do
      nil -> {Shaders, push, mirrored, [first: part.first, count: part.count, instances: n]}
      {sides, more, counts} -> {CullShaders, Map.merge(push, more), mirrored or sides, [counts: counts]}
    end
    draw = fn vertex, fragment, push, more -> {:draw, vertex, fragment, [indices: buffer, push: push] ++ count ++ more} end
    # `cull: :back` leaves out what goes clockwise, and that is the front of a mirrored part. A shader with `discard()` is slower, so only the parts that need it have it.
    cull = if(mirrored or material.double_sided, do: :none, else: :back)
    corner = shaders.corner()
    case material do
      # In a view of the sun or a lamp, both sides of a surface throw a shadow.
      %{alpha: :mask} when view > 0 -> [draw.(shaders.cast_holes(), Shaders.holes(), push, [])]
      _ when view > 0 -> [draw.(shaders.cast(), nil, push, [])]
      %{alpha: :blend, double_sided: true} -> for sides <- [2, 0], do: draw.(corner, Shaders.paint_clear(), %{push | sides: sides}, blend: :alpha, depth: {:greater, :read}, cull: if(sides == 0 and not mirrored, do: :back, else: :none))
      %{alpha: :blend} -> [draw.(corner, Shaders.paint_clear(), push, blend: :alpha, depth: {:greater, :read}, cull: cull)]
      %{alpha: alpha} -> [draw.(corner, if(cull == :back and alpha == :opaque, do: Shaders.paint(), else: Shaders.paint_sides()), push, depth: :greater, cull: cull)]
    end
  end
  # With `set: @none` the shader reads no image.
  defp texture(material, kind) do
    case material.textures do
      %{^kind => t} -> %Shaders.Texture{image: t.image, sampler: t.sampler, set: t.set}
      _ -> %Shaders.Texture{image: 0, sampler: 0, set: @none}
    end
  end
  defp bit(yes), do: if(yes, do: 1, else: 0)

  # `{order, heads}`. The middle that is the least far along `back` is the farthest one, and those with the same distance stay as in the list. The first head is the camera, and those after it are the views of the sun, then of the lamps.
  defp heads!(world, o, window) do
    o[:tone] in [:neutral, :none] || bad("tone: is :neutral or :none, and not #{inspect(o[:tone], limit: 5)}")
    {toward, sun} = world.sun
    {from, camera} = Map.pop!(camera!(o[:camera], world), :from)
    order = world.clear |> Enum.sort_by(fn {_, middle} -> dot(camera.back, middle) end) |> Enum.map(&elem(&1, 0))
    {shadow, views} = views(world, camera, from, toward, window)
    {high, low} = world.sky
    head = Map.merge(camera, %{bits: bit(o[:tone] == :neutral) + world.lamps, toward: toward, sun: sun, high: high, low: low, now: if(world.groups == [], do: {0, 0}, else: now()), shadow: shadow, image: 0, sampler: 0})
    {order, [struct!(Shaders.Head, head) | views ++ world.views]}
  end
  defp live(world, [camera | views], images) do
    # In a view of a lamp, the compare says what is blocked and not what is lit, because there 1 is near.
    views = for {view, image} <- Enum.zip(views, images), into: <<>>, do: Shader.pack(%{view | image: image.slot, sampler: Card.sampler(compare: if(elem(view.lens, 0) < 0, do: :less_equal, else: :less)).slot})
    Shader.pack(camera) <> views <> world.rows
  end

  # `{shadow, views}` for `Shaders.Head`. The view of the camera has four parts from near to far, and each view of the sun covers a ball around its part, so a turn of the camera changes no size.
  # The size goes in steps, and the middle in whole pixels of the image. So the edge of a shadow stays where it is when the camera moves.
  defp views(%{shadow: nil}, _, _, _, _), do: {{0.0, 0.0}, []}
  defp views(%{shadow: {to, size}} = world, camera, from, toward, window) do
    to = to || if(world.free, do: 100.0)
    {least, most} = world.box
    {middle, half} = {times(0.5, plus(least, most)), times(0.5, minus(most, least))}
    # A clip can move a model out of its box.
    half = if(world.groups == [], do: half, else: times(1.5, half))
    long = fn {x, y, z}, {a, b, c} -> abs(x) * a + abs(y) * b + abs(z) * c end
    # The box of the world begins and ends so far from the camera, along its view.
    {way, reach, flat} = {dot(camera.back, minus(from, middle)), long.(camera.back, half), elem(camera.lens, 2) == 0}
    {near, far} = cond do
      world.free -> {if(flat, do: 0.0, else: elem(camera.lens, 1)), to}
      flat -> {way - reach, way + reach}
      true -> {max(way - reach, elem(camera.lens, 1)), max(way + reach, elem(camera.lens, 1))}
    end
    far = if(to, do: min(to, far), else: far)
    {near, first} = {min(near, far), max(min(near, far), far / 100)}
    ends = for i <- 1..4, do: if(flat, do: near + (far - near) * i / 4, else: first * :math.pow(far / first, i / 4))
    # The square of half the diagonal of what the camera sees, in meters at the distance 1, or everywhere without perspective. The window can get another form with no new call, so it counts as two to one at least.
    {w, h} = with(true <- :ets.whereis(Vole) != :undefined, [size | _] <- :ets.lookup(Vole, {:size, window}), do: elem(size, 1), else: (_ -> {2, 1}))
    wide = max(max(w, h) / max(min(w, h), 1), 2)
    k = (1 + wide * wide) / (camera.scale * camera.scale)
    all = :math.sqrt(dot(half, half))
    {right, up} = axes(toward)
    # The depth goes over the whole box with some room. Nobody knows where the places of a buffer are, so there it goes over ten times the ball.
    {deep, z} = {long.(toward, half), dot(toward, middle)}
    {views, _} = Enum.map_reduce(ends, near, fn b, a ->
      {way, r} = if(flat, do: {(a + b) / 2, :math.sqrt((b - a) * (b - a) / 4 + k)}, else: with(c <- min(b, (a + b) / 2 * (1 + k)), do: {c, :math.sqrt((b - c) * (b - c) + b * b * k)}))
      {place, r} = if(not world.free and all <= r, do: {middle, all}, else: {minus(from, times(way, camera.back)), r})
      large = Enum.max(for({x, y, z} <- [place, middle], v <- [x, y, z], do: abs(v)))
      r = :math.pow(2, :math.ceil(4 * :math.log2(max(r, max(1.0e-5 * large, 1.0e-25)))) / 4)
      # The image has room for the steps of the middle and for what the shader looks at beside a place.
      pixel = 2 * r / (size - 16)
      {deep, z} = if(world.free, do: {max(deep, 10 * r), dot(toward, place)}, else: {deep, z})
      {half, step} = {1.5 * deep + r, &(:math.floor(dot(&1, place) / pixel) * pixel)}
      eye = plus(plus(times(step.(right), right), times(step.(up), up)), times(z, toward))
      {%Shaders.Head{right: right, scale: 2 / (pixel * size), up: up, bits: 0, back: toward, eye: eye, lens: {-0.5 / half, 0.5, 0.0, 1.0}, toward: toward, sun: {0.0, 0.0, 0.0}, high: {0.0, 0.0, 0.0}, low: {0.0, 0.0, 0.0}, now: {0, 0},
        shadow: {pixel, 0.25 * pixel + 1.0e-6 * (half + large)}}, b}
    end)
    {if(to, do: {if(flat, do: to - dot(camera.back, minus(from, camera.eye)), else: to), 10 / to}, else: {1.0e37, 1.0}), views}
  end

  defp now, do: with(<<low::little-32, high::little-32>> <- <<Vole.now()::little-64>>, do: {low, high})

  defp camera!(nil, %{free: true}), do: bad("a world with a buffer of places needs camera:, because Vole does not know where these places are")
  defp camera!(nil, world), do: world |> box() |> Orbit.fit() |> camera!(world)
  defp camera!(%Orbit{} = orbit, world), do: orbit |> Orbit.camera() |> camera!(world)
  defp camera!(%{from: from, to: to} = camera, world) when not is_struct(camera) do
    keys = Map.keys(camera) -- [:from, :to, :angle, :flat, :near]
    keys == [] || bad("camera: has no #{inspect(hd(keys), limit: 5)}. It has from:, to:, angle:, near: and flat:")
    {eye, to} = {point!(from, "from: of camera:"), point!(to, "to: of camera:")}
    back = one!(minus(eye, to), "from: and to: of camera: are two places, and these are one")
    {right, up} = axes(back)
    Map.merge(%{right: right, up: up, back: back, eye: eye, from: eye}, lens!(camera, eye, to, back, world))
  end
  defp camera!(other, _), do: bad("camera: is a Vole.Orbit or a map such as %{from: {0, 1, 5}, to: {0, 1, 0}, angle: 0.8}, and not #{inspect(other, limit: 5, printable_limit: 40)}")

  # `{right, up}` of a view. One along the up axis has -z at the top.
  defp axes(back) do
    right = case cross({0.0, 1.0, 0.0}, back) do {x, _, z} when x * x + z * z < 1.0e-12 -> {1.0, 0.0, 0.0}; side -> one!(side, "") end
    {right, cross(back, right)}
  end

  # The nearest depth is 1.0. With perspective it is `near` through the distance, so it is 0.0 endlessly far away. Without, it goes over the box of the world.
  # A move of the eye along the view changes nothing there, so it goes to the middle of the box, and the numbers stay small.
  # The places in a buffer can be anywhere, so there the depth goes over 1000 times what the camera sees, on both sides of `to`.
  defp lens!(%{flat: flat} = camera, eye, to, back, world) do
    is_map_key(camera, :angle) and bad("camera: has angle: or flat:, and not both")
    is_map_key(camera, :near) and bad("camera: with flat: sees the whole world and has no near:")
    flat = over!(flat, "flat:")
    far = {1000 * flat, 1000 * flat, 1000 * flat}
    {{a, b, c}, {d, e, f}} = box(if(world.free, do: %{world | box: nil, places: [{%{box: {minus(to, far), plus(to, far)}}, @here} | world.places]}, else: world))
    {middle, {x, y, z}} = {{(a + d) / 2, (b + e) / 2, (c + f) / 2}, back}
    half = 0.51 * (abs(x) * (d - a) + abs(y) * (e - b) + abs(z) * (f - c)) + 1.0e-5 * Enum.max([abs(a), abs(b), abs(c), abs(d), abs(e), abs(f), 1.0e-20])
    %{eye: plus(eye, times(dot(back, minus(middle, eye)), back)), scale: 2 / flat, lens: {0.5 / half, 0.5, 0.0, 1.0}}
  end
  defp lens!(camera, _, _, _, _) do
    angle = Map.get(camera, :angle, 0.8)
    is_number(angle) and angle >= 0.001 and angle <= 3.1 || bad("angle: of camera: is a number from 0.001 to 3.1, and not #{inspect(angle, limit: 5)}")
    %{scale: 1 / :math.tan(angle / 2), lens: {0.0, over!(Map.get(camera, :near, 0.01), "near:"), -1.0, 0.0}}
  end
  defp over!(n, what), do: if(is_number(n) and n >= 1.0e-25 and n <= 1.0e25, do: n * 1.0, else: bad("#{what} of camera: is a number over 0, and not #{inspect(n, limit: 5)}"))

  # The box around the turned box of each model.
  defp box(world) do
    {least, most} = world.box || whole(world.places)
    Enum.all?(Tuple.to_list(least) ++ Tuple.to_list(most), &(abs(&1) <= 1.0e30)) || bad("a model of this world is more than 1.0e30 meters away")
    {least, most}
  end
  defp whole([]), do: {{-1.0, -1.0, -1.0}, {1.0, 1.0, 1.0}}
  defp whole(places) do
    boxes = for {%{box: {{x0, y0, z0}, {x1, y1, z1}}}, {a, b, c, x, d, e, f, y, g, h, i, z}} <- places do
      {{mx, my, mz}, {hx, hy, hz}} = {{(x0 + x1) / 2, (y0 + y1) / 2, (z0 + z1) / 2}, {(x1 - x0) / 2, (y1 - y0) / 2, (z1 - z0) / 2}}
      middle = {a * mx + b * my + c * mz + x, d * mx + e * my + f * mz + y, g * mx + h * my + i * mz + z}
      half = {abs(a) * hx + abs(b) * hy + abs(c) * hz, abs(d) * hx + abs(e) * hy + abs(f) * hz, abs(g) * hx + abs(h) * hy + abs(i) * hz}
      {minus(middle, half), plus(middle, half)}
    end
    Enum.reduce(boxes, fn {l, m}, {least, most} -> {each(l, least, &min/2), each(m, most, &max/2)} end)
  end

  # ---- Numbers

  # A matrix has 3 rows of 4, as in a part of a model.
  defp times({a, b, c, x, d, e, f, y, g, h, i, z}, {j, k, l, u, m, n, o, v, p, q, r, w}), do: {
    a * j + b * m + c * p, a * k + b * n + c * q, a * l + b * o + c * r, a * u + b * v + c * w + x,
    d * j + e * m + f * p, d * k + e * n + f * q, d * l + e * o + f * r, d * u + e * v + f * w + y,
    g * j + h * m + i * p, g * k + h * n + i * q, g * l + h * o + i * r, g * u + h * v + i * w + z}
  defp times({a, b, c, x, d, e, f, y, g, h, i, z}, {u, v, w}), do: {a * u + b * v + c * w + x, d * u + e * v + f * w + y, g * u + h * v + i * w + z}
  defp times(k, {x, y, z}), do: {k * x, k * y, k * z}
  defp mirrored?({a, b, c, _, d, e, f, _, g, h, i, _}), do: a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g) < 0

  # A number of 32 bits ends at 3.4e38, and a larger one becomes endless.
  defguardp small(x) when x >= -1.0e37 and x <= 1.0e37
  defp row({a, b, c, x, d, e, f, y, g, h, i, z}) do
    small(a) and small(b) and small(c) and small(d) and small(e) and small(f) and small(g) and small(h) and small(i) and small(x) and small(y) and small(z) || bad("a model of this world is too large or too far away")
    <<a::float-little-32, b::float-little-32, c::float-little-32, x::float-little-32, d::float-little-32, e::float-little-32, f::float-little-32, y::float-little-32,
      g::float-little-32, h::float-little-32, i::float-little-32, z::float-little-32>>
  end

  defp number!(n, what), do: if(is_number(n) and abs(n) <= 1.0e30, do: n * 1.0, else: bad("#{what} is a number, at most 1.0e30, and not #{inspect(n, limit: 5, printable_limit: 40)}"))
  defp point!({x, y, z}, what), do: {number!(x, "x in #{what}"), number!(y, "y in #{what}"), number!(z, "z in #{what}")}
  defp point!(other, what), do: bad("#{what} is {x, y, z}, and not #{inspect(other, limit: 5, printable_limit: 40)}")
  # The same direction with the length 1.
  defp one!({x, y, z}, why) do
    k = Enum.max([abs(x), abs(y), abs(z)])
    k > 1.0e-30 || bad(why)
    {x, y, z} = {x / k, y / k, z / k}
    times(1 / :math.sqrt(x * x + y * y + z * z), {x, y, z})
  end
  defp each({a, b, c}, {d, e, f}, fun), do: {fun.(a, d), fun.(b, e), fun.(c, f)}
  defp plus(a, b), do: each(a, b, &+/2)
  defp minus(a, b), do: each(a, b, &-/2)
  defp dot({a, b, c}, {d, e, f}), do: a * d + b * e + c * f
  defp cross({a, b, c}, {d, e, f}), do: {b * f - c * e, c * d - a * f, a * e - b * d}
  defp bad(text), do: raise(ArgumentError, text)
end
