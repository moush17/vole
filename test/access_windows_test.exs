# The screen readers of Windows. On Linux only the part of the door that knows nothing of Windows (door/src/tree.h), with a program of its own and the sanitizers of the compiler.
# The bytes for the door need no window. The tests with a real reader (test/access.ps1) need Windows and `VOLE_SCREEN`, as in vole_test.exs.
# A press of a reader can bring the window to the front of the person at the machine, also when it opened without the focus. So these tests run only on a Windows desktop of their own, which no screen shows.
# The program that starts them makes it with `CreateDesktopW`, starts Elixir with its name in `STARTUPINFO.lpDesktop`, and gives the name in `VOLE_DESKTOP`. When this program is on another desktop, it ends with 71 before the first window.
Code.require_file("support/setup.ex", __DIR__)
Code.require_file("support/look.ex", __DIR__)
Process.whereis(ExUnit.Server) || ExUnit.start()

defmodule Vole.AccessWindowsTest do
  use ExUnit.Case
  alias Vole.Access.{Text, Tree, Windows}

  if :os.type() == {:unix, :linux} do
    @tag timeout: 120_000
    test "the door's copy of a tree and the ranges of its texts, beside a slow version" do
      program = Path.join(System.tmp_dir!(), "vole-tree-#{System.pid()}-#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm(program) end)
      flags = ~w(-std=c++20 -O1 -Wall -Wextra -Werror -fsanitize=address,undefined -fno-sanitize-recover=all)
      assert {"", 0} = System.cmd("c++", flags ++ ["door/src/tree_test.cpp", "-o", program], stderr_to_stdout: true)
      seed = :rand.uniform(1_000_000_000)
      assert {"ok, " <> _, 0} = System.cmd(program, ["#{seed}", "1000"], stderr_to_stdout: true)
    end
  end

  # ---- The bytes for the door

  defp any(list), do: Enum.random(list)
  defp font, do: with({:ok, font} <- Vole.Text.font(Path.join(__DIR__, "fonts/DejaVuSans.ttf")), do: font)

  # What `reader::Tree::apply` of the door makes of the bytes.
  defp apply_to(_, {nil, [], [], "", _}, old), do: old
  defp apply_to(tree, {nodes, texts, letters, _, _}, old) do
    <<fresh, root::64-little, focus::64-little, rest::binary>> = nodes
    old = if(fresh == 1, do: %{slots: %{}}, else: old)
    {texts, letters} = {Map.new(texts, fn {n, first, text, marks, rows} -> {n, {first, text, marks, rows}} end), Map.new(letters)}
    # Nothing goes that the door drops.
    sent = for {:node, n, _} <- parts(rest), do: n
    assert Enum.all?(Map.keys(texts) ++ Map.keys(letters), &(&1 in sent))
    assert length(Enum.uniq(sent)) == length(sent)
    # All nodes come before the lists of children, wherever they stand in the bytes, and what is gone comes last.
    slots = Enum.reduce(Enum.sort_by(parts(rest), &Enum.find_index([:node, :children, :gone], fn k -> k == elem(&1, 0) end)), old.slots, fn
      {:node, n, node}, slots ->
        was = slots[n] || %{text: nil, letters: nil, children: nil}
        text = if(Bitwise.band(node.flags, 4096) != 0, do: texts[n] || was.text || flunk("no text for a node"))
        Map.put(slots, n, Map.merge(node, %{text: text, letters: if(text, do: letters[n] || was.letters), children: was.children}))
      {:children, n, ids}, slots -> assert(Enum.all?(ids, &is_map_key(slots, &1))); put_in(slots[n].children, ids)
      {:gone, n}, slots -> assert(is_map_key(slots, n)); Map.delete(slots, n)
    end)
    assert root == tree.numbers[tree.root]
    %{root: root, focus: focus, slots: slots}
  end
  defp parts(""), do: []
  defp parts(<<1, n::64-little, role, flags::32-little, numbers::binary-size(56), from::64-little, to::64-little, a::32-little, b::32-little, name::binary-size(a), help::binary-size(b), rest::binary>>),
    do: [{:node, n, %{role: role, flags: flags, numbers: numbers, from: from, to: to, name: name, help: help}} | parts(rest)]
  defp parts(<<2, n::64-little, count::32-little, ids::binary-size(count * 8), rest::binary>>), do: [{:children, n, for(<<id::64-little <- ids>>, do: id)} | parts(rest)]
  defp parts(<<3, n::64-little, rest::binary>>), do: [{:gone, n} | parts(rest)]

  # A window with nodes in a random order under each other, and some with a text.
  defp some_tree(font) do
    {below, _} = Enum.reduce(Enum.shuffle(Enum.take_random(1..12, any(0..12))), {%{0 => []}, nil}, fn id, {all, _} ->
      parent = any(for(p <- Map.keys(all), rem(p, 4) != 1, do: p))
      {all |> Map.update!(parent, &[id | &1]) |> Map.put(id, []), nil}
    end)
    build = fn build, id ->
      opts = [box: any([nil, {id, 0, 10, 9.5}]), checked: any([nil, true, false, :mixed]), selected: any([nil, true, false]), open: any([nil, true, false]), disabled: any([true, false]), value: any([nil, {1, 0, 9}, {2.5, 0, 9}]), help: any([nil, "help é"]), live: any([true, false])]
      if rem(id, 4) == 1 do
        text = Enum.map_join(1..any(1..6), fn _ -> any(["a", " ", "\n", "مرحبا ", "👍🏽", "words "]) end)
        first = any([0, 0, 9])
        more = any([[text: text, rows: any([nil, [first + byte_size(text)]])], [layout: {any([5, 1.0e200]), 6, Vole.Text.layout(text, font: font, size: 20, width: 60)}, box: {0, 0, any([100, 90]), 60}], if(id == 1, do: [role: :none], else: [text: ""])])
        more = if(more[:role], do: [], else: more ++ [first: first, selection: any([nil, {first, first + byte_size(text)}, {first, first}])])
        more = if(more[:text] == "", do: Keyword.put(more, :selection, any([nil, {first, first}])), else: more)
        {if(id == 1, do: :text, else: :text_field), id, any(["A", "B"]), Keyword.merge(opts, more)}
      else
        {if(id == 0, do: :window, else: any([:group, :button, :radio, :list, :status, :dialog])), id, any(["A", "é\0"]), opts, for(child <- below[id], do: build.(build, child))}
      end
    end
    build.(build, 0) |> Tree.check!()
  end

  test "each change goes to the door, and its copy is the same as one of the whole tree" do
    font = font()
    Enum.reduce(1..1500, {nil, %{slots: %{}}, %{}}, fn n, {old, copy, marks} ->
      {tree, changes} = Tree.next(old, some_tree(font))
      changes = if(old == nil, do: :new, else: changes)
      {_, _, _, events, marks} = all = Windows.encode(old, tree, changes, marks)
      copy = apply_to(tree, all, copy)
      {_, _, _, first, whole} = fresh = Windows.encode(nil, tree, :new, %{})
      assert copy == apply_to(tree, fresh, nil), "after #{n} trees and #{inspect(changes)}"
      assert marks == whole
      # Each event names a node that is there, and the order is that of the changes.
      assert <<1, root::64-little, 0, 0::64>> = first
      assert root == tree.numbers[0]
      told = for <<what, number::64-little <- events>>, do: {what, number}
      assert Enum.all?(told, fn {what, number} -> what in 1..12 and is_map_key(tree.ids, number) or {what, number} == {0, 0} end)
      if changes != :new do
        want = %{focus: 0, children: 1, name: 2, value: 8, text: 9, part: 9, selection: 10, live: 11}
        assert for({w, n} <- told, w in Map.values(want), do: {w, n}) == for(c <- changes, w = want[elem(c, 0)], do: {w, if(w == 0, do: 0, else: tree.numbers[elem(c, 1)])})
      end
      if(any(1..40) == 1, do: {nil, %{slots: %{}}, %{}}, else: {tree, copy, marks})
    end)
  end

  test "of a long text, the door gets the part, and only the letters in it" do
    text = String.duplicate("Hello words of the line\n", 20_000)
    layout = Vole.Text.layout(text, font: font(), size: 15, width: 300)
    tree = fn caret, top -> Tree.check!({:window, 0, "W", [], [{:text_field, 1, "T", [text: text, layout: {0, -top, layout}, box: {0, 0, 300, 400}, selection: {caret, caret}]}]}) end
    {one, :new} = Tree.next(nil, tree.(0, 0))
    {_, [{number, 0, part, marks, rows}], [{number, letters}], _, known} = Windows.encode(nil, one, :new, %{})
    assert byte_size(part) < 262_145 and byte_size(marks) == byte_size(part) and known == %{1 => marks}
    assert rem(byte_size(letters), 24) == 0 and byte_size(letters) > 24 * 100
    assert <<0::32, 24::32-little, _::binary>> = rows
    # The caret is far from what shows.
    {two, changes} = Tree.next(one, tree.(24 * 19_000, 0))
    assert {_, [{^number, first, part, marks, <<0::32, _::binary>>}], [{^number, ""}], _, _} = Windows.encode(one, two, changes, known)
    assert first > 100_000 and byte_size(marks) == byte_size(part) and Text.marks(two.nodes[1]) == marks
  end
end

defmodule Vole.AccessReaderTest do
  use ExUnit.Case
  alias Vole.Access.{Text, Windows}
  alias Vole.Vk.Door
  import VoleTest.Look, only: [wait: 1]
  @moduletag timeout: 180_000
  @moduletag skip: !(System.get_env("VOLE_SCREEN") && System.get_env("VOLE_DESKTOP") && match?({:win32, _}, :os.type())) || Vole.TestSetup.skip()

  setup_all do
    {here, want} = {Door.test_access(0, 5, 0), System.get_env("VOLE_DESKTOP")}
    if here != want or here == "Default" do
      IO.puts("These tests run on the desktop #{inspect(here)} and not on #{want}, so they end here.")
      System.halt(71)
    end
    :ok
  end

  setup do
    Vole.TestSetup.no_demo()
    start_supervised!(%{id: Demo, start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: Demo]]}, type: :supervisor})
    [x, y | _] = System.get_env("VOLE_SCREEN") |> String.split(",") |> Enum.map(&String.to_integer/1)
    {:ok, vole} = Vole.open(supervisor: Demo, size: {640, 480}, at: {x + 80, y + 80}, focus: false, title: "Vole reader test", layer: System.get_env("VOLE_LAYER") == "1")
    %{vole: vole, hwnd: :sys.get_state(Vole).windows.main.hwnd}
  end

  # ---- The reader

  # It gets questions over a connection of its own machine, see test/access.ps1.
  defp reader do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, packet: 4, ip: {127, 0, 0, 1}])
    {:ok, number} = :inet.port(listen)
    port = Port.open({:spawn_executable, System.find_executable("powershell")}, [:binary, :hide, :exit_status, :stderr_to_stdout, args: ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", Path.join(__DIR__, "access.ps1"), "#{number}", "170"]])
    socket = case :gen_tcp.accept(listen, 30_000) do
      {:ok, socket} -> socket
      {:error, reason} -> flunk("the reader did not start: #{reason}, #{inspect(output(port))}")
    end
    :gen_tcp.close(listen)
    socket
  end
  defp output(port), do: (receive do {^port, {:data, text}} -> text <> output(port); {^port, {:exit_status, code}} -> "exit #{code}" after 0 -> "" end)

  defp ask(socket, question) do
    :ok = :gen_tcp.send(socket, for(part <- question, text = to_string(part), do: [<<byte_size(text)::32>>, text]))
    answer(socket)
  end
  defp answer(socket) do
    receive do
      {:tcp, ^socket, bytes} ->
        case for(<<size::32, text::binary-size(size) <- bytes>>, do: text) do
          ["event" | event] -> send(self(), {:event, event}); answer(socket)
          ["ok" | answer] -> {:ok, answer}
          ["error" | why] -> {:error, why}
        end
      {:tcp_closed, ^socket} -> flunk("the reader ended")
    after
      60_000 -> flunk("no answer of the reader")
    end
  end

  # `{control type, name, help, states, children}`, without the parts of the frame that Windows adds.
  defp tree(socket, hwnd) do
    {:ok, all} = ask(socket, ["tree", hwnd])
    [root] = all |> Enum.chunk_every(7) |> Enum.map(fn [deep | rest] -> {String.to_integer(deep), rest} end) |> nest(0)
    root
  end
  defp nest([{deep, [_id, type, name, help, _box, states]} | rest], deep) do
    {below, rest} = Enum.split_while(rest, fn {d, _} -> d > deep end)
    [{type, name, help, states, nest(below, deep + 1)} | nest(rest, deep)]
  end
  defp nest([], _), do: []

  defp give(tree), do: (:ok = Vole.access(:main, tree); :sys.get_state(Vole.Access); :ok)

  test "the root with its children, names, roles and states", %{hwnd: hwnd} do
    r = reader()
    # Before the first tree, the window is there with no children but its frame.
    assert {"Window", _, "", _, [{"TitleBar", _, _, _, _}]} = tree(r, hwnd)
    assert_receive {:vole, {:access, :on}}, 5000
    give({:window, :root, "Notes é", [], [
      {:button, :save, "Save", [box: {10, 10, 80, 30}, help: "Saves all"]},
      {:check, :bold, "Bold", [checked: true]},
      {:list, :files, "Files", [], [{:item, 1, "مرحبا", [selected: true]}, {:item, 2, "two 👍🏽", [selected: false, disabled: true]}]},
      {:slider, :zoom, "Zoom", [value: {2.5, 0, 10}, focus: true]},
      {:text_field, :page, "Page", [text: "Hello\nwords", selection: {2, 2}, box: {10, 50, 300, 100}]}
    ]})
    assert {"Window", "Notes é", "", _, [{"TitleBar", _, _, _, _} | nodes]} = tree(r, hwnd)
    assert nodes == [
      {"Button", "Save", "Saves all", "Invoke ScrollItem focusable", []},
      {"CheckBox", "Bold", "", "ScrollItem focusable offscreen toggle=On", []},
      {"List", "Files", "", "ScrollItem Selection focusable offscreen", [
        {"ListItem", "مرحبا", "", "ScrollItem focusable offscreen selected=True", []},
        {"ListItem", "two 👍🏽", "", "ScrollItem disabled focusable offscreen selected=False", []}
      ]},
      {"Slider", "Zoom", "", "ScrollItem focusable offscreen range=2.5/0/10/False", []},
      {"Edit", "Page", "", "ScrollItem Text focusable value=Hello\nwords/False", []}
    ]
  end

  # The node as Vole knows it, a node for the reader, and a question that must have an answer.
  defp known(id), do: :sys.get_state(Vole.Access).windows.main.tree.nodes[id]
  defp number(id), do: :sys.get_state(Vole.Access).windows.main.tree.numbers[id]
  defp find(r, hwnd, name), do: (assert([n] = ask!(r, ["find", hwnd, name])); assert(n != "", "no node #{name}"); n)
  defp ask!(r, question), do: (assert({:ok, answer} = ask(r, question)); answer)
  defp error(r, question), do: (assert({:error, [kind, code | _]} = ask(r, question)); {kind, code})
  defp numbers(text), do: for(n <- String.split(text), do: elem(Float.parse(n), 0))
  # The program hears `event`, and nothing else came before it. Windows can ask for the focus of the node before a press, also with `SetAutoSetFocus(0)`.
  defp hears(event) do
    heard = receive do {:vole, {:access, _, _} = heard} -> heard; {:vole, {:access, _, _, _} = heard} -> heard after 5000 -> flunk("the program did not hear #{inspect(event)}") end
    case heard do
      ^event -> :ok
      {:access, :focus, id} when id == elem(event, 2) -> hears(event)
      _ -> assert heard == event
    end
  end
  defp quiet do
    receive do
      {:vole, {:access, :focus, _}} -> quiet()
      {:vole, event} when elem(event, 0) == :access -> flunk("the program heard #{inspect(event)}")
    after 200 -> :ok end
  end

  defp on(hwnd), do: (r = reader(); ask!(r, ["window", hwnd]); assert_receive({:vole, {:access, :on}}, 5000); r)

  test "a reader presses, chooses and sets, and the program hears it", %{hwnd: hwnd} do
    r = on(hwnd)
    give({:window, :root, "W", [], [
      {:button, :save, "Save", []},
      {:button, :off, "Off", [disabled: true]},
      {:check, :bold, "Bold", [checked: :mixed]},
      {:radio, :left, "Left", [checked: false]},
      {:list, :files, "Files", [], [{:item, 1, "one", [selected: true]}, {:item, 2, "two", [selected: false]}, {:item, 3, "three", [open: false]}, {:item, 4, "four", [open: true]}]},
      {:slider, :zoom, "Zoom", [value: {2, 0, 10}]},
      {:progress, :done, "Done", [value: {2, 0, 10}]},
      {:text_field, :page, "Page", [text: "Hello"]}
    ]})
    [save, off, bold, left, one, two, three, four, zoom, done, page] = for name <- ~w(Save Off Bold Left one two three four Zoom Done Page), do: find(r, hwnd, name)
    for {question, event} <- [{["press", save], {:access, :press, :save}}, {["toggle", bold], {:access, :press, :bold}}, {["select", left], {:access, :press, :left}}, {["select", two], {:access, :press, 2}},
          {["add", two], {:access, :press, 2}}, {["expand", three], {:access, :press, 3}}, {["collapse", four], {:access, :press, 4}}, {["show", one], {:access, :show, 1}}] do
      ask!(r, question)
      hears(event)
    end
    for {question, event} <- [{["number", zoom, "7.5"], {:access, :value, :zoom, 7.5}}, {["value", page, "é 👍🏽"], {:access, :text, :page, "é 👍🏽"}}, {["value", page, ""], {:access, :text, :page, ""}}] do
      ask!(r, question)
      hears(event)
    end
    # It has this state already.
    for question <- [["select", one], ["expand", four], ["collapse", three]], do: ask!(r, question)
    # The node is off, it is not possible now, or a wrong argument.
    for {question, code} <- [{["press", off], "0x80040200"}, {["remove", one], "0x80131509"}, {["number", zoom, "11"], "0x80070057"}, {["number", zoom, "NaN"], "0x80070057"}, {["number", done, "3"], "0x80131509"},
          {["half", page], "0x80070057"}], do: assert({question, {"COMException", code}} == {question, error(r, question)})
    quiet()
    assert 0 == Door.test_access(hwnd, 1, number(:zoom))
    hears({:access, :focus, :zoom})
    assert ask!(r, ["selected", find(r, hwnd, "Files")]) == ["False", "one"]
    [files] = ask!(r, ["container", two])
    assert ask!(r, ["same", files, find(r, hwnd, "Files")]) == ["True"]
    # From node to node.
    for {from, way, to} <- [{one, "next", two}, {two, "before", one}, {files, "first", one}, {files, "last", four}, {one, "parent", files}], do: assert(ask!(r, ["same", hd(ask!(r, ["go", from, way])), to]) == ["True"])
    assert ask!(r, ["go", four, "next"]) == [""]
  end

  @page "Hello مرحبا بالعالم 123 end.\nTwo 👍🏽 and 👨‍👩‍👧 here, e\u0301 too\n\nThe last line of it"
  defp page(more) do
    font = with({:ok, font} <- Vole.Text.font(Path.join(__DIR__, "fonts/DejaVuSans.ttf")), do: font)
    {text, more} = Keyword.pop(more, :text, @page)
    {id, more} = Keyword.pop(more, :id, :page)
    {:window, :root, "W", [], [{:text_field, id, "Page", Keyword.merge([layout: {20, 30, Vole.Text.layout(text, font: font, size: 20, width: 200)}, box: {20, 30, 200, 400}, selection: {0, 0}, lines: true], more)}]}
  end
  # The parts of a text between the starts of a unit.
  defp units(node, unit), do: units(node, node.first, unit)
  defp units(node, at, unit) do
    case Text.next(node, at, unit) do
      ^at -> []
      to -> [binary_part(node.text, at - node.first, to - at) | units(node, to, unit)]
    end
  end

  test "a reader goes through a text by letter, word and line, and finds, sees and marks a part of it", %{hwnd: hwnd} do
    r = on(hwnd)
    give(page(selection: {6, 12}))
    page = find(r, hwnd, "Page")
    n = known(:page)
    assert tuple_size(n.rows) > 5
    for {name, unit} <- [{"Character", :letter}, {"Word", :word}, {"Line", :row}], do: assert(ask!(r, ["units", page, name]) == units(n, unit), name)
    assert ask!(r, ["units", page, "Paragraph"]) == ["Hello مرحبا بالعالم 123 end.\n", "Two 👍🏽 and 👨‍👩‍👧 here, e\u0301 too\n", "\n", "The last line of it"]
    assert ask!(r, ["units", page, "Document"]) == [@page]
    # The selection, in both directions.
    assert [mark] = ask!(r, ["selection", page])
    assert ask!(r, ["text", mark, -1]) == ["مرح"]
    give(page(selection: {12, 6}))
    assert [mark] = ask!(r, ["selection", page])
    assert ask!(r, ["text", mark, -1]) == ["مرح"] and ask!(r, ["text", mark, 2]) == ["مر"]
    # Places on the screen: the reader has the whole screen, and Vole the window.
    [_, _, _, _, box, _] = ask!(r, ["node", page])
    [left, top, 200.0, 400.0] = numbers(box)
    {left, top} = {left - 20, top - 30}
    # Windows gives whole pixels.
    boxes = for box <- ask!(r, ["boxes", mark]), do: numbers(box)
    want = for {x, y, w, h} <- Text.boxes(n, 6, 12), do: [x + left, y + top, w, h]
    assert length(boxes) == length(want) and Enum.all?(Enum.zip(List.flatten(boxes), List.flatten(want)), fn {a, b} -> abs(a - b) < 1 end), inspect({boxes, want})
    for {from, to, x, y, w, h} <- Text.letters(n), w > 0 do
      [place] = ask!(r, ["from", page, x + w / 2 + left, y + h / 2 + top])
      assert ask!(r, ["text", place, -1]) == [""]
      ask!(r, ["expand to", place, "Character"])
      assert ask!(r, ["text", place, -1]) == [binary_part(@page, from, to - from)]
    end
    # Steps, and ranges beside each other.
    [all] = ask!(r, ["document", page])
    [a] = ask!(r, ["clone", all])
    assert ask!(r, ["compare", a, all]) == ["True"]
    ask!(r, ["expand to", a, "Word"])
    assert ask!(r, ["text", a, -1]) == ["Hello "] and ask!(r, ["text", all, -1]) == [@page]
    assert ask!(r, ["compare", a, all]) == ["False"] and ask!(r, ["compare ends", a, "Start", all, "Start"]) == ["0"]
    assert ["-" <> _] = ask!(r, ["compare ends", a, "End", all, "End"])
    assert ask!(r, ["move", a, "Word", 2]) == ["2"] and ask!(r, ["text", a, -1]) == ["بالعالم "]
    assert ask!(r, ["move", a, "Word", -100]) == ["-2"] and ask!(r, ["text", a, -1]) == ["Hello "]
    assert ask!(r, ["end", a, "End", "Character", -1]) == ["-1"] and ask!(r, ["text", a, -1]) == ["Hello"]
    ask!(r, ["end to", a, "Start", all, "End"])
    assert ask!(r, ["text", a, -1]) == [""] and ask!(r, ["compare ends", a, "End", all, "End"]) == ["0"]
    # A word that is there, and none.
    for {what, back, any_case, want} <- [{"HELLO", "", "any case", 0}, {"👍🏽", "", "", nil}, {"مرحبا", "back", "", 6}, {"e", "back", "", nil}] do
      [found] = ask!(r, ["find text", all, what, back, any_case])
      assert [text] = ask!(r, ["text", found, -1])
      assert String.downcase(text) == String.downcase(what)
      if want == 0, do: assert(ask!(r, ["compare ends", found, "Start", all, "Start"]) == ["0"])
    end
    for what <- ["HELLO", "xyz"], do: assert(ask!(r, ["find text", all, what, "", ""]) == [""])
    # What a range knows of its text.
    assert ask!(r, ["read only", all]) == ["False"] and ask!(r, ["bold", all]) == ["True"]
    assert [element, "0"] = ask!(r, ["element", all])
    assert ask!(r, ["same", element, page]) == ["True"]
    [found] = ask!(r, ["find text", all, "👍🏽", "", ""])
    {at, size} = :binary.match(@page, "👍🏽")
    quiet()
    ask!(r, ["mark", page, "👍🏽"])
    hears({:access, :select, :page, {at, at + size}})
    assert {"COMException", "0x80131509"} == error(r, ["mark more", page, "👍🏽"])
    ask!(r, ["scroll to", page, "👍🏽"])
    hears({:access, :show, :page})
    # The text changes while the reader holds a range, and the range stays in the text.
    give(page(text: "é"))
    for range <- [found, all], do: assert(ask!(r, ["text", range, -1]) in [[""], ["é"]])
    assert ask!(r, ["units", page, "Character"]) == ["é"]
    give(page(text: ""))
    assert ask!(r, ["units", page, "Line"]) == [""] and ask!(r, ["boxes", all]) == []
    give({:window, :root, "W", [], [{:group, :page, "Page", []}]})
    assert {"ElementNotAvailableException", _} = error(r, ["text", all, -1])
  end

  test "of a text over 256 KB, a reader gets the part around the caret with the right places", %{hwnd: hwnd} do
    r = on(hwnd)
    line = "Hello مرحبا words of the line\n"
    text = String.duplicate(line, 15_000)
    tree = fn text, caret -> {:window, :root, "W", [], [{:text_field, :page, "Page", [text: text, first: 1000, selection: {1000 + caret, 1000 + caret}, lines: true]}]} end
    assert byte_size(text) > 400_000
    size = byte_size(line)
    give(tree.(text, 7_000 * size + 6))
    page = find(r, hwnd, "Page")
    n = known(:page)
    assert n.first > 1000 and byte_size(n.text) < byte_size(text)
    [all] = ask!(r, ["document", page])
    assert ask!(r, ["text", all, -1]) == [n.text]
    [caret] = ask!(r, ["selection", page])
    ask!(r, ["expand to", caret, "Word"])
    assert ask!(r, ["text", caret, -1]) == ["مرحبا "]
    ask!(r, ["mark", page, ""])
    from = 1000 + 7_000 * size + 6
    hears({:access, :select, :page, {from, from + byte_size("مرحبا ")}})
    # A letter more before the caret, and then the other end of the text.
    {head, tail} = {binary_part(text, 0, 7_000 * size + 6), binary_part(text, 7_000 * size + 6, 8_000 * size - 6)}
    give(tree.(head <> "é" <> tail, 7_000 * size + 8))
    [caret] = ask!(r, ["selection", page])
    ask!(r, ["expand to", caret, "Word"])
    assert ask!(r, ["text", caret, -1]) == ["éمرحبا "]
    give(tree.(text, byte_size(text)))
    [caret] = ask!(r, ["selection", page])
    assert ask!(r, ["move", caret, "Line", -1]) == ["-1"]
    ask!(r, ["expand to", caret, "Line"])
    assert ask!(r, ["text", caret, -1]) == [line]
  end

  test "the element at a point, and the rectangles", %{hwnd: hwnd} do
    r = on(hwnd)
    give({:window, :root, "W", [], [{:group, :all, "All", [box: {0, 0, 640, 480}], [{:button, :save, "Save", [box: {100, 100, 80, 30}]}, {:button, :over, "Over", [box: {150, 100, 80, 30}]}]}]})
    [_, _, _, _, box, _] = ask!(r, ["node", find(r, hwnd, "Save")])
    [x, y, w, h] = numbers(box)
    assert {w, h} == {80.0, 30.0}
    for {dx, dy, name} <- [{10, 10, "Save"}, {60, 10, "Over"}, {10, 60, "All"}] do
      [there] = ask!(r, ["at", x + dx, y + dy])
      assert [_, _, ^name | _] = ask!(r, ["node", there])
    end
  end

  # The program gives this tree, and the reader hears these events in any order, and no other. The two ways of a reader to listen do not wait for each other.
  defp tells(tree, want) do
    give(tree)
    for event <- want, do: assert_receive({:event, ^event}, 5000, "no #{inspect(event)}")
    Vole.say(:main, "the end")
    assert_receive {:event, ["say", "the end" | _]}, 5000
    refute_receive {:event, _}, 100
  end
  # Another process takes the messages of the reader, so each event is there as `{:event, [...]}`.
  defp events(r) do
    test = self()
    pid = spawn_link(fn -> receive(do: (:go -> events(r, test))) end)
    :ok = :gen_tcp.controlling_process(r, pid)
    send(pid, :go)
  end
  defp events(r, test) do
    receive do
      {:tcp, ^r, bytes} ->
        case for(<<size::32, text::binary-size(size) <- bytes>>, do: text) do
          ["event" | event] -> send(test, {:event, event})
          _ -> :ok
        end
        events(r, test)
      {:tcp_closed, ^r} -> :ok
    end
  end

  test "a reader hears what changes, and what the program says", %{hwnd: hwnd} do
    r = on(hwnd)
    ask!(r, ["listen", hwnd])
    ask!(r, ["listen more", hwnd])
    # No test window has the keyboard, so the door only acts as if.
    Door.test_access(hwnd, 2, 1)
    tree = fn more ->
      o = Map.merge(%{name: "Save", focus: :save, help: nil, off: false, on: false, one: true, two: false, open: false, value: 2, text: "Hello", caret: 0, box: {0, 0, 9, 9}, state: "Not saved", items: []}, Map.new(more))
      {:window, :root, "W", [], [
        {:button, :save, o.name, [focus: o.focus == :save, help: o.help, disabled: o.off, box: o.box]},
        {:check, :bold, "Bold", [checked: o.on, focus: o.focus == :bold]},
        {:list, :files, "Files", [], [{:item, 1, "one", [selected: o.one]}, {:item, 2, "two", [selected: o.two or not o.one, open: o.open]} | o.items]},
        {:slider, :zoom, "Zoom", [value: {o.value, 0, 10}]},
        {:text_field, :page, "Page", [text: o.text, selection: {o.caret, o.caret}]},
        {:status, :state, o.state, [live: true]}
      ]}
    end
    assert ask!(r, ["property", hwnd, 30174]) == ["False"]
    events(r)
    # A program can say something before it gives a tree.
    Vole.say(:main, "Loading")
    assert_receive {:event, ["say", "Loading" | _]}, 5000
    tells(tree.([]), [["children", "W", "ChildrenInvalidated"], ["focus", "Save"]])
    for {more, want, back} <- [
          {[focus: :bold], [["focus", "Bold"]], [["focus", "Save"]]},
          {[name: "Saved é"], [["Name", "Saved é", "Save", "Saved é"]], [["Name", "Save", "Saved é", "Save"]]},
          {[help: "Help"], [["HelpText", "Save", "", "Help"]], [["HelpText", "Save", "Help", ""]]},
          {[off: true], [["IsEnabled", "Save", "True", "False"]], [["IsEnabled", "Save", "False", "True"]]},
          {[on: true], [["ToggleState", "Bold", "0", "1"]], [["ToggleState", "Bold", "1", "0"]]},
          {[one: false], [["IsSelected", "one", "True", "False"], ["ElementRemovedFromSelection", "one"], ["IsSelected", "two", "False", "True"], ["ElementSelected", "two"]],
            [["IsSelected", "one", "False", "True"], ["ElementSelected", "one"], ["IsSelected", "two", "True", "False"], ["ElementRemovedFromSelection", "two"]]},
          {[two: true], [["IsSelected", "two", "False", "True"], ["ElementAddedToSelection", "two"]], [["IsSelected", "two", "True", "False"], ["ElementRemovedFromSelection", "two"]]},
          {[open: true], [["ExpandCollapseState", "two", "0", "1"]], [["ExpandCollapseState", "two", "1", "0"]]},
          {[value: 3.5], [["Value", "Zoom", "2", "3.5"]], [["Value", "Zoom", "3.5", "2"]]},
          {[text: "Hallo"], [["TextChanged", "Page"], ["Value", "Page", "Hello", "Hallo"]], [["TextChanged", "Page"], ["Value", "Page", "Hallo", "Hello"]]},
          {[caret: 3], [["TextSelectionChanged", "Page"]], [["TextSelectionChanged", "Page"]]},
          {[box: {5, 0, 9, 9}], [["BoundingRectangle", "Save", "System.Double[]", "System.Double[]"]], [["BoundingRectangle", "Save", "System.Double[]", "System.Double[]"]]},
          {[state: "Saved"], [["Name", "Saved", "Not saved", "Saved"], ["live", "Saved"]], [["Name", "Not saved", "Saved", "Not saved"], ["live", "Not saved"]]},
          {[items: [{:item, 3, "three", []}]], [["children", "Files", "ChildrenInvalidated"]], [["children", "Files", "ChildrenInvalidated"]]}
        ] do
      tells(tree.(more), want)
      tells(tree.([]), back)
    end
    Vole.say(:main, "Hello 👍🏽 مرحبا")
    assert_receive {:event, ["say", "Hello 👍🏽 مرحبا", "4", "2", "Vole.say"]}, 5000
  end

  test "a dialog says that it is one", %{hwnd: hwnd} do
    r = on(hwnd)
    give({:dialog, :root, "Sure?", [], []})
    assert ask!(r, ["property", hwnd, 30174]) == ["True"]
  end

  # ---- Things that end while a reader is there

  # All objects of the door that Windows and the readers hold.
  defp objects, do: Door.test_access(0, 0, 0)
  defp gone(r, question), do: assert({"ElementNotAvailableException", _} = error(r, question))
  # Windows gives the error of the door, or no way to press it.
  defp no_press(r, node), do: assert(error(r, ["press", node]) in [{"COMException", "0x80040201"}, {"InvalidOperationException", "0x80131509"}])
  defp hwnd, do: :sys.get_state(Vole).windows.main.hwnd
  # The names of the nodes that a reader finds in a window.
  defp names(r, hwnd), do: (for({type, name, _, _, _} <- elem(tree(r, hwnd), 4), type != "TitleBar", do: name))
  defp small(name), do: {:window, :root, "W", [], [{:button, :save, name, []}]}

  test "1,000 trees while a reader reads", %{hwnd: hwnd} do
    r = on(hwnd)
    ask!(r, ["listen", hwnd])
    tree = fn n ->
      items = for i <- Enum.take_random(1..30, rem(n, 20)), do: {:item, i, "#{i} of #{n}", [selected: rem(n, i) == 0]}
      {:window, :root, "W", [], [{:list, :files, "Files", [], items}, {:text_field, {:page, rem(div(n, 50), 2)}, "Page", [text: String.duplicate("words #{n} مرحبا\n", rem(n, 9) + 1), selection: {0, 0}]}]}
    end
    give(tree.(0))
    writer = Task.async(fn -> for n <- 1..1000, do: (give(tree.(n)); Process.sleep(5)) end)
    answers = Stream.repeatedly(fn ->
      all = ask(r, ["tree", hwnd])
      with {:ok, [page]} when page != "" <- ask(r, ["find", hwnd, "Page"]), do: [all, ask(r, ["units", page, "Word"])], else: (_ -> [all])
    end) |> Enum.take_while(fn _ -> Process.alive?(writer.pid) end) |> List.flatten()
    Task.await(writer)
    # A node that goes between two questions about its patterns has none any more.
    for {:error, [kind, _, why | _]} <- answers, do: assert(kind == "ElementNotAvailableException" or why =~ "Unsupported Pattern", why)
    assert Enum.count(answers, &match?({:ok, _}, &1)) > 10
    {:window, _, _, _, [{:list, _, _, _, items} | _]} = tree.(1000)
    assert names(r, hwnd) == ["Files", "Page"]
    assert [{"List", _, _, _, there}] = for({"List", _, _, _, _} = n <- elem(tree(r, hwnd), 4), do: n)
    assert length(there) == length(items) and Enum.all?(there, &(elem(&1, 1) =~ " of 1000"))
  end

  test "four threads call all methods of all objects while the tree changes, and no object stays", %{hwnd: hwnd} do
    Door.test_access(hwnd, 3, 1)
    assert_receive {:vole, {:access, :on}}, 5000
    tree = fn n ->
      {:window, :root, "W", [], [
        {:list, :files, "Files", [box: {0, 0, 300, 300}], for(i <- 1..(rem(n, 7) + 1), do: {:item, i, "one", [selected: rem(n, i) == 0, box: {0, i * 20, 300, 20}]})},
        {:check, :bold, "Bold", [checked: rem(n, 2) == 0]}, {:item, :part, "Part", [open: rem(n, 3) == 0, disabled: rem(n, 5) == 0]}, {:slider, :zoom, "Zoom", [value: {2, 0, 10}]}
      ] ++ elem(page(id: {:page, rem(div(n, 20), 2)}, text: Enum.at([@page, "", "é a"], rem(n, 3)), selection: if(rem(n, 3) == 0, do: {6, 12})), 4)}
    end
    give(tree.(0))
    writer = Task.async(fn -> Stream.iterate(1, &(&1 + 1)) |> Enum.each(fn n -> give(tree.(n)); Process.sleep(1) end) end)
    Door.test_access(hwnd, 3, 20_000)
    Task.shutdown(writer, :brutal_kill)
    asked = heard([])
    # Windows takes and frees objects with each event. Without one, their number can only go down.
    before = objects()
    assert Door.test_access(hwnd, 3, 5_000) <= before
    asked = heard(asked)
    assert Enum.any?(asked, &match?({:access, :press, _}, &1))
    for event <- asked do
      case event do
        {:access, what, _} when what in [:press, :focus, :show] -> :ok
        {:access, :value, :zoom, v} -> assert v >= 0 and v <= 10
        {:access, :text, {:page, _}, text} -> assert String.valid?(text)
        {:access, :select, {:page, _}, {from, to}} -> assert from in 0..byte_size(@page) and to in 0..byte_size(@page)
      end
    end
  end
  defp heard(all), do: (receive do {:vole, event} when elem(event, 0) == :access -> heard([event | all]) after 200 -> all end)

  test "nodes that are gone, and a window that closes while a reader holds it", %{hwnd: hwnd} do
    r = on(hwnd)
    w = fn more -> {:window, :root, "W", [], [{:button, :one, "One", []} | more]} end
    two = {:button, :two, "Two", []}
    give(w.([two]))
    {one, old} = {find(r, hwnd, "One"), find(r, hwnd, "Two")}
    give(w.([]))
    gone(r, ["node", old])
    assert ask!(r, ["go", old, "parent"]) == [""]
    no_press(r, old)
    assert ask!(r, ["go", one, "next"]) == [""]
    # The same id is another node for a reader.
    give(w.([two]))
    gone(r, ["node", old])
    new = find(r, hwnd, "Two")
    assert ask!(r, ["same", old, new]) == ["False"]
    ask!(r, ["press", new])
    hears({:access, :press, :two})
    # Another window comes and goes.
    {:ok, :other, _} = Vole.window(:other, size: {200, 100}, focus: false)
    assert_receive {:vole, :other, {:access, :on}}, 5000
    other = :sys.get_state(Vole).windows.other.hwnd
    :ok = Vole.access(:other, small("Save"))
    :sys.get_state(Vole.Access)
    save = find(r, other, "Save")
    :ok = Vole.close(:other)
    gone(r, ["node", save])
    no_press(r, save)
    assert names(r, hwnd) == ["One", "Two"]
    ask!(r, ["listen", hwnd])
    [root] = ask!(r, ["window", hwnd])
    :ok = Vole.close()
    for n <- [root, one, new], do: gone(r, ["node", n])
  end

  # Here, because Windows starts this menu only for the window in front. WM_SYSCOMMAND with SC_KEYMENU comes after F10, Alt and Alt+F, and the call stays in the loop of the menu until the menu ends.
  test "F10 and Alt start no menu of Windows that takes the next key" do
    {:ok, :front, _} = Vole.window(:front, size: {200, 100}, focus: true)
    hwnd = :sys.get_state(Vole).windows.front.hwnd
    for letter <- [0, ?f] do
      call = Task.async(fn -> user32("SendMessageW", [hwnd, 0x112, 0xF100, letter]) end)
      ended = Task.yield(call, 2000)
      # WM_CANCELMODE ends a menu.
      ended || user32("PostMessageW", [hwnd, 0x1F, 0, 0])
      assert ended == {:ok, 0}
    end
  end
  defp user32(name, args) do
    {calls, block, places} = Vole.Window.Windows.layout(Door.symbol("user32", name), args, "")
    {<<result::little-64>>, _} = Door.play(calls, block, places)
    result
  end

  test "all that a reader asked for goes away with the window, but for one object of the window", %{hwnd: hwnd} do
    before = objects()
    r = on(hwnd)
    give(small("Save"))
    for _ <- 1..40, do: {:ok, _} = ask(r, ["tree", hwnd])
    :ok = Vole.close()
    :gen_tcp.close(r)
    # Windows can keep the object of the window for good, with nothing of the tree in it.
    left = Enum.find(1..90, fn _ -> objects() <= before + 1 || (Process.sleep(1000); false) end)
    assert left, "#{before} objects before, and #{objects()} now"
  end

  test "after a crash of Vole or Vole.Access a reader goes on, and after three in a minute it finds an empty window", %{vole: vole, hwnd: hwnd} do
    r = on(hwnd)
    give(small("Save"))
    save = find(r, hwnd, "Save")
    ExUnit.CaptureLog.capture_log(fn ->
      # The new window has the tree of before, and nobody asks the program for it.
      Process.exit(vole, :kill)
      assert_receive {:vole, :new_card}, 15_000
      wait(fn -> is_pid(Process.whereis(Vole)) end)
      new = hwnd()
      :sys.get_state(Vole.Access)
      gone(r, ["node", save])
      ask!(r, ["press", find(r, new, "Save")])
      hears({:access, :press, :save})
      crash = fn event ->
        pid = Process.whereis(Vole.Access)
        Process.exit(pid, :kill)
        assert_receive {:vole, {:access, ^event}}, 5000
        wait(fn -> Process.whereis(Vole.Access) not in [nil, pid] end)
      end
      for n <- 1..2 do
        save = find(r, new, "Save")
        crash.(:on)
        # Its number is another one now. The reader still sees the last tree until the program gives a new one.
        give(small("Save"))
        gone(r, ["node", save])
        ask!(r, ["press", find(r, new, "Save")])
        hears({:access, :press, :save})
        assert names(r, new) == ["Save"], "after crash #{n}"
      end
      save = find(r, new, "Save")
      crash.(:on)
      assert_receive {:vole, {:access, :off}}, 5000
      gone(r, ["node", save])
      assert names(r, new) == []
      assert Vole.access(:main, small("B")) == :ok
      :sys.get_state(Vole.Access)
      assert names(r, new) == []
      refute_receive {:vole, {:access, :on}}, 100
    end)
  end

  test "after the last reader left, Vole works no more for it, and a new one starts it again", %{hwnd: hwnd} do
    r = on(hwnd)
    give(small("Save"))
    find(r, hwnd, "Save")
    ask!(r, ["listen", hwnd])
    ask!(r, ["listen more", hwnd])
    look = fn -> send(Vole.Access, {Windows, :look, 1}); :sys.get_state(Vole.Access).on end
    # It asks nothing, but it listens.
    Process.sleep(100)
    assert look.()
    refute_received {:vole, {:access, :off}}
    # It ends without a word to Windows. Another program on the machine can listen all the time, and that one does not count here.
    :gen_tcp.close(r)
    Door.test_access(hwnd, 4, 1)
    wait(fn -> not look.() end)
    Door.test_access(hwnd, 4, 0)
    assert_receive {:vole, {:access, :off}}
    assert Vole.access(:main, :wrong) == :ok
    r = on(hwnd)
    assert names(r, hwnd) == []
    give(small("Again"))
    assert names(r, hwnd) == ["Again"]
  end

  # A program with a window on another BEAM.
  @program ~S"""
  [x, y | _] = System.get_env("VOLE_SCREEN") |> String.split(",") |> Enum.map(&String.to_integer/1)
  me = self()
  true = Vole.Vk.Door.test_access(0, 5, 0) == System.get_env("VOLE_DESKTOP")
  spawn(fn ->
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, _} = Vole.open(supervisor: Demo, size: {300, 200}, at: {x + 80, y + 80}, focus: false, title: "Vole that ends", layer: System.get_env("VOLE_LAYER") == "1")
    send(me, {:window, :sys.get_state(Vole).windows.main.hwnd})
    receive do {:vole, {:access, :on}} -> :ok = Vole.access(:main, {:window, :root, "W", [], for(i <- 1..50, do: {:text_field, i, "Save", [text: "Hello"]})}) end
    Process.sleep(:infinity)
  end)
  receive do {:window, hwnd} -> hwnd after 30_000 -> :none end
  """

  test "the BEAM ends while a reader asks", %{hwnd: hwnd} do
    r = on(hwnd)
    give(small("Save"))
    paths = for path <- :code.get_path(), path != ~c".", arg <- [~c"-pa", path], do: arg
    for {m, f} <- [{:erlang, :halt}, {:init, :stop}] do
      {:ok, peer, _} = :peer.start(%{connection: :standard_io, args: paths, peer_down: :crash})
      on_exit(fn -> try do :peer.stop(peer) catch :exit, _ -> :ok end end)
      {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:elixir])
      {other, _} = :peer.call(peer, Code, :eval_string, [@program], 40_000)
      assert is_integer(other)
      ask!(r, ["window", other])
      wait(fn -> length(names(r, other)) == 50 end)
      ask!(r, ["listen", other])
      ref = Process.monitor(peer)
      :ok = :gen_tcp.send(r, for(part <- ["time", "1000", "tree", "#{other}"], do: [<<byte_size(part)::32>>, part]))
      Process.sleep(300)
      ExUnit.CaptureLog.capture_log(fn ->
        :peer.cast(peer, m, f, [0])
        assert_receive {:DOWN, ^ref, _, _, reason}, 20_000
        assert reason == {:exit_status, 0}, "#{m}.#{f}: #{inspect(reason)}"
      end)
      # Which error it is depends on the moment.
      assert {:error, _} = answer(r)
      assert names(r, hwnd) == ["Save"]
    end
  end
end
