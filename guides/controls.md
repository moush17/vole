# Ready controls to copy

Vole has no buttons and no menus of its own. But one file has a button, a box to check, a bar to scroll, a list and a menu bar, and you can copy it into your program. From then on it is your code: change what you do not like. This guide makes a small window with a list, a button and a menu.

The controls know the mouse, the keyboard and the screen reader. To see how that works inside, or to draw your own button, read [the guide about a form](form-and-screen-reader.md).

## Copy the file

Use a project with Vole, made as in [the first guide](first-window.md). In its folder, copy the file from the package:

```sh
cp deps/vole/demo/controls.ex lib/controls.ex
```

In the command prompt of Windows, it is `copy deps\vole\demo\controls.ex lib\controls.ex`.

The file has the module `Controls` and one more for each control, such as `Controls.Button`. When your program has a `Controls` already, change the name in the copy.

## The program

Save this as `fruit.exs`, and run it with `mix run fruit.exs`:

```elixir
# fruit.exs
defmodule Hello.Fruit do
  alias Controls.{Button, ListBox, MenuBar}

  @fruit {"Apple", "Cherry", "Fig", "Pear", "Plum"}
  # The place of each control: left, top, width and height.
  @boxes %{menu: {0, 0, 460, 30}, fruit: {20, 50, 260, 200}, remove: {300, 50, 140, 34}}

  def run do
    {:ok, _} = Vole.open(supervisor: Hello.Supervisor, title: "Fruit", scale: true, size: {460, 270})
    # Tab goes through them in this order, and the list has the keys first.
    controls = [
      menu: MenuBar.new("Menu bar", menus: [{"Fruit", [{:all, "Put all back", []}, :line, {:quit, "Quit", keys: "Escape"}]}]),
      fruit: ListBox.new("Fruit", rows: @fruit, chosen: 0, focus: true),
      remove: Button.new("Remove")
    ]
    loop(%{controls: controls, colors: colors(Vole.theme())})
  end

  # The colors of the file, but with a green ring and a green row.
  defp colors(:dark), do: %{Controls.colors(:dark) | focus: "5fd39a"}
  defp colors(_), do: %{Controls.colors(:light) | focus: "0a7d4f"}

  defp loop(st) do
    :ok = Vole.show([{:rect, 0, 0, 4000, 4000, fill: st.colors.window}, Controls.items(st.controls, @boxes, st.colors)])
    Vole.access(:main, {:window, :root, "Fruit", [], Controls.access(st.controls, @boxes)}, always: true)
    MenuBar.show(st.controls[:menu], st.colors)
    receive do
      {:vole, event} -> event(event, st)
      # The open menu is a window with the name :menu.
      {:vole, :menu, event} -> event({:menu, event}, st)
    end
  end

  defp event(:close, _), do: Vole.close()
  defp event(:lost, _), do: :lost
  defp event({:theme, theme}, st), do: loop(%{st | colors: colors(theme)})

  defp event(event, st) do
    # In the menu bar, Escape goes back to the control of before.
    escape = event == {:key, :down, :escape} and Controls.focused(st.controls) != :menu
    {controls, todo} = Controls.form(st.controls, event, @boxes)
    Controls.run(todo)
    if escape or {:press, :quit} in todo, do: Vole.close(), else: loop(Enum.reduce(todo, %{st | controls: controls}, &todo/2))
  end

  # What the person did. The button and the entries of the menu both come as :press.
  defp todo({:press, :remove}, st), do: rows(st, Tuple.delete_at(st.controls[:fruit].rows, st.controls[:fruit].chosen))
  defp todo({:press, :all}, st), do: rows(st, @fruit)
  defp todo(_, st), do: st

  # The controls are values, so the program changes them as any other.
  defp rows(st, rows) do
    chosen = if rows != {}, do: min(st.controls[:fruit].chosen || 0, tuple_size(rows) - 1)
    controls = st.controls
      |> Keyword.update!(:fruit, &%{&1 | rows: rows, chosen: chosen})
      |> Keyword.update!(:remove, &%{&1 | disabled: rows == {}})
    %{st | controls: controls}
  end
end

Hello.Fruit.run()
```

Choose a row and click "Remove". Then do the same with the keys: the arrows choose a row, Tab goes to the button, and Space presses it. F10 or Alt goes to the menu bar, and the arrow down opens the menu.

## How it works

The program keeps a list of controls, each with an id, and a map with the box of each id. A control without a box does not show now. Leave 5 pixels or more between two boxes, because the ring around the control with the focus needs them.

- `Controls.form/3` takes each event and gives `{controls, todo}`. It moves the focus, and `todo` says what the person did.
- `Controls.run/1` opens and closes the menu. Call it with each `todo`.
- `Controls.items/3` is the picture.
- `Controls.access/2` has the nodes for the screen reader.
- `Controls.MenuBar.show/2` draws the open menu into its window. While the menu is closed, it does nothing.

A new control is one more line in the list, one more box, and what your program does with its `todo`:

| Control | How to make it | What comes in `todo` |
|---|---|---|
| Button | `Button.new("Add")` | `{:press, id}` |
| Box to check | `CheckBox.new("Dark", checked: true)` | `{:check, id, checked}` |
| List | `ListBox.new("Files", rows: {"a", "b"}, chosen: 0)` | `{:choose, id, n}`, and `{:open, id, n}` for Enter or two clicks |
| Bar to scroll | `ScrollBar.new("Page", all: 2000)`, with the height of the content | `{:scroll, id, top}` |
| Menu bar | `MenuBar.new("Menu bar", menus: menus)` | `{:press, id}` with the id of the entry |
| Place to write | `Vole.Field.new(size: 15)` | what `Vole.Field.event/3` says |

- The name is the text on a button and on a box to check, and the screen reader says it for each control. A field has no name, so give it to `Controls.access/3`: `%{name: "Your name"}` for the field with the id `:name`.
- A button and a box to check take `disabled: true`.
- An entry of a menu is `{id, text, options}`. The options are `keys:`, `disabled:` and `checked:`.
- The box of a bar to scroll is the whole view, and the bar stands at its right edge. So the wheel works over the whole view. The program draws the content, and `ScrollBar.top/2` says how far it went. The list has a bar inside.

`demo/controls.exs` in the repository of Vole has all of them in one window.

## Change the colors

`Controls.colors/1` gives a map, and `fruit.exs` changes one color in it. These are all of them:

| Color | Where |
|---|---|
| `window` | the window and the menu bar |
| `back` | a button, the list, an open menu |
| `over` | a button below the mouse |
| `text`, `hint` | the text, and the text of what is disabled |
| `edge` | the borders and the thumb of the bar |
| `focus`, `on_focus` | the ring and what is chosen, and the text on it |
| `select` | the chosen text in a field |

To change them for the whole program, change `@colors` in your copy. The size of the text and the round corners stand in the same file, in `label/4` and `frame/3`.

A person must be able to read it. The colors of the file have a contrast of 4.5 to 1 or more for text, and 3 to 1 for borders and the ring. Check yours, in light and in dark.

## The limits

- They look the same on each system, and not like the other programs of the person.
- `fruit.exs` opens its window with `scale: true`, so all sizes are units, and the controls are as large as in other programs on each screen. Without it, the sizes are real pixels, and on a screen with 200 % the controls are half as large.
- Tab does not stop at the menu bar, as on Windows and in GTK. F10, Alt, the mouse and the screen reader reach it.
- `keys: "Escape"` is only a text in the menu. The program does what the keys do, as `fruit.exs` does with Escape.
- A menu has no menu inside of it, and a letter does not choose an entry.
- The open menu is always the window `:menu` over `:main`.
- A list has one text in each row, rows of one height and one chosen row. It draws only the rows that show, so 100,000 rows are fine. A letter that no row starts with takes about 60 ms there.
- A press beside the thumb of a bar goes on by one page. It does not repeat while the button is down.
- The tests of Vole send events to these controls. The menu also opened in a real window on Linux, with Weston. Nobody has tried them on Windows or with a screen reader yet.
