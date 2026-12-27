# A form for the mouse, the keyboard and a screen reader

Vole draws what you tell it, and nothing else. So a button is a rectangle, and your program says what a click does. That is little code when one list describes the form. This guide builds such a form: an order for coffee, with three buttons, a box to check and a place for a name. `Vole.Field` is that place, and it also moves the keyboard from one control to the next.

A person who does not see the window uses a screen reader: a program that says what is there and presses the buttons for the person. It cannot read pixels. `Vole.access/2` gives it the same form as a tree of names and places.

## The program

Use a project with Vole, made as in [the first guide](first-window.md). Save this as `form.exs`, and run it with `mix run form.exs`:

```elixir
# form.exs
defmodule Hello.Form do
  alias Vole.Field

  def run do
    {:ok, _} = Vole.open(supervisor: Hello.Supervisor, title: "Coffee", size: {440, 420}, scale: true)
    # The Tab key goes through them in this order. true is a button or a box to check that has the keyboard.
    fields = [less: true, more: false, milk: false, name: Field.new(id: :name, size: 18, max: 100), order: false]
    loop(%{fields: fields, cups: 1, milk: false, said: "Nothing ordered yet"})
  end

  # Each control: role, id, name for the reader, text on it, place, more for the tree.
  defp controls(form) do
    [
      {:button, :less, "One cup less", "−", {30, 80, 48, 48}, []},
      {:button, :more, "One cup more", "+", {190, 80, 48, 48}, []},
      {:check, :milk, "With milk", "With milk", {30, 160, 208, 40}, [checked: form.milk]},
      {:field, :name, "Your name", "Your name", {30, 246, 260, 36}, []},
      {:button, :order, "Order", "Order", {30, 310, 110, 48}, []}
    ]
  end

  defp loop(form) do
    :ok = Vole.show(picture(form))
    Vole.access(:main, tree(form), always: true)
    receive do {:vole, event} -> with %{} = new <- event(event, form), do: loop(new) end
  end

  # What a press does. The mouse, the keyboard and the reader all come here.
  defp press(form, :less), do: %{form | cups: max(form.cups - 1, 1)}
  defp press(form, :more), do: %{form | cups: min(form.cups + 1, 9)}
  defp press(form, :milk), do: %{form | milk: not form.milk}
  defp press(form, :order) do
    name = String.trim(Field.text(form.fields[:name]))
    %{form | said: "Ordered: #{cups(form)}#{if form.milk, do: " with milk"}#{if name != "", do: " for #{name}"}"}
  end
  defp press(form, _), do: form

  defp event({:key, :down, :escape}, _), do: Vole.close()
  defp event(:close, _), do: Vole.close()
  defp event(:lost, _), do: :lost
  defp event({:access, :press, id} = event, form), do: form |> give(event) |> press(id)

  defp event({:mouse, :down, :left, x, y} = event, form) do
    control = Enum.find(controls(form), &inside?(elem(&1, 4), x, y))
    form = give(form, event)
    if control, do: press(form, elem(control, 1)), else: form
  end

  # In the place for the name nothing is true, so Space writes there and presses nothing.
  defp event({:key, :down, key} = event, form) when key in [:space, :enter] do
    case List.keyfind(form.fields, true, 1) do
      {id, true} -> press(form, id)
      nil -> give(form, event)
    end
  end

  defp event(event, form), do: give(form, event)

  # Tab, a click and a reader move the keyboard here, and the person writes the name.
  defp give(form, event) do
    boxes = Map.new(controls(form), &{elem(&1, 1), elem(&1, 4)})
    {fields, todo} = Field.form(form.fields, event, boxes)
    Field.run(todo)
    %{form | fields: fields}
  end

  defp inside?({left, top, w, h}, x, y), do: x >= left and x < left + w and y >= top and y < top + h
  defp cups(form), do: if(form.cups == 1, do: "1 cup", else: "#{form.cups} cups")

  # What a reader gets: the window, and in it each control and each text.
  defp tree(form) do
    nodes = for {role, id, name, _, box, more} <- controls(form) do
      if role == :field, do: Field.access(form.fields[id], box, name), else: {role, id, name, [box: box, focus: form.fields[id]] ++ more}
    end
    {:window, :root, "Coffee", [], [{:text, :cups, cups(form), [box: {90, 80, 90, 48}, live: true]} | nodes] ++ [{:status, :said, form.said, [box: {30, 374, 380, 28}, live: true]}]}
  end

  defp picture(form) do
    [
      {:rect, 0, 0, 4000, 4000, fill: "f1ece0"},
      {:text, 30, 50, 24, "2b2118", "Your coffee", font: :bold},
      {:text, 104, 111, 20, "2b2118", cups(form), []},
      for(control <- controls(form), do: draw(control, form.fields[elem(control, 1)])),
      {:text, 30, 394, 16, "2b2118", form.said, []}
    ]
  end

  # The field draws its text, its caret and its border.
  defp draw({:field, _, _, text, {x, y, _, _} = box, _}, field), do: [{:text, x, y - 10, 16, "2b2118", text, []}, Field.items(field, box)]

  # The ring shows where the keyboard is.
  defp draw({role, _, _, text, {x, y, w, h}, more}, focus) do
    ring = if focus, do: {:rect, x - 4, y - 4, w + 8, h + 8, radius: 10, stroke: {2, "e67e22"}}, else: []
    [ring | draw(role, text, x, y, w, h, more)]
  end

  defp draw(:button, text, x, y, w, h, _) do
    [{:rect, x, y, w, h, fill: "0a5a61", radius: 6}, {:text, x + 18, y + 31, 20, "ffffff", text, font: :bold}]
  end

  defp draw(:check, text, x, y, _, _, more) do
    mark = if more[:checked], do: {:path, [from: {x + 14, y + 20}, line: {x + 19, y + 26}, line: {x + 28, y + 13}], stroke: {3, "0a5a61"}}, else: []
    [{:rect, x + 8, y + 8, 24, 24, fill: "ffffff", stroke: {2, "0a5a61"}, radius: 4}, mark, {:text, x + 44, y + 27, 18, "2b2118", text, []}]
  end
end

Hello.Form.run()
```

Click the buttons and write a name, then do the same with Tab, Shift and Tab, and Space.

## One list for all

`controls/1` describes the form, and three functions read it: `picture/1` draws it, `event/2` finds what the mouse hit, and `tree/1` tells the reader. So a new button is one line here and one word in `fields`, and no part forgets it.

Each control has a name of its own beside its text. A minus sign says little to a person who hears it, and "One cup less" says all.

## The place for the name

`Vole.Field` is a value that the program keeps, as the number of cups is. It knows what a person expects of a place to write: the keys, a selection with the mouse, copy and paste, undo, both directions of writing, and input methods for Chinese, Japanese and Korean.

- `Field.form/3` takes each event. It moves the keyboard on Tab, on a click and when a reader asks for it, for the buttons too. In its list, a button is only `true` or `false`.
- `Field.run/1` does what the window has to do then, such as a copy. The caret blinks because of it.
- `Field.items/2` is the picture, and `Field.access/3` is the node for the reader.

The program shows the picture after each event. When nothing changed, the items are the same, and `Vole.show/2` draws nothing.

Give a click to `Field.form/3` first, and press the button after it. A person can click "Order" while the input method still has the last syllable open. The click takes the keyboard from the field, and the syllable becomes a part of the name.

A place for a longer text has `lines: true`, with a bar to scroll. With `scale: true` in `Vole.open/1`, as here, the bar is wide enough for the mouse on each screen. Only in a window that counts in real pixels, the field needs a `scale:` of its own, such as `scale: 2.0` at 200 %.

An editor needs a little more. `spans:` gives a function that colors parts of a line, such as words in quotes. `Vole.Field.lines/2` says where each line shows, for the numbers beside the text, and `Vole.Field.set/2` changes the font or the size and keeps the undo.
For a menu, `Vole.Field.undo/1`, `cut/1` and the others do what the keys do, and `Vole.Field.can?/2` says which entries are gray. "An editor" in the docs of `Vole.Field` has a whole program with colors and numbers, and `demo/editor.exs` has the menu too.

## The tree

A node is `{role, id, name, options}`, and the nodes stand in the order in which a person reads them.

- `box:` is the place in the window, with the same numbers as in the picture. When the window comes to a screen with another scale, the reader needs the tree again. This program gives it after each event, and `{:factor, k}` is one.
- `focus: true` says which control has the keyboard. Without it, a reader does not know where the person is.
- `checked:` is for a box to check.
- The node of the field has the text, the selection and the place of each letter. A password gives only dots.
- `live: true` lets the reader say the node when its name changes. A person who presses "One cup more" hears "2 cups", and does not have to look for it.
- `:status` is the role of a line that says what happened.

Give the whole tree after each change. While no reader is there, the call only looks into a table.

`always: true` checks the tree also when no reader is there, so a mistake raises on your computer and not on that of the person. Take it out when the form is done.

## What the reader wants

A reader presses a button with `{:access, :press, :order}` and moves the keyboard with `{:access, :focus, :milk}`. In the form, both go the way of the mouse. That is the whole work: what a click can do, a reader can do.

Try it with a real one. On Windows, press Ctrl, the Windows key and Enter for Narrator. On GNOME, press Alt, the Windows key and S for Orca. The tests of Vole ask the tree as a reader does, on both systems, but no person with a reader has tried it yet.

## Before you ship a form

- Can you do all of it with the keyboard alone, and do you always see where you are?
- Does each control have a name that is clear without the picture?
- Does each change that a person sees also reach the tree?

The docs of `Vole.access/2` have all roles, options and events. Those of `Vole.Field` have a form with two fields, and `demo/editor.exs` is an editor for files. `Vole.Event` has the keys.
