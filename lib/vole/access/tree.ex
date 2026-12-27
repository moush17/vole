defmodule Vole.Access.Tree do
  @moduledoc false
  # The tree of `Vole.access/2`: the check, the form that `Vole.Access` and the systems use, and the changes between two trees.
  # A checked tree is `%{root: id, focus: id or nil, nodes: %{id => node}, texts: [id]}`. `texts` has the nodes with a text. `next/2` adds `numbers: %{id => number}` and `ids: %{number => id}`.
  alias Vole.Access.Text

  @most 10_000
  @deep 64
  # A longer name or help is cut, because a stranger can have written it.
  @long 16_384
  @roles [:window, :group, :text, :button, :check, :radio, :link, :text_field, :list, :item, :tree, :menu, :menu_item, :tab, :slider, :progress, :image, :table, :row, :cell, :dialog, :status]
  # `at` is the place in the whole tree, in the order of the program, and `index` the one under the parent. Both start at 0.
  # `Vole.Access.Text` makes the last six from the options.
  @node %{role: nil, name: "", parent: nil, children: [], at: 0, index: 0, box: nil, checked: nil, selected: nil, open: nil, disabled: false, value: nil, help: nil, live: false, lines: false, password: false,
          text: nil, first: nil, selection: nil, rows: nil, layout: nil, all: nil}
  @options [box: "{x, y, width, height}", focus: "true or false", checked: "true, false or :mixed", selected: "true or false", open: "true or false", disabled: "true or false",
            value: "{now, min, max}, with now from min to max", help: "UTF-8 text", live: "true or false", lines: "true or false", password: "true or false", text: "a text", first: "a number of bytes",
            selection: "{from, to}, two places in the text", rows: "a list of places in the text", layout: "{x, y, layout}, with that of Vole.Text.layout/2, or a list of {x, y, layout, first}"]
  # All that a system can see of a node and that is neither its name, its value nor its text.
  @states [:box, :checked, :selected, :open, :disabled, :help, :live, :lines, :rows, :layout]

  # ---- The check

  @doc "The tree of a program as a checked one. It raises an `ArgumentError` that names the node."
  def check!(tree) do
    {root, {count, focus, texts, nodes}} = walk(tree, nil, 0, 1, {0, nil, [], []})
    all = Map.new(nodes)
    map_size(all) == count || wrong(twice(nodes, %{}), "two nodes have this id")
    %{root: root, focus: focus, nodes: all, texts: texts}
  end
  defp twice([{id, _} | rest], seen), do: if(is_map_key(seen, id), do: id, else: twice(rest, Map.put(seen, id, true)))

  defp walk({role, id, name, opts}, parent, index, deep, st), do: walk({role, id, name, opts, []}, parent, index, deep, st)
  defp walk({role, id, name, opts, children}, parent, index, deep, {count, focus, texts, nodes}) do
    id != nil || wrong(id, "an id is any term but nil")
    role in @roles || wrong(id, "#{short(role)} is no role. The roles are #{inspect(@roles, limit: :infinity)}")
    if(deep == 1, do: role in [:window, :dialog], else: role != :window) || wrong(id, "the first node is a :window or a :dialog, and no other one is a :window")
    text?(name) || wrong(id, "the name is UTF-8 text, and not #{short(name)}")
    count < @most || wrong(id, "a tree has #{@most} nodes at most")
    deep <= @deep || wrong(id, "a tree has #{@deep} levels at most")
    {node, focused} = options(opts, id, %{@node | role: role, name: cut(name), parent: parent, at: count, index: index}, false)
    focused and focus != nil && wrong(id, "it has the focus, and #{short(focus)} has it too")
    node = Text.check!(node, &wrong(id, &1))
    {ids, {count, focus, texts, nodes}} = children(children, id, 0, deep + 1, {count + 1, if(focused, do: id, else: focus), if(node.all, do: [id | texts], else: texts), nodes})
    {id, {count, focus, texts, [{id, %{node | children: ids}} | nodes]}}
  end
  defp walk(other, parent, _, _, _), do: raise(ArgumentError, "a node of Vole.access is {role, id, name, options} or {role, id, name, options, children}, and not #{short(other)}#{parent && " (in the node #{short(parent)})"}")

  defp children([child | rest], id, index, deep, st) do
    {first, st} = walk(child, id, index, deep, st)
    {ids, st} = children(rest, id, index + 1, deep, st)
    {[first | ids], st}
  end
  defp children([], _, _, _, st), do: {[], st}
  defp children(other, id, _, _, _), do: wrong(id, "the children are a list, and not #{short(other)}")

  defp options([{:focus, value} | rest], id, node, _), do: options(rest, id, node, is_boolean(value) && value || (value != false && wrong(id, "focus: is true or false, and not #{short(value)}")))
  defp options([{key, value} | rest], id, node, focus) do
    value == nil or right?(key, value) || wrong(id, if(what = is_atom(key) && @options[key], do: "#{key}: is #{what}#{if(key != :text, do: ", and not #{short(value)}")}", else: "#{short(key)} is no option. The options are #{inspect(Keyword.keys(@options), limit: :infinity)}"))
    # An option that is nil is not there.
    options(rest, id, if(value == nil, do: node, else: %{node | key => if(key == :help, do: cut(value), else: value)}), focus)
  end
  defp options([], _, node, focus), do: {node, focus}
  defp options(other, id, _, _), do: wrong(id, "the options are a list of {name, value}, and not #{short(other)}")

  defp right?(:box, {x, y, w, h}), do: number?(x) and number?(y) and number?(w) and number?(h) and w >= 0 and h >= 0
  defp right?(:checked, value), do: value in [true, false, :mixed]
  defp right?(key, value) when key in [:selected, :open, :disabled, :live, :lines, :password], do: is_boolean(value)
  defp right?(:value, {now, min, max}), do: number?(now) and number?(min) and number?(max) and min <= now and now <= max
  defp right?(:help, value), do: text?(value)
  defp right?(:text, value), do: is_binary(value)
  defp right?(:first, value), do: is_integer(value) and value >= 0 and value < 0x4000000000000000
  defp right?(:selection, {from, to}), do: is_integer(from) and is_integer(to)
  defp right?(key, _), do: key in [:rows, :layout]

  # The systems take the numbers as those of C.
  defp number?(n), do: is_number(n) and n >= -1.0e15 and n <= 1.0e15
  defp text?(text), do: is_binary(text) and String.valid?(text)
  @doc "At most 16 KB of a text that a reader says in one go."
  def cut(text) when byte_size(text) <= @long, do: text
  def cut(text), do: binary_part(text, 0, Text.border(text, @long))
  defp wrong(id, why), do: raise(ArgumentError, "the node #{short(id)} of Vole.access: #{why}")
  # A wrong value can be a tree with 10,000 nodes.
  defp short(term), do: term |> hide() |> inspect(limit: 8, printable_limit: 100)
  # A text can be a password, so no error shows one, whatever is wrong around it.
  defp hide({:text, _}), do: {:text, :hidden}
  defp hide([one | rest]), do: [hide(one) | hide(rest)]
  defp hide(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> Enum.map(&hide/1) |> List.to_tuple()
  defp hide(%_{} = struct), do: struct.__struct__
  defp hide(%{} = map), do: Map.new(map, &hide/1)
  defp hide(other), do: other

  # ---- The changes

  @doc """
  The new tree with its numbers and with the part of each text that a system sees, and the changes from the old one: `{tree, changes}`.
  `changes` is `:new` when there is no old tree or when it has another root. Else it is a list in this order: `{:gone, id}`, `{:children, id}`, `{:name, id}`, `{:value, id}`, `{:state, id, which}`,
  `{:focus, id or nil}`, `{:text, id, from, old, new}`, `{:part, id}`, `{:selection, id}` and `{:live, id}`.
  """
  def next(old, new) do
    if old != nil and old.root == new.root and old.nodes[old.root].role == new.nodes[new.root].role, do: changed(old, new), else: first(new)
  end

  defp first(new) do
    nodes = Enum.reduce(new.texts, new.nodes, fn id, nodes -> Map.update!(nodes, id, &elem(Text.next(nil, &1), 0)) end)
    numbers = Map.new(nodes, fn {id, _} -> {id, number()} end)
    {Map.merge(new, %{nodes: nodes, numbers: numbers, ids: Map.new(numbers, fn {id, n} -> {n, id} end)}), :new}
  end
  # Also after a crash of `Vole.Access`, a number never comes again.
  defp number, do: System.unique_integer([:positive, :monotonic])

  defp changed(old, new) do
    {nodes, texts} = Enum.reduce(new.texts, {new.nodes, %{}}, fn id, {nodes, texts} ->
      node = nodes[id]
      before = with(%{} = before <- old.nodes[id], true <- same?(before, node), do: before, else: (_ -> nil))
      {node, change} = Text.next(before, node)
      {%{nodes | id => node}, if(change, do: Map.put(texts, id, change), else: texts)}
    end)
    {fresh, changes} = :maps.fold(fn id, node, {fresh, changes} ->
      case old.nodes do
        %{^id => ^node} -> {fresh, changes}
        %{^id => %{role: role, password: password} = before} when role == node.role and password == node.password -> {fresh, compare(id, before, node, texts[id], changes)}
        _ -> {[id | fresh], if(node.live, do: [{9, node.at, {:live, id}} | changes], else: changes)}
      end
    end, {[], []}, nodes)
    # An id with another role is another thing, and so is one that is a password now or no more. Its parent has the same list of ids then, and must say it too.
    turned = for id <- fresh, before = old.nodes[id], do: {id, before.at, nodes[id].parent}
    left = if(map_size(old.nodes) + length(fresh) - length(turned) == map_size(nodes), do: [], else: for({id, node} <- old.nodes, not is_map_key(nodes, id), do: {id, node.at, nil}))
    gone = for {id, at, _} <- turned ++ left, do: {0, at, {:gone, id}}
    others = MapSet.new(turned, &elem(&1, 0))
    parents = for {_, _, parent} <- turned, parent not in others, do: {1, nodes[parent].at, {:children, parent}}
    focus = if(old.focus != new.focus or new.focus in fresh, do: [{5, 0, {:focus, new.focus}}], else: [])
    changes = (gone ++ parents ++ focus ++ changes) |> Enum.sort() |> Enum.map(&elem(&1, 2)) |> Enum.dedup()

    out = for {_, _, {_, id}} <- gone, do: id
    numbers = for id <- fresh, into: Map.drop(old.numbers, out), do: {id, number()}
    ids = for id <- fresh, into: Map.drop(old.ids, for(id <- out, do: old.numbers[id])), do: {numbers[id], id}
    {Map.merge(new, %{nodes: nodes, numbers: numbers, ids: ids}), changes}
  end

  # A field for a password has another role on Linux. So one that shows its letters now is a new node, and nobody compares the letters with the dots.
  defp same?(old, new), do: old.role == new.role and old.password == new.password

  # The changes with their place in the list: the kind first, then the order of the tree.
  defp compare(id, old, new, text, changes) do
    add = fn changes, there, rank, change -> if(there, do: [{rank, new.at, change} | changes], else: changes) end
    said = old.name != new.name or old.value != new.value or text != nil
    changes = changes |> add.(old.children != new.children, 1, {:children, id}) |> add.(old.name != new.name, 2, {:name, id}) |> add.(old.value != new.value, 3, {:value, id})
    changes = Enum.reduce(@states, changes, &add.(&2, Map.fetch!(old, &1) != Map.fetch!(new, &1), 4, {:state, id, &1}))
    changes = case text do
      {from, old, new} -> add.(changes, true, 6, {:text, id, from, old, new})
      :part -> add.(changes, true, 7, {:part, id})
      nil -> changes
    end
    changes |> add.(old.selection != new.selection, 8, {:selection, id}) |> add.(new.live and said, 9, {:live, id})
  end
end
