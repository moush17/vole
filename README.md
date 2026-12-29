# Vole

Windows and pictures for Elixir, drawn on the graphics card. For Windows and for Linux with Wayland, not for macOS.

![The demo: a sheet of paper with a title, two lines of text, a thin line and a wave](demo/demo.png)

```elixir
# hello.exs
{:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Hello)
{:ok, _} = Vole.open(supervisor: Hello, title: "Hello", size: {640, 360}, scale: true)

Vole.show([
  {:rect, 0, 0, 640, 360, fill: "f1ece0"},
  {:text, 60, 95, 32, "2b2118", "Hello from Elixir", font: :bold},
  {:wave, 60, 190, 520, "0a5a61", []}
])

receive do {:vole, :close} -> Vole.close() end
```

A picture is a list. Any process can show one, and Vole keeps it on the screen until that process changes it or ends. If the graphics driver restarts, Vole brings the same pictures back.

## Try it

You need Elixir 1.20 and a driver for Vulkan 1.4 ([details](guides/system.md)). Add this to `deps` in `mix.exs`:

```elixir
{:vole, "~> 0.6"}
```

Then run `mix deps.get` and `mix run hello.exs`.

## What it does

- Shapes, text in most scripts, images, gradients, shadows, blur and motion
- PNG, SVG and PDF from the same list, also on a server with no screen
- A text field, the clipboard, gamepads and screen readers
- Your own shaders, written in Elixir
- [3D models](guides/world.md) from glTF files or from your own numbers, with light, shadows, movement and a camera

![An island in 3D with a mountain, a forest, a lighthouse and sailing boats on clear water](demo/world.png)

In a clone of the repository, `mix run demo/world.exs` makes this island from formulas.

It has no ready set of buttons and menus. You draw them, or you copy [this file](guides/controls.md).

## Guides

- [A first window](guides/first-window.md)
- [Pictures on a server](guides/pictures-on-a-server.md)
- [A form](guides/form-and-screen-reader.md)
- [A game](guides/game.md)
- [A shader](guides/shader.md)
- [Tests](guides/test-your-program.md)

## Before you use it

This is version 0.6, and names can still change. It ran on one NVIDIA card with Windows 11, and on Linux only without a graphics card. [What it cannot do, and what is not tested](guides/limits.md).

Skia, the renderer of Chrome, is faster in most scenes. Vole is faster with many complex paths. [The numbers](https://github.com/moush17/vole/blob/HEAD/bench/README.md).

MIT license. Some files have [others](https://github.com/moush17/vole/blob/HEAD/registry/README.md).
