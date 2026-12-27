defmodule Vole.Access.Windows do
  @moduledoc false
  # The screen readers of Windows: UI Automation. Windows asks on threads of its own, so the door has a copy of each tree and gives all answers from it, see `door/src/access.cpp`.
  # This module only sends the door what changed, and passes on what a reader wants. The functions are those that `Vole.Access` names.
  alias Vole.Access.Text
  alias Vole.Vk.Door

  # Windows never says that a reader left. So while one is there, a look each 30 s asks if there was a question in the last 60 s.
  @look 30_000
  @quiet 60_000
  # The order of `Role` in `door/src/tree.h`.
  @roles ~w(window group text button check radio link text_field list item tree menu menu_item tab slider progress image table row cell dialog status)a |> Enum.with_index() |> Map.new()
  # The order of `Tell` in `door/src/access.cpp`.
  @tells ~w(focus children name help disabled checked selected open value text selection live box)a |> Enum.with_index() |> Map.new()

  # `windows` has `%{tree: the last tree or nil, marks: %{id => the marks of its text}}` for each handle, and `look` says that a look is on its way.
  def new, do: %{look: false, windows: %{}}

  # When a reader asked already, the door says it again.
  def open(st, window), do: (:ok = Door.access_open(window, self()); put_in(st.windows[window], none()))
  def close(st, window), do: (:ok = Door.access_close(window); %{st | windows: Map.delete(st.windows, window)})

  def update(st, window, tree, changes) do
    w = if(changes == :new, do: none(), else: st.windows[window])
    {nodes, texts, letters, events, marks} = encode(w.tree, tree, changes, w.marks)
    # `:gone` when the window ended in the meantime. Then `close/2` comes.
    if nodes != nil, do: Door.access_update(window, nodes, texts, letters, events)
    put_in(st.windows[window], %{tree: tree, marks: marks})
  end

  def say(st, window, text), do: (Door.access_say(window, text); st)

  def event(st, {:access, :asked}), do: {[:on], if(st.look, do: st, else: look(st))}
  def event(st, {:access, number, what}), do: {[{:ask, number, what}], st}
  def event(st, {__MODULE__, :look, quiet}) do
    if Door.access_quiet(quiet), do: {[:off], %{st | look: false, windows: Map.new(st.windows, fn {window, _} -> {window, none()} end)}}, else: {[], look(st)}
  end
  def event(st, _), do: {[], st}

  defp look(st), do: (Process.send_after(self(), {__MODULE__, :look, @quiet}, @look); %{st | look: true})
  defp none, do: %{tree: nil, marks: %{}}

  @doc """
  What the door needs to know after `changes`: `{nodes, texts, letters, events, marks}` for `Vole.Vk.Door.access_update/5`, with the marks of all texts for the next time. `nodes` is nil when nothing changed.
  A node goes as a whole when anything of it changed, but its text and its letters only when they did.
  """
  def encode(_, _, [], marks), do: {nil, [], [], "", marks}
  def encode(_, tree, :new, _) do
    all = Map.keys(tree.nodes)
    {texts, marks} = texts(tree, for(id <- tree.texts, do: {id, nil}), %{})
    {IO.iodata_to_binary([head(1, tree), Enum.map(all, &[node(tree, &1), children(tree, &1)])]), texts, letters(tree, tree.texts), told([{:children, tree.root}, {:focus, tree.focus}], tree), marks}
  end
  def encode(old, tree, changes, marks) do
    fresh = for {:children, id} <- changes, do: fresh(old, tree, tree.nodes[id].children)
    fresh = fresh |> List.flatten() |> Enum.uniq()
    gone = for {:gone, id} <- changes, do: id
    changed = for change <- changes, elem(change, 0) not in [:gone, :focus], do: elem(change, 1)
    lists = fresh ++ for({:children, id} <- changes, do: id)

    # What changed in a text. Its rows can change alone.
    news = Map.new(for({:state, id, :rows} <- changes, do: {id, :same}) ++ for({:part, id} <- changes, do: {id, nil}) ++ for({:text, id, from, was, is} <- changes, do: {id, {from, was, is}}) ++ for(id <- fresh, tree.nodes[id].text != nil, do: {id, nil}))
    # A `:text` can lose its text.
    {news, none} = Map.split_with(news, fn {id, _} -> tree.nodes[id].text != nil end)
    {texts, marks} = texts(tree, Enum.to_list(news), Map.drop(marks, gone ++ Map.keys(none)))
    shown = Enum.uniq(for({:state, id, :layout} <- changes, do: id) ++ Map.keys(news))
    nodes = [head(0, tree), for(id <- Enum.uniq(fresh ++ changed), do: node(tree, id)), for(id <- Enum.uniq(lists), do: children(tree, id)), for(id <- gone, do: <<3, old.numbers[id]::64-little>>)]
    {IO.iodata_to_binary(nodes), texts, letters(tree, shown), told(changes, tree), marks}
  end

  # The new nodes of a list of children, with all that is new below them.
  defp fresh(old, tree, ids), do: for(id <- ids, old.numbers[id] != tree.numbers[id], do: [id | fresh(old, tree, tree.nodes[id].children)])

  defp head(fresh, tree), do: <<fresh, tree.numbers[tree.root]::64-little, tree.numbers[tree.focus] || 0::64-little>>

  defp node(tree, id) do
    n = tree.nodes[id]
    {x, y, w, h} = n.box || {0, 0, 0, 0}
    {now, min, max} = n.value || {0, 0, 0}
    {from, to} = n.selection || {0, 0}
    help = n.help || ""
    numbers = for v <- [x, y, w, h, now, min, max], into: <<>>, do: <<v::float-64-little>>
    [<<1, tree.numbers[id]::64-little, @roles[n.role], flags(n)::32-little, numbers::binary, from::64-little, to::64-little, byte_size(n.name)::32-little, byte_size(help)::32-little>>, n.name, help]
  end
  # The flags of `door/src/tree.h`.
  defp flags(n) do
    [n.box != nil, n.value != nil, n.checked != nil, n.checked == true, n.checked == :mixed, n.selected != nil, n.selected == true, n.open != nil, n.open == true, n.disabled, n.live, n.selection != nil, n.text != nil, n.password]
    |> Enum.with_index() |> Enum.sum_by(fn {there, bit} -> if(there, do: Bitwise.bsl(1, bit), else: 0) end)
  end

  defp children(tree, id) do
    ids = tree.nodes[id].children
    [<<2, tree.numbers[id]::64-little, length(ids)::32-little>> | for(child <- ids, do: <<tree.numbers[child]::64-little>>)]
  end

  # `news` has nil for a text that is new, what changed, or `:same`.
  defp texts(tree, news, marks) do
    Enum.map_reduce(news, marks, fn {id, change}, marks ->
      n = tree.nodes[id]
      known = case change do nil -> Text.marks(n); :same -> marks[id]; change -> Text.marks(n, change, marks[id]) end
      {{tree.numbers[id], n.first, n.text, known, for(at <- Tuple.to_list(n.rows), into: <<>>, do: <<at - n.first::32-little>>)}, Map.put(marks, id, known)}
    end)
  end

  # The rows that show can go on after the part of the text that a system gets.
  defp letters(tree, ids) do
    for id <- ids, n = tree.nodes[id], n.text != nil do
      {tree.numbers[id], for({from, to, x, y, w, h} <- Text.letters(n), from >= n.first, to <= n.first + byte_size(n.text), into: <<>>, do: <<from - n.first::32-little, to - n.first::32-little, letter(x)::binary, letter(y)::binary, letter(w)::binary, letter(h)::binary>>)}
    end
  end
  # The place of a layout is any number.
  defp letter(v), do: <<v |> max(-1.0e15) |> min(1.0e15)::float-32-little>>

  # Which event of Windows it becomes is the matter of the door. Of the places, only that of the node with the focus counts: a magnifier follows it.
  defp told(changes, tree) do
    for change <- changes, what = tell(change, tree.focus), into: <<>>, do: (id = elem(change, 1); <<@tells[what], (if(what == :focus, do: 0, else: tree.numbers[id]))::64-little>>)
  end
  defp tell({:state, id, :box}, focus), do: if(id == focus, do: :box)
  defp tell({:state, _, which}, _) when which in [:help, :disabled, :checked, :selected, :open], do: which
  defp tell({what, _}, _) when what in [:focus, :children, :name, :value, :selection, :live], do: what
  defp tell({:part, _}, _), do: :text
  defp tell({:text, _, _, _, _}, _), do: :text
  defp tell(_, _), do: nil
end
