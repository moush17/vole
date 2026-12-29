# A 3D model in a window

Vole shows 3D models, with light, in the same window as your texts and shapes. You need to know nothing about 3D. Use a project with Vole, made as in [the first guide](first-window.md).

## A model of your own

Most models are `.glb` files. Such a file holds the form, the colors and the images of a thing. Many websites have free ones. In Blender, a free program for 3D, choose File, Export, glTF 2.0 and the format "glTF Binary".

Put your file into the project as `model.glb`, save this as `viewer.exs`, and run it with `mix run viewer.exs`:

```elixir
# viewer.exs
alias Vole.{Model, Orbit, World}
{:ok, _} = Vole.open(supervisor: Hello.Supervisor, title: "Viewer", size: {960, 540})
model = Model.load!("model.glb")

loop = fn loop, camera ->
  World.show([{:model, model}, {:sun, {-1, -2, -1}}], camera: camera, back: "202428")
  receive do
    {:vole, :close} -> Vole.close()
    {:vole, {:key, :down, :escape}} -> Vole.close()
    {:vole, event} -> loop.(loop, Orbit.event(camera, event))
  end
end

loop.(loop, Orbit.around(model))
```

Drag with the left button to turn the model, and use the wheel to go nearer.

- A world is a list, and you show the whole list again when something changes.
- A file can have clips, such as a run or a jump: `model.clips` has their names, and `{:model, model, play: "Run"}` plays the clip `"Run"` again and again.
- A place is `{x, y, z}` in meters: x goes to the right, y up, and z to you.
- The sun shines along its three numbers, here to the left, down and away from you. It throws shadows, and `{:sun, {-1, -2, -1}, shadow: false}` has none.
- `{:lamp, {0, 2, 1}}` in the list is a lamp at that place, and its light gets weaker with the distance. For a night, leave out the sun and add `{:sky, {"1a2238", "0c0a08"}}`, the soft light from above and from below.
- The light of a lamp goes through walls, until it has `shadow: true`: `{:lamp, {0, 2, 1}, shadow: true}`. A lamp that shines down only, such as `{:lamp, {0, 2, 1}, toward: {0, -1, 0}, angle: 1.5, shadow: true}`, needs much less work for it.
- A file can have lamps of its own: `{:model, model, lights: true}` turns them on. When they are too bright, `lights: [light: 0.01]` gives a hundredth of their light.
- The camera is the place that you look from. `Vole.Orbit` moves it with the mouse.

## Many things that move

This program shows the model six times, in a circle. A text lies on top:

```elixir
# circle.exs
alias Vole.{Model, Orbit, World}
{:ok, _} = Vole.open(supervisor: Hello.Supervisor, title: "Circle", size: {960, 540})
model = Model.load!("model.glb")
camera = Orbit.around(model)
wide = camera.distance

loop = fn loop, camera ->
  receive do
    {:vole, :close} -> Vole.close()
    {:vole, {:key, :down, :escape}} -> Vole.close()
    {:vole, {:beat, now, _}} ->
      things = for n <- 0..5 do
        angle = now / 1_000_000 + n * :math.pi() / 3
        {:model, model, at: {wide * :math.sin(angle), 0, wide * :math.cos(angle)}, turn: angle}
      end
      World.show([{:sun, {-1, -2, -1}} | things], camera: camera)
      Vole.beat()
      loop.(loop, camera)
    {:vole, event} -> loop.(loop, Orbit.event(camera, event))
  end
end

Vole.show([{:text, 40, 60, 28, "ffffff", "Six of one model", []}])
Vole.beat()
loop.(loop, %{camera | distance: 3 * wide})
```

`Vole.beat/0` asks for one message when the screen is ready for the next picture. Its time is in microseconds. `camera.distance` is how far the camera is from the model, so the circle fits a model of any size.

## Thousands of one model

A forest or a crowd needs one thing in the list, `{:many, model, places}`, and the card draws only the places in view. In `viewer.exs`, put `{:many, model, for(x <- -20..19, z <- 0..24, do: {4 * x, 0, -4 * z})}` in place of `{:model, model}`, and 1,000 models stand there, four meters apart. A model with few corners can stand at many more places. A place can also have an angle and a scale: `{x, y, z, turn, scale}`. A list that did not change costs nothing in the next call, so keep it in a variable when the camera moves.

## A form of your own

`Vole.Model.new/1` makes a model from numbers, so a hill or a chart needs no file:

```elixir
# hill.exs
alias Vole.{Model, Orbit, World}
{:ok, _} = Vole.open(supervisor: Hello.Supervisor, title: "Hill", size: {960, 540})
places = for z <- -20..20, x <- -20..20, do: {x / 10, :math.exp(-(x * x + z * z) / 100), z / 10}
faces = for z <- 0..39, x <- 0..39, a = 41 * z + x, face <- [{a, a + 41, a + 1}, {a + 1, a + 41, a + 42}], do: face
hill = Model.new([%{places: places, faces: faces, color: "5a8f3c"}])
World.show([{:model, hill}, {:sun, {-1, -2, -1}}], camera: Orbit.around(hill), back: "9fcbe8")
receive do {:vole, event} when event in [:close, {:key, :down, :escape}] -> Vole.close() end
```

A face is three places, counted from 0 and against the clock as you see them. In a clone of the repository, `demo/world.exs` makes a whole island in this way.

## What is there, and what is not

The colors and images of the file, metal, glow, glass, parts with holes, movement, lamps and shadows are there. Light from a picture of a room or a sky is not there yet.

The docs of `Vole.World` have all options, and [Limits](limits.md) has the rest.
