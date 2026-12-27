# A game

`mix run demo/game.exs` in a clone of the repository starts a small game in one file: a submarine in a sea of 200 x 200 tiles, with 50,000 fish that the card moves, lights, a menu that blurs what is behind it, and gamepads.

This is the start of such a program, with a map and one figure. `Walk.main()` starts it:

```elixir
defmodule Walk do
  @step 8_333

  def main(opts \\ []) do
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Walk.Supervisor)
    {:ok, _} = Vole.open([supervisor: Walk.Supervisor, title: "Walk", size: {960, 540}] ++ opts)
    # One image for all sprites, drawn by Vole. It can also be {:file, "sprites.png"}.
    sprites = [{:rect, 0, 0, 32, 32, fill: "6aa84f"}, {:rect, 32, 0, 32, 32, fill: "5b9a42"}, {:circle, 80, 16, 14, fill: "f2b632", stroke: {2, "8a5a1c"}}]
    atlas = Vole.Card.image({96, 32, Vole.picture(sprites, {96, 32})}, format: :bgra8)
    # The map: x, y, turn and scale of each tile, its part of the image, and its color. The card keeps it.
    map = for y <- 0..99, x <- 0..99, v <- [x * 32, y * 32, 0, 1, rem(x + y, 2) * 32, 0, 32, 32, 1, 1, 1, 1], into: <<>>, do: <<v::float-little-32>>
    Vole.beat()
    loop(%{atlas: atlas, map: Vole.Card.buffer(map), size: {960, 540}, keys: MapSet.new(), x: 1600, y: 1600, at: System.monotonic_time(:microsecond)})
  end

  # `Vole.beat/1` gives one message when the screen is ready for the next picture.
  defp loop(game) do
    receive do
      {:vole, :close} -> Vole.close()
      {:vole, :lost} -> :ok
      {:vole, {:size, w, h}} when w > 0 -> loop(%{game | size: {w, h}})
      {:vole, {:key, :down, key}} -> loop(%{game | keys: MapSet.put(game.keys, key)})
      {:vole, {:key, :up, key}} -> loop(%{game | keys: MapSet.delete(game.keys, key)})
      {:vole, {:focus, false}} -> loop(%{game | keys: MapSet.new()})
      {:vole, {:beat, now, _}} ->
        game = steps(game, div(now - game.at, @step))
        Vole.show([picture(game)])
        Vole.beat()
        loop(game)
      {:vole, _} -> loop(game)
    end
  end

  # The game goes on in steps of one length, so it is the same on each computer. After a long stop it does at most 12 of them.
  defp steps(game, n) do
    down = fn key -> if key in game.keys, do: 2 * min(n, 12), else: 0 end
    %{game | x: game.x + down.(:right) - down.(:left), y: game.y + down.(:down) - down.(:up), at: game.at + n * @step}
  end

  # The group is the camera. A tile is one pixel larger than its place, so no line shows between two of them.
  defp picture(%{size: {w, h}} = game) do
    {:group, [at: {w / 2 - game.x, h / 2 - game.y}], [
      {:many, {:image, -0.5, -0.5, 33, 33, game.atlas, []}, {game.map, 10_000}, own: true},
      {:image, game.x - 16, game.y - 16, 32, 32, game.atlas, part: {64, 0, 32, 32}}
    ]}
  end
end
```

- The map is one `:many` with a buffer that never changes. When the camera moves, Elixir sends one new number for all tiles. The pixel more makes the tiles a little softer. For sharp pixel art, use a camera on whole pixels and tiles of their own size. `Vole.Items` has more under "A map of tiles".
- 100 enemies that Elixir moves are a `:many` with a list. For 50,000, a compute shader moves them, see `Game.Fish` in the demo.
- For W, A, S and D take `{:key_at, :down, "W"}`: it is the place of the key, which is the same on a French keyboard.
- After a lost card, Vole makes the image and the map again from their bytes.
- Vole has no sound. A game needs another library for it.

## Many things that move

At 360 frames per second, a frame has 2.78 ms. In that time, one core of a 3.5 GHz server processor makes about this many places for a new picture:

| What Elixir makes for each frame | Places in 2.78 ms |
|---|---|
| `:many` with bytes, 16 for each place | 8,000 |
| `:many` with a list of `{x, y, turn, scale}` | 4,000 |
| a `:path` with its own `at:` and `turn:` for each place | 400 |

The numbers are the middle of 59 pictures with 10,000 places, with the sine and the cosine for each place and all checks of the items. The time that `Vole.show` then waits for the graphics process comes on top.

A path or a stroke that has a new form in each frame is a list of steps in `{:path, steps, opts}`. Such a closed line with a width, round joins and about 300 points takes 2.78 ms of Elixir.
A line that is only a stroke, with one `from:` and then 15 or more `line:` steps, no `close:` and no `dash:`, is much quicker when it changes in each frame: the card makes its outline from the points. 5,000 new points take about 1.5 ms of Elixir.
For the card such a path is no problem: one with 22,600 curves that turned took 0.7 ms on a desktop card, and a line as wide as the window with 1,000 points took 0.7 ms.

Two ways need no Elixir in a frame, because the card moves the items:

- `:move`: one call of `Vole.show` starts the motion, and the card does the rest.
- `:many` with a buffer, `{:many, shape, {buffer, count}, scale: 1}`: a compute pass of `Vole.scene` writes the places into the buffer in each frame. With `time: :time` in its `push:` it knows the time.
  With `own: true` each place also has its own part of an image and its own color, so sprites of all kinds with an animation are one draw.

## Gamepads

`Vole.Pad` needs no window. It sends the events of all pads to one process:

```elixir
Vole.Pad.start_link(self())
receive do
  {:vole, {:pad, 0, :on, name}} -> IO.puts(name)
  {:vole, {:pad, 0, :down, :south}} -> :jump
  {:vole, {:pad, 0, :axis, :left_x, v}} -> v
end
```

A button has the name of its place: `:south` is A on an Xbox pad and the cross on a PlayStation pad. A stick goes from -1.0 to 1.0, and -1.0 is left or up. A trigger goes from 0.0 to 1.0.
`Vole.Pad.state/1` gives all of it at one time, for a game that reads the pads in each frame. The docs of the module have all names.

On Windows the pads come from XInput: four at most, and only those of the Xbox kind. On Linux they come from `/dev/input/js*`, which most systems let each user read.
The tests use made-up pads. No real pad is tested yet, on Windows or on Linux.

