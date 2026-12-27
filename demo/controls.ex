# A button, a box to check, a bar to scroll, a list and a menu bar for Vole. Copy this file into your program and change it: it is no module of Vole.
# The guide "Ready controls to copy" explains it, and `mix run demo/controls.exs` in the repository of Vole shows it.
#
# Each control is a value that the program keeps, as a `Vole.Field` is, with the same three functions:
#
#     event(control, event, box)   -> {control, todo}
#     items(control, box, colors)  -> the picture
#     access(control, box)         -> the node for a screen reader
defmodule Controls do
  @moduledoc """
  A window of controls: a list such as `[name: Vole.Field.new(), add: Controls.Button.new("Add")]` in the order of Tab, and a map with the box of each id.
  Tab does not stop at a menu bar: F10, Alt, the mouse and a screen reader reach it.
  A control without a box does not show now. A box can have fractions, and a size under 0 is 0, so `h - 120` is fine in a small window. The boxes stand 5 pixels apart or more, because the ring around the one with the focus needs them.
  """
  alias Vole.{Field, Text}
  alias Controls.MenuBar

  @modifiers [:shift, :ctrl, :alt, :windows]
  @colors %{
    # `focus` is the ring and what is chosen, with `on_focus` as its text. `over` is below the mouse, and `hint` is for what is disabled and for the keys in a menu.
    light: %{window: "f3f3f3", text: "1f1f1f", hint: "5f5f5f", back: "ffffff", over: "e3ecf8", edge: "7a7a7a", focus: "1a66c9", on_focus: "ffffff", select: "b5d5ff"},
    dark: %{window: "2b2b2b", text: "e8e8e8", hint: "b4b4b4", back: "1e1e1e", over: "3a3a3a", edge: "909090", focus: "6aa9ff", on_focus: "101010", select: "264f78"}
  }

  @doc "The colors for `Vole.theme/0`. `:unknown` is light."
  def colors(theme), do: @colors[if(theme == :dark, do: :dark, else: :light)]

  @doc "Gives an event to all controls: `{controls, todo}`. An event of the menu goes in as `{:menu, event}`. Do `run/1` with `todo` then, and look in it for `{:press, id}` and the others."
  def form(controls, event, boxes) do
    # What goes down in the menu can come up in the window, so all controls hear of Shift, Ctrl and Alt.
    event = with {:menu, {:key, _, key} = event} when key in @modifiers <- event, do: event
    boxes = Map.filter(sized(boxes), fn {id, _} -> on?(controls[id]) end)
    {controls, moved} = move(controls, event, boxes)
    {controls, todo} = Enum.map_reduce(controls, moved, fn
      {id, %Field{} = field}, todo -> {{id, field}, todo}
      {id, %kind{} = control}, todo ->
        {control, more} = if box = boxes[id], do: kind.event(%{control | id: id}, event, box), else: hidden(%{control | id: id}, event)
        {{id, control}, todo ++ more}
    end)
    # The menu bar takes the focus, and gives it back.
    {keys, todo} = Enum.split_with(todo, &match?({:focus, _}, &1))
    case keys do
      [{:focus, id} | _] when is_map_key(boxes, id) ->
        {new, more} = move(controls, {:access, :focus, id}, boxes)
        # A field of one line selects all of its text with the focus. But "Cut" in the menu is for what the person selected.
        {with(%Field{} = field <- controls[id], do: Keyword.update!(new, id, &Field.select(&1, Field.selection(field))), else: (_ -> new)), todo ++ more}
      # What had the focus is not there any more.
      [_ | _] -> {for({id, control} <- controls, do: {id, if(is_struct(control, MenuBar), do: %{control | focus: false}, else: control)}), todo}
      [] -> {controls, todo}
    end
  end

  defp sized(boxes), do: for({id, box} <- boxes, box != nil, {x, y, w, h} = box, into: %{}, do: {id, {x, y, max(w, 0), max(h, 0)}})

  # One without a box, or disabled, hears only if Ctrl or Alt is down, as a `Vole.Field` does. The mouse lets go of it, and an open menu closes.
  defp hidden(%{held: held} = control, event), do: {%{control | held: held?(held, event), over: false, down: false}, []}
  defp hidden(%{hold: _} = bar, _), do: {%{bar | hold: nil, over: false}, []}
  defp hidden(%{bar: bar} = list, event), do: {%{list | bar: elem(hidden(bar, event), 0)}, []}
  defp hidden(%MenuBar{} = menu, event), do: MenuBar.event(menu, event, nil)
  defp hidden(control, _), do: {control, []}

  # `Vole.Field.form/3` knows Tab, the click and the reader. A row of the list has the id `{id, n}`, and it moves the focus to the list.
  defp move(controls, event, boxes) do
    had = focused(controls)
    event = with({:access, what, {id, _}} when what in [:focus, :press] <- event, do: {:access, what, id})
    tab = match?({:key, how, :tab} when how != :up, event)
    # Tab does not stop at the menu bar, as on Windows and in GTK.
    boxes = if tab, do: Map.reject(boxes, fn {id, _} -> is_struct(controls[id], MenuBar) end), else: boxes
    # While nothing has the focus, the first one here has it, so that Tab starts from there.
    fields = [{__MODULE__, had == nil} | for({id, control} <- controls, do: {id, if(is_struct(control, Field), do: control, else: control.focus)})]
    # Only a field tells `Vole.Field.form/3` that Shift is down. Without a field, Tab goes through the turned list.
    turn = if tab and Enum.any?(controls, &match?({_, %{shift: true}}, &1)) and not Enum.any?(controls, &match?({_, %Field{}}, &1)), do: &Enum.reverse/1, else: & &1
    {fields, todo} = Field.form(turn.(fields), event, boxes)
    controls = Enum.zip_with(controls, tl(turn.(fields)), fn
      {id, _}, {_, %Field{} = field} -> {id, field}
      {id, control}, {_, focus} ->
        control = %{control | focus: focus, shift: shift?(control.shift, event)}
        {id, if(is_struct(control, MenuBar) and focus and had != id, do: %{control | from: had}, else: control)}
    end)
    {controls, todo}
  end

  defp shift?(_, {:key, how, :shift}), do: how != :up
  defp shift?(shift, event), do: shift and not match?({:focus, _}, event)

  @doc "The id of the control that has the keys, or nil."
  def focused(controls), do: Enum.find_value(controls, fn {id, control} -> control.focus && id end)

  # One that is disabled hears nothing. While it has the focus, it keeps it until the person goes on.
  defp on?(%{disabled: true, focus: focus}), do: focus
  defp on?(control), do: control != nil

  @doc "Does what the window has to do: opens and closes the menu, and `Vole.Field.run/1` for the fields."
  def run(todo) do
    for {:menu, what} <- todo do
      case what do
        {:open, at, size} -> {:ok, _, _} = Vole.window(:menu, popup: :main, at: at, side: :below, size: size)
        :close -> Vole.close(:menu)
      end
    end
    Field.run(todo)
  end

  @doc "The picture of all controls that have a box. The menu has a window of its own, see `Controls.MenuBar.show/2`."
  def items(controls, boxes, colors) do
    for {id, control} <- controls, box = sized(boxes)[id] do
      case control do
        %Field{} -> Field.items(control, box, colors: [caret: colors.text, bar: colors.edge] ++ Map.to_list(Map.take(colors, [:text, :hint, :back, :edge, :focus, :select])))
        %kind{} -> kind.items(control, box, colors)
      end
    end
  end

  @doc "The nodes for `Vole.access/3`. `names` has the name of each `Vole.Field`, because the others have one of their own."
  def access(controls, boxes, names \\ %{}) do
    for {id, control} <- controls, box = sized(boxes)[id] do
      case control do
        %Field{} -> Field.access(%{control | id: id}, box, names[id])
        %kind{} -> kind.access(%{control | id: id}, box)
      end
    end
  end

  # ---- What the controls share

  def inside?({left, top, w, h}, x, y), do: x >= left and x < left + w and y >= top and y < top + h

  # What a click, Space, Enter and a reader do with a button: `{control, pressed?}`. As on other programs, the mouse presses when it comes up on the button, so a person can still go away from it.
  def press(control, event, box) do
    control = %{control | held: held?(control.held, event)}
    case event do
      _ when control.disabled -> {%{control | down: false, over: false}, false}
      {:mouse, :move, x, y} -> {%{control | over: inside?(box, x, y)}, false}
      {:mouse, :down, :left, x, y} -> {%{control | down: inside?(box, x, y)}, false}
      {:mouse, :up, :left, x, y} -> {%{control | down: false}, control.down != false and inside?(box, x, y)}
      # The system took the mouse. After a finger, the `:up` still comes.
      {:mouse, :free} -> {%{control | down: control.down && :free}, false}
      {:focus, _} -> {%{control | down: false}, false}
      {:key, :down, key} when key in [:space, :enter] -> {control, control.focus and not control.held}
      {:access, :press, id} -> {control, id == control.id}
      _ -> {control, false}
    end
  end

  # Is Ctrl or Alt down? Alt and Space is a key of the system.
  defp held?(_, {:key, how, key}) when key in [:alt, :ctrl], do: how != :up
  defp held?(held, event), do: held and not match?({:focus, _}, event)

  # One row of text in the middle of the height, cut with `…` at the end of the box.
  def label({x, y, w, h}, text, color, opts \\ []) do
    layout = Text.layout(text, [size: 15, width: max(w, 1), rows: 1, cut: "…"] ++ opts)
    {:layout, x, y + round((h - elem(Text.size(layout), 1)) / 2), layout, color, []}
  end

  def wide(text), do: Text.layout(text, size: 15) |> Text.size() |> elem(0) |> ceil()

  def mark(x, y, color), do: {:path, [from: {x + 4, y + 9}, line: {x + 8, y + 13}, line: {x + 14, y + 5}], stroke: {2, color}}

  # The border, and the ring for the focus with a gap between the two.
  def frame({x, y, w, h}, focus, colors) do
    [{:rect, x - 0.5, y - 0.5, w + 1, h + 1, stroke: {1, colors.edge}, radius: 4},
     if(focus, do: {:rect, x - 4, y - 4, w + 8, h + 8, stroke: {2, colors.focus}, radius: 7}, else: [])]
  end
end

defmodule Controls.Button do
  @moduledoc "A button. In `todo`: `{:press, id}`."
  import Controls
  defstruct [:id, :name, disabled: false, focus: false, shift: false, over: false, down: false, held: false]

  def new(name, opts \\ []), do: struct!(%__MODULE__{name: name}, opts)

  def event(button, event, box) do
    {button, pressed} = press(button, event, box)
    {button, if(pressed, do: [{:press, button.id}], else: [])}
  end

  def items(button, box, colors) do
    {x, y, w, h} = box
    # It goes one pixel down with the mouse.
    y = if button.down == true and button.over, do: y + 1, else: y
    [{:rect, x, y, w, h, fill: if(button.over, do: colors.over, else: colors.back), radius: 4}, frame(box, button.focus, colors),
     label({x + 6, y, w - 12, h}, button.name, if(button.disabled, do: colors.hint, else: colors.text), align: :center)]
  end

  def access(button, box), do: {:button, button.id, button.name, [box: box, focus: button.focus, disabled: button.disabled]}
end

defmodule Controls.CheckBox do
  @moduledoc "A box to check, with its text beside it. In `todo`: `{:check, id, checked}`."
  import Controls
  defstruct [:id, :name, checked: false, disabled: false, focus: false, shift: false, over: false, down: false, held: false]

  def new(name, opts \\ []), do: struct!(%__MODULE__{name: name}, opts)

  def event(check, event, box) do
    {check, pressed} = press(check, event, box)
    if pressed, do: {%{check | checked: not check.checked}, [{:check, check.id, not check.checked}]}, else: {check, []}
  end

  def items(check, {x, y, w, h} = box, colors) do
    top = y + floor((h - 18) / 2)
    {fill, edge} = cond do check.checked -> {colors.focus, colors.focus}; check.over -> {colors.over, colors.edge}; true -> {colors.back, colors.edge} end
    [if(check.focus, do: tl(frame(box, true, colors)), else: []),
     {:rect, x + 4.5, top + 0.5, 17, 17, fill: fill, stroke: {1, edge}, radius: 3},
     if(check.checked, do: mark(x + 4, top, colors.on_focus), else: []),
     label({x + 30, y, w - 30, h}, check.name, if(check.disabled, do: colors.hint, else: colors.text))]
  end

  def access(check, box), do: {:check, check.id, check.name, [box: box, checked: check.checked, focus: check.focus, disabled: check.disabled]}
end

defmodule Controls.ScrollBar do
  @moduledoc """
  A view that scrolls up and down. Its box is the whole view, and the bar stands at the right edge. `all:` is the height of what is in it, and `step:` that of a row.
  Draw the content between `items/3` and what comes next, in `{:group, [clip: {:rect, x, y, w, h}, at: {0, -top(bar, box)}], content}` or with places of your own. In `todo`: `{:scroll, id, top}`.
  """
  import Controls
  # hold: how far below the top of the thumb the mouse holds it. at: the place that it asks for, and `top/2` keeps it between the ends.
  defstruct [:id, :name, all: 0, step: 28, at: 0, focus: false, shift: false, over: false, hold: nil]
  @wide 14

  def new(name, opts \\ []), do: struct!(%__MODULE__{name: name}, opts)

  @doc "How many pixels are above the view now."
  def top(bar, box), do: bar.at |> min(most(bar, box)) |> max(0) |> round()

  @doc "Scrolls as little as it takes until the content from `from` to `to` shows."
  def show(bar, from, to, {_, _, _, h} = box), do: %{bar | at: bar |> top(box) |> max(to - h) |> min(from)}

  @doc "The width of the view beside the bar."
  def inside(bar, {_, _, w, _} = box), do: if(most(bar, box) > 0, do: max(w - @wide, 0), else: w)

  @doc "Is this place on the bar?"
  def on?(bar, {x, _, _, _} = box, px, py), do: most(bar, box) > 0 and inside?(box, px, py) and px >= x + inside(bar, box)

  def event(%{id: id} = bar, event, {_, y, _, h} = box) do
    now = top(bar, box)
    # A page leaves one row of the old one.
    page = max(h - bar.step, bar.step)
    go = %{up: now - bar.step, down: now + bar.step, page_up: now - page, page_down: now + page, home: 0, end: most(bar, box)}
    {from, long} = thumb(bar, box)
    bar = case event do
      {:mouse, :move, px, py} ->
        # The way of the thumb is shorter than that of the content.
        at = if bar.hold, do: (py - y - bar.hold) * most(bar, box) / max(h - long, 1), else: bar.at
        %{bar | over: inside?(box, px, py), at: at}
      {:mouse, :down, :left, px, py} ->
        cond do
          not on?(bar, box, px, py) -> bar
          py < from -> %{bar | at: now - page}
          py >= from + long -> %{bar | at: now + page}
          true -> %{bar | hold: py - from}
        end
      {:mouse, :up, _, _, _} -> %{bar | hold: nil}
      {:mouse, :free} -> %{bar | hold: nil}
      # Three rows for each step. A touchpad has parts of a step, so `at` is no whole number.
      {:wheel, :up_down, n} when bar.over -> %{bar | at: (if round(bar.at) == now, do: bar.at, else: now) - n * 3 * bar.step}
      {:key, what, key} when what != :up and bar.focus -> %{bar | at: Map.get(go, key, bar.at)}
      {:access, :value, ^id, percent} -> %{bar | at: percent / 100 * most(bar, box)}
      _ -> bar
    end
    new = top(bar, box)
    {bar, if(new != now, do: [{:scroll, id, new}], else: [])}
  end

  def items(bar, {x, y, w, h} = box, colors) do
    {from, long} = thumb(bar, box)
    {x, wide} = {x + inside(bar, box), min(@wide, w)}
    thumb = [{:rect, x, y, wide, h, fill: colors.back}, {:rect, x + 3, from + 2, max(wide - 6, 0), max(long - 4, 0), fill: if(bar.hold, do: colors.focus, else: colors.edge), radius: 4}]
    [if(most(bar, box) > 0, do: thumb, else: []), frame(box, bar.focus, colors)]
  end

  def access(bar, box), do: {:slider, bar.id, bar.name, [box: box, focus: bar.focus, value: {round(top(bar, box) * 100 / max(most(bar, box), 1)), 0, 100}]}

  # A whole number as `top/2`, also with a fraction in the box.
  defp most(bar, {_, _, _, h}), do: ceil(max(bar.all - max(h, 0), 0))
  # The thumb is never too small for the mouse.
  defp thumb(bar, {_, y, _, h} = box) do
    long = (h * h / max(bar.all, max(h, 1))) |> max(24) |> min(h) |> floor()
    {y + round((h - long) * top(bar, box) / max(most(bar, box), 1)), long}
  end
end

defmodule Controls.ListBox do
  @moduledoc """
  A list with one chosen row. `rows:` is a tuple of texts, and `chosen:` a number from 0 or nil. The program can change both at any time, and `show/3` scrolls to a row.
  In `todo`: `{:choose, id, n}`, and `{:open, id, n}` for Enter and two clicks.
  """
  import Controls
  alias Controls.ScrollBar
  # typed: the letters of a person who looks for a row, with their time. clicked: the last click, `{row, time}`.
  defstruct [:id, :name, rows: {}, chosen: nil, row: 28, focus: false, shift: false, bar: %ScrollBar{}, typed: {"", 0}, clicked: nil]

  def new(name, opts \\ []), do: struct!(%__MODULE__{name: name}, opts)

  @doc "Scrolls until this row shows."
  def show(list, n, box), do: %{list | bar: ScrollBar.show(bar(list), n * list.row, (n + 1) * list.row, box)}

  def event(%{id: id} = list, event, box) do
    {bar, _} = ScrollBar.event(bar(list), event, box)
    {last, chosen, now} = {tuple_size(list.rows) - 1, chosen(list), System.monotonic_time(:millisecond)}
    list = %{list | bar: bar, chosen: chosen}
    case event do
      {:mouse, :down, :left, x, y} ->
        n = floor((y - elem(box, 1) + ScrollBar.top(bar, box)) / list.row)
        cond do
          not inside?(box, x, y) or ScrollBar.on?(bar, box, x, y) or n > last -> {list, []}
          match?({^n, at} when now - at < 500, list.clicked) -> {%{list | clicked: nil}, [{:open, id, n}]}
          true -> choose(%{list | clicked: {n, now}}, n, box)
        end
      {:access, what, {^id, n}} when what in [:press, :focus] and n in 0..last//1 -> choose(list, n, box)
      {:access, :show, {^id, n}} when n in 0..last//1 -> {show(list, n, box), []}
      _ when not list.focus or last < 0 -> {list, []}
      {:key, :down, :enter} when chosen != nil -> {list, [{:open, id, chosen}]}
      {:key, what, key} when what != :up and key in [:up, :down, :page_up, :page_down, :home, :end] ->
        page = max(floor(elem(box, 3) / list.row) - 1, 1)
        # Without a chosen row, each key starts at the first one.
        from = chosen || if(key in [:up, :down], do: %{up: 1, down: -1}[key], else: 0)
        choose(list, %{up: from - 1, down: from + 1, page_up: from - page, page_down: from + page, home: 0, end: last}[key] |> max(0) |> min(last), box)
      {:char, c} -> find(list, c, chosen, now, box)
      _ -> {list, []}
    end
  end

  defp choose(list, nil, _), do: {list, []}
  defp choose(list, n, box), do: {show(%{list | chosen: n}, n, box), if(n != list.chosen, do: [{:choose, list.id, n}], else: [])}

  # The letters of one second are the start of a row. The same letter again goes to the next row with it.
  # shortcut: it looks at each row, 100,000 in about 60 ms. Take an index when a list has many more.
  defp find(list, c, chosen, now, box) do
    {{typed, at}, c, many} = {list.typed, String.downcase(c), tuple_size(list.rows)}
    typed = if now - at < 1000 and typed != c, do: typed <> c, else: c
    from = if String.length(typed) == 1, do: (chosen || -1) + 1, else: chosen || 0
    found = Enum.find(from..(from + many - 1), &(list.rows |> elem(rem(&1, many)) |> String.slice(0, String.length(typed)) |> String.downcase() == typed))
    choose(%{list | typed: {typed, now}}, if(found, do: rem(found, many), else: chosen), box)
  end

  def items(list, {x, y, w, h} = box, colors) do
    bar = bar(list)
    {top, wide} = {ScrollBar.top(bar, box), ScrollBar.inside(bar, box)}
    rows = for n <- seen(list, box), at = y + n * list.row - top do
      on = n == chosen(list)
      [if(on, do: {:rect, x, at, wide, list.row, fill: colors.focus}, else: []), label({x + 10, at, wide - 20, list.row}, elem(list.rows, n), if(on, do: colors.on_focus, else: colors.text))]
    end
    [{:rect, x, y, w, h, fill: colors.back}, {:group, [clip: {:rect, x, y, w, h}], rows}, ScrollBar.items(%{bar | focus: list.focus}, box, colors)]
  end

  # The rows that show, and the chosen one without a box when it does not. `help:` says the place, because the reader sees only these.
  def access(list, {x, y, _, h} = box) do
    {bar, chosen, many} = {bar(list), chosen(list), tuple_size(list.rows)}
    {top, wide, seen} = {ScrollBar.top(bar, box), ScrollBar.inside(bar, box), seen(list, box)}
    rows = for n <- Enum.uniq(Enum.sort(if(chosen, do: [chosen], else: []) ++ Enum.to_list(seen))) do
      {from, to} = {max(y + n * list.row - top, y), min(y + (n + 1) * list.row - top, y + h)}
      {:item, {list.id, n}, elem(list.rows, n), [box: if(n in seen, do: {x, from, wide, to - from}), selected: n == chosen, focus: list.focus and n == chosen, help: "#{n + 1} of #{many}"]}
    end
    {:list, list.id, list.name, [box: box, focus: list.focus and chosen == nil], rows ++ if(tuple_size(list.rows) * list.row > h, do: [ScrollBar.access(bar, box)], else: [])}
  end

  # The program can have changed the rows since the last event.
  defp bar(list), do: %{list.bar | id: {list.id, :bar}, name: "Scroll", all: tuple_size(list.rows) * list.row, step: list.row}
  defp chosen(list), do: if(list.chosen != nil and list.chosen < tuple_size(list.rows), do: list.chosen)
  defp seen(list, {_, _, _, h} = box) do
    top = ScrollBar.top(bar(list), box)
    floor(top / list.row)..(min(ceil((top + h) / list.row), tuple_size(list.rows)) - 1)//1
  end
end

defmodule Controls.MenuBar do
  @moduledoc """
  A bar with menus: `menus: [{"File", [{:open, "Open", keys: "Ctrl+O"}, :line, {:quit, "Quit", []}]}]`. An entry is `{id, text, opts}` with `keys:` (only a text, the program does what the keys do), `disabled:` and `checked:`.
  In `todo`: `{:press, id}` with the id of the entry. The open menu is the window `:menu`, a popup of `:main`. `show/2` draws it, and its events go into `event/3` as `{:menu, event}`.
  """
  import Controls
  # at: the title with the keys or the open menu. hot: the number of the entry. from: what had the focus before. shut: when the system closed the menu. alt: Alt is down, and no other key since then.
  defstruct [:id, :name, menus: [], focus: false, shift: false, at: 0, open: false, hot: nil, from: nil, shut: nil, alt: false]

  def new(name, opts \\ []), do: struct!(%__MODULE__{name: name}, opts)

  def event(%{open: false} = menu, {:menu, _}, _), do: {menu, []}
  def event(menu, {:menu, :closed}, _), do: {%{menu | open: false, hot: nil, shut: System.monotonic_time(:millisecond)}, back(menu)}
  def event(menu, _, nil), do: if(menu.open, do: close(menu), else: {%{menu | alt: false}, []})
  def event(menu, event, box) do
    %{menus: menus, at: at} = menu = there(menu)
    {popup, event} = with({:menu, event} <- event, do: {true, event}, else: (_ -> {false, event}))
    {alone, menu} = {menu.alt, %{menu | alt: alt?(menu.alt, event)}}
    case event do
      # As in other programs, Alt counts when it comes up and no other key was down with it. AltGr is another key.
      {:key_at, :up, :left_alt} when alone -> keys(menu)
      {:key, :down, {:f, 10}} -> keys(menu)
      # Enter that repeats must not run the first entry of the menu that it opened.
      {:key, what, key} when (what == :down or (what == :repeat and key in [:left, :right, :up, :down, :home, :end])) and (menu.open or menu.focus) -> key(menu, key, box)
      # In the open menu
      {:mouse, :move, x, y} when popup -> {%{menu | hot: under(menu, x, y)}, []}
      {:mouse, :up, :left, x, y} when popup -> run(menu, under(menu, x, y))
      # A reader can still have the entries of the menu before.
      {:access, :press, {_, ^at, n}} when popup -> run(menu, n)
      {:access, :focus, {_, ^at, n}} when popup -> {%{menu | hot: n}, []}
      _ when popup -> {menu, []}
      # On the bar
      {:mouse, :move, x, y} when menu.open -> with(n when n not in [nil, at] <- title(menu, box, x, y), do: open(menu, n, nil, box), else: (_ -> {menu, []}))
      {:mouse, :down, :left, x, y} -> click(menu, title(menu, box, x, y), inside?(box, x, y), box)
      {:access, :press, {id, ^at}} when id == menu.id and menu.open -> close(menu)
      {:access, :press, {id, n}} when id == menu.id and n < length(menus) -> open(menu, n, 0, box)
      {:access, :focus, {id, n}} when id == menu.id and n < length(menus) -> {%{menu | at: n}, []}
      _ -> {menu, []}
    end
  end

  # The program can have changed the menus since the last event.
  defp there(menu), do: %{menu | at: menu.at |> min(length(menu.menus) - 1) |> max(0)}

  defp alt?(alt, {:key_at, what, :left_alt}), do: alt or what == :down
  defp alt?(alt, event), do: alt and not (match?({:key_at, _, _}, event) or match?({:mouse, :down, _, _, _}, event) or match?({:focus, _}, event))

  # F10, Alt and Escape: into the bar, or out of it.
  defp keys(%{open: true} = menu), do: close(menu)
  defp keys(%{focus: true} = menu), do: {menu, back(menu)}
  defp keys(%{menus: []} = menu), do: {menu, []}
  defp keys(menu), do: {%{menu | at: 0}, [{:focus, menu.id}]}
  defp back(menu), do: [{:focus, menu.from}]
  defp close(menu), do: {%{menu | open: false, hot: nil}, [{:menu, :close} | back(menu)]}

  # On a title, and in an open menu. A menu that opens by a key has its first entry chosen, or its last one.
  defp key(menu, key, box) do
    all = for {n, _, _} <- entries(menu), do: n
    at = Enum.find_index(all, &(&1 == menu.hot))
    cond do
      key == :escape -> keys(menu)
      menu.menus == [] -> {menu, []}
      key in [:left, :right] ->
        n = Integer.mod(menu.at + if(key == :left, do: -1, else: 1), length(menu.menus))
        if menu.open, do: open(menu, n, 0, box), else: {%{menu | at: n}, []}
      not menu.open and key in [:up, :down, :enter, :space] -> open(menu, menu.at, if(key == :up, do: -1, else: 0), box)
      menu.open and key in [:enter, :space] -> run(menu, menu.hot)
      menu.open and all != [] and key in [:up, :down, :home, :end] ->
        to = %{up: (at || 0) - 1, down: (at || -1) + 1, home: 0, end: -1}[key]
        {%{menu | hot: Enum.at(all, rem(to, length(all)))}, []}
      true -> {menu, []}
    end
  end

  # A press on the title of the open menu closes the menu first, and then the press comes here. It must not open the menu again.
  defp click(menu, nil, inside, _), do: {menu, if(inside, do: back(menu), else: [])}
  defp click(menu, n, _, box), do: if(menu.shut != nil and n == menu.at and System.monotonic_time(:millisecond) - menu.shut < 200, do: {%{menu | shut: nil}, back(menu)}, else: open(menu, n, nil, box))

  # `hot` is the place among the entries that are no line, or nil.
  defp open(menu, n, hot, box) do
    menu = %{menu | at: n, open: true}
    {{x, y, w, h}, _} = menu |> titles(box) |> Enum.at(n)
    hot = with(true <- hot != nil, {n, _, _} <- Enum.at(entries(menu), hot), do: n, else: (_ -> nil))
    # `Vole.window/2` takes whole numbers.
    {%{menu | hot: hot}, [{:menu, {:open, {floor(x), floor(y), w, ceil(h)}, elem(popup(menu), 1)}}]}
  end

  defp under(menu, x, y), do: Enum.find_value(entries(menu), fn {n, _, box} -> inside?(box, x, y) && n end)
  defp run(menu, n) do
    case List.keyfind(entries(menu), n, 0) do
      {_, {id, _, opts}, _} -> if(opts[:disabled], do: {menu, []}, else: with({menu, todo} <- close(menu), do: {menu, todo ++ [{:press, id}]}))
      nil -> {menu, []}
    end
  end

  # `{box, text}` for each title, one beside the other.
  defp titles(menu, {x, y, _, h}), do: menu.menus |> Enum.map_reduce(x, fn {text, _}, x -> w = wide(text) + 24; {{{x, y, w, h}, text}, x + w} end) |> elem(0)
  defp title(menu, box, x, y), do: menu |> titles(box) |> Enum.find_index(fn {box, _} -> inside?(box, x, y) end)

  # `{n, entry, box}` for each entry of the open menu, and the size of its window.
  defp popup(menu) do
    {_, list} = title(menu)
    [texts, keys] = for what <- [&elem(&1, 1), &(elem(&1, 2)[:keys] || "")], do: Enum.max(for({_, _, _} = one <- list, do: wide(what.(one))), fn -> 0 end)
    w = 80 + texts + keys
    {rows, y} = list |> Enum.with_index() |> Enum.map_reduce(4, fn
      {:line, n}, y -> {{n, :line, {12, y + 4, w - 24, 1}}, y + 9}
      {one, n}, y -> {{n, one, {4, y, w - 8, 28}}, y + 28}
    end)
    {rows, {w, y + 4}}
  end
  # The menu at the place `at`, or one with nothing in it.
  defp title(menu), do: Enum.at(menu.menus, there(menu).at, {"", []})
  defp entries(menu), do: for({_, {_, _, _}, _} = row <- elem(popup(menu), 0), do: row)

  def items(menu, {x, y, w, h} = box, colors) do
    [{:rect, x, y, w, h, fill: colors.window} | for {{{x, y, w, h}, text}, n} <- Enum.with_index(titles(menu, box)) do
      on = n == there(menu).at and (menu.focus or menu.open)
      [if(on, do: {:rect, x + 1, y + 2, w - 2, max(h - 4, 0), fill: colors.focus, radius: 4}, else: []), label({x + 12, y, w, h}, text, if(on, do: colors.on_focus, else: colors.text))]
    end]
  end

  def access(menu, box) do
    menu = there(menu)
    titles = for {{at, text}, n} <- Enum.with_index(titles(menu, box)), do: {:menu_item, {menu.id, n}, text, [box: at, open: n == menu.at and menu.open, focus: n == menu.at and menu.focus]}
    {:menu, menu.id, menu.name, [box: box], titles}
  end

  @doc "Draws the open menu into its window, and gives the reader its tree. It does nothing while the menu is closed."
  def show(%{open: false}, _), do: :ok
  def show(menu, colors) do
    :ok = Vole.show(open_items(menu, colors), window: :menu)
    Vole.access(:menu, open_access(menu))
  end

  @doc "The picture of the open menu. A test can draw it with `Vole.picture/3`."
  def open_items(menu, colors) do
    {rows, {w, h}} = popup(menu)
    [{:rect, 0, 0, w, h, fill: colors.back}, {:rect, 0.5, 0.5, w - 1, h - 1, stroke: {1, colors.edge}} | for {n, one, {x, y, w, h} = box} <- rows do
      with {_, text, opts} <- one do
        hot = n == menu.hot
        color = cond do opts[:disabled] -> colors.hint; hot -> colors.on_focus; true -> colors.text end
        # The keys also stop at an entry that is disabled, so that a person knows of it. Then it has only a border.
        back = if opts[:disabled], do: {:rect, x + 1, y + 1, w - 2, h - 2, stroke: {2, colors.focus}, radius: 4}, else: {:rect, x, y, w, h, fill: colors.focus, radius: 4}
        [if(hot, do: back, else: []), if(opts[:checked], do: mark(x + 7, y + 5, color), else: []), label({x + 32, y, w - 32, h}, text, color),
         label(put_elem(box, 2, w - 12), opts[:keys] || "", if(hot, do: color, else: colors.hint), align: :right)]
      else
        :line -> {:rect, x, y, w, h, fill: colors.edge}
      end
    end]
  end

  def open_access(menu) do
    nodes = for {n, {_, text, opts}, box} <- entries(menu), do: {:menu_item, {menu.id, there(menu).at, n}, text, [box: box, focus: n == menu.hot, disabled: opts[:disabled], checked: opts[:checked], help: opts[:keys]]}
    {{title, _}, {_, {w, h}}} = {title(menu), popup(menu)}
    {:window, :root, title, [], [{:menu, menu.id, title, [box: {0, 0, w, h}, focus: menu.hot == nil], nodes}]}
  end
end
