# Vole

Vole opens a Vulkan 1.4 window for Elixir programs on Windows. Any process can show a picture in it, and Vole draws all of them on the graphics card.

![The demo: a sheet of paper with a title, two lines of text, a thin line and a wave](demo/demo.png)

- A picture is a list of items: paper, text, lines, waves. A process sends it once, and Vole keeps it until the process sends another one or ends.
- When nothing moves, no frame is drawn.
- When the driver loses the card, or when Vole crashes, Vole starts again and shows the same pictures.
- A program can also draw its own frames, with each Vulkan call as an Elixir function.

## What a PC needs

- Windows, 64-bit. The tests ran on Windows 11 only.
- Elixir 1.20 or newer, and a 64-bit Erlang/OTP. The tests ran with Elixir 1.20.4 and OTP 29.
- Git, because Vole is not on Hex.
- Visual C++ with a Windows SDK, because Vole builds a small native part. Install the
  [Visual Studio Build Tools](https://visualstudio.microsoft.com/downloads/) with "Desktop development with C++", which has both. The Vulkan SDK is not needed.
- A graphics card with a driver for Vulkan 1.4. `Vole.open` checks the rest, and its error names each card and what it lacks:
  - `VK_KHR_swapchain`, and graphics in the first queue family.
  - From Vulkan 1.0 and 1.2: `shaderSampledImageArrayDynamicIndexing`, `bufferDeviceAddress`, `scalarBlockLayout`, `runtimeDescriptorArray`, `shaderSampledImageArrayNonUniformIndexing`.
  - From Vulkan 1.3 and 1.4: `synchronization2`, `dynamicRendering`, `maintenance5`, `pushDescriptor`.

Vole uses these parts when the card has them:

| Optional part | Without it |
|---|---|
| A second queue in the first family | Uploads and frames take turns. Your program does nothing for this |
| `VK_KHR_present_mode_fifo_latest_ready` | Nothing changes when the card has the mode MAILBOX. Without both, Windows can drop frames in groups, and a frame can come about 30 ms late |
| `VK_KHR_present_id2`, `VK_KHR_calibrated_timestamps`, `VK_EXT_present_timing` | Only a program that uses `Vole.Screen` directly loses something: the times at which frames came on the screen |

## A first program

Make a project with `mix new hello`, and go into its folder with `cd hello`. Add Vole to `deps` in `mix.exs`:

```elixir
{:vole, github: "moush17/vole"}
```

Then get and build it. The first build took 7 seconds on the PC of the tests.

```
mix deps.get
mix compile
```

Save this as `window.exs` in the same folder:

```elixir
defmodule Hello.Window do
  def run do
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Hello.Supervisor)
    {:ok, _} = Vole.open(supervisor: Hello.Supervisor, title: "Hello", size: {640, 360})
    loop()
  end

  defp loop do
    receive do
      {:vole, {:size, w, h}} when w > 0 -> Vole.show(picture(w, h)); loop()
      {:vole, {:key, :down, :escape}} -> Vole.close()
      {:vole, :close} -> Vole.close()
      {:vole, :lost} -> :ok
      {:vole, _} -> loop()
    end
  end

  defp picture(w, h) do
    [
      {:sheet, 0, 0, w, h, "e8dbc1", [shadow: false]},
      {:sheet, 30, 30, w - 60, h - 60, "f1ece0", [radius: 4]},
      {:text, 60, 95, 32, "2b2118", "Hello from Elixir", [font: :bold]},
      {:text, 60, 135, 18, "2b2118", "Press Escape to close the window.", []},
      {:wave, 60, 190, w - 120, "0a5a61", []}
    ]
  end
end

Hello.Window.run()
```

Run it with `mix run window.exs`. A window with a sheet of paper opens. It has a title, a line of text and a wave that moves. Escape or the X of the window ends the program.

In an application, give `Vole.open` the supervisor of the application. The demo in the picture shows one window with three processes. To run it, clone this repository and use `mix run demo/run.exs`.

## Items

Places and sizes are in real pixels from the top left of the window. A color is `"rrggbb"` or `"rrggbbaa"`. The last item is on top.

| Item | Options and their defaults |
|---|---|
| `{:sheet, x, y, w, h, color, opts}` | `radius: 0`, `shadow: true`, `paper: true` |
| `{:text, x, y, size, color, string, opts}`, where `y` is the line that the letters stand on, and `size` is at most 1000 | `font: :reg`. `:reg` and `:bold` are Segoe UI, and `fonts:` of `Vole.open` replaces them |
| `{:line, {x, y}, {x, y}, width, color}` | |
| `{:wave, x, y, w, color, opts}`, where `y` is its middle | `height: 6`, `length: 26`, `width: 2.4` |
| `{:move, {dx, dy}, Vole.now(), ms, items}`: the items start `dx, dy` away and go to their place in `ms` milliseconds | |

## Events

The process that calls `Vole.open` or `Vole.subscribe` gets each event as `{:vole, event}`. These are the usual ones, and `Vole.Event` has all:

- `{:size, w, h}`, `{:focus, true}`, `{:scale, 1.5}`, `:close`
- `{:key, :down, "A"}`, `{:key, :repeat, :left}`, `{:key, :up, {:f, 5}}`, `{:char, "é"}`
- `{:mouse, :move, x, y}`, `{:mouse, :down, :left, x, y}`, `{:wheel, :up_down, 1.0}`

## A program that draws by itself

`Vole.card/2` makes buffers, images and pipelines on the card. `Vole.scene/2` takes a function that returns Vulkan calls, and these run in each frame, below the pictures.
`Vole.mouse/1` gives the mouse to the window, as a game needs it. `Vole.Vk` has the Vulkan calls, and `Vole.Spirv` makes shaders from Elixir terms.
The docs of the module `Vole` have an example: start `iex -S mix` and type `h Vole`.

## Limits

- Windows only. On another system Vole compiles, and `Vole.open` raises.
- One window for each BEAM.
- No text input: the program gets the characters, but there is no text field, no selection and no clipboard.
- Text has no kerning, no right-to-left order and no character over U+FFFF, so no emoji. A font must be a TrueType file with a Unicode table for Windows (`cmap` 3, 1 in format 4).
- The letters of all pictures that show at one time must fit into one image of 2048 x 2048 pixels. That is room for about 20,000 letters of size 18, or a few of size 1000. The same letter in another size,
  or at another quarter of a pixel, counts again. When they do not fit, `Vole.show` raises, and the old pictures stay. Letters that no longer show make room by themselves.
- A fault in the driver, or a wrong address in your own Vulkan calls, can end the whole BEAM. Give Vole a BEAM of its own when your program has important state.
- Vole ran on one NVIDIA card only. A card of another maker, a card that really has one queue and a PC with two cards are not tested.
- Windows sometimes gives no image back for 0.1 to 0.4 seconds, most often in the first second of a window. No new frame comes in that time. The cause is not known.

## Tests

`mix test` in a clone of this repository runs the tests that need no window. What a PC lacks is skipped. These variables turn on more:

- `VOLE_SCREEN=0,0,1920,1080`: the place of a screen, for the tests that open windows.
- `VOLE_LAYER=1`: the validation layer of the Vulkan SDK, for the window tests.
- `VOLE_SPIRV_VAL`: the path of `spirv-val.exe`, when it is not on the PATH.
- `VOLE_OUT`: a folder for the files that tests write.
- `VOLE_WITHOUT=second_queue`: the demo and the window tests then run as on a smaller card. It takes names of optional extensions too, with commas.

## Licenses

Vole has the MIT license, see `LICENSE`. The files in `registry/` are from the Khronos Group and keep their own headers: the Vulkan files are "Apache-2.0 OR MIT", and `spirv.json` is MIT, see `registry/LICENSE`.
`gen/gen.exs` makes the tables of `Vole.Vk` from them.
