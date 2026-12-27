# Test your program

A program with Vole can be tested with no window, no mouse and no person. What the person does comes as a message, so a test can send it. The picture is a list, and `Vole.read/1` gives its pixels. The tree for a screen reader is a value.

This guide tests a small program in three ways, from the quick one to the whole one. The tests also run on a computer with no screen and no graphics card.

## The program

Use a project with Vole, made with `mix new hello --sup` as in [the first guide](first-window.md). This is a counter with a button and a bar that grows:

```elixir
# lib/hello/counter.ex
defmodule Hello.Counter do
  use GenServer
  @button {60, 120, 160, 48}

  # `opts` go to `Vole.open/1`. A test gives `window: false`.
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts), do: {:ok, new(), {:continue, opts}}

  @impl true
  def handle_continue(opts, state) do
    {:ok, _} = Vole.open([supervisor: Hello.Supervisor, title: "Counter", size: {320, 200}] ++ Keyword.put_new(opts, :scale, true))
    {:noreply, shown(state)}
  end

  @impl true
  # A supervisor starts a process again that ends, so the whole program ends here.
  def handle_info({:vole, event}, state) when event in [:close, :lost], do: (System.stop(); {:noreply, state})
  def handle_info({:vole, event}, state), do: {:noreply, state |> event(event) |> shown()}

  defp shown(state) do
    :ok = Vole.show(picture(state))
    Vole.access(:main, tree(state))
    state
  end

  # These functions need no window and no process.
  def new, do: %{clicks: 0}

  def event(state, {:mouse, :down, :left, x, y}) do
    {left, top, w, h} = @button
    if x >= left and x < left + w and y >= top and y < top + h, do: add(state), else: state
  end

  def event(state, {:key, :down, key}) when key in [:space, :enter], do: add(state)
  def event(state, {:access, :press, :add}), do: add(state)
  def event(state, _), do: state

  defp add(state), do: %{state | clicks: state.clicks + 1}

  def picture(state) do
    {left, top, w, h} = @button
    [
      {:rect, 0, 0, 320, 200, fill: "f1ece0"},
      {:text, 20, 50, 24, "2b2118", "Clicks: #{state.clicks}", []},
      {:rect, 20, 70, 1 + state.clicks * 20, 12, fill: "e67e22"},
      {:rect, left, top, w, h, fill: "0a5a61", radius: 8},
      {:text, left + 34, top + 31, 20, "ffffff", "Add one", []}
    ]
  end

  def tree(state) do
    {:window, :root, "Counter", [], [
      {:text, :clicks, "Clicks: #{state.clicks}", [box: {20, 26, 280, 32}, live: true]},
      {:button, :add, "Add one", [box: @button, focus: true]}
    ]}
  end
end
```

Two things make it easy to test:

- `event/2`, `picture/1` and `tree/1` take the state and give a value. The process around them is small.
- The process takes options for `Vole.open/1`, so a test can say `window: false`.

In the application, the window must not open during the tests. Write `mod: {Hello.Application, [window: Mix.env() != :test]}` in `mix.exs`, and in `start(_type, args)` of `lib/hello/application.ex` write `children = if args[:window], do: [{Hello.Counter, []}], else: []`.

## The tests

Save this as `test/hello/counter_test.exs`, and run it with `mix test`:

```elixir
# test/hello/counter_test.exs
defmodule Hello.CounterTest do
  use ExUnit.Case
  alias Hello.Counter

  # The state after these events.
  defp after_events(events), do: Enum.reduce(events, Counter.new(), &Counter.event(&2, &1))

  test "a click on the button counts, and one beside it does not" do
    state = after_events([{:mouse, :down, :left, 70, 130}, {:mouse, :down, :left, 5, 5}, {:key, :down, :space}])
    assert state.clicks == 2
    assert Enum.any?(Counter.picture(state), &match?({:text, _, _, _, _, "Clicks: 2", _}, &1))
  end

  test "a reader hears the number, and each button does what a click on it does" do
    state = after_events([{:access, :press, :add}])
    {:window, :root, "Counter", _, nodes} = Counter.tree(state)
    assert {:text, :clicks, "Clicks: 1", _} = List.keyfind(nodes, :clicks, 1)

    for {:button, id, _, opts} <- nodes do
      {x, y, w, h} = opts[:box]
      assert Counter.event(state, {:access, :press, id}) == Counter.event(state, {:mouse, :down, :left, x + div(w, 2), y + div(h, 2)})
    end
  end

  describe "the whole program" do
    # Without a driver for Vulkan: mix test --exclude card
    @describetag :card

    setup do
      on_exit(fn -> Process.whereis(Vole) && Vole.close() end)
      %{pid: start_supervised!({Counter, window: false})}
    end

    # Sends what a person does, and waits until the program did all of it.
    defp person(pid, events) do
      for event <- events, do: send(pid, {:vole, event})
      :sys.get_state(pid)
    end

    # Red, green and blue at a place of the picture.
    defp color({w, _h, pixels}, x, y) do
      <<r, g, b, _>> = binary_part(pixels, (y * w + x) * 4, 4)
      {r, g, b}
    end

    test "the bar grows with each click", %{pid: pid} do
      person(pid, [])
      assert color(Vole.read(), 50, 76) == {0xF1, 0xEC, 0xE0}
      assert person(pid, [{:mouse, :down, :left, 70, 130}, {:key, :down, :enter}]).clicks == 2
      {w, _, pixels} = picture = Vole.read()
      # To look at it when the test fails.
      Vole.Png.write(Path.join(System.tmp_dir!(), "counter.png"), w, pixels)
      assert color(picture, 50, 76) == {0xE6, 0x7E, 0x22}
    end

    test "the tree is right in each state", %{pid: pid} do
      person(pid, [])
      for clicks <- [0, 1, 1000], do: assert(Vole.access(:main, Counter.tree(%{clicks: clicks}), always: true) == :ok)
    end
  end
end
```

## Send events

`Vole.Event` has all events. For the test, a click is `{:mouse, :down, :left, x, y}`, and a letter that a person writes is `{:key, :down, "A"}` and then `{:char, "a"}`. Another window than `:main` sends `{:vole, name, event}`.

A program that is a loop of its own with `receive` gets them in the same way, with `send(pid, {:vole, event})`. A `GenServer` is easier to test: `:sys.get_state/1` waits until it did all messages before, and `Vole.show/2` waits until Vole has the picture. So the test needs no `Process.sleep/1`.

An event with a wrong form raises nothing here. A program that takes all events ignores it, so check that a test fails when you take the click out of it.

## Read the picture

`Vole.read/1` draws what the window shows now, and gives `{width, height, pixels}` with red, green, blue and alpha for each pixel. A few pixels say enough in most tests: is the bar there, does the ring stand around the right button?

- Take a place inside of a shape and not at its edge, because an edge has colors between the two.
- You can also keep a whole picture as a file, read it with `Vole.Png.read/1` and compare. Take a font of your own for that, with `fonts:` of `Vole.open/1`, because each system has other ones. Two drivers can also give colors that are a little different, so allow 2 of 255.
- A wave and a `:move` are other pictures at another time. Look at the items for these.
- `Vole.read/1` counts in real pixels. With `window: false` and `scale: true` a unit is one pixel, so the places in the test are those of the picture. `{Counter, window: false, scale: 1.5}` gives the picture of a screen with 150 %, with 480 x 300 pixels. The events stay in units.
- For one part of a program, `Vole.picture/3` draws items into a picture of its own. It needs `Vole.open/1` too, and with `format: :rgba8` its order is the one of `Vole.read/1`.

## Look at the tree

The tree is what a person with a screen reader has in place of the picture. The second test above compares the two: a press of the reader must do the same as a click in the middle of the box.

While no reader is there, `Vole.access/3` does not look at the tree. `always: true` checks it each time, and a mistake raises an `ArgumentError` with the id of the node. Give it the states that are rare too: an empty list, a long text, an error.

## With no screen, and in CI

`window: false` needs no screen and no compositor, but a driver for Vulkan 1.4. The one of Mesa draws on the processor. On Ubuntu 24.04 with its updates or on Debian 13, these lines are enough before `mix test`:

```
apt-get update
apt-get install -y libvulkan1 mesa-vulkan-drivers fonts-dejavu-core
```

A dependency from git builds its native part, so it needs `g++` too. Where no driver is there, `mix test --exclude card` runs the tests that need none.

## What these tests do not say

- With `window: false`, `Vole.window/2` raises, so a second window and a menu do not open. Test their functions, and draw their items with `Vole.picture/3`.
- No real key, input method, clipboard or compositor takes part. Try these by hand on each system that you ship for.
- A tree without a mistake can still be hard to use. Only a person with a reader can say that it is good.
