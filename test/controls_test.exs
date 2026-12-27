# demo/controls.ex and demo/controls.exs: what a person does goes in as events, and the test looks at the state, the picture and the tree for a reader.
Code.require_file("support/setup.ex", __DIR__)
Process.whereis(ExUnit.Server) || ExUnit.start()

defmodule Vole.ControlsTest do
  use ExUnit.Case
  # The program and the controls come from demo/.
  @compile {:no_warn_undefined, [Controls, Controls.Button, Controls.CheckBox, Controls.ListBox, Controls.MenuBar, Controls.ScrollBar, ControlsDemo]}
  alias Controls.{Button, CheckBox, ListBox, MenuBar, ScrollBar}
  @demo Path.expand("../demo/controls.exs", __DIR__)

  setup_all do
    # All but the last line, which opens the window.
    [code, ""] = @demo |> File.read!() |> String.split("ControlsDemo.main()\n")
    Code.eval_string(code, [], file: @demo)
    :ok
  end

  # The state after these events, and all of `todo`.
  defp play(%kind{} = control, events, box) do
    Enum.reduce(events, {control, []}, fn event, {control, all} -> with({control, todo} <- kind.event(control, event, box), do: {control, all ++ todo}) end)
  end
  defp play(st, events), do: Enum.reduce(events, st, &elem(ControlsDemo.event(&2, &1), 0))
  defp keys(keys), do: for(key <- keys, do: {:key, :down, key})
  defp back_tab, do: [{:key, :down, :shift}, {:key, :down, :tab}, {:key, :up, :shift}]
  # All items with this name, also in groups.
  defp find(items, name) when is_list(items), do: Enum.flat_map(items, &find(&1, name))
  defp find({:group, _, items}, name), do: find(items, name)
  defp find(item, name), do: if(is_tuple(item) and elem(item, 0) == name, do: [item], else: [])
  defp texts(items), do: for({:layout, _, _, layout, _, _} <- find(items, :layout), do: layout.text)
  defp light, do: Controls.colors(:light)

  test "a button: the mouse, the keys, a reader, and one that is disabled" do
    box = {10, 10, 100, 30}
    button = Button.new("Save", id: :save)
    assert {_, [press: :save]} = play(button, [{:mouse, :down, :left, 20, 20}, {:mouse, :up, :left, 30, 20}], box)
    # The person goes away with the mouse, or comes from elsewhere.
    assert {%{down: false}, []} = play(button, [{:mouse, :down, :left, 20, 20}, {:mouse, :up, :left, 200, 20}, {:mouse, :down, :left, 200, 20}, {:mouse, :up, :left, 20, 20}], box)
    # A finger, where the window is free before the button comes up.
    assert {_, [press: :save]} = play(button, [{:mouse, :down, :left, 20, 20}, {:mouse, :free}, {:mouse, :up, :left, 30, 20}], box)
    assert {_, []} = play(button, keys([:space, :enter]), box)
    assert {_, [press: :save, press: :save]} = play(%{button | focus: true}, keys([:space, :enter, :left]), box)
    # Alt and Space opens the menu of the system.
    assert {_, []} = play(%{button | focus: true}, keys([:alt, :space]), box)
    assert {_, [press: :save]} = play(button, [{:access, :press, :save}, {:access, :press, :other}], box)
    off = %{button | disabled: true, focus: true}
    assert {^off, []} = play(off, keys([:space]) ++ [{:access, :press, :save}, {:mouse, :down, :left, 20, 20}, {:mouse, :up, :left, 30, 20}], box)

    assert Button.access(%{button | focus: true}, box) == {:button, :save, "Save", [box: box, focus: true, disabled: false]}
    assert texts(Button.items(button, box, light())) == ["Save"]
    # The ring is there with the focus only.
    ring = &Enum.count(find(Button.items(&1, box, light()), :rect), fn {:rect, _, _, _, _, opts} -> opts[:stroke] == {2, light().focus} end)
    assert {ring.(button), ring.(off)} == {0, 1}
  end

  test "a box to check" do
    box = {10, 10, 100, 30}
    check = CheckBox.new("Wrap", id: :wrap, focus: true)
    assert {%{checked: true} = on, [{:check, :wrap, true}]} = play(check, keys([:space]), box)
    assert {%{checked: false}, [{:check, :wrap, false}]} = play(on, [{:mouse, :down, :left, 20, 20}, {:mouse, :up, :left, 90, 20}], box)
    assert {%{checked: false}, [_, _]} = play(check, [{:access, :press, :wrap}, {:access, :press, :wrap}], box)
    assert {:check, :wrap, "Wrap", opts} = CheckBox.access(on, box)
    assert {opts[:checked], opts[:focus]} == {true, true}
    assert {find(CheckBox.items(check, box, light()), :path), length(find(CheckBox.items(on, box, light()), :path))} == {[], 1}
  end

  test "a bar to scroll" do
    # 1,000 pixels in a view of 200, so the thumb has 40 of 200.
    box = {0, 50, 300, 200}
    bar = ScrollBar.new("Page", id: :page, all: 1000, step: 20, focus: true)
    top = fn events, bar -> bar |> play(events, box) |> elem(0) |> ScrollBar.top(box) end
    assert for(key <- [:down, :up, :page_down, :end, :home], do: top.(keys([key]), %{bar | at: 100})) == [120, 80, 280, 800, 0]
    assert {top.(keys([:up]), bar), top.(keys([:down]), %{bar | at: 800}), top.(keys([:down]), %{bar | focus: false})} == {0, 800, 0}
    # The wheel counts for the view below the mouse, also in parts of a step.
    assert top.([{:mouse, :move, 20, 100}, {:wheel, :up_down, -1.0}], bar) == 60
    assert top.([{:mouse, :move, 20, 100} | List.duplicate({:wheel, :up_down, -0.004}, 10)], bar) == 2
    assert top.([{:mouse, :move, 20, 300}, {:wheel, :up_down, -1.0}], bar) == 0
    # Below the thumb and above it, one page.
    assert top.([{:mouse, :down, :left, 295, 200}], bar) == 180
    assert top.([{:mouse, :down, :left, 295, 55}], %{bar | at: 400}) == 220
    assert top.([{:mouse, :down, :left, 100, 200}], bar) == 0
    # The thumb follows the mouse, also beside the bar, until the button is up or the system takes the mouse.
    drag = [{:mouse, :down, :left, 295, 60}, {:mouse, :move, 100, 140}]
    assert {_, [{:scroll, :page, 400}]} = play(bar, drag, box)
    for up <- [{:mouse, :up, :left, 100, 140}, {:mouse, :free}], do: assert(top.(drag ++ [up, {:mouse, :move, 100, 60}], bar) == 400)
    assert top.([{:access, :value, :page, 50}], bar) == 400

    assert ScrollBar.access(%{bar | at: 200}, box) == {:slider, :page, "Page", [box: box, focus: true, value: {25, 0, 100}]}
    # What fits has no bar, and it stays at 0.
    small = %{bar | all: 150}
    assert {top.(keys([:end]), small), ScrollBar.inside(small, box), ScrollBar.inside(bar, box)} == {0, 300, 286}
    assert length(find(ScrollBar.items(small, box, light()), :rect)) == length(find(ScrollBar.items(bar, box, light()), :rect)) - 2
  end

  describe "a list" do
    @box {0, 0, 200, 100}
    defp list(rows, opts \\ []), do: ListBox.new("Files", [id: :files, rows: List.to_tuple(rows), row: 20, focus: true] ++ opts)

    test "the keys and letters" do
      list = list(for n <- 0..99, do: "Row #{n}")
      at = fn keys, from -> list |> Map.put(:chosen, from) |> play(keys(keys), @box) |> elem(0) |> Map.get(:chosen) end
      assert for(key <- [:down, :up, :page_down, :page_up, :end, :home], do: at.([key], 50)) == [51, 49, 54, 46, 99, 0]
      assert {at.([:up], 0), at.([:down], 99), at.([:down], nil), at.([:up], nil), at.([:end], nil)} == {0, 99, 0, 0, 99}
      # The chosen row shows, and what stays the same says nothing.
      assert {%{chosen: 99} = down, [{:choose, :files, 99}]} = play(list, keys([:end, :end]), @box)
      assert texts(ListBox.items(down, @box, light())) == for(n <- 95..99, do: "Row #{n}")
      assert {_, [{:open, :files, 99}]} = play(down, keys([:enter]), @box)
      assert {%{chosen: nil}, []} = play(%{list | focus: false}, keys([:down, :enter]) ++ [{:char, "r"}], @box)

      list = list(["ant", "Bee", "bat", "beetle", "Öl"])
      type = fn letters -> list |> play(for(c <- letters, do: {:char, c}), @box) |> elem(0) end
      assert for(letters <- [["b"], ["b", "b"], ["b", "b", "b", "b"], ["b", "e", "e", "t"], ["ö"], ["x"]], do: type.(letters).chosen) == [1, 2, 1, 3, 4, nil]
      # After a second, a letter starts a new word.
      late = %{type.(["b"]) | typed: {"b", System.monotonic_time(:millisecond) - 1001}}
      assert {%{chosen: 0}, _} = play(late, [{:char, "a"}], @box)
    end

    test "the mouse and the bar" do
      list = list(for n <- 0..99, do: "Row #{n}")
      assert {%{chosen: 2} = list, [{:choose, :files, 2}]} = play(list, [{:mouse, :down, :left, 10, 45}], @box)
      # Two clicks on one row open it, and two rows with one click each do not.
      assert {_, [{:open, :files, 2}]} = play(list, [{:mouse, :down, :left, 10, 45}], @box)
      assert {_, [{:choose, :files, 3}, {:choose, :files, 2}]} = play(list, [{:mouse, :down, :left, 10, 65}, {:mouse, :down, :left, 10, 45}], @box)
      # The wheel, the bar, and then a click on what shows there. The chosen row stays.
      assert {%{chosen: 2} = list, []} = play(list, [{:mouse, :move, 10, 10}, {:wheel, :up_down, -2}, {:mouse, :down, :left, 195, 95}, {:mouse, :up, :left, 195, 95}], @box)
      assert {_, [{:choose, :files, 10}]} = play(list, [{:mouse, :down, :left, 10, 5}], @box)
      # Below the last row there is nothing.
      assert {_, []} = play(list(["one"]), [{:mouse, :down, :left, 10, 50}], @box)
      assert {_, []} = play(list([]), [{:mouse, :down, :left, 10, 10}, {:key, :down, :down}, {:char, "a"}], @box)
    end

    test "the tree has the rows that show and the chosen one, and a reader can take each of them" do
      {list, _} = play(list(for n <- 0..99, do: "Row #{n}"), keys([:down]) ++ [{:mouse, :move, 10, 10}, {:wheel, :up_down, -1.5}], @box)
      assert {:list, :files, "Files", opts, nodes} = ListBox.access(list, @box)
      refute opts[:focus]
      assert [{:item, {:files, 0}, "Row 0", first} | rows] = nodes
      assert {first[:box], first[:selected], first[:focus], first[:help]} == {nil, true, true, "1 of 100"}
      # The first one and the last one show in part.
      assert for({:item, {_, n}, _, opts} <- rows, do: {n, opts[:box]}) == [{4, {0, 0, 186, 10}}, {5, {0, 10, 186, 20}}, {6, {0, 30, 186, 20}}, {7, {0, 50, 186, 20}}, {8, {0, 70, 186, 20}}, {9, {0, 90, 186, 10}}]
      assert {:slider, {:files, :bar}, _, [_, _, value: {5, 0, 100}]} = List.last(rows)
      assert {%{chosen: 6}, [{:choose, :files, 6}]} = play(list, [{:access, :press, {:files, 6}}], @box)
      assert {%{chosen: 0} = shown, []} = play(list, [{:access, :show, {:files, 50}}, {:access, :press, {:files, 100}}], @box)
      assert "Row 50" in texts(ListBox.items(shown, @box, light()))
      assert {%{chosen: 0} = end_, []} = play(list, [{:access, :value, {:files, :bar}, 100}], @box)
      assert "Row 99" in texts(ListBox.items(end_, @box, light()))
      # Rows that the program took away.
      assert {:list, _, _, _, [{:item, {:files, 0}, "one", _}]} = ListBox.access(%{list | rows: {"one"}, chosen: 7}, @box)
    end

    test "100,000 rows make as many items and nodes as 100" do
      [few, many] = for n <- [100, 100_000], do: play(list(for n <- 1..n, do: "Row #{n}"), keys([:end]), @box) |> elem(0)
      for fun <- [&length(find(ListBox.items(&1, @box, light()), :layout)), &length(elem(ListBox.access(&1, @box), 4))], do: assert(fun.(few) == fun.(many))
    end
  end

  test "a menu bar and its menus" do
    box = {0, 0, 400, 30}
    menus = [{"File", [{:open, "Open", keys: "Ctrl+O"}, :line, {:save, "Save", disabled: true}, {:quit, "Quit", []}]}, {"View", [{:wrap, "Wrap", checked: true}]}]
    menu = MenuBar.new("Menu bar", id: :menu, menus: menus, from: :text)
    {:menu, :menu, "Menu bar", _, [{:menu_item, {:menu, 0}, "File", file}, {:menu_item, {:menu, 1}, "View", view}]} = MenuBar.access(menu, box)
    {{x, y, w, _}, {x2, y2, _, _}} = {file[:box], view[:box]}
    assert {x + w, file[:open], file[:focus]} == {x2, false, false}
    press = &{:mouse, :down, :left, &1 + 5, &2 + 5}

    # F10 and Alt go into the bar and out of it. Alt with another key, and AltGr, do not.
    alt = [{:key_at, :down, :left_alt}, {:key_at, :up, :left_alt}]
    assert {_, [focus: :menu]} = play(menu, keys([{:f, 10}]), box)
    assert {_, [focus: :menu]} = play(menu, alt, box)
    bar = %{menu | focus: true}
    for events <- [keys([{:f, 10}]), alt, keys([:escape])], do: assert({%{open: false}, [focus: :text]} = play(bar, events, box))
    for other <- [{:key_at, :down, :tab}, press.(200, 100), {:focus, false}], do: assert({_, []} = play(menu, List.insert_at(alt, 1, other), box))
    assert {_, []} = play(menu, [{:key_at, :down, :right_alt}, {:key_at, :up, :right_alt}], box)

    # The keys. The line is no entry, and one that is disabled does nothing.
    assert {%{at: 1, open: false}, []} = play(bar, keys([:right, :right, :left]), box)
    assert {%{open: true, hot: 0} = open, [{:menu, {:open, at, {_, 101}}}]} = play(bar, keys([:down]), box)
    assert at == file[:box]
    assert for(keys <- [[:down], [:down, :down], [:down, :down, :down], [:up], [:end], [:end, :home]], do: elem(play(open, for(key <- keys, do: {:menu, {:key, :down, key}}), box), 0).hot) == [2, 3, 0, 3, 3, 0]
    assert {%{open: false}, [{:menu, :close}, {:focus, :text}, {:press, :open}]} = play(open, [{:menu, {:key, :down, :enter}}], box)
    assert {%{open: true}, []} = play(open, [{:menu, {:key, :down, :down}}, {:menu, {:key, :down, :enter}}], box)
    assert {%{open: true, at: 1, hot: 0}, [{:menu, {:open, _, _}}]} = play(open, [{:menu, {:key, :down, :left}}], box)
    assert {%{open: false}, [{:menu, :close}, {:focus, :text}]} = play(open, [{:menu, {:key, :down, {:f, 10}}}], box)

    # The mouse: a press opens, a move to another title opens that one, and the press that closed the menu does not open it again.
    assert {%{open: true, at: 0, hot: nil} = open, [_]} = play(menu, [press.(x, y)], box)
    assert {%{open: true, at: 1}, [{:menu, {:open, _, _}}]} = play(open, [{:mouse, :move, x + 5, y + 5}, {:mouse, :move, x2 + 5, y2 + 5}], box)
    assert {%{open: false}, [{:focus, :text}, {:focus, :text}]} = play(open, [{:menu, :closed}, press.(x, y)], box)
    assert {%{open: true}, [_, {:menu, {:open, _, _}}, ]} = play(open, [{:menu, :closed}, press.(x2, y2)], box)
    late = &%{&1 | shut: System.monotonic_time(:millisecond) - 201}
    assert {%{open: true}, [{:menu, _}]} = open |> play([{:menu, :closed}], box) |> elem(0) |> late.() |> play([press.(x, y)], box)
    {:window, :root, "File", [], [{:menu, :menu, "File", _, entries}]} = MenuBar.open_access(open)
    assert [{:menu_item, {:menu, 0, 0}, "Open", first}, {:menu_item, {:menu, 0, 2}, "Save", save}, {:menu_item, {:menu, 0, 3}, "Quit", quit}] = entries
    assert {first[:help], save[:disabled], quit[:focus]} == {"Ctrl+O", true, false}
    {qx, qy, _, _} = quit[:box]
    assert {_, [{:menu, :close}, _, {:press, :quit}]} = play(open, [{:menu, {:mouse, :move, qx + 1, qy + 1}}, {:menu, {:mouse, :up, :left, qx + 1, qy + 1}}], box)

    # A reader
    assert {%{open: true, at: 1} = view, [_]} = play(menu, [{:access, :press, {:menu, 1}}], box)
    assert {%{open: false}, [{:menu, :close}, _]} = play(view, [{:access, :press, {:menu, 1}}], box)
    assert {%{at: 1, open: false}, []} = play(menu, [{:access, :focus, {:menu, 1}}], box)
    assert {_, [_, _, {:press, :wrap}]} = play(view, [{:menu, {:access, :press, {:menu, 1, 0}}}], box)
    # An entry or an event of a menu that is gone.
    assert {_, []} = play(view, [{:menu, {:access, :press, {:menu, 0, 3}}}], box)
    assert {_, []} = play(menu, [{:menu, {:key, :down, :enter}}, {:menu, {:char, " "}}], box)

    assert texts(MenuBar.items(menu, box, light())) == ["File", "View"]
    # The keys are a text of their own, and Wrap has its mark.
    assert Enum.reject(texts(MenuBar.open_items(open, light())), &(&1 == "")) == ["Open", "Ctrl+O", "Save", "Quit"]
    assert length(find(MenuBar.open_items(view, light()), :path)) == 1
  end

  # What `Vole.show/2` and `Vole.access/3` say about a picture and its nodes: they raise when one is wrong.
  defp takes!(items, nodes) do
    Vole.Drawing.make(items, size: {800, 600}, letters: false)
    Vole.Access.Tree.check!({:window, :root, "Test", [], nodes})
  end
  # One event after the other through `Controls.form/3`: `{controls, todo}`.
  defp form(controls, events, boxes) do
    Enum.reduce(events, {controls, []}, fn event, {controls, all} -> with({controls, todo} <- Controls.form(controls, event, boxes), do: {controls, all ++ todo}) end)
  end

  test "a menu gives the focus back to a field, and the selection there stays" do
    boxes = %{menu: {0, 0, 300, 30}, name: {0, 40, 200, 30}}
    field = Vole.Field.new(text: "one two three", focus: true) |> Vole.Field.select({4, 7})
    controls = [menu: MenuBar.new("Menu bar", menus: [{"Edit", [{:cut, "Cut", []}]}]), name: field]
    f10 = {:key, :down, {:f, 10}}
    for events <- [[f10, {:key, :down, :down}, {:menu, {:key, :down, :enter}}], [f10, f10], [f10, {:key, :down, :escape}], [{:mouse, :down, :left, 5, 5}, {:menu, :closed}]] do
      {controls, _} = form(controls, events, boxes)
      assert {Controls.focused(controls), Vole.Field.selection(controls[:name])} == {:name, {4, 7}}
    end
  end

  test "a box of any size: 0, under 0 and with a fraction" do
    controls = [
      menu: MenuBar.new("Menu bar", menus: [{"File", [{:quit, "Quit", []}]}]), rows: ListBox.new("Rows", rows: {"a", "b", "c"}, chosen: 1, focus: true), none: ListBox.new("None"),
      view: ScrollBar.new("View", all: 500), empty: ScrollBar.new("Empty"), add: Button.new("Add"), dark: CheckBox.new("Dark"), name: Vole.Field.new(), text: Vole.Field.new(lines: true)
    ]
    for w <- [-20, 0, 5, 100, 100.5], h <- [-20, 0, 3, 30, 50.5], y <- [40, 40.5] do
      boxes = Map.new(controls, fn {id, _} -> {id, {10, y, w, h}} end)
      takes!(Controls.items(controls, boxes, light()), Controls.access(controls, boxes, %{name: "Name", text: "Text"}))
      {controls, todo} = form(controls, [{:mouse, :move, 12, 41}, {:mouse, :down, :left, 12, 41}, {:mouse, :up, :left, 12, 41}, {:wheel, :up_down, -1.0}, {:access, :focus, :rows}, {:key, :down, :page_down}, {:key, :down, {:f, 10}}, {:key, :down, :down}], boxes)
      takes!(Controls.items(controls, boxes, light()), Controls.access(controls, boxes, %{name: "Name", text: "Text"}))
      # The place and the size of the menu are whole numbers.
      for {:menu, {:open, at, size}} <- todo, do: assert(%{} = Vole.Names.check!(:menu, popup: :main, at: at, side: :below, size: size))
    end
    # The same without `Controls.form/3`, and the bar does not stand beside a small box.
    for h <- [-20, 0, 3], do: assert({_, []} = play(ListBox.new("None", focus: true), keys([:down]), {0, 0, 100, h}))
    refute ScrollBar.on?(ScrollBar.new("View", all: 500), {10, 0, 5, 50}, 8, 10)
    # A click with a fraction in the box: row 1 goes from 78.5 to 106.5.
    assert {%{chosen: 1}, _} = play(ListBox.new("Rows", rows: {"a", "b", "c"}), [{:mouse, :down, :left, 20, 100}], {10, 50.5, 100, 90.5})
  end

  test "a control that goes away holds neither a key nor the mouse, and hears that Ctrl came up" do
    boxes = %{add: {0, 40, 80, 30}, view: {0, 80, 80, 100}, rows: {100, 80, 80, 100}, menu: {0, 0, 200, 30}}
    controls = [menu: MenuBar.new("Menu bar", menus: [{"File", [{:quit, "Quit", []}]}]), add: Button.new("Add", focus: true), view: ScrollBar.new("View", all: 1000), rows: ListBox.new("Rows", rows: List.to_tuple(Enum.to_list(1..50) |> Enum.map(&"#{&1}")))]
    ctrl = &{:key, &1, :ctrl}
    press = fn controls -> controls |> form(keys([:space]), boxes) |> elem(1) end
    {down, _} = form(controls, [ctrl.(:down)], boxes)
    # The page is another one, or the button is disabled, while Ctrl comes up.
    {gone, _} = form(down, [ctrl.(:up)], Map.delete(boxes, :add))
    assert press.(gone) == [press: :add]
    {off, _} = form(Keyword.update!(down, :add, &%{&1 | disabled: true}), [ctrl.(:up)], boxes)
    assert press.(Keyword.update!(off, :add, &%{&1 | disabled: false})) == [press: :add]
    # Ctrl went down while the button was not there.
    {shows, _} = form(controls, [ctrl.(:down)], Map.delete(boxes, :add))
    assert press.(shows) == []

    # The mouse holds a thumb, or a button, and the control goes away.
    for {id, x, y} <- [{:view, 75, 85}, {:rows, 175, 85}, {:add, 10, 50}] do
      {held, _} = form(controls, [{:mouse, :down, :left, x, y}], boxes)
      {gone, _} = form(held, [{:mouse, :up, :left, x, y}], Map.delete(boxes, id))
      {back, todo} = form(gone, [{:mouse, :move, x, y + 60}, {:mouse, :up, :left, x, y}], boxes)
      assert {todo, ScrollBar.top(back[:view], boxes.view), ScrollBar.top(back[:rows].bar, boxes.rows)} == {[], 0, 0}
    end

    # An open menu closes with its bar. When the system closed it, there is nothing to close.
    {open, _} = form(controls, keys([{:f, 10}, :down]), boxes)
    assert {[menu: %{open: false}, add: %{focus: true}, view: _, rows: _], [{:menu, :close}]} = form(open, [{:mouse, :move, 1, 1}], Map.delete(boxes, :menu))
    assert {[{:menu, %{open: false}} | _], []} = form(open, [{:menu, :closed}], Map.delete(boxes, :menu))
  end

  test "a key that repeats goes through a menu and runs nothing" do
    menu = MenuBar.new("Menu bar", id: :menu, focus: true, menus: [{"File", [{:new, "New", []}, {:open, "Open", []}]}])
    box = {0, 0, 300, 30}
    for key <- [:enter, :space] do
      assert {%{open: true, hot: 0}, [{:menu, {:open, _, _}}]} = play(menu, [{:key, :down, key}, {:key, :repeat, key}, {:menu, {:key, :repeat, key}}], box)
    end
    assert {%{open: true, hot: 1}, _} = play(menu, [{:key, :down, :down}, {:menu, {:key, :repeat, :down}}], box)
  end

  test "a menu with no entry, a bar with no menu, and fewer menus than before" do
    box = {0, 0, 300, 30}
    all = [:left, :right, :up, :down, :home, :end, :enter, :space]
    for menus <- [[{"Recent", []}], [{"Recent", [:line]}], []], focus <- [true, false], open <- [true, false], at <- [0, 3] do
      menu = MenuBar.new("Menu bar", id: :menu, menus: menus, focus: focus, open: open, at: at)
      {menu, todo} = play(menu, keys([{:f, 10} | all]) ++ for(key <- all, do: {:menu, {:key, :down, key}}) ++ [{:menu, {:mouse, :move, 5, 5}}, {:mouse, :move, 5, 5}, {:mouse, :down, :left, 5, 5}], box)
      for {:menu, {:open, at, size}} <- todo, do: assert(%{} = Vole.Names.check!(:menu, popup: :main, at: at, side: :below, size: size))
      takes!(MenuBar.items(menu, box, light()), [MenuBar.access(menu, box)])
      Vole.Drawing.make(MenuBar.open_items(menu, light()), letters: false)
      Vole.Access.Tree.check!(MenuBar.open_access(menu))
    end
    # F10 has nowhere to go, and Escape still leaves an open menu whose entries are gone.
    assert {_, []} = play(MenuBar.new("Menu bar", id: :menu), keys([{:f, 10}]), box)
    assert {%{open: false}, [{:menu, :close}, {:focus, :name}]} = play(MenuBar.new("Menu bar", id: :menu, open: true, from: :name), [{:menu, {:key, :down, :escape}}], box)
  end

  test "an entry of the menu before runs nothing in the next one" do
    menu = MenuBar.new("Menu bar", id: :menu, open: true, at: 1, menus: [{"File", [{:new, "New", []}]}, {"Edit", [{:delete, "Delete", []}]}])
    assert {^menu, []} = play(menu, [{:menu, {:access, :press, {:menu, 0, 0}}}, {:menu, {:access, :focus, {:menu, 0, 0}}}], {0, 0, 300, 30})
    assert {_, [_, _, {:press, :delete}]} = play(menu, [{:menu, {:access, :press, {:menu, 1, 0}}}], {0, 0, 300, 30})
  end

  # ---- Random events

  # CONTROLS_SEED=7,8 plays these seeds, such as the one of a failure.
  test "random events, boxes, rows and menus" do
    seeds = with(seed when seed != nil <- System.get_env("CONTROLS_SEED"), do: seed |> String.split(",") |> Enum.map(&String.to_integer/1), else: (_ -> for(_ <- 1..2, do: System.unique_integer([:positive]) + rem(System.os_time(), 1_000_000_000))))
    for seed <- seeds do
      :rand.seed(:exsss, {1, 2, seed})
      Enum.reduce(1..300, any_controls(), fn n, st ->
        change = any_change(st)
        try do
          st |> step(change) |> right!()
        rescue
          e -> reraise "CONTROLS_SEED=#{seed}, step #{n}, #{inspect(change, limit: 20)}: #{Exception.message(e)}", __STACKTRACE__
        end
      end)
    end
  end

  @rows [{}, {"one"}, {"ant", "Bee", "bat", "beetle", "Öl", ""}, List.to_tuple(for n <- 1..60, do: "Row #{n}")]
  @menus [
    [], [{"Recent", []}], [{"Lines", [:line, :line]}], [{"File", [{:open, "Open", keys: "Ctrl+O"}, :line, {:quit, "Quit", disabled: true}]}],
    [{"File", [{:open, "Open", []}]}, {"", []}, {"View", [:line, {:wrap, "Wrap", checked: true}, {:zoom, "Zoom", disabled: true}, {5, "5", []}]}]
  ]
  # popup: is the window of the menu open? down: which of Ctrl and Alt the person holds, and :mouse for its left button.
  defp any_controls do
    controls = [
      menu: MenuBar.new("Menu bar", menus: Enum.random(@menus)), rows: ListBox.new("Rows", rows: Enum.random(@rows), chosen: Enum.random([nil, 0])), view: ScrollBar.new("View", all: 700),
      add: Button.new("Add"), off: Button.new("Off", disabled: true), dark: CheckBox.new("Dark"), name: Vole.Field.new(text: "one two"), text: Vole.Field.new(text: "a\nb\nc", lines: true)
    ]
    controls = Enum.shuffle(if(:rand.uniform(3) == 1, do: Keyword.drop(controls, [:name, :text]), else: controls))
    %{controls: controls, boxes: Map.new(controls, fn {id, _} -> {id, any_box(id)} end), popup: false, down: []}
  end
  # Each one has a column of its own, because boxes do not stand one over the other.
  defp any_box(id), do: {250 * Enum.find_index([:menu, :rows, :view, :add, :off, :dark, :name, :text], &(&1 == id)) + Enum.random([0, 10, 33.5]), Enum.random([0, 60, 150.25, -10]), Enum.random([-30, 0, 3, 13, 80, 200, 200, 120.5]), Enum.random([-30, 0, 3, 20, 30, 100, 100, 99.75])}

  defp any_change(%{controls: controls} = st) do
    {id, control} = Enum.random(controls)
    case :rand.uniform(20) do
      1 -> {:box, id, Enum.random([:gone, nil, any_box(id), any_box(id), any_box(id)])}
      2 -> {:put, :rows, rows: Enum.random(@rows)}
      3 -> {:put, :menu, menus: Enum.random(@menus)}
      4 -> if(is_map_key(control, :disabled), do: {:put, id, disabled: not control.disabled}, else: {:put, :view, all: Enum.random([0, 50, 700, 333.3])})
      n when n < 8 and st.popup -> {:event, {:menu, any_event(st)}}
      8 -> {:event, {:menu, Enum.random([:closed, any_event(st)])}}
      # From a field into the menu and back, or else it is too rare.
      9 -> {:event, {:char, "b"}}
      n when n < 13 ->
        key = {:key, :down, if(controls[:menu].focus, do: Enum.random([:escape, :down, :enter]), else: {:f, 10})}
        {:event, if(st.popup, do: {:menu, key}, else: key)}
      _ -> {:event, any_event(st)}
    end
  end
  defp any_event(%{controls: controls, boxes: boxes}) do
    {id, _} = Enum.random(controls)
    {x, y, w, h} = boxes[id] || {0, 0, 50, 50}
    {x, y} = {floor(x + max(w, 1) * :rand.uniform()), floor(y + max(h, 1) * :rand.uniform())}
    node = Enum.random([id, id, {id, :rand.uniform(4) - 1}, {:menu, Enum.random(0..2), Enum.random(0..3)}, {:rows, 59}, {:rows, :bar}])
    key = Enum.random([:tab, :up, :down, :left, :right, :home, :end, :page_up, :page_down, :enter, :space, :escape, {:f, 10}, {:f, 10}, :shift, :ctrl, :alt, "A"])
    case :rand.uniform(12) do
      n when n < 5 -> {:key, Enum.random([:down, :down, :down, :repeat, :up]), key}
      5 -> {:mouse, :move, x, y}
      6 -> {:mouse, :down, Enum.random([:left, :left, :left, :right]), x, y}
      7 -> {:mouse, :up, :left, x, y}
      8 -> {:access, Enum.random([:press, :focus, :show]), node}
      9 -> Enum.random([{:access, :value, :view, 40}, {:access, :value, {:rows, :bar}, 100}, {:wheel, :up_down, Enum.random([-2.0, -0.3, 1.0])}])
      10 -> {:char, Enum.random(["b", "e", "Ö", " "])}
      11 -> {:key_at, Enum.random([:down, :up]), Enum.random([:left_alt, :left_alt, :tab])}
      12 -> Enum.random([{:mouse, :free}, {:focus, false}, {:focus, true}, {:size, 5, 5}, {:theme, :dark}, :new_card, {:factor, 1.5}])
    end
  end

  defp step(st, {:box, id, :gone}), do: %{st | boxes: Map.delete(st.boxes, id)}
  defp step(st, {:box, id, box}), do: %{st | boxes: Map.put(st.boxes, id, box)}
  defp step(st, {:put, id, new}), do: %{st | controls: Keyword.update!(st.controls, id, &struct!(&1, new))}
  defp step(%{controls: old, boxes: boxes} = st, {:event, event}) do
    st = if(event == {:menu, :closed}, do: %{st | popup: false}, else: st)
    {controls, todo} = Controls.form(old, event, boxes)
    st = Enum.reduce(todo, %{st | controls: controls, down: down(event, st.down)}, &todo!/2)
    assert {:open, st.popup} == {:open, controls[:menu].open}
    # No program changed them since, so the values themselves are right.
    if boxes[:rows], do: assert(controls[:rows].chosen in [nil | Enum.to_list(0..(tuple_size(controls[:rows].rows) - 1)//1)])
    for {id, control} <- controls do
      case control do
        # What had the focus before the menu has its selection again.
        %Vole.Field{focus: true} -> if(old[:menu].focus and boxes[id] && not match?({:mouse, _, _, _, _}, event) and not match?({:key, _, :tab}, event) and not match?({:access, _, _}, event), do: assert(Vole.Field.selection(control) == Vole.Field.selection(old[id])))
        %{held: held, down: down} -> assert({id, held and st.down -- [:mouse] == [], down != false and :mouse not in st.down} == {id, false, false})
        %{hold: hold} -> assert({id, hold != nil and :mouse not in st.down} == {id, false})
        %{bar: %{hold: hold}} -> assert({id, hold != nil and :mouse not in st.down} == {id, false})
        _ -> :ok
      end
    end
    st
  end

  defp down({:menu, {:key, _, _} = event}, down), do: down(event, down)
  defp down({:key, :up, key}, down), do: List.delete(down, key)
  defp down({:key, _, key}, down) when key in [:ctrl, :alt], do: Enum.uniq([key | down])
  defp down({:mouse, what, :left, _, _}, down), do: if(what == :down, do: Enum.uniq([:mouse | down]), else: List.delete(down, :mouse))
  defp down({:focus, _}, down), do: down -- [:ctrl, :alt]
  defp down(_, down), do: down

  # What `Controls.run/1` and a program do with it must work.
  defp todo!({:menu, :close}, st), do: %{st | popup: (assert(st.popup); false)}
  defp todo!({:menu, {:open, at, size}}, st) do
    Vole.Names.check!(:menu, popup: :main, at: at, side: :below, size: size)
    %{st | popup: true}
  end
  defp todo!({:press, id}, st) do
    entries = for {_, list} <- st.controls[:menu].menus, {entry, _, opts} <- list, !opts[:disabled], do: entry
    assert id in entries or (st.boxes[id] != nil and not st.controls[id].disabled)
    st
  end
  defp todo!({what, :rows, n}, st) when what in [:choose, :open], do: with(true <- (assert n in 0..(tuple_size(st.controls[:rows].rows) - 1)//1), do: st)
  defp todo!({:check, :dark, on}, st), do: with(true <- (assert st.controls[:dark].checked == on), do: st)
  defp todo!({:scroll, :view, top}, st), do: with(true <- (assert is_integer(top)), do: st)
  defp todo!(other, st), do: with(true <- (assert elem(other, 0) not in [:focus, :menu, :press, :choose, :open, :check, :scroll]), do: st)

  defp right!(%{controls: controls, boxes: boxes} = st) do
    assert length(for {id, %{focus: true}} <- controls, do: id) <= 1
    takes!(Controls.items(controls, boxes, light()), Controls.access(controls, boxes, %{name: "Name", text: "Text"}))
    if controls[:menu].open do
      Vole.Drawing.make(MenuBar.open_items(controls[:menu], light()), letters: false)
      Vole.Access.Tree.check!(MenuBar.open_access(controls[:menu]))
    end
    {view, rows} = {controls[:view], controls[:rows]}
    with {_, _, _, h} = box <- boxes[:view], do: assert(ScrollBar.top(view, box) in 0..ceil(max(view.all - max(h, 0), 0)))
    # The first and the last node of the list are rows that are there.
    with {_, _, _, _} = box when elem(box, 2) >= 0 and elem(box, 3) >= 0 <- boxes[:rows], {:list, _, _, _, nodes} = ListBox.access(rows, box), do: for({:item, {_, n}, text, _} <- nodes, do: assert(elem(rows.rows, n) == text))
    st
  end

  test "the whole demo with the keys only" do
    st = ControlsDemo.new()
    where = &Controls.focused(&1.controls)
    order = Enum.scan(1..6, st, fn _, st -> play(st, keys([:tab])) end) |> Enum.map(where)
    assert order == [:name, :add, :remove, :dark, :about, :rows]
    assert where.(play(st, back_tab())) == :about

    # A new row from the field, and then it goes away again.
    st = play(st, keys([:tab]) ++ [{:char, "o"}, {:char, "k"}] ++ keys([:tab, :space]))
    assert {elem(st.controls[:rows].rows, 100_000), st.controls[:rows].chosen, st.said} == {"ok", 100_000, "Added: ok"}
    st = play(st, keys([:tab, :enter]))
    assert {tuple_size(st.controls[:rows].rows), st.said} == {100_000, "Removed: ok"}
    assert play(st, keys([:tab, :space])).theme == :dark

    # The menu takes the keys and gives them back to the control of before.
    menu = play(st, keys([{:f, 10}, :right, :down, :down]))
    assert {where.(menu), menu.controls[:menu].open} == {:menu, true}
    few = play(menu, [{:menu, {:key, :down, :enter}}])
    assert {where.(few), tuple_size(few.controls[:rows].rows), few.said} == {:remove, 100, "100 rows"}
    # In the menu, a letter is not for the list, and Shift that comes up there is up in the field too.
    assert play(ControlsDemo.new(), keys([{:f, 10}]) ++ [{:char, "f"}]).controls[:rows].chosen == 0
    shift = play(few, keys([:shift, {:f, 10}, :down]) ++ [{:menu, {:key, :up, :shift}}, {:menu, {:key, :down, :escape}}] ++ keys([:tab]))
    assert where.(shift) == :dark

    # A list with no row: Remove is disabled, keeps the focus and does nothing. Tab goes on from there, and then does not come back.
    none = Enum.reduce(1..100, few, fn _, st -> play(st, keys([:space])) end)
    assert {none.controls[:rows].rows, none.controls[:remove].disabled, where.(none)} == {{}, true, :remove}
    assert none |> play(keys([:space])) |> where.() == :remove
    assert none |> play(keys([:tab]) ++ back_tab()) |> where.() == :add
  end

  test "Tab with no field: Shift turns it, it does not stop at the menu bar, and it starts when nothing has the focus" do
    boxes = %{menu: {0, 0, 400, 30}, a: {0, 40, 80, 30}, b: {0, 80, 80, 30}, c: {0, 120, 80, 30}}
    controls = [menu: MenuBar.new("Menu bar", menus: [{"File", [{:quit, "Quit", []}]}]), a: Button.new("A"), gone: Button.new("Gone"), b: Button.new("B", disabled: true), c: Button.new("C")]
    go = fn controls, events -> Enum.reduce(events, controls, &elem(Controls.form(&2, &1, boxes), 0)) end
    where = fn controls, events -> controls |> go.(events) |> Controls.focused() end
    at = &go.(controls, [{:access, :focus, &1}])
    assert {where.(controls, keys([:tab])), where.(controls, back_tab())} == {:a, :c}
    assert for(id <- [:a, :c], keys <- [keys([:tab]), back_tab()], do: where.(at.(id), keys)) == [:c, :c, :a, :a]
    assert {where.(at.(:c), keys([{:f, 10}])), where.(at.(:c), keys([{:f, 10}, :tab])), where.(at.(:c), keys([{:f, 10}, :escape]))} == {:menu, :a, :c}
    # Shift came up in another program. And one that has the focus is not in the window any more.
    controls = Keyword.replace!(controls, :b, Button.new("B"))
    assert where.(go.(controls, [{:access, :focus, :b}]), [{:key, :down, :shift}, {:focus, false}, {:focus, true}, {:key, :down, :tab}]) == :c
    assert where.(go.(controls, [{:access, :focus, :b}]), back_tab()) == :a
    assert {_, []} = Controls.form([menu: controls[:menu]], {:key, :down, :tab}, boxes)
    gone = Keyword.replace!(controls, :gone, Button.new("Gone", focus: true))
    assert {where.(gone, keys([:tab])), where.(gone, back_tab())} == {:a, :c}
  end

  test "an event that means nothing to the controls changes nothing" do
    st = ControlsDemo.new()
    for event <- [:new_card, :screens, {:access, :on}, {:state, :maximized}, {:scale, 1.5}, {:wheel, :left_right, 1.0}, {:mouse, :down, :right, 60, 100}, {:touch, :cancel}, {:drop, :leave}, {:menu, :closed}, {:menu, :new_card}, {:menu, {:size, 9, 9}}] do
      new = play(st, [event])
      assert {event, Controls.focused(new.controls), new.controls[:rows], new.said, new.theme} == {event, :rows, %{st.controls[:rows] | id: :rows, bar: new.controls[:rows].bar}, st.said, st.theme}
    end
  end

  test "each text has a contrast of 4.5 to 1, and each border, ring and mark 3 to 1" do
    light = fn color -> for(<<c <- Base.decode16!(color, case: :lower)>>, do: if(c / 255 <= 0.04045, do: c / 255 / 12.92, else: :math.pow((c / 255 + 0.055) / 1.055, 2.4))) |> Enum.zip_with([0.2126, 0.7152, 0.0722], &*/2) |> Enum.sum() end
    contrast = fn a, b -> [low, high] = Enum.sort([light.(a), light.(b)]); (high + 0.05) / (low + 0.05) end
    texts = for(text <- [:text, :hint], ground <- [:window, :back, :over], do: {text, ground, 4.5}) ++ [{:on_focus, :focus, 4.5}, {:text, :select, 4.5}]
    lines = for line <- [:edge, :focus], ground <- [:window, :back, :over], do: {line, ground, 3}
    for theme <- [:light, :dark], colors = Controls.colors(theme), {a, b, least} <- texts ++ lines do
      assert contrast.(colors[a], colors[b]) >= least, "#{theme}: #{a} on #{b} has #{contrast.(colors[a], colors[b])}"
    end
  end

  @tag skip: Vole.TestSetup.skip()
  test "Vole takes the picture and the tree in each state" do
    Vole.TestSetup.no_demo()
    start_supervised!(%{id: Hello, start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: Hello]]}, type: :supervisor})
    {:ok, _} = Vole.open(supervisor: Hello, window: false, size: {820, 560})
    st = ControlsDemo.new()
    dark = play(st, [{:theme, :dark}])
    for st <- [st, dark, play(st, [{:size, 640, 420}]), play(dark, keys([{:f, 10}, :down, :down])), play(st, keys([:end, :tab])), put_in(st.controls[:rows].rows, {})] do
      assert Vole.show(ControlsDemo.picture(st)) == :ok
      assert Vole.access(:main, ControlsDemo.tree(st), always: true) == :ok
      menu = st.controls[:menu]
      if menu.open, do: assert(Vole.access(:main, MenuBar.open_access(%{menu | id: :menu}), always: true) == :ok)
      assert {_, _, _} = Vole.read()
    end
    # The ring of the list in the light picture, and the window beside it in both.
    for {st, color} <- [{st, "1a66c9"}, {dark, "6aa9ff"}] do
      :ok = Vole.show(ControlsDemo.picture(st))
      {w, _, pixels} = Vole.read()
      assert <<r, g, b, _>> = binary_part(pixels, (200 * w + 16) * 4, 4)
      for {have, want} <- Enum.zip([r, g, b], :binary.bin_to_list(Base.decode16!(color, case: :lower))), do: assert(abs(have - want) <= 2)
    end
    Vole.close()
  end
end
