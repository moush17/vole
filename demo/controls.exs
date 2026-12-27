# All controls of demo/controls.ex in one window: mix run demo/controls.exs
# Tab goes from one to the next but not to the menu bar. F10 or Alt goes there.
Code.require_file("controls.ex", __DIR__)

defmodule ControlsDemo do
  alias Controls.{Button, CheckBox, ListBox, MenuBar, ScrollBar}
  alias Vole.{Field, Text}

  def main do
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: ControlsDemo)
    {:ok, _} = Vole.open(supervisor: ControlsDemo, title: "Controls", scale: true, size: {820, 560}, min: {640, 420})
    loop(new(Vole.theme()))
  end

  defp loop(st) do
    :ok = Vole.show(picture(st))
    Vole.access(:main, tree(st), always: true)
    MenuBar.show(st.controls[:menu], Controls.colors(st.theme))
    receive do
      {:vole, :lost} -> :lost
      {:vole, :close} -> Vole.close()
      {:vole, :menu, event} -> next(st, {:menu, event})
      {:vole, event} -> next(st, event)
    end
  end

  defp next(st, event) do
    {st, todo} = event(st, event)
    Controls.run(todo)
    if {:press, :quit} in todo, do: Vole.close(), else: loop(st)
  end

  # ---- The state. These functions need no window.

  def new(theme \\ :light) do
    controls = [
      menu: MenuBar.new("Menu bar"),
      rows: ListBox.new("Rows", rows: rows(100_000), chosen: 0, focus: true),
      name: Field.new(size: 15, max: 200),
      add: Button.new("Add"),
      remove: Button.new("Remove"),
      dark: CheckBox.new("Dark colors"),
      about: ScrollBar.new("About the keys")
    ]
    dark(%{controls: controls, size: {820, 560}, theme: :light, said: "100000 rows", text: nil}, theme == :dark)
  end

  defp rows(many), do: List.to_tuple(for n <- 1..many, do: "#{Enum.at(~w(Apple Birch Cedar Dogwood Elm Fir), rem(n, 6))} #{n}")

  def event(st, {:size, w, h}) when w > 0, do: {about(%{st | size: {w, h}}), []}
  def event(st, {:theme, theme}), do: {dark(st, theme == :dark), []}
  def event(st, event) do
    {controls, todo} = Controls.form(st.controls, event, boxes(st))
    st = %{st | controls: controls}
    # Enter in the field does what the button beside it does.
    todo = if event == {:key, :down, :enter} and Controls.focused(controls) == :name, do: todo ++ [{:press, :add}], else: todo
    {Enum.reduce(todo, st, &todo/2), todo}
  end

  defp todo({:press, :add}, st) do
    list = st.controls[:rows]
    text = String.trim(Field.text(st.controls[:name]))
    text = if text == "", do: "New row", else: text
    last = tuple_size(list.rows)
    list = ListBox.show(%{list | rows: Tuple.insert_at(list.rows, last, text), chosen: last}, last, boxes(st).rows)
    st |> put(:rows, list) |> say("Added: #{text}")
  end
  defp todo({:press, :remove}, st) do
    list = st.controls[:rows]
    text = elem(list.rows, list.chosen)
    rows = Tuple.delete_at(list.rows, list.chosen)
    st |> put(:rows, %{list | rows: rows, chosen: if(rows != {}, do: min(list.chosen, tuple_size(rows) - 1))}) |> say("Removed: #{text}")
  end
  defp todo({:press, many}, st) when is_integer(many), do: st |> put(:rows, %{st.controls[:rows] | rows: rows(many), chosen: 0} |> ListBox.show(0, boxes(st).rows)) |> say("#{many} rows")
  defp todo({:press, :dark}, st), do: dark(st, st.theme != :dark)
  defp todo({:check, :dark, dark}, st), do: dark(st, dark)
  defp todo({:open, :rows, n}, st), do: say(st, "Opened: #{elem(st.controls[:rows].rows, n)}")
  defp todo(_, st), do: st

  defp dark(st, dark), do: put(%{st | theme: if(dark, do: :dark, else: :light)}, :dark, %{st.controls[:dark] | checked: dark})
  defp say(st, said), do: %{put(st, :remove, %{st.controls[:remove] | disabled: st.controls[:rows].rows == {}}) | said: said}

  # The menu says what the state is, so each change makes it again.
  defp put(st, id, control) do
    controls = Keyword.replace!(st.controls, id, control)
    menus = [
      {"Rows", [{:add, "Add", []}, {:remove, "Remove", disabled: controls[:rows].rows == {}}, :line, {:quit, "Quit", []}]},
      {"View", [{:dark, "Dark colors", checked: controls[:dark].checked}, :line, {100, "100 rows", []}, {100_000, "100000 rows", []}]}
    ]
    %{st | controls: Keyword.replace!(controls, :menu, %{controls[:menu] | menus: menus})} |> about()
  end

  # ---- The places, the picture and the tree

  def boxes(%{size: {w, h}}) do
    %{menu: {0, 0, w, 30}, rows: {20, 70, 280, h - 120}, name: {330, 70, w - 460, 34}, add: {w - 110, 70, 90, 34}, remove: {330, 120, 110, 34}, dark: {460, 120, 160, 34}, about: {330, 200, w - 350, h - 250}}
  end

  @about [
    "Tab and Shift+Tab go from one control to the next. The ring shows where the keys go.",
    "Space or Enter presses a button. Both also check a box.",
    "In the list, the arrows, Home, End, Page Up and Page Down choose a row. A letter goes to the next row that starts with it, and more letters look for a longer start. Enter opens the row, and so do two clicks.",
    "F10 or Alt goes to the menu bar. There the arrows go to a menu, and Enter or the arrow down opens it. In an open menu, the arrows go to an entry or to the menu beside it. Escape leaves it.",
    "Here, the arrows and Page Up and Page Down scroll the text. The wheel does it too, for the view below the mouse. A press beside the thumb of the bar goes on by one page, and the thumb follows the mouse.",
    "A list with 100,000 rows needs no more time than one with 100, because it draws only the rows that show."
  ]
  defp about(%{size: {w, _}} = st) do
    text = Text.layout(Enum.join(@about, "\n\n"), size: 15, width: w - 350 - 34)
    %{st | text: text, controls: Keyword.update!(st.controls, :about, &%{&1 | all: ceil(elem(Text.size(text), 1)) + 20})}
  end

  def picture(%{size: {w, h}} = st) do
    colors = Controls.colors(st.theme)
    {x, y, wide, high} = box = boxes(st).about
    bar = st.controls[:about]
    [
      {:rect, 0, 0, w, h, fill: colors.window},
      {:rect, x, y, wide, high, fill: colors.back},
      {:group, [clip: {:rect, x, y, wide, high}], [{:layout, x + 10, y + 10 - ScrollBar.top(bar, box), st.text, colors.text, []}]},
      Controls.items(st.controls, boxes(st), colors),
      for({text, x, y} <- [{"Rows", 20, 42}, {"New row", 330, 42}, {"About the keys", 330, 172}], do: Controls.label({x, y, 280, 22}, text, colors.text)),
      Controls.label({20, h - 36, w - 40, 24}, st.said, colors.text)
    ]
  end

  def tree(%{size: {w, h}} = st) do
    nodes = Controls.access(st.controls, boxes(st), %{name: "New row"})
    {x, y, wide, high} = box = boxes(st).about
    text = {:text, :text, "About the keys", [box: {x, y, wide - 14, high}, layout: {x + 10, y + 10 - ScrollBar.top(st.controls[:about], box), st.text}]}
    {:window, :root, "Controls", [], nodes ++ [text, {:status, :said, st.said, [box: {20, h - 36, w - 40, 24}, live: true]}]}
  end
end

ControlsDemo.main()
