# A shader of your own

A shader is a small program that runs on the graphics card. The card calls it for each pixel, thousands of times side by side, and it answers with a color. So it makes what a list of shapes cannot: light, water, smoke, noise.

With Vole you write a shader in Elixir, in a module of your project. When the module compiles, the shader is ready for the card, and a mistake in it is a compile error with its line. Use a project with Vole, made as in [the first guide](first-window.md).

## The shader

Save this as `lib/hello/glow.ex`:

```elixir
# lib/hello/glow.ex
defmodule Hello.Glow do
  use Vole.Shader

  # What your program gives to all pixels: the size of the window, and a place where the time stands.
  defgpustruct Push, size: vec2, time: address(u32)

  # The three corners of one triangle that covers the whole window.
  defshader :vertex, corner(), do: vec4(vec2(vertex_index() &&& 1, vertex_index() >>> 1) * 4 - 1, 0, 1)

  defshader :fragment, paint(p :: push(Push)) do
    # From -1 to 1 over the shorter side, with 0 in the middle.
    at = (frag_coord().xy * 2 - p.size) / min(p.size.x, p.size.y)
    vec4(light(at, f32(p.time[0]) / 1_000_000), 1)
  end

  @doc "The color at a place, after so many seconds."
  defgpu light(at :: vec2, seconds :: f32) do
    rays = 0.6 + 0.4 * sin(atan2(at.y, at.x) * 8 + seconds)
    near = exp(-length(at) * 2)
    mix(vec3(0.05, 0.08, 0.16), vec3(1.0, 0.7, 0.3), saturate(near * 1.4 * mix(rays, 1.0, near)))
  end
end
```

- The card draws triangles. So a `:vertex` shader gives the corners, and a `:fragment` shader the color of each pixel inside.
- `frag_coord().xy` is the place of the pixel. It is the only thing that is different from pixel to pixel here.
- A `vec2` is two numbers, and a `vec4` is a color: red, green, blue and alpha, from 0 to 1. `+` and `*` work on all numbers of a vector at one time.
- `defgpu` is a function for shaders. `exp(-length(at) * 2)` is 1 in the middle and falls to 0 outside, so it is a round light.

## In a window

Save this as `glow.exs`, and run it with `mix run glow.exs`:

```elixir
# glow.exs
alias Hello.Glow
{:ok, _} = Vole.open(supervisor: Hello.Supervisor, title: "Glow", size: {640, 360})

:ok = Vole.scene([
  {:render, [{:draw, Glow.corner(), Glow.paint(), count: 3, push: %Glow.Push{size: :size, time: :time}}]}
])

:ok = Vole.show([{:text, 30, 330, 18, "ffffff", "The text is an item, on top of the shader", []}])

wait = fn wait ->
  receive do
    {:vole, {:key, :down, :escape}} -> Vole.close()
    {:vole, :close} -> Vole.close()
    {:vole, :lost} -> :ok
    {:vole, _} -> wait.(wait)
  end
end

wait.(wait)
```

`Vole.scene/2` takes the steps of one frame, and Vole plays them for each new frame. No Elixir code runs then. `:size` and `:time` are values that Vole fills in: the size of the window, and the time in microseconds.

## Try a change while it runs

Start `iex -S mix`, and paste the program up to the line of `Vole.show`. Change a number in `lib/hello/glow.ex`, save the file, and call `Vole.Shader.reload(Hello.Glow)`. The window has the new shader at once. A mistake comes back as `{:error, text}`, and the old shader goes on.

## Test it with no card

A `defgpu` is also a function of Elixir, with the same numbers as on the card. So a test needs no card and no picture:

```elixir
# light.exs
{red, _, blue} = Hello.Glow.light({0.0, 0.0}, 0.0)
true = red > blue

{red, _, blue} = Hello.Glow.light({3.0, 0.0}, 0.0)
true = red < blue
```

## A filter for items

A shader can also change what is drawn already. A group of items takes it as a filter, and then you need no corners. This one moves each row to the side, as water does. Save it as `lib/hello/water.ex`:

```elixir
# lib/hello/water.ex
defmodule Hello.Water do
  use Vole.Shader
  alias Vole.Filter

  # The values are how far the rows go, how long a wave is, and where it begins.
  defshader :fragment, water(at :: Filter.At, values :: push(Filter.Values)) do
    turn = (at.p.y / Filter.value(values, 1) + Filter.value(values, 2)) * 2 * pi()
    Filter.color(at, values, at.p + vec2(Filter.value(values, 0) * sin(turn), 0))
  end
end
```

`at.p` is the place of the pixel in the group, and `Filter.color/3` is the color of the items at a place. This program writes a picture with it, so it needs no window:

```elixir
# water.exs
{:ok, _} = Vole.open(supervisor: Hello.Supervisor, window: false, size: {640, 200})

:ok = Vole.show([
  {:rect, 0, 0, 640, 200, fill: "0b3954"},
  {:group, [filter: [{:shader, Hello.Water.water(), [6, 40, 0.0]}]], [
    {:text, 60, 125, 72, "ffffff", "Under water", font: :bold}
  ]}
])

{w, _h, pixels} = Vole.read()
Vole.Png.write("water.png", w, pixels)
```

For water that moves in a window, show the items again with another third value.

## Next

The docs of `Vole.Shader` are a longer guide, with all functions and a table for those who know GLSL or WGSL. `Vole.Card` has buffers, images and compute shaders, for thousands of things that move.
