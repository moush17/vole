# Vole

Vole opens Vulkan 1.4 windows for Elixir programs, on Windows and on Linux with Wayland. Any process can show a picture in a window, and Vole draws all of them on the graphics card.
Without a window, it draws the same pictures into memory.

![The demo: a sheet of paper with a title, two lines of text, a thin line and a wave](demo/demo.png)

- A picture is a list of items: shapes, text, lines, waves. A process sends it once, and Vole keeps it until the process sends another one or ends.
- When nothing moves, no frame is drawn.
- When the driver loses the card, or when Vole crashes, Vole starts again and shows the same pictures.
- A program can also draw its own frames, with each Vulkan call as an Elixir function.

## What Vole is not

Vole draws, and it says what the person does. It has no set of controls as Qt or a browser has: `Vole.Field`, a place to write text, is the only one.
Your program draws its buttons, lists, menus and bars to scroll from items, and says what a click does.
For a start, [one file with these controls](guides/controls.md) is there to copy into your program.

| You want | Take |
|---|---|
| A program of forms, tables and menus that looks like the others on the desktop | A toolkit such as Qt, or the `wx` that comes with Erlang |
| Something that people open with no install, or on a phone | A page in a browser, for example with Phoenix LiveView |
| A window on macOS or X11 | Another library. The windows of Vole are for Windows and for Linux with Wayland |
| A large game with models, sound and physics | A game engine |

Vole is for a program in Elixir that needs a picture of its own: a chart, a dashboard, a tool with a few fields, a small game, or pictures on a server.

This is where it ran:

- Windows 11, with one NVIDIA card.
- Linux with Mesa's software driver only. The windows ran in the compositors river and Weston. No real graphics card on Linux, no GNOME and no KDE is tested.
- No person with a screen reader has tried it, and no real gamepad.

## What a PC needs

- Windows or Linux, 64-bit. The tests on Windows ran on Windows 11 only. Linux has a part of its own, see [Linux](#linux).
- Elixir 1.20 or newer, and a 64-bit Erlang/OTP. The tests ran with Elixir 1.20.4 and OTP 29.
- A C++ compiler, because Vole is not on Hex yet, but no Vulkan SDK. The package for Hex brings a built native part for Windows on x64 and for Linux with glibc on x64 or arm64. Nobody has loaded the one for arm64 yet. See [The native part](#the-native-part).
- A graphics card with a driver for Vulkan 1.4. `Vole.open` checks the rest, and its error names each card and what it lacks:
  - `VK_KHR_swapchain`, and graphics in the first queue family.
  - From Vulkan 1.0: `shaderSampledImageArrayDynamicIndexing`, `shaderStorageImageArrayDynamicIndexing`, `shaderStorageImageExtendedFormats`.
  - From Vulkan 1.2: `bufferDeviceAddress`, `scalarBlockLayout`, `runtimeDescriptorArray`, `hostQueryReset`, `shaderSampledImageArrayNonUniformIndexing`, `shaderStorageImageArrayNonUniformIndexing`,
    `descriptorBindingPartiallyBound`, `descriptorBindingSampledImageUpdateAfterBind`, `descriptorBindingStorageImageUpdateAfterBind`, `descriptorBindingUpdateUnusedWhilePending`.
  - From Vulkan 1.3 and 1.4: `synchronization2`, `dynamicRendering`, `maintenance5`, `pushDescriptor`.

Vole uses these parts when the card has them:

| Optional part | Without it |
|---|---|
| A second queue in the first family | Uploads and frames take turns. Your program does nothing for this |
| `VK_KHR_present_mode_fifo_latest_ready` | Nothing changes when the card has the mode MAILBOX. Without both, Windows can drop frames in groups, and a frame can come about 30 ms late |
| `VK_KHR_present_id2`, `VK_KHR_calibrated_timestamps`, `VK_EXT_present_timing` | Only a program that uses `Vole.Screen` directly loses something: the times at which frames came on the screen |

### The native part

Vole has a small native part in C++. A dependency from GitHub builds it with a C++ compiler. With the package from Hex, which is not there yet, `mix compile` downloads a built one, checks its SHA-256 against the list in the package, and keeps it in the cache folder of the user.

- `VOLE_DOORS` can name another place for the download: a folder, as a whole path, or an address of your own. So a computer with no internet can compile Vole too.
- `VOLE_BUILD_DOOR=1 mix deps.compile vole --force` builds it from source with a C++ compiler. In PowerShell, call `$env:VOLE_BUILD_DOOR = "1"` first.
- A system with no built part, such as Alpine Linux, always builds from source.
- With `MIX_TARGET`, as for Nerves, Vole builds no native part, and `VOLE_DOOR` names the file of one, without its `.so`.

To build from source, Linux needs a compiler with C++20 as `c++` on the PATH, such as g++. Windows needs Visual C++ with a Windows SDK: install the
[Visual Studio Build Tools](https://visualstudio.microsoft.com/downloads/) with "Desktop development with C++", which has both.

## Linux

- The Vulkan loader, `libvulkan.so.1`, in a place where the system finds it.
- A driver for Vulkan 1.4. Mesa has it from version 25.0 on, and its software driver works too, so no graphics card is needed. On Debian and Ubuntu, `libvulkan1` and `mesa-vulkan-drivers` are the packages for the loader and the driver.
- A font of the system: Vole takes the first `sans-serif` font of `fonts.conf`. With no font there, give `Vole.open` your own files: `fonts: %{reg: "DejaVuSans.ttf", bold: "DejaVuSans-Bold.ttf"}`.
- For a window, a Wayland compositor with `xdg_wm_base`, and the libraries `libwayland-client.so.0` and `libxkbcommon.so.0`. There is no window for X11.

The window uses these parts when the compositor has them:

| Optional part | Without it |
|---|---|
| `wl_seat` in version 5 or newer | No keys and no mouse |
| `zxdg_decoration_manager_v1` | Vole draws the title bar, see `Vole.set/2`. This is so on GNOME |
| `wp_viewporter` | The scale is 1, and the window can have the old size for one frame after a new one. A strict compositor can end the connection for that when the window fills the screen. The title bar that Vole draws has no edges around the window, so they do not change its size |
| `wp_fractional_scale_manager_v1` | The scale is 1, and the compositor stretches the window |
| `wp_cursor_shape_manager_v1` | The pointer keeps the look that it had before it came over the window, and `Vole.mouse/1` does not hide it |
| `zwp_relative_pointer_manager_v1` and `zwp_pointer_constraints_v1` | `Vole.mouse/1` always gets the answer `:unlocked` |

The events are the same as on Windows. A program has no say in the place of its window, so `at:` and `focus:` count for nothing. When the compositor ends, the listeners get
`{:vole, :lost}`, the log has the reason, and Vole ends without a new start.

On Linux, Vole ran with Mesa's software driver only: in a virtual machine with NixOS 26.11 and the compositor river, and on Ubuntu 24.04 with the compositor Weston 13 and no screen. A real graphics card and other compositors are not tested.

## A first program

Make a project with `mix new hello`, and go into its folder with `cd hello`. Add Vole to `deps` in `mix.exs`:

```elixir
{:vole, github: "moush17/vole"}
```

Vole is not on Hex yet. From GitHub, `mix compile` builds the native part, so it needs a C++ compiler: on Windows "Desktop development with C++" of the Visual Studio Build Tools, and on Linux `g++`.

Then get and compile it:

```
mix deps.get
mix compile
```

Save this as `window.exs` in the same folder. On a Linux with no fonts, add `fonts:` to `Vole.open`, as in [Linux](#linux):

```elixir
defmodule Hello.Window do
  def run do
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Hello.Supervisor)
    {:ok, _} = Vole.open(supervisor: Hello.Supervisor, title: "Hello", size: {640, 360}, scale: true)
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
      {:rect, 0, 0, w, h, fill: "e8dbc1"},
      {:rect, 30, 30, w - 60, h - 60, fill: "f1ece0", radius: 4, shadow: [{{0, 3}, 3, "422c0e29"}, {{0, 1}, 0.5, "422c0e4d"}]},
      {:text, 60, 95, 32, "2b2118", "Hello from Elixir", [font: :bold]},
      {:text, 60, 135, 18, "2b2118", "Press Escape to close the window.", []},
      {:wave, 60, 190, w - 120, "0a5a61", []}
    ]
  end
end

Hello.Window.run()
```

Run it with `mix run window.exs`. A window with a sheet of paper opens. It has a title, a line of text and a wave that moves. Escape or the X of the window ends the program.

With `scale: true`, the program counts in units, and the window has the right size also on a screen that shows all things at 150 %. Without it, all numbers are real pixels, which is better for a game. The docs of `Vole.open/1` say more.

In an application, give `Vole.open` the supervisor of the application. These guides go on from here:

- [A first window in five minutes](guides/first-window.md), with a button and a window in an application
- [Charts and pictures on a server with no screen](guides/pictures-on-a-server.md)
- [A form for the mouse, the keyboard and a screen reader](guides/form-and-screen-reader.md)
- [Ready controls to copy](guides/controls.md): a button, a box to check, a list, a bar to scroll and a menu bar
- [A shader of your own](guides/shader.md)
- [Test your program](guides/test-your-program.md), with no window and in CI

The demo in the picture shows one window with three processes. To run it, clone this repository and use `mix run demo/run.exs`.

## More windows

`Vole.open` opens the window `:main`, and `Vole.window(name, opts)` opens each further one. The name is any term, and the process that opened the window owns it:

```elixir
{:ok, :settings, _} = Vole.window(:settings, title: "Settings", size: {480, 360}, parent: :main, scale: true)
:ok = Vole.show([{:rect, 0, 0, 480, 360, fill: "f1ece0"}], window: :settings)
receive do {:vole, :settings, :close} -> Vole.close(:settings) end
```

With `popup: :main` in place of `parent:`, the window is a menu that closes when the person presses outside of it. The docs of `Vole.window/2` have an example of a menu and all options.

`Vole.set` changes an open window, also `:main`. Its docs have all options, such as the limits of the size, fullscreen, a window with no frame, the pointer over it (`cursor:`), its icon (`icon:`) and a window that is see-through where nothing is drawn (`clear: true`):

```elixir
{:ok, _} = Vole.set(:main, title: "Letter 2", min: {400, 300}, state: :maximized)
```

On Linux, some compositors give a window no title bar, such as that of GNOME. Vole then draws a plain one with the title and the buttons, and the program has nothing to do for it. It was tested with Weston, and not on GNOME.

A window with `frame: false` can draw its own title bar. After a press there, `Vole.grab(:main, :move)` gives the window to the pointer, and `:left`, `:top_left` and the other sides change its size.
`Vole.screens()` has the screens of the person with their size and scale, and `Vole.theme()` is `:light` or `:dark`. On Linux it is `:unknown` when the person has no wish, or when the desktop does not say it.

`Vole.open(color: :p3)` shows the colors of Display P3, and `color: :hdr` also light that is brighter than white, such as `{:linear, 4, 4, 4, 1}`. `open` raises when the screen has no format for that. The docs of `Vole.open/1` say what it costs.

## Pictures without a window

With `window: false`, Vole opens no window, and `Vole.read` gives the picture as pixels.

```elixir
{:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Hello.Supervisor)
{:ok, _} = Vole.open(supervisor: Hello.Supervisor, window: false, size: {640, 360}, fonts: %{reg: "DejaVuSans.ttf"})
:ok = Vole.show([{:rect, 0, 0, 640, 360, fill: "f1ece0"}, {:text, 60, 95, 32, "2b2118", "Hello from Elixir", []}])
{w, _h, pixels} = Vole.read()
Vole.Png.write("hello.png", w, pixels)
```

`mix run demo/picture.exs demo.png test/fonts/DejaVuSans.ttf` does the same with the demo. The card does not need `VK_KHR_swapchain`, and no frame is drawn between two calls of `Vole.read`.
A program that has its own image on the card can draw into it with `Vole.Screen.target/3`.

On Linux with Mesa's software driver, the demo is the same picture as on Windows, with at most 2 of 255 between them in each color.

`Vole.picture(items, {w, h})` draws items into a picture of its own and returns the bytes, with or without a window. What `Vole.show` put there does not change.
The bytes have the order that the shared memory of Wayland needs, so a program can put them on a surface of its own. `clear: "ffffff"` gives the color where no item is, and `format: :rgba8` gives red first. `Vole.png(items, {w, h}, "card.png")` writes the picture as a PNG.

`Vole.pdf([{items, {595, 842}}], "page.pdf")` writes pages of items as a PDF with paths and text, so they are sharp at each size, and programs can search and copy the text. The file has the part of each font that it needs, and each emoji in color one time. It needs no card, but for images.

`Vole.Path` makes new shapes of paths: `union/2`, `intersection/2`, `difference/2`, `xor/2`, `simplify/1`, the outline of a line with `stroke/2`, of a text with `Vole.Text.path/1`, and the place, the direction and a part at a length with `length/1`, `at/2` and `part/3`.

`Vole.svg(items, {640, 360}, "chart.svg")` writes the same items as an SVG, for a browser or a page of HTML. The letters are paths, so no font is needed there, and each row is there as text too, for search and for a reader of the screen.
It has blur and shadows, which a PDF does not have. Its docs say which items raise.

`mix run demo/report.exs .` makes a chart on a computer with no screen, and writes it as a PNG, a PDF and an SVG from the same items.

With `format: :rgba16f`, each pixel has four floats of 16 bits in place of four bytes. Take it when 256 steps are not enough: for colors outside of sRGB, such as those of Display P3, or for a program that goes on to calculate with the picture.

`Vole.open(window: false, log: 100)` writes down how long the card needed for each picture, and `List.last(Vole.log()).card` has the microseconds of the last one. The same log is there for the frames of a window.

## Items

Places and sizes are in real pixels from the top left of the window, or in units with `scale: true`. A color is `"rrggbb"` or `"rrggbbaa"`, also with a `#` before it, or it names its space, such as `{:p3, 1, 0.3, 0, 1}`. The last item is on top, and a list inside of the list is allowed.

| Item | Options and their defaults |
|---|---|
| `{:rect, 20, 20, 300, 80, fill: "f1ece0", radius: 12, shadow: [{{0, 3}, 3, "422c0e29"}]}`: left, top, width, height | `radius: 0`, `shadow: []`. A shadow is `{{x, y}, blur, color}` |
| `{:circle, 60, 60, 24, fill: "2b2118"}`: the middle and the radius | `shadow: []` |
| `{:ellipse, 60, 60, 40, 20, stroke: {3, "2b2118"}}`: the middle and two radii | |
| `{:path, heart, fill: "c0392b"}`, where `heart` is a `Vole.Path`, or a list of steps for a path that is new in each picture | `rule: :nonzero` |
| `{:triangles, [{{0, 0}, "ff0000"}, {{90, 0}, "00ff00"}, {{0, 90}, "0000ff"}], []}`: three points for each triangle, each with its color | |
| `{:image, x, y, w, h, photo, opts}`: an image of `Vole.Card.image/2`, such as `Vole.Card.image({:file, "photo.jpg"}, mipmaps: true)` | `alpha: 1`, `part:`, `slice: {24, 24, 24, 24}` for a frame whose corners keep their size, `filter: :linear`, and the place as for a shape |
| `{:text, x, y, size, color, string, opts}`, where `y` is the line that the letters stand on, and `size` is at most 1000 | `font: :reg`. `:reg` and `:bold` are Segoe UI on Windows and the `sans-serif` font of the system on Linux, and `fonts:` of `Vole.open` replaces them. Emoji in the string are in color |
| `{:layout, x, y, layout, color, opts}`, a text of `Vole.Text.layout/2` with rows, spans of colors and lines | `rows: 0..9` for a part of the rows |
| `{:line, {x, y}, {x, y}, width, color}` | |
| `{:wave, x, y, w, color, opts}`, where `y` is its middle | `height: 6`, `length: 26`, `width: 2.4` |
| `{:group, [at: {40, 40}, turn: 0.1], items}`: the items move, turn and grow as one | `scale: 1`, `around: {0, 0}`, `matrix:`, `clip: {:rect, 0, 0, 200, 100, radius: 12}` (or `{:path, heart, []}`), `opacity: 1`, `mask: items`, `filter: [blur: 4]` (also `:shadow`, `:colors` and `:shader` for a fragment shader of your own), `behind: {:blur, 12}` for frosted glass, `blend: :over` (or `:add`, `:screen`, and 25 that read what is below, such as `:multiply`, `:difference`, `:color` and `:src`). A `matrix:` with 16 numbers turns the group away from the eye |
| `{:many, {:circle, 0, 0, 3, fill: "ffffff"}, places, opts}`: one shape, image or `:text` at many places, a list of `{x, y}`, `{x, y, turn, scale}` or `{x, y, turn, scale, part, color}`, bytes, or a buffer of the card | `scale:`, `own:` |
| `{:move, {dx, dy}, Vole.now(), ms, items}`: the items start `dx, dy` away and go to their place in `ms` milliseconds. With `{dx, dy, turn}` each item also starts turned by `turn` radians | |

The first four take `fill:` and `stroke:`, and the first five take `at: {0, 0}`, `turn: 0`, `scale: 1` and `around: {0, 0}`. The docs of `Vole.Items` say more.

A fill, a stroke, a line and a text can have a gradient in place of a color: `{:gradient, {:line, {0, 0}, {0, 200}}, [{0, "2f80ed"}, {1, "f1c40f"}], []}`. The other forms are `{:circle, {x, y}, radius}`, `{:circles, {x, y}, radius, {x, y}, radius}` from one circle to another and `{:sweep, {x, y}, angle}`, and the options are `extend: :pad` (or `:repeat`, `:mirror`), `mix: :linear`, `at:`, `turn:`, `scale:`, `around:` and `matrix:`.

### A small chart

A chart needs no more than these items. A list inside of the list is allowed, so `for` can stand between the others:

![The chart: a blue line with a round mark at each of its eight values, over an area that fades out](demo/chart.png)

```elixir
values = [12, 30, 22, 48, 41, 60, 75, 58]
points = for {v, i} <- Enum.with_index(values), do: {60 + i * 70, 260 - v * 2.5}
line = Vole.Path.points(points)
area = Vole.Path.points(points ++ [{550, 260}, {60, 260}])
sky = {:gradient, {:line, {0, 60}, {0, 260}}, [{0, "2f80edaa"}, {1, "2f80ed00"}], []}

chart = [
  {:rect, 0, 0, 640, 320, fill: "ffffff"},
  for(y <- 60..260//50, do: {:line, {60, y}, {550, y}, 1, "e0e0e0"}),
  {:path, area, fill: sky},
  {:path, line, stroke: {3, "2f80ed", join: :round, cap: :round}},
  {:many, {:circle, 0, 0, 5, fill: "ffffff", stroke: {2, "2f80ed"}}, points, []},
  for({{x, _}, i} <- Enum.with_index(points), do: {:text, x - 8, 285, 13, "707070", "Q#{i + 1}", []}),
  {:text, 60, 36, 18, "202020", "Sales", font: :bold}
]
Vole.show(chart)
```

For new values, make the list again and show it. Vole keeps the paths that did not change.

### Many things that move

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

### How large a picture can be

A picture that is over one of these raises in the process that shows it, and the old one stays:

| What | At most |
|---|---|
| Items. A letter, a triangle and each of its outer edges count as one, and so does each place of a `:many` | 1,048,576 |
| Each number of an item | 1,048,576 |
| Draws. Items beside each other that Vole draws in the same way are one draw | 16,384 |
| The size of a letter | 1,000 |
| Letters of at most 40 pixels in all pictures that show | about 20,000 different ones of size 18, see [Limits](#limits) |
| Stops of a gradient | 256 |
| Paths that are a list of steps | 1,024, with 1,048,576 curves together and about 32 times the pixels of the picture |
| Clips inside of each other | 4 |
| Groups inside of each other | 64 |
| Groups that need an image of their own (a layer), such as those with a `mask:`, a `filter:` or a `matrix:` of 16 numbers | 1,024. The docs say which ones count more than one time |
| Memory of the layers | 256 MB, and two times that for a picture with `format: :rgba16f` and for a window with `color:` |
| Reach of the filters of a group and of those around it | 768 pixels, which is a blur of 256 |
| Values of a shader in `filter:` | 64 |
| The time of a `:move` | 15 minutes |

A path with too many curves above each other raises too, because the card would need too long for it. The docs of `Vole.Items` have the details.

## Events

The process that calls `Vole.open` or `Vole.subscribe` gets each event as `{:vole, event}`, and the owner of another window gets `{:vole, name, event}`. These are the usual ones, and `Vole.Event` has all:

- `{:size, w, h}`, `{:state, :maximized}`, `{:focus, true}`, `:close`
- `{:scale, 1.5}`: the window came to a screen with another scale. With `scale: true` it is `{:factor, 1.5}`, also right after the first size: a unit has 1.5 pixels, and Vole made the picture again
- `{:key, :down, "A"}`, `{:key, :repeat, :left}`, `{:key, :up, {:f, 5}}`, `{:char, "é"}`
- `{:key_at, :down, "W"}`: the same key by its place on a US keyboard, for W, A, S and D on each keyboard (`Vole.Event`)
- `{:beat, at, step}`: the next refresh of the screen, one time for each call of `Vole.beat/1`. A game makes one picture for each of them
- `{:typing, %{insert: "", draft: "にほ", ...}}`: an input method (IME) for Japanese, Chinese, Korean and others, after `Vole.typing/2`
- `{:drop, :over, x, y, [:files]}`, `{:drop, :files, x, y, ["/home/a/notes.txt"]}`, `{:drop, :leave}`: a person drags something onto the window, with `Vole.accept/2`
- `{:mouse, :move, x, y}`, `{:mouse, :down, :left, x, y}`, `{:wheel, :up_down, 1.0}`
- `:screens`, `{:theme, :dark}`: a screen or the theme changed. Only `:main` hears it
- `{:access, :on}`, `{:access, :press, :save}`: a screen reader is there, and it wants something from the window, with `Vole.access/2`

## Text fields

`Vole.Field` is a place to write text: a search box, a form, or an editor of 100,000 lines. It has the keys, the mouse, the clipboard, the undo and the input method, and it writes in both directions.
It is a value that the program keeps, and it draws items like all others:

```elixir
field = Vole.Field.new(id: :page, text: "Hello", lines: true, focus: true)
box = {20, 50, 760, 500}

receive do
  {:vole, event} ->
    {field, todo} = Vole.Field.event(field, event, box)
    Vole.Field.run(todo)
    Vole.show(Vole.Field.items(field, box, theme: Vole.theme()))
end
```

The docs of the module have a whole form with two fields and a button in under 40 lines. `mix run demo/editor.exs` starts an editor with a list of files, the numbers of the lines, a menu, a window to find a word or a line, and the colors of the system.
`mix run demo/editor.exs <folder>` opens the files of that folder, and Ctrl+S writes to them.

## Screen readers

A screen reader cannot see a picture. `Vole.access` gives it the same window as a tree of names, roles and places:

```elixir
Vole.access(:main, {:window, :root, "notes.txt", [], [
  {:button, :save, "Save", [box: {700, 8, 80, 28}]},
  {:text_field, :page, "Text", [box: {20, 50, 760, 500}, focus: true, lines: true, text: "Hello", selection: {5, 5}]}
]})
receive do {:vole, {:access, :press, :save}} -> :save end
```

A program gives the whole tree after each change, and Vole finds what is new. Without a reader the call costs almost nothing. `Vole.say(:main, "Saved")` lets the reader say one sentence. The docs of `Vole.access/2` have all roles, options and events.
`Vole.Field.access/3` makes the node of a text field, with its text and its caret.

On Linux the readers get the tree over AT-SPI, which Vole speaks in plain Elixir. It opens a connection to them only while the desktop says that a reader is there.
The tests use libatspi 2.52, the library that such readers use, with its own registry on a private bus: it walks the tree, reads the text, presses buttons and hears the changes. No test with a whole reader, such as Orca, and a person was made yet.
Wayland does not tell a program where its window is, so a reader gets places in the window, and none on the screen.

On Windows the readers get the tree over UI Automation. The tests ask a window on Windows 11 as a reader does, with the two libraries that Windows has for it (.NET and COM): they walk the tree, read the text, press buttons and hear the changes.
No person with a real reader, such as Narrator or NVDA, has tried it yet.
A press of a reader can bring the window to the front there. Some other programs also listen to UI Automation all the time. While one does, Vole acts as if a reader is there: `{:access, :on}` comes, and no `{:access, :off}`.

A program can check its trees on each system with `always: true`.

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

## A program that draws by itself

There are two ways, and a program can use both:

| Take | When |
|---|---|
| `Vole.Card` | You want to draw or compute with your own shaders. A frame is a list of passes, and Vole does the memory, the order and the waiting. After a lost card, all of it comes back. The docs of the module are a guide that needs no Vulkan |
| `Vole.Vk` | You know Vulkan, and you need a part that `Vole.Card` does not have: mesh shaders, rays, images with layers or three dimensions, indirect draws. You write each call and each barrier, and after a lost card you make all objects again |

With `Vole.Vk`, `Vole.card/2` makes buffers, images and pipelines on the card. `Vole.scene/2` takes a function that returns Vulkan calls, and these run in each frame, below the pictures.
`Vole.mouse/1` gives the mouse to the window, as a game needs it. `Vole.Vk` has the Vulkan calls, and `Vole.Shader` makes the shaders for both ways.
The docs of the module `Vole` have an example: start `iex -S mix` and type `h Vole`.

## A game

`mix run demo/game.exs` is a small game in one file: a submarine in a sea of 200 x 200 tiles, with 50,000 fish that the card moves, lights, a menu that blurs what is behind it, and gamepads.
This is the frame of such a program, with a map and one figure:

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

## Shaders in Elixir

```elixir
defmodule Glow do
  use Vole.Shader
  defgpustruct Push, size: vec2

  defshader :fragment, paint(p :: push(Push)) do
    at = (frag_coord().xy * 2 - p.size) / min(p.size.x, p.size.y)
    vec4(vec3(1.0, 0.6, 0.2) * exp(-length(at) * 3), 1)
  end
end
```

`Glow.paint().code` is the SPIR-V, made when the module compiles. A mistake is a compile error with its line. All stages work: vertex, fragment, compute, mesh, task and rays.
A test runs the same code in Elixir with `Vole.Shader.run/4`, and `Vole.Shader.reload/1` takes a changed file into a program that runs.
The docs of `Vole.Shader` are a guide for people who never wrote a shader, with a table for GLSL and WGSL. A pass of `Vole.Card` takes `Glow.paint()` as it is.

## Vole beside Skia

Skia is the renderer of Chrome and Android, in C++. Both drew the same six moving scenes on one card. In ms for each frame, the middle and 99 of 100. The lower number is better:

| 1920 x 1080 | Vole, program (of it `Vole.show`) | Skia, program | Vole, card | Skia, card |
|---|---|---|---|---|
| 10,000 paths of 16 curves, 100 different ones | 2.56, 3.59 (1.40) | 9.19, 9.64 | 0.87, 0.92 | 1.59, 1.95 |
| the same picture, each of the 100 drawn into an image first | 2.47, 3.73 (1.28) | 0.25, 0.35 | 1.16, 1.17 | 0.22, 0.22 |
| 5,000 letters, each on its own way | 1.39, 2.12 (0.84) | 0.32, 0.38 | 0.16, 0.17 | 0.02, 0.03 |
| 200 cards with a soft shadow | 0.80, 1.61 (0.78) | 0.74, 0.88 | 0.07, 0.08 | 0.07, 0.07 |
| 20,000 images that turn | 3.24, 5.64 (1.02) | 0.73, 0.88 | 0.43, 0.43 | 0.16, 0.16 |
| a page of 4,500 words that scrolls | 1.19, 1.76 (1.19) | 0.12, 0.22 | 0.06, 0.06 | 0.03, 0.04 |

The time of the program for Vole has the new places, made in Elixir. For Skia it has only the work of Skia: a C++ program also needs time for the places, and nobody measured that. So compare the number in brackets too.

Vole is faster with paths that stay paths. It is slower here:

- Paths as images: a program that can draw its shapes into an image first gets the same picture from Skia with a tenth of the program time and a fifth of the card time. In Vole this way brings nothing.
- Letters: Vole needs 4 times the program time and about 8 times the card time, because letters at many places are paths in Vole and small ready pictures in Skia.
- Shadows: the card is equal, and the middle of the program nearly so, but 1 frame of 100 takes Vole 1.6 ms or more, and Skia 0.9.
- Images: Vole needs 4 times the program time, most of it for the places in Elixir, and 2.7 times the card time. 1 frame of 100 takes 5.6 ms or more, which is too long for 360 frames per second.
- The page: Vole needs 10 times the program time and 2 times the card time.
- With no card, for a report as a file on a server: the 100th picture of a server takes Vole 486 ms as a PNG and Skia 327, and 393 ms as a PDF and Skia 146. A new program with one picture needs 2.1 s for the PNG and Skia 0.7, and 1.6 s for the PDF and Skia 0.5. Vole also needs 5 to 7 times the memory.

Measured on 2026-12-26 on Windows 11 with an NVIDIA GeForce RTX 3090 Ti (driver 621.01) and 4 threads of a desktop processor. Vole of this tree with Elixir 1.20.4 and OTP 29. Skia 144 from skia-python 144.1, with Ganesh on OpenGL 4.6 and the faster of two kinds of antialiasing for each scene.
500 frames, 3 runs in turn, and the card had 2040 to 2070 MHz on both sides. The two pictures of each scene were compared: the same things at the same places, with small differences at the edges, and some letters of the page stand one pixel apart.
Not measured: a window, Skia on Vulkan or with Graphite, a card of another maker, and Linux with a card. The programs and all numbers are in [bench](https://github.com/moush17/vole/blob/HEAD/bench/README.md).

## Limits

- This is version 0.1. Names and options can still change before 1.0.
- Vole comes back after a lost card or a crash of its own, but not for ever: at the fourth lost card in 10 minutes it sends `:lost` and ends.
- A window opens on Windows and on Linux with Wayland. On other systems Vole compiles, and `Vole.open` raises.
- At most 64 windows for each BEAM. One process draws for all of them, so a crash of it or a lost card reaches each window.
- `Vole.Field` is the only control. The program draws its buttons and lists itself. The field has no menu on the right button and no paste with the middle button. Nothing can be dragged out of a window.
- Emoji are in color when their font has `COLR`, `CBDT` or `sbix` pictures, such as Segoe UI Emoji and Noto Color Emoji. The first picture with new emoji waits until they are drawn, about 5 ms for each and up to 1 s for a rare flag. The table `SVG ` is not read.
- Text has the letter forms and the order of its script for Latin, Greek, Cyrillic, Hebrew, Arabic, Syriac, Chinese, Japanese, Korean, Thai, Lao, Khmer, Myanmar, and nine scripts of India: Devanagari, Bengali, Gurmukhi, Gujarati,
  Odia, Tamil, Telugu, Kannada and Malayalam. The scripts of the Universal Shaping Engine have it too: real texts of Sinhala, Tibetan and Javanese were compared with HarfBuzz, and random texts of Balinese, Mongolian, N'Ko and 59 others.
  Those with no free font at hand were not compared, such as Kawi, Makasar, Nandinagari, Old Uyghur and Vithkuqi, and the head of `lib/vole/text/shape.ex` has the names. The letters of other scripts show with no shaping of their own.
- Vole draws Mongolian and Phags-pa in rows from left to right, and not in columns.
- Thai, Lao, Khmer and Myanmar have no spaces between words, and Vole has no list of their words. So a line breaks only at a space, or between two letters when a row without one is too long.
- A font must have a Unicode table (`cmap` in format 4, 6, 12 or 13). One for `fonts:` of `Vole.open` must have outlines too (`glyf`, `CFF ` or `CFF2`). A font of `Vole.Text.font/2` can have pictures only, such as the Noto Color Emoji with `CBDT`.
- The letters of all pictures that show at one time must fit into one image of 2048 x 2048 pixels. That is room for about 20,000 letters of size 18. Letters over 40 pixels, and those that turn or have a scale, are paths and
  need no room there. The same letter in another size,
  or at another quarter of a pixel, counts again. When they do not fit, `Vole.show` raises, and the old pictures stay. Letters that no longer show make room by themselves.
- Picture files are PNG, of any kind, JPEG, baseline and progressive, in gray, YCbCr and RGB, and WebP, lossy and lossless, with and without alpha. Of an animation the first picture is taken. A JPEG file with CMYK, 12 bits, lossless or arithmetic coding, or a sampling such as 3 to 2 raises. So does a file with more than 100 million pixels, and a progressive one with more than 64 scans for one part of the color.
- A PDF has no blur, no shadows and no links. The docs of `Vole.pdf/3` say which items raise.
- An image has no compressed format of the card (BC, ASTC) and is not read from KTX2. A small or large one is drawn with `:linear` or `:nearest` and with mipmaps, and not with a cubic filter.
- A gradient mixes its colors in sRGB or in linear light, and not in OKLab. A `radius:` is one number for all four corners, and other corners need a path.
- Edges and letters are always smooth, in steps of gray: no drawing without smooth edges, and no letters for the red, green and blue stripes of a screen (LCD, ClearType). `Vole.Text.path/1` gives the outlines of a text without its emoji in color and its underlines.
- A graphics debugger, such as RenderDoc, shows the names of images, passes and shaders only with `Vole.open(layer: true)`, which needs the validation layer of the Vulkan SDK. Buffers have no names there.
- A fault in the driver, or a wrong address in your own Vulkan calls, can end the whole BEAM. Give Vole a BEAM of its own when your program has important state.
- On Windows, Vole ran on one NVIDIA card only. A card of another maker, a card that really has one queue and a PC with two cards are not tested. For Linux, see [Linux](#linux).
- Windows sometimes gives no image back for 0.1 to 0.4 seconds, most often in the first second of a window. No new frame comes in that time. The cause is not known.

## Tests

`mix test` in a clone of this repository runs the tests that need no window, on Windows and on Linux. What a PC lacks is skipped.
`test/wayland_test.exs` tests the window of Linux with a made-up compositor, so it needs no screen.
`test/dbus_test.exs` tests the theme of Linux on a bus of its own, when the program `dbus-daemon` is there. No test touches the settings or the bus of your desktop.
`test/clipboard.ps1` tests the clipboard of Windows in a window station of its own, so your clipboard stays as it is. These variables turn on more:

- `VOLE_SCREEN=0,0,1920,1080`: the place of a screen, for the tests that open windows.
- `VOLE_DESKTOP=name`: for the tests with a screen reader on Windows, the name of a desktop of their own (`CreateDesktopW`) on which Elixir runs. Without it they do not run, because a reader can bring their window to the front.
- `VOLE_RESIZE`: on Linux, a program that gives the window a new size, for the test of that.
- `VOLE_LAYER=1`: the validation layer of the Vulkan SDK, for the window tests, `test/picture_test.exs` and `test/items_test.exs`.
- `VOLE_SPIRV_VAL`: the path of `spirv-val`, when it is not on the PATH.
- `VOLE_OUT`: a folder for the files that tests write.
- `VOLE_WITHOUT=second_queue`: the demo and the window tests then run as on a smaller card. It takes names of optional extensions too, with commas.

## Licenses

Vole has the MIT license, see `LICENSE`. The files in `registry/` are from the Khronos Group and keep their own headers: the Vulkan files are "Apache-2.0 OR MIT", and `spirv.json` is MIT, see `registry/LICENSE`.
`gen/gen.exs` makes the tables of `Vole.Vk` from them.
The files in `registry/wayland/` are from the Wayland project. Each one has its own copyright and license in its first lines. `gen/wayland.exs` makes `door/src/protocols.h` from them.
`registry/unicode.bin` has data of Unicode 18.0.0 with the Unicode License V3, see `registry/UNICODE-LICENSE.txt`. `tools/unicode.exs` makes it.
The tables in `lib/vole/webp/tables.ex` are from RFC 6386, copyright Google Inc., with a BSD license, see `registry/WEBP-LICENSE.txt`.
The two tables in `registry/use/` are from Microsoft with the MIT license, see `registry/use/MICROSOFT-LICENSE.txt`.
The syllables of the scripts of India, Thai, Lao, Khmer, Myanmar and the Universal Shaping Engine follow the source of HarfBuzz, which has the "Old MIT" license, and a list of Microsoft with the MIT license, see `registry/HARFBUZZ-LICENSE.txt`.
The fonts in `test/fonts/` are DejaVu Sans, two small parts of Noto Color Emoji and two of Noto Sans and Noto Serif, with their licenses beside them. Only the tests use them.
The pictures in `test/images/` are drawn by a formula and written with libjpeg, libpng and libwebp, and they have the license of this repository.
