# A first window in five minutes

You make a small program that opens a window, draws in it and hears the person. You need Elixir 1.20 or newer, on Windows or on Linux with Wayland. You need to know nothing about graphics.

## The project

Make a project, and go into its folder:

```
mix new hello --sup
cd hello
```

Open `mix.exs` and put this line into the list of `deps`:

```elixir
{:vole, github: "moush17/vole"}
```

It builds a small native part, so it needs a C++ compiler: on Windows "Desktop development with C++" of the Visual Studio Build Tools, and on Linux `g++`.

Then call `mix deps.get`, and after it `mix compile`.

## The window

Save this as `window.exs` in the folder `hello`:

```elixir
# window.exs
{:ok, _} = Vole.open(supervisor: Hello.Supervisor, title: "Hello", size: {640, 360}, scale: true)

:ok = Vole.show([
  {:rect, 0, 0, 640, 360, fill: "f1ece0"},
  {:circle, 540, 100, 50, fill: "e67e22"},
  {:text, 60, 110, 32, "2b2118", "Hello from Elixir", font: :bold},
  {:text, 60, 150, 18, "2b2118", "Press Escape to close this window.", []}
])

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

Run it with `mix run window.exs`. A window with a text and an orange circle opens. When it does not, the error says what is missing and what to do.

- `Vole.open/1` starts the window under a supervisor. `mix new --sup` made `Hello.Supervisor`, and it runs already when the script starts.
- `Vole.show/2` takes the whole picture as a list of items. The first item is at the bottom, and the last one is on top.
- `scale: true` gives the window the right size on each screen, see [below](#the-size-on-each-screen).
- Places are in units from the top left. On a screen with a scale of 100 % a unit is one pixel, and with 150 % it is one and a half. `{:rect, 0, 0, 640, 360, ...}` is left, top, width and height. For a text, the second number is the line that the letters stand on.
- A color is `"rrggbb"` or `"#rrggbb"`, as on a web page.
- The picture stays until this process shows another one or ends. While nothing changes, Vole draws nothing.
- What the person does comes as a message `{:vole, event}`. `Vole.Event` has all of them. Take each message out of the mailbox, also those that you do not need.

## A button

Now the picture follows the state of the program. This one counts how often you click a button. Save it as `clicks.exs`, and run it with `mix run clicks.exs`:

```elixir
# clicks.exs
defmodule Hello.Clicks do
  @button {60, 200, 160, 48}

  def run do
    {:ok, _} = Vole.open(supervisor: Hello.Supervisor, title: "Clicks", size: {640, 360}, scale: true)
    loop(nil, %{size: {640, 360}, clicks: 0, over: false, at: Vole.now()})
  end

  # Shows the picture when the state is a new one, and waits for the next event.
  defp loop(old, state) do
    if state != old, do: :ok = Vole.show(picture(state))
    receive do {:vole, event} -> with %{} = new <- event(event, state), do: loop(state, new) end
  end

  # What an event does to the state. An answer that is no state ends the loop.
  defp event({:size, w, h}, state) when w > 0, do: %{state | size: {w, h}}
  defp event({:mouse, :move, x, y}, state), do: %{state | over: inside?(x, y)}
  defp event({:mouse, :down, :left, x, y}, state), do: if(inside?(x, y), do: %{state | clicks: state.clicks + 1, at: Vole.now()}, else: state)
  defp event({:key, :down, :escape}, _), do: Vole.close()
  defp event(:close, _), do: Vole.close()
  defp event(:lost, _), do: :lost
  defp event(_, state), do: state

  defp inside?(x, y) do
    {left, top, w, h} = @button
    x >= left and x < left + w and y >= top and y < top + h
  end

  defp picture(%{size: {w, h}} = state) do
    {left, top, width, height} = @button
    [
      {:rect, 0, 0, w, h, fill: "f1ece0"},
      {:move, {0, -30}, state.at, 200, [{:text, 60, 150, 72, "0a5a61", "#{state.clicks}", font: :bold}]},
      {:rect, left, top, width, height, fill: if(state.over, do: "0e7a83", else: "0a5a61"), radius: 8, shadow: [{{0, 2}, 4, "00000050"}]},
      {:text, left + 34, top + 31, 20, "ffffff", "Click me", []}
    ]
  end
end

Hello.Clicks.run()
```

- `picture/1` makes the whole picture from the state each time. Vole finds out what is new, so you change no single item.
- The window can get another size. `{:size, w, h}` says so in units, and the background fills the new size.
- `:move` lets the number fall into its place in 200 milliseconds after each click. The graphics card does that, and no Elixir code runs for it.
- The places of the mouse are in units too, so `inside?/2` compares them with the numbers of the picture.

## The size on each screen

A person can tell the system to show all things larger, at 125 %, 150 % or 200 %. With `scale: true` your window follows. At 150 %, the window of 640 x 360 units has 960 x 540 pixels, and the text is as sharp as at 100 %. When the person moves the window to another screen, Vole makes the picture again, and your program does nothing.

Without `scale: true`, each number is a pixel of the screen, and the same window looks smaller at 150 %. Take real pixels for these programs:

- A game, or pixel art, where each pixel counts.
- An image that must show pixel by pixel. In units it grows with its item, and at 150 % it is a little soft.
- Shaders and passes of your own with `Vole.Card`, which always count in real pixels.

Such a program finds the scale in `Vole.screens/0` and in the event `{:scale, 1.5}`, and multiplies its numbers when it wants to.

A thin line needs care. A line of one unit covers 1.25 pixels at 125 %, so its edges are soft. The event `{:factor, k}` says how many pixels a unit has, right after the first `{:size, w, h}` and at each change. Keep `k` in the state, and draw the line on whole pixels: `{:rect, x, round(y * k) / k, w, round(k) / k, fill: color}`. It has one pixel at 125 % and two at 150 %.

## In your application

A script is good for a try. In an application, a process of the supervisor has the window:

```elixir
# lib/hello/window.ex
defmodule Hello.Window do
  use GenServer

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(_), do: {:ok, nil, {:continue, :open}}
  # Vole.open starts Vole under the same supervisor. That one waits until init is over, so the call is here.
  @impl true
  def handle_continue(:open, state) do
    {:ok, _} = Vole.open(supervisor: Hello.Supervisor, title: "Hello", size: {640, 360}, scale: true)
    {:noreply, state}
  end

  @impl true
  def handle_info({:vole, {:size, w, h}}, state) when w > 0 do
    :ok = Vole.show([{:rect, 0, 0, w, h, fill: "f1ece0"}, {:text, 60, 110, 32, "2b2118", "Hello from an application", font: :bold}])
    {:noreply, state}
  end

  # The person closed the window, or Vole ended for good. So the program ends.
  def handle_info({:vole, event}, state) when event in [:close, :lost], do: (System.stop(); {:noreply, state})
  def handle_info({:vole, _}, state), do: {:noreply, state}
end
```

In `lib/hello/application.ex`, write `children = [Hello.Window]`, and start the program with `mix run --no-halt`.

## Next

`Vole.Items` has all that you can draw, `Vole` has more windows, menus and the clipboard. For a form that also works with the keyboard and with a screen reader, read [the next guide](form-and-screen-reader.md).
