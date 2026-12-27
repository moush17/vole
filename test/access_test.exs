# The trees for screen readers. A made-up system stands in place of the readers. The first tests have no window and no card, and the last ones need `VOLE_SCREEN`, as in vole_test.exs.
Code.require_file("support/setup.ex", __DIR__)
Code.require_file("support/look.ex", __DIR__)
Process.whereis(ExUnit.Server) || ExUnit.start()

# It tells the test all that it gets, and does what the test says: `send(Vole.Access, {:todo, list})`.
defmodule Vole.AccessTest.Reader do
  def new, do: (tell(:new); %{})
  def open(st, window), do: (tell({:open, window}); true = not is_map_key(st, window); Map.put(st, window, nil))
  def close(st, window), do: (tell({:close, window}); true = st == %{} or is_map_key(st, window); Map.delete(st, window))
  def update(st, window, tree, changes), do: (tell({:update, window, tree, changes}); true = is_map_key(st, window); Map.put(st, window, tree))
  def say(st, window, text), do: (tell({:say, window, text}); st)
  def event(st, {:todo, todo}), do: {todo, st}
  def event(_, :crash), do: raise("a fault of the reader")
  def event(st, _), do: {[], st}
  # The test can be over.
  defp tell(message), do: with(pid when pid != nil <- Process.whereis(:access_test), do: send(pid, message))
end

defmodule Vole.AccessTest do
  use ExUnit.Case
  alias Vole.Access.{Text, Tree}

  @roles [:group, :button, :check, :radio, :link, :list, :item, :tree, :menu, :menu_item, :tab, :slider, :progress, :image, :table, :row, :cell, :dialog, :status]
  @letters ["a", "b", " ", "  ", "\n", ".", "é", "م", "ر", "حبا ", "👍🏽", "👨‍👩‍👧", "日", "e\u0301", "🇩🇪", "3.5", "\r\n"]

  defp next(old, tree), do: Tree.next(old, Tree.check!(tree))
  defp any(list), do: Enum.random(list)
  defp text(n), do: Enum.map_join(1..n//1, fn _ -> any(@letters) end)

  # The changes of `Tree.next/2` on the old tree. Only what a change names comes from the new one, and `{:text, ...}` brings its own bytes.
  defp replay(old, changes, new) do
    nodes = Enum.reduce(changes, old.nodes, fn
      {:gone, id}, nodes -> Map.delete(nodes, id)
      {:children, id}, nodes ->
        nodes = if(is_map_key(nodes, id), do: put_in(nodes[id].children, new.nodes[id].children), else: nodes)
        fresh(new.nodes[id].children, id, nodes, new)
      {:name, id}, nodes -> put_in(nodes[id].name, new.nodes[id].name)
      {:value, id}, nodes -> put_in(nodes[id].value, new.nodes[id].value)
      {:state, id, which}, nodes -> put_in(nodes[id][which], new.nodes[id][which])
      {:selection, id}, nodes -> put_in(nodes[id].selection, new.nodes[id].selection)
      {:part, id}, nodes -> put_in(nodes[id], Map.merge(nodes[id], Map.take(new.nodes[id], [:text, :first])))
      {:text, id, from, was, is}, nodes ->
        update_in(nodes[id], fn node ->
          {at, size} = {from - node.first, byte_size(was)}
          <<head::binary-size(^at), ^was::binary-size(^size), tail::binary>> = node.text
          %{node | text: head <> is <> tail}
        end)
      {what, _}, nodes when what in [:focus, :live] -> nodes
    end)
    focus = with({_, id} <- List.keyfind(changes, :focus, 0), do: id, else: (_ -> old.focus))
    %{focus: focus, nodes: nodes}
  end
  # A node that is new brings itself and what is new below it. One that moved keeps all but its parent.
  defp fresh(ids, parent, nodes, new) do
    Enum.reduce(ids, nodes, fn id, nodes ->
      if is_map_key(nodes, id), do: put_in(nodes[id].parent, parent), else: fresh(new.nodes[id].children, id, Map.put(nodes, id, new.nodes[id]), new)
    end)
  end
  # The two places in the order, and the whole text of the program, are no news for a system.
  defp view(%{nodes: nodes, focus: focus}), do: %{focus: focus, nodes: Map.new(nodes, fn {id, node} -> {id, Map.drop(node, [:at, :index, :all])} end)}

  defp one(id) do
    opts = [box: any([nil, {0, id, 10, 10}, {0, id, 20, 10}]), checked: any([nil, true, :mixed]), selected: any([nil, true, false]), open: any([nil, true]), disabled: any([true, false, false]), value: any([nil, {1, 0, 9}, {2.5, 0, 9}]), help: any([nil, "help"]), live: any([true, false])]
    if rem(id, 5) == 0 do
      text = text(any(0..12))
      places = [0 | for({c, n} <- Enum.with_index(String.codepoints(text), 1), c != "", do: text |> String.codepoints() |> Enum.take(n) |> Enum.join() |> byte_size())]
      first = any([0, 0, 0, 7])
      {:text_field, id, any(["A", "B"]), [text: text, first: first, selection: any([nil, {first + any(places), first + any(places)}]), rows: any([nil, [first + any(places)]]), lines: any([true, false])] ++ opts}
    else
      {any(Enum.take(@roles, 1 + rem(id, 3))), id, any(["A", "B", "C"]), opts}
    end
  end
  # Each id stands under a random one before it.
  defp tree do
    ids = Enum.take_random(1..14, any(1..14))
    parents = Map.new(Enum.with_index(ids), fn {id, n} -> {id, if(n == 0, do: 0, else: any([0 | ids |> Enum.take(n) |> Enum.reject(&(rem(&1, 5) == 0))]))} end)
    build = fn build, parent -> for id <- Enum.shuffle(ids), parents[id] == parent, do: one(id) |> Tuple.insert_at(4, build.(build, id)) end
    focus = any([nil | ids])
    children = put_focus(build.(build, 0), focus)
    {:window, 0, "W", [], children}
  end
  defp put_focus(nodes, focus), do: for({role, id, name, opts, children} <- nodes, do: {role, id, name, if(id == focus, do: [{:focus, true} | opts], else: opts), put_focus(children, focus)})

  test "the changes on the old tree give the new one, and a number stays with its id" do
    {last, _} = Enum.reduce(1..3000, {nil, %{}}, fn _, {old, seen} ->
      {new, changes} = next(old, tree())
      if old != nil do
        assert view(replay(old, changes, new)) == view(new)
        assert changes == Enum.uniq(changes)
        for {id, n} <- new.numbers, old.nodes[id] != nil, do: assert((old.numbers[id] == n) == (old.nodes[id].role == new.nodes[id].role))
      else
        assert changes == :new
      end
      assert new.ids == Map.new(new.numbers, fn {id, n} -> {n, id} end) and Map.keys(new.numbers) == Map.keys(new.nodes)
      # Never the same number for another thing.
      seen = Enum.reduce(new.numbers, seen, fn {id, n}, seen -> assert Map.get(seen, n, id) == id; Map.put(seen, n, id) end)
      {new, seen}
    end)
    assert {^last, []} = {last, last |> then(&Tree.next(&1, Map.take(&1, [:root, :focus, :nodes, :texts]))) |> elem(1)}
  end

  test "letters, words and rows, and the marks after a change" do
    field = fn text -> next(nil, {:window, 0, "W", [], [{:text_field, 1, "T", text: text, lines: true, first: 0}]}) |> elem(0) end
    node = field.("Hi, you  two.\n\nمرحبا بالعالم 👨‍👩‍👧 end").nodes[1]
    walk = fn unit -> Stream.iterate(0, &Text.next(node, &1, unit)) |> Enum.take_while(&(&1 < byte_size(node.text))) end
    words = for {a, b} <- Enum.zip(walk.(:word), tl(walk.(:word)) ++ [byte_size(node.text)]), do: binary_part(node.text, a, b - a)
    assert words == ["Hi", ", ", "you  ", "two", ".\n", "\n", "مرحبا ", "بالعالم ", "👨‍👩‍👧 ", "end"]
    assert walk.(:row) == [0, 14, 15]
    assert length(walk.(:letter)) == String.length(node.text)
    for unit <- [:letter, :word, :row], all = walk.(unit), {a, b} <- Enum.zip(all, tl(all)), do: assert Text.prev(node, b, unit) == a
    for _ <- 1..2000 do
      {old, new} = {field.(text(any(0..20))), text(any(0..20))}
      cut = any([0, 0, String.length(new)])
      new = if(cut == 0, do: new, else: old.nodes[1].text <> new)
      {tree, changes} = next(old, {:window, 0, "W", [], [{:text_field, 1, "T", text: new, lines: true, first: 0}]})
      with {:text, 1, at, was, is} <- List.keyfind(changes, :text, 0) do
        marks = Text.marks(tree.nodes[1])
        assert Text.marks(tree.nodes[1], {at, was, is}, Text.marks(old.nodes[1])) == marks
        for {bit, unit} <- [{1, :letter}, {2, :word}] do
          places = for {m, i} <- Enum.with_index(:binary.bin_to_list(marks)), Bitwise.band(m, bit) != 0, do: i
          assert places == Stream.iterate(0, &Text.next(tree.nodes[1], &1, unit)) |> Enum.take_while(&(&1 < byte_size(new)))
        end
      end
    end
  end

  # The places come from the whole text here, and the library looks only near the caret.
  test "of a text over 256 KB, the part around the caret goes to a system" do
    long = for(_ <- 1..14_000, into: "", do: text(10))
    edges = fn text -> for {at, _} <- :binary.matches(text, ["\n", " "]), do: at + 1 end
    field = fn text, first, caret, rows -> {:window, 0, "W", [], [{:text_field, 1, "T", text: text, first: first, selection: {caret, caret}, rows: rows, lines: true}]} end
    first = 1000
    assert byte_size(long) > 400_000
    Enum.reduce(1..150, {nil, long, 0}, fn n, {old, text, caret} ->
      places = edges.(text)
      # Small steps, far jumps, and letters at the caret and before the part.
      {text, caret} = case any([:step, :step, :step, :jump, :type, :type, :head]) do
        :step -> {text, Enum.find(places, 0, &(&1 > caret + any([0, 5000, 20_000])))}
        :jump -> {text, any(places)}
        :type -> new = text(any([1, 3000])) <> " "; {binary_part(text, 0, caret) <> new <> binary_part(text, caret, byte_size(text) - caret), caret + byte_size(new)}
        :head -> {"é " <> text, caret + 3}
      end
      rows = if(rem(n, 3) == 0, do: nil, else: for(at <- edges.(text), do: at + first))
      {new, changes} = next(old, field.(text, first, caret + first, rows))
      node = new.nodes[1]
      {from, to} = {node.first - first, node.first - first + byte_size(node.text)}
      assert node.text == binary_part(text, from, to - from) and String.valid?(node.text) and to - from <= 262_144
      assert (from == 0 or caret - from >= 16_384) and (to == byte_size(text) or to - caret >= 16_384) and node.selection == {caret + first, caret + first}
      starts = if(rows, do: edges.(text), else: for({at, _} <- :binary.matches(text, "\n"), do: at + 1))
      assert Tuple.to_list(node.rows) == [from | for(at <- starts, at > from and (at < to or at == byte_size(text)), at <= to, do: at)] |> Enum.map(&(&1 + first))
      if old, do: assert(view(replay(old, changes, new)) == view(new)), else: assert(changes == :new)
      {new, text, caret}
    end)
    # Each byte as the edge of what the library looks at, and a text that is no UTF-8 near the caret, at its start and at its end.
    long = String.duplicate("مé日👍🏽", 40_000)
    for n <- 200_000..200_015, caret = n + Enum.find(0..3, &String.valid?(binary_part(long, 0, n + &1))), do: assert(String.valid?(next(nil, field.(long, 0, caret, nil)) |> elem(0) |> then(& &1.nodes[1].text)))
    for {text, at} <- [{<<0x80>> <> long, 0}, {long <> <<0xE2, 0x82>>, byte_size(long)}, {"ab" <> <<255>> <> "c", 2}, {<<0x82, 0xAC>>, 0}, {"a" <> <<0xF0>>, 1}],
      do: assert_raise(ArgumentError, ~r/the text is not UTF-8 at the place #{at}$/, fn -> next(nil, field.(text, 0, at, nil)) end)
  end

  # ---- One node

  defp alone(node), do: (next(nil, {:window, 0, "W", [], [node]}) |> elem(0)).nodes[elem(node, 1)]
  defp font do
    {:ok, font} = Vole.Text.font(Path.join(__DIR__, "fonts/DejaVuSans.ttf"))
    font
  end

  test "each role and each option" do
    for role <- [:text | @roles], do: assert(%{role: ^role, name: "A", parent: 0, at: 1, index: 0, text: nil} = alone({role, 1, "A", []}))
    for root <- [:window, :dialog], do: assert({%{root: "r", focus: nil, nodes: %{"r" => %{role: ^root, parent: nil}}}, :new} = next(nil, {root, "r", "", []}))
    options = [box: {-1, 2.5, 3, 0}, checked: :mixed, checked: false, selected: true, open: false, disabled: true, value: {0.5, 0, 1}, value: {3, 3, 3}, help: "é", live: true, lines: true]
    for {key, value} <- options, do: assert(alone({:group, 1, "", [{key, value}]})[key] == value)
    none = alone({:group, 1, "", []})
    assert alone({:group, 1, "", for({key, _} <- options ++ [text: 1, first: 1, selection: 1, rows: 1, layout: 1], do: {key, nil})}) == none
    assert next(nil, {:window, 0, "", [], [{:group, 1, "", [focus: false]}, {:group, 2, "", [focus: true]}]}) |> elem(0) |> Map.get(:focus) == 2
    # What a stranger wrote can be long.
    for {name, size} <- [{String.duplicate("a", 20_000), 16_384}, {"a" <> String.duplicate("é", 20_000), 16_383}] do
      node = alone({:group, 1, name, [help: name]})
      assert byte_size(node.name) == size and String.valid?(node.name) and node.help == node.name
    end
    # The order of the tree, and the places under the parent.
    {tree, :new} = next(nil, {:window, 0, "", [], [{:list, :a, "", [], [{:item, :b, "", []}, {:item, :c, "", []}]}, {:button, :d, "", []}]})
    assert for({id, n} <- Enum.sort_by(tree.nodes, &elem(&1, 1).at), do: {id, n.at, n.index, n.parent, n.children}) == [{0, 0, 0, nil, [:a, :d]}, {:a, 1, 0, 0, [:b, :c]}, {:b, 2, 0, :a, []}, {:c, 3, 1, :a, []}, {:d, 4, 1, 0, []}]
    assert Enum.sort_by(tree.numbers, &elem(&1, 1)) |> length() == 5
  end

  test "a password: only dots, and no error shows its text" do
    check = fn opts -> Vole.Access.Tree.check!({:window, :root, "W", [], [{:text_field, :p, "Password", opts}]}) end
    old = check.(password: true, text: "•••", selection: {3, 3})
    assert old.nodes[:p].password
    for opts <- [[password: true, text: "geheim"], [password: true, text: "••t"], [password: true, text: "geheim", lines: true], [password: true, text: ~c"geheim"], [text: "geheim", password: "geheim" != ""] ++ [:x],
                 %{text: "geheim"}, [password: true, text: "•", layout: {0, 0, Vole.Text.layout("geheim", font: Vole.Text.font!(Path.join(__DIR__, "fonts/DejaVuSans.ttf")))}], [text: "geheim" <> <<255>>], [text: "geheim", selection: {0, 90}]] do
      e = assert_raise ArgumentError, fn -> check.(opts) end
      refute Exception.message(e) =~ ~r/geheim|104, 101/
    end
    e = assert_raise ArgumentError, ~r/node of Vole.access is/, fn -> Vole.Access.Tree.check!({:window, :root, "W", [], [{:text_field, :p, [text: "geheim"]}]}) end
    refute Exception.message(e) =~ "geheim"
    assert_raise ArgumentError, ~r/only a :text_field/, fn -> Vole.Access.Tree.check!({:window, :root, "W", [], [{:text, :p, "", [password: true, text: "•"]}]}) end
    # The person wants to see the letters: it is another node then.
    {old, :new} = Vole.Access.Tree.next(nil, old)
    {new, changes} = Vole.Access.Tree.next(old, check.(text: "abc", selection: {3, 3}))
    assert {:gone, :p} in changes and new.numbers[:p] != old.numbers[:p]
    # Windows hears it as a flag of the node.
    {nodes, _, _, _, _} = Vole.Access.Windows.encode(nil, old, :new, %{})
    number = old.numbers[:p]
    [_, <<_, flags::32-little, _::binary>>] = :binary.split(nodes, <<1, number::64-little>>)
    assert Bitwise.band(flags, 8192) == 8192
  end

  test "a wrong tree raises with the node and the reason" do
    layout = Vole.Text.layout("Hello", font: font())
    button = {:button, :b, "B", []}
    deep = fn n -> Enum.reduce(n..2//-1, [], fn id, below -> [{:group, id, "", [], below}] end) end
    text = fn opts -> [{:text_field, :b, "B", opts}] end
    assert Tree.check!({:window, 1, "", [], deep.(64)}).nodes |> map_size() == 64
    assert Tree.check!({:window, 0, "", [], for(n <- 1..9999, do: {:item, n, "", []})}).nodes |> map_size() == 10_000
    for {children, why} <- [
          {[button, {:list, :l, "", [], [button]}], ":b of Vole.access: two nodes have this id"},
          {[{:button, nil, "B", []}], "nil of Vole.access: an id is any term but nil"},
          {[{:knob, :b, "B", []}], ":b of Vole.access: :knob is no role. The roles are \\[:window"},
          {[{:window, :b, "B", []}], ":b of Vole.access: the first node is a :window or a :dialog, and no other one is a :window"},
          {[{:button, :b, :b, []}], ":b of Vole.access: the name is UTF-8 text, and not :b"},
          {[{:button, :b, <<255>>, []}], ":b of Vole.access: the name is UTF-8 text"},
          {[{:button, :b, "B", [focus: true]}, {:button, {:c, 1}, "C", [focus: true]}], "{:c, 1} of Vole.access: it has the focus, and :b has it too"},
          {deep.(65), "65 of Vole.access: a tree has 64 levels at most"},
          {for(n <- 1..10_000, do: {:item, n, "", []}), "10000 of Vole.access: a tree has 10000 nodes at most"},
          {button, "0 of Vole.access: the children are a list, and not {:button"},
          {[{:button, :b, "B"}], "a node of Vole.access is {role, id, name, options} or .* and not {:button, :b, \"B\"} \\(in the node 0\\)"},
          {[nil], "a node of Vole.access is .* and not nil"},
          {[{:button, :b, "B", :no}], ":b of Vole.access: the options are a list of {name, value}, and not :no"},
          {[{:button, :b, "B", [:focus]}], ":b of Vole.access: the options are a list"},
          {[{:button, :b, "B", [size: 1]}], ":b of Vole.access: :size is no option. The options are \\[:box, :focus"},
          {[{:button, :b, "B", [{"box", 1}]}], ":b of Vole.access: \"box\" is no option"}
        ] ++ (for {key, value} <- [box: {1, 2, 3}, box: {1, 2, -3, 4}, box: {1.0e16, 2, 3, 4}, focus: 1, checked: :yes, selected: :mixed, open: 1, disabled: "no", value: {2, 0, 1}, value: {0, 1, 0}, value: 1, help: <<255>>, live: 1, lines: 1],
             do: {[{:button, :b, "B", [{key, value}]}], ":b of Vole.access: #{key}: is .* and not "}) ++ [
          {[{:button, :b, "B", [text: "a"]}], ":b of Vole.access: only a :text_field and a :text have text: or layout:"},
          {text.([]), ":b of Vole.access: a :text_field needs text: or layout:, or nobody can read it"},
          {[{:text, :b, "B", [rows: [0]]}], ":b of Vole.access: rows: needs text: or layout:"},
          {[{:text, :b, "B", [selection: {0, 0}]}], ":b of Vole.access: selection: needs text: or layout:"},
          {text.(text: ~c"a"), ":b of Vole.access: text: is a text$"},
          {text.(text: "a", first: -1), ":b of Vole.access: first: is a number of bytes"},
          {text.(text: "a", first: 0x4000000000000000), ":b of Vole.access: first: is a number of bytes"},
          {text.(text: "a", selection: 1), ":b of Vole.access: selection: is {from, to}"},
          {text.(text: "a", selection: {0, 2}), ":b of Vole.access: selection: is not in the text, which has the places 0 to 1"},
          {text.(text: "a", first: 5, selection: {5, 4}), ":b of Vole.access: selection: is not in the text, which has the places 5 to 6"},
          {text.(text: "é", selection: {1, 2}), ":b of Vole.access: selection: {1, 2} is inside of a character"},
          {text.(text: "é", selection: {2, 1}), ":b of Vole.access: selection: {2, 1} is inside of a character"},
          {text.(text: "a", rows: 1), ":b of Vole.access: rows: is a list of places"},
          {text.(text: "a", rows: [2]), ":b of Vole.access: rows: is a list of places where a character of the text starts, from 0 to 1"},
          {text.(text: "é", rows: [1]), ":b of Vole.access: rows: is a list of places"},
          {text.(text: "ab", rows: [0 | 1]), ":b of Vole.access: rows: is a list of places"},
          {text.(layout: layout), ":b of Vole.access: layout: is {x, y, layout}"},
          {text.(layout: {0, 0, "Hello"}), ":b of Vole.access: layout: is {x, y, layout}"},
          {text.(layout: [{0, 0, layout, 0}]), ":b of Vole.access: a list in layout: needs text:"},
          {text.(layout: {0, 0, layout}, text: "Hallo"), ":b of Vole.access: the layout at the place 0 has another text than text:"},
          {text.(layout: [{0, 0, layout, 0}, {0, 9, layout, 6}], text: "Hello Hell"), ":b of Vole.access: the layout at the place 6 has another text than text:"}
        ] do
      assert_raise ArgumentError, ~r/#{String.replace(why, ["{", "}"], &"\\#{&1}")}/, fn -> Tree.check!({:window, 0, "W", [], children}) end
    end
    assert_raise ArgumentError, ~r/the first node is a :window or a :dialog/, fn -> Tree.check!(button) end
    # The message stays short.
    long = String.duplicate("a", 100_000)
    assert %ArgumentError{message: message} = catch_error(Tree.check!({:window, long, long, [text: long, focus: long]}))
    assert byte_size(message) < 500
  end

  test "the last row has no end, or an empty one after it" do
    for {text, rows, stops} <- [{"ab\ncd", nil, [0, 3, 5]}, {"ab\n", nil, [0, 3]}, {"ab cd ef", [3], [0, 3, 8]}, {"ab cd ef", [6, 0, 3, 3], [0, 3, 6, 8]}, {"", nil, [0]}, {"a", nil, [0, 1]}] do
      node = alone({:text, 1, "", [text: text, first: 10, rows: rows && Enum.map(rows, &(&1 + 10))]})
      stops = Enum.map(stops, &(&1 + 10))
      stop = List.last(stops)
      assert Stream.iterate(10, &Text.next(node, &1, :row)) |> Enum.take(length(stops) + 1) == stops ++ [stop]
      assert Stream.iterate(stop, &Text.prev(node, &1, :row)) |> Enum.take(length(stops) + 1) == Enum.reverse(stops) ++ [10]
      for unit <- [:letter, :word], do: assert({Text.next(node, stop, unit), Text.prev(node, 10, unit)} == {stop, 10})
    end
  end

  test "the places in the window come from the layout, and only from the rows that show" do
    [one, two] = for text <- ["Hello words of a long line, مرحبا بالعالم and more", "two\nthree"], do: Vole.Text.layout(text, font: font(), size: 20, width: 200)
    text = one.text <> "\n" <> two.text
    second = byte_size(one.text) + 1
    {_, height} = Vole.Text.size(one)
    all = {0, 0, 1000, 1000}
    for {opts, parts, first} <- [{[layout: {100, 50, one}, box: all], [{one, 0, 50}], 0}, {[layout: {100, 50, one}, first: 7, box: all], [{one, 0, 50}], 7},
          {[text: text, layout: [{100, 50, one, 0}, {100, 50 + height, two, second}], box: all], [{one, 0, 50}, {two, second, 50 + height}], 0}] do
      node = alone({:text_field, 1, "", opts})
      assert Text.letters(node) == for({l, at, y} <- parts, {from, to, lx, ly, w, h} <- Vole.Text.letters(l), do: {from + at + first, to + at + first, lx + 100, ly + y, w, h})
      for {l, at, y} <- parts do
        for {from, to, lx, ly, w, h} <- Vole.Text.letters(l), px <- [lx, lx + w / 2, lx + w] do
          assert Text.at(node, {px + 100, ly + h / 2 + y}) == elem(Vole.Text.at(l, {px, ly + h / 2}), 0) + at + first
          boxes = for {bx, by, bw, bh} <- Vole.Text.boxes(l, from, to), do: {bx + 100, by + y, bw, bh}
          assert Text.boxes(node, from + at + first, to + at + first) == boxes
        end
      end
      # Above all rows and below them.
      assert Text.at(node, {0, -500}) == node.first
      assert Text.at(node, {5000, 5000}) in [node.first + byte_size(node.text), node.first + byte_size(node.text) - 1]
      # The caret has a place too, also at both ends.
      for {l, at, y} <- parts, byte <- [0, 1, byte_size(l.text)], {cx, cy, h, _} = Vole.Text.caret(l, byte), do: assert(Text.boxes(node, at + first + byte, at + first + byte) == [{cx + 100, cy + y, 0.0, h}])
    end
    # Two rows of the first layout, and the rows of the text stay.
    [_, {_, _, y, h, _, _}, {_, to, _, _, _, _} | _] = rows = Vole.Text.rows(one)
    assert length(rows) == 3
    node = alone({:text_field, 1, "", layout: {0, -y, one}, box: {0, 0, 200, h * 2}})
    assert tuple_size(node.rows) == length(rows)
    assert {elem(Enum.min(Text.letters(node)), 0), elem(Enum.max_by(Text.letters(node), &elem(&1, 1)), 1)} == {elem(Enum.at(rows, 1), 0), to}
    assert Text.boxes(node, 0, 1) == []
    for opts <- [[layout: {0, 5000, one}, box: {0, 0, 200, 100}], [layout: {0, 0, one}], [text: "Hello", box: all]] do
      node = alone({:text_field, 1, "", opts})
      assert {Text.letters(node), Text.boxes(node, 0, 3), Text.at(node, {1, 1})} == {[], [], nil}
    end
  end

  # ---- The process

  # `:main` has the handle 7. The events come to this process, as `Vole` gets them.
  defp start(on \\ true) do
    Process.register(self(), :access_test)
    :ets.new(Vole, [:named_table, :public])
    :ets.insert(Vole, {:window, 7})
    start_supervised!({Vole.Access, {self(), Vole.AccessTest.Reader}})
    assert_receive {:open, 7}
    # Without a window, the first start comes before the table.
    :ets.delete(Vole, :access_starts)
    assert_received :new
    if on, do: (todo(:on); assert_receive({:window, 7, :access, :on}))
  end
  defp todo(what), do: (send(Vole.Access, {:todo, List.wrap(what)}); :sys.get_state(Vole.Access))
  defp messages, do: (if(pid = Process.whereis(Vole.Access), do: :sys.get_state(pid)); all())
  defp all, do: (receive do m -> [m | all()] after 0 -> [] end)
  defp small(name \\ "Save"), do: {:window, :root, "W", [], [{:button, :save, name, []}]}

  test "with no reader, nothing happens and nothing is checked" do
    # Not even a table.
    assert {Vole.access(:main, :wrong), Vole.say(:main, 1)} == {:ok, :ok}
    assert Vole.access(:main, small(), always: true) == :ok
    assert_raise ArgumentError, ~r/a node of Vole.access is/, fn -> Vole.access(:main, :wrong, always: true) end
    assert_raise ArgumentError, "there is no window :a", fn -> Vole.access(:a, small(), always: true) end
    assert_raise ArgumentError, ~r/unknown keys \[:never\]/, fn -> Vole.access(:main, small(), never: true) end
    start(false)
    assert {Vole.access(:main, :wrong), Vole.access(:no, small()), Vole.access(:main, small(), always: true), Vole.say(:main, "a")} == {:ok, :ok, :ok, :ok}
    assert messages() == []
    todo(:on)
    assert messages() == [{:window, 7, :access, :on}]
    assert_raise ArgumentError, fn -> Vole.access(:main, :wrong) end
    for wrong <- [1, <<255>>], do: assert_raise(ArgumentError, "Vole.say takes UTF-8 text", fn -> Vole.say(:main, wrong) end)
    for call <- [&Vole.access(&1, small()), &Vole.say(&1, "a")], do: assert_raise(ArgumentError, "there is no window :no", fn -> call.(:no) end)
    :ok = Vole.access(:main, small())
    assert [{:update, 7, %{focus: nil}, :new}] = messages()
    # A second reader, and then both are gone.
    todo([:on, :off, :off])
    assert messages() == [{:window, 7, :access, :off}]
    assert Vole.access(:main, :wrong) == :ok and :sys.get_state(Vole.Access).windows.main.tree == nil
    # The next reader needs the tree again.
    todo(:on)
    assert messages() == [{:window, 7, :access, :on}]
    for {name, changes} <- [{"Save", :new}, {"Go", [{:name, :save}]}, {"Go", []}] do
      :ok = Vole.access(:main, small(name))
      assert [{:update, 7, _, ^changes}] = messages()
    end
    :ok = Vole.say(:main, String.duplicate("é", 10_000))
    assert [{:say, 7, said}] = messages()
    assert byte_size(said) == 16_384 and String.valid?(said)
  end

  test "the boxes of a window with scale: go to the reader in pixels" do
    start()
    tree = {:window, :root, "W", [], [{:button, :save, "Save", [box: {10, 20, 31, 11}]}]}
    for {row, box} <- [{{{:size, :main}, {480, 360}, 1.5}, {15, 30, 47, 17}}, {{{:size, :main}, {480, 360}}, {10, 20, 31, 11}}] do
      :ets.insert(Vole, row)
      :ok = Vole.access(:main, tree)
      assert [{:update, 7, %{nodes: nodes}, _}] = messages()
      assert nodes.save.box == box
    end
  end

  test "what a reader wants comes as an event, and never outside of the limits" do
    start()
    :ok = Vole.access(:main, {:window, :root, "W", [], [{:button, {:save, 1}, "Save", []}, {:slider, :size, "Size", [value: {2, 1, 5}]}, {:text_field, :page, "Text", [text: "aé日b", first: 100]}, {:text, :note, "Note", [text: "note"]},
      {:slider, :off, "Off", [value: {2, 1, 5}, disabled: true]}, {:text_field, :old, "Old", [text: "old", disabled: true]}]})
    assert_receive {:update, 7, %{numbers: n}, :new}
    # A new field of 7 bytes: a, é at 101, 日 at 103, b at 106.
    for {id, what, event} <- [
          {{:save, 1}, :press, {:press, {:save, 1}}}, {{:save, 1}, :focus, {:focus, {:save, 1}}}, {:root, :show, {:show, :root}}, {{:save, 1}, {:value, 1}, nil}, {{:save, 1}, {:text, "a"}, nil}, {{:save, 1}, {:select, {0, 0}}, nil},
          {:size, {:value, 3.5}, {:value, :size, 3.5}}, {:size, {:value, -1.0e300}, {:value, :size, 1}}, {:size, {:value, 9}, {:value, :size, 5}}, {:size, {:value, "3"}, nil},
          {:page, {:select, {101, 106}}, {:select, :page, {101, 106}}}, {:page, {:select, {105, 102}}, {:select, :page, {103, 101}}}, {:page, {:select, {-5, 1_000_000_000_000}}, {:select, :page, {100, 107}}}, {:page, {:select, {0.5, 1}}, nil},
          {:page, {:text, "new\n"}, {:text, :page, "new\n"}}, {:page, {:text, <<255>>}, nil}, {:page, {:text, 1}, nil},
          {:note, {:select, {1, 2}}, {:select, :note, {1, 2}}}, {:note, {:text, "a"}, nil},
          {:off, :press, nil}, {:off, {:value, 3}, nil}, {:off, :focus, {:focus, :off}}, {:old, {:text, "a"}, nil}, {:old, {:select, {0, 1}}, {:select, :old, {0, 1}}}, {:page, :jump, nil}, {:page, {:jump, 1}, nil}, {:page, "jump", nil}] do
      todo({:ask, n[id], what})
      assert messages() == if(event, do: [{:window, 7, :access, event}], else: [])
    end
    # A number that is no node, or no longer one.
    todo([{:ask, 0, :press}, {:ask, nil, :press}])
    :ok = Vole.access(:main, small())
    assert [{:update, 7, _, changes}] = messages()
    assert {:gone, {:save, 1}} in changes
    todo({:ask, n[{:save, 1}], :press})
    # Any message that is not for this process.
    send(Vole.Access, :hello)
    assert messages() == []
  end

  test "two windows, one that closes and one that opens again" do
    start()
    :ets.insert(Vole, [{{:name, :two}, 0, self(), %{}}, {{:window, :two}, 8}])
    Vole.Access.open(:two, 8)
    assert [{:open, 8}, {:window, 8, :access, :on}] = messages()
    for {name, title} <- [main: "A", two: "B"], do: :ok = Vole.access(name, small(title))
    assert [{:update, 7, a, :new}, {:update, 8, b, :new}] = messages()
    # The same id in both, and each has its own number.
    assert a.numbers[:save] != b.numbers[:save]
    todo([{:ask, a.numbers[:save], :press}, {:ask, b.numbers[:save], :press}])
    :ok = Vole.say(:two, "Hi")
    assert messages() == [{:window, 7, :access, {:press, :save}}, {:window, 8, :access, {:press, :save}}, {:say, 8, "Hi"}]
    # It opens again with another handle, and the tree goes along. While it has no handle, the last tree waits.
    :ets.delete(Vole, {:window, :two})
    Vole.Access.closed(8)
    :ok = Vole.access(:two, small("C"))
    :ok = Vole.say(:two, "nobody hears it")
    todo({:ask, b.numbers[:save], :press})
    Vole.Access.open(:two, 9)
    assert [{:close, 8}, {:open, 9}, {:update, 9, %{nodes: %{save: %{name: "C"}}}, :new}] = messages()
    # The program looks into the table before this process hears of the new handle, or it saw the old one.
    Vole.Access.closed(9)
    :ets.insert(Vole, {{:window, :two}, 10})
    :ok = Vole.access(:two, small("D"))
    Vole.Access.open(:two, 10)
    assert [{:close, 9}, {:open, 10}, {:update, 10, %{nodes: %{save: %{name: "D"}}}, :new}] = messages()
    :ets.insert(Vole, {{:window, :two}, 9})
    :ok = Vole.access(:two, small("E"))
    assert messages() == [{:window, 10, :access, :on}]
    # It closes for good. The message about it still waits, so the call is no error.
    for key <- [{:window, :two}, {:name, :two}], do: :ets.delete(Vole, key)
    Vole.Access.closed(10)
    Vole.Access.forget(:two)
    send(self(), {:vole, :two, :closed})
    assert {Vole.access(:two, small()), Vole.say(:two, "a")} == {:ok, :ok}
    # Two processes sent these, so either can be first.
    assert Enum.sort(messages()) == [{:close, 10}, {:vole, :two, :closed}]
    assert_raise ArgumentError, "there is no window :two", fn -> Vole.access(:two, small()) end
    assert Map.keys(:sys.get_state(Vole.Access).windows) == [:main]
    # `Vole` crashed: all handles are new, and the tree of the program stays.
    :ets.insert(Vole, {:window, 11})
    Vole.Access.window(11)
    assert [{:close, 7}, {:open, 11}, {:update, 11, %{nodes: %{save: %{name: "A"}}}, :new}] = messages()
    # `Vole` ended.
    Vole.Access.window(nil)
    assert messages() == [{:close, 11}] and :sys.get_state(Vole.Access).windows == %{}
  end

  test "of the trees that wait, only the last one of each window counts" do
    start()
    :ets.insert(Vole, [{{:name, :two}, 0, self(), %{}}, {{:window, :two}, 8}])
    Vole.Access.open(:two, 8)
    messages()
    :sys.suspend(Vole.Access)
    for n <- 1..20, name <- [:main, :two], do: :ok = Vole.access(name, small("#{n}"))
    :sys.resume(Vole.Access)
    assert [{:update, 7, %{nodes: %{save: %{name: "20"}}}, :new}, {:update, 8, %{nodes: %{save: %{name: "20"}}}, :new}] = messages()
  end

  test "after a crash the program hears :on again, and after three in a minute the readers are off" do
    start()
    :ok = Vole.access(:main, small())
    assert_receive {:update, 7, %{numbers: numbers}, :new}
    messages()
    log = ExUnit.CaptureLog.capture_log(fn ->
      crash = fn ->
        pid = Process.whereis(Vole.Access)
        ref = Process.monitor(pid)
        send(pid, :crash)
        assert_receive {:DOWN, ^ref, _, _, _}
        VoleTest.Look.wait(fn -> Process.whereis(Vole.Access) not in [nil, pid] end)
        messages()
      end
      for _ <- 1..2 do
        assert crash.() == [:new, {:open, 7}, {:window, 7, :access, :on}]
        :ok = Vole.access(:main, small())
        assert [{:update, 7, new, :new}] = messages()
        # A reader that kept a number of before finds nothing.
        assert Enum.all?(new.numbers, fn {_, n} -> n > Enum.max(Map.values(numbers)) end)
      end
      # The system forgets the window.
      assert crash.() == [:new, {:close, 7}, {:window, 7, :access, :on}, {:window, 7, :access, :off}]
      assert Vole.access(:main, :wrong) == :ok
      send(Vole.Access, {:todo, [:on]})
      assert messages() == []
    end)
    assert log =~ "the part of Vole for screen readers crashed again and again, so it is off now"
  end

  # ---- The examples

  # Runs the example of `Vole.access/2` with a window of 800 x 600. The function gets the last tree of the system for the changes that it waits for.
  defp example do
    {:docs_v1, _, _, _, _, _, docs} = Code.fetch_docs(Vole)
    {_, _, _, %{"en" => doc}, _} = List.keyfind(docs, {:function, :access, 3}, 0)
    [code] = Regex.run(~r/^    defmodule Notes do.*?^    end$/ms, doc)
    [{notes, _}] = Code.compile_string(code)
    on_exit(fn -> :code.purge(notes); :code.delete(notes) end)
    {notes, %{layout: Vole.Text.layout("Hello\nwords", font: font(), size: 20, width: 760), caret: 0}}
  end
  defp read(changes), do: (receive do {:update, _, tree, ^changes} -> tree after 5000 -> flunk("no tree with #{inspect(changes)}, but #{inspect(for {:update, _, _, changes} <- all(), do: changes)}") end)
  # A reader finds the button by its name, reads the field, moves its caret and presses the button.
  defp use_example do
    tree = read(:new)
    [{:save, %{role: :button, disabled: false}}] = Enum.filter(tree.nodes, fn {_, n} -> n.name == "Save" end)
    page = tree.nodes[tree.focus]
    assert {page.name, page.text, page.rows, page.lines} == {"Text", "Hello\nwords", {0, 6}, true}
    assert [{x, y, w, h}] = Text.boxes(page, 0, 5)
    assert x == 20 and y == 50 and w > 20 and w < 80 and h > 15
    assert tree.nodes.state.name == "Not saved"
    todo({:ask, tree.numbers.page, {:select, {0, Text.next(page, 0, :row)}}})
    assert read([{:selection, :page}]).nodes.page.selection == {6, 6}
    todo({:ask, tree.numbers.save, :press})
    assert read([{:name, :state}, {:state, :save, :disabled}, {:live, :state}]).nodes.state.name == "Saved"
    # It is disabled now.
    todo({:ask, tree.numbers.save, :press})
  end

  test "a reader presses the button of the example in the docs" do
    start()
    {notes, page} = example()
    program = Task.async(fn -> notes.loop(page, false) end)
    # In place of `Vole`.
    relay = spawn_link(fn ->
      Stream.repeatedly(fn ->
        {:done, [main: event]} = Vole.Access.event(receive(do: (m -> m)), %{windows: %{main: %{hwnd: 7}, two: %{hwnd: 8}}})
        send(program.pid, {:vole, event})
      end) |> Stream.run()
    end)
    :sys.replace_state(Vole.Access, &%{&1 | to: relay})
    use_example()
    send(program.pid, {:vole, :close})
    assert Task.await(program) == {%{page | caret: 6}, true}
    # Its trees are right with no reader too.
    todo(:off)
    for saved <- [true, false], do: assert(Vole.access(:main, notes.tree(page, saved), always: true) == :ok)
    # The one of the README.
    [_, code] = Regex.run(~r/## Screen readers.*?```elixir\n(.*?)```/s, File.read!(Path.join(__DIR__, "../README.md")))
    :sys.replace_state(Vole.Access, &%{&1 | to: nil})
    todo(:on)
    send(self(), {:vole, {:access, :press, :save}})
    assert {:save, _} = Code.eval_string(code)
    assert read(:new).nodes.page.text == "Hello"
  end

  # ---- The times

  # The limits are 5 times what the machine of the first measurements needs.
  test "9,999 items become rows in a moment" do
    tree = fn role -> {:window, 0, "W", [], for(i <- 1..9999, do: {role, i, "", []})} end
    {old, :new} = next(nil, tree.(:item))
    {time, {_, changes}} = :timer.tc(fn -> next(old, tree.(:row)) end)
    assert length(changes) == 10_000 and time < 1_000_000
  end

  test "one name in a tree of 10,000 nodes, and a caret in a text of 1 MB" do
    start()
    middle = fn trees ->
      Vole.access(:main, hd(trees))
      read(:new)
      times = for tree <- tl(trees), do: elem(:timer.tc(fn -> Vole.access(:main, tree); receive(do: ({:update, _, _, [_]} -> :ok)) end), 0)
      Enum.at(Enum.sort(times), div(length(times), 2)) / 1000
    end
    assert middle.(for n <- 1..10, do: {:window, 0, "W", [], for(i <- 1..9999, do: {:item, i, if(i == 5000, do: "Name #{n}", else: "File number #{i}"), [box: {0, i * 24, 200, 24}]})}) < 100
    text = String.duplicate("Hello words of the line, and more text here goes on and on.\n", 17_000)
    layout = Vole.Text.layout(text, font: font(), size: 15, width: 300)
    rows = for {from, _, _, _, _, _} <- Vole.Text.rows(layout), do: from
    for more <- [[layout: {0, -20_000, layout}], [text: text, rows: rows]] do
      todo([:off, :on])
      assert middle.(for n <- 4000..4030, do: {:window, 0, "W", [], [{:text_field, 1, "T", [box: {0, 0, 300, 900}, selection: {n * 60, n * 60}] ++ more}]}) < 10
    end
  end
end

# The same with windows of the system, and with all of `Vole` between the program and the made-up system.
defmodule Vole.AccessWindowTest do
  use ExUnit.Case
  import VoleTest.Look, only: [wait: 1]
  @moduletag skip: !System.get_env("VOLE_SCREEN") || Vole.TestSetup.skip()

  setup do
    Vole.TestSetup.no_demo()
    Process.register(self(), :access_test)
    start_supervised!(%{id: Demo, start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: Demo]]}, type: :supervisor})
    open()
  end
  defp open do
    [x, y | _] = System.get_env("VOLE_SCREEN") |> String.split(",") |> Enum.map(&String.to_integer/1)
    {:ok, vole} = Vole.open(supervisor: Demo, size: {400, 300}, at: {x + 80, y + 80}, focus: false, layer: System.get_env("VOLE_LAYER") == "1")
    # The made-up system in place of the one of Vole.
    :ok = Supervisor.terminate_child(Vole.Helpers, Vole.Access)
    :ok = Supervisor.delete_child(Vole.Helpers, Vole.Access)
    {:ok, _} = Supervisor.start_child(Vole.Helpers, {Vole.Access, {Vole, Vole.AccessTest.Reader}})
    :ets.delete(Vole, :access_starts)
    %{vole: vole}
  end
  defp hwnd(name), do: :sys.get_state(Vole).windows[name].hwnd
  defp todo(what), do: send(Vole.Access, {:todo, List.wrap(what)})
  defp tree(name), do: {:window, :root, "W", [], [{:button, :save, name, []}]}
  defp none(event), do: (:sys.get_state(Vole.Access); :sys.get_state(Vole); refute_received(^event))

  test "the events go to the listeners of their window, and the trees outlive a crash of Vole", %{vole: vole} do
    {:ok, :two, _} = Vole.window(:two, size: {200, 100}, focus: false)
    {:ok, :menu, _} = Vole.window(:menu, popup: :main, at: {1, 2, 3, 4}, size: {50, 50})
    todo(:on)
    assert_receive {:vole, {:access, :on}}
    assert_receive {:vole, :two, {:access, :on}}
    for name <- [:main, :two], do: :ok = Vole.access(name, tree(inspect(name)))
    [main, two] = for name <- [:main, :two], hwnd = hwnd(name), do: (assert_receive({:update, ^hwnd, tree, :new}); tree)
    todo([{:ask, main.numbers.save, :press}, {:ask, two.numbers.save, :focus}])
    assert_receive {:vole, {:access, :press, :save}}
    assert_receive {:vole, :two, {:access, :focus, :save}}
    # A new listener hears that a reader is there.
    test = self()
    spawn_link(fn -> :ok = Vole.subscribe(); receive(do: ({:vole, {:access, :on}} -> send(test, :heard))) end)
    assert_receive :heard
    # It opens again with its tree, and nobody asks the program.
    old = hwnd(:two)
    {:ok, :two, _} = Vole.window(:two, parent: :main)
    assert_receive {:close, ^old}
    new = hwnd(:two)
    assert_receive {:update, ^new, %{nodes: %{save: %{name: ":two"}}}, :new}
    none({:vole, :two, {:access, :on}})
    # `Vole` crashes. The popup does not come back.
    Process.exit(vole, :kill)
    assert_receive {:vole, :new_card}, 15_000
    wait(fn -> is_pid(Process.whereis(Vole)) end)
    for name <- [:main, :two], hwnd = hwnd(name), title = inspect(name), do: assert_receive({:update, ^hwnd, %{nodes: %{save: %{name: ^title}}}, :new})
    assert Enum.sort(Map.keys(:sys.get_state(Vole.Access).windows)) == [:main, :two]
    :ok = Vole.access(:two, tree("B"))
    assert_receive {:update, _, _, [{:name, :save}]}
    # A window that closes takes its tree along.
    hwnd = hwnd(:two)
    :ok = Vole.close(:two)
    assert_receive {:close, ^hwnd}
    assert_raise ArgumentError, "there is no window :two", fn -> Vole.access(:two, tree("C")) end
    wait(fn -> Map.keys(:sys.get_state(Vole.Access).windows) == [:main] end)
    todo(:off)
    assert_receive {:vole, {:access, :off}}
    assert Vole.access(:main, :wrong) == :ok
  end

  test "Vole.Access crashes three times, and no window ends", %{vole: vole} do
    todo(:on)
    assert_receive {:vole, {:access, :on}}
    helpers = Process.whereis(Vole.Helpers)
    ExUnit.CaptureLog.capture_log(fn ->
      for event <- [:on, :on, :off] do
        pid = Process.whereis(Vole.Access)
        send(pid, :crash)
        assert_receive {:vole, {:access, ^event}}, 5000
        wait(fn -> Process.whereis(Vole.Access) not in [nil, pid] end)
      end
    end)
    assert {Process.whereis(Vole), Process.whereis(Vole.Helpers)} == {vole, helpers}
    # `close/0` and `open/1` start with no trace of it, how often a program does it.
    for _ <- 1..4 do
      :ok = Vole.close()
      %{vole: _} = open()
      assert :sys.get_state(Vole.Access).module == Vole.AccessTest.Reader
      assert Vole.access(:main, :wrong) == :ok
    end
  end
end
