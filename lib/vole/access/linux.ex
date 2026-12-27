defmodule Vole.Access.Linux do
  @moduledoc false
  # The screen readers of Linux: AT-SPI, which is D-Bus on a bus of its own. The functions are those that `Vole.Access` describes, and all run in its process.
  #
  # The session bus says if a reader is there (`org.a11y.Status`) and where the bus of the readers is (`org.a11y.Bus`). Vole connects to that one only while a reader is there.
  # Then it tells the registry its first object, and each reader finds the windows from there. It answers all questions from the last trees.
  # The names, numbers and signatures are those of at-spi2-core 2.52.
  #
  # Each node has a path with its number. A reader counts characters, and Vole counts bytes, see `Vole.Access.Linux.Text`.
  alias Vole.{Access, Dbus, Names}
  alias Vole.Access.Linux.Text

  @a "org.a11y.atspi."
  @accessible @a <> "Accessible"
  @application @a <> "Application"
  @cache @a <> "Cache"
  @component @a <> "Component"
  @action @a <> "Action"
  @text @a <> "Text"
  @editable @a <> "EditableText"
  @value @a <> "Value"
  @selection @a <> "Selection"
  @object @a <> "Event.Object"
  @window @a <> "Event.Window"
  @properties "org.freedesktop.DBus.Properties"

  @here "/org/a11y/atspi/accessible/"
  @root @here <> "root"
  @items "/org/a11y/atspi/cache"
  @null {"", "/org/a11y/atspi/null"}
  @registry "org.a11y.atspi.Registry"
  @status "org.a11y.Bus"
  @status_path "/org/a11y/bus"
  @dbus "org.freedesktop.DBus"

  # Milliseconds until the next try, each twice as long as the one before, and for the registry, which the bus starts when it is asked.
  @pause 250
  @longest 4000
  @start 25_000
  # So many signals at most for one list of children.
  @many 1000
  # Bytes of the answer with all nodes. `Vole.Dbus` takes 16 MB.
  @most 12_000_000

  @roles %{window: {23, "frame"}, dialog: {16, "dialog"}, group: {99, "grouping"}, text: {29, "label"}, button: {43, "push button"}, check: {7, "check box"}, radio: {44, "radio button"}, link: {88, "link"},
           text_field: {79, "entry"}, password: {40, "password text"}, page: {61, "text"}, list: {31, "list"}, item: {32, "list item"}, tree: {65, "tree"}, tree_item: {91, "tree item"}, menu: {33, "menu"}, menu_item: {35, "menu item"},
           check_item: {8, "check menu item"}, tab: {37, "page tab"}, slider: {51, "slider"}, progress: {42, "progress bar"}, image: {27, "image"}, table: {55, "table"}, row: {90, "table row"}, cell: {56, "table cell"},
           status: {54, "status bar"}, application: {75, "application"}}
  @states [active: 1, checked: 4, collapsed: 5, editable: 7, enabled: 8, expandable: 9, expanded: 10, focusable: 11, focused: 12, multi_line: 17, selectable: 22, selected: 23, sensitive: 24, showing: 25,
           single_line: 26, visible: 30, indeterminate: 32, selectable_text: 38, checkable: 41]
  # What a click does something with, what can have the keyboard, and what has children that can be selected.
  @press [:button, :check, :radio, :link, :item, :menu, :menu_item, :tab, :row, :cell]
  @keys [:text_field, :list, :tree, :slider | @press]
  @holds [:list, :tree, :table]

  # The signature of what each method takes.
  @methods %{
    {@accessible, "GetChildAtIndex"} => "i", {@accessible, "GetChildren"} => "", {@accessible, "GetIndexInParent"} => "", {@accessible, "GetRelationSet"} => "", {@accessible, "GetRole"} => "",
    {@accessible, "GetRoleName"} => "", {@accessible, "GetLocalizedRoleName"} => "", {@accessible, "GetState"} => "", {@accessible, "GetAttributes"} => "", {@accessible, "GetApplication"} => "",
    {@accessible, "GetInterfaces"} => "", {@application, "GetLocale"} => "u", {@cache, "GetItems"} => "",
    {@component, "Contains"} => "iiu", {@component, "GetAccessibleAtPoint"} => "iiu", {@component, "GetExtents"} => "u", {@component, "GetPosition"} => "u", {@component, "GetSize"} => "", {@component, "GetLayer"} => "",
    {@component, "GetMDIZOrder"} => "", {@component, "GrabFocus"} => "", {@component, "GetAlpha"} => "", {@component, "SetExtents"} => "iiiiu", {@component, "SetPosition"} => "iiu", {@component, "SetSize"} => "ii",
    {@component, "ScrollTo"} => "u", {@component, "ScrollToPoint"} => "uii",
    {@action, "GetDescription"} => "i", {@action, "GetName"} => "i", {@action, "GetLocalizedName"} => "i", {@action, "GetKeyBinding"} => "i", {@action, "GetActions"} => "", {@action, "DoAction"} => "i",
    {@text, "GetStringAtOffset"} => "iu", {@text, "GetText"} => "ii", {@text, "SetCaretOffset"} => "i", {@text, "GetTextBeforeOffset"} => "iu", {@text, "GetTextAtOffset"} => "iu", {@text, "GetTextAfterOffset"} => "iu",
    {@text, "GetCharacterAtOffset"} => "i", {@text, "GetAttributeValue"} => "is", {@text, "GetAttributes"} => "i", {@text, "GetDefaultAttributes"} => "", {@text, "GetCharacterExtents"} => "iu",
    {@text, "GetOffsetAtPoint"} => "iiu", {@text, "GetNSelections"} => "", {@text, "GetSelection"} => "i", {@text, "AddSelection"} => "ii", {@text, "RemoveSelection"} => "i", {@text, "SetSelection"} => "iii",
    {@text, "GetRangeExtents"} => "iiu", {@text, "GetBoundedRanges"} => "iiiiuuu", {@text, "GetAttributeRun"} => "ib", {@text, "GetDefaultAttributeSet"} => "", {@text, "ScrollSubstringTo"} => "iiu",
    {@text, "ScrollSubstringToPoint"} => "iiuii",
    {@editable, "SetTextContents"} => "s", {@editable, "InsertText"} => "isi", {@editable, "CopyText"} => "ii", {@editable, "CutText"} => "ii", {@editable, "DeleteText"} => "ii", {@editable, "PasteText"} => "i",
    {@selection, "GetSelectedChild"} => "i", {@selection, "SelectChild"} => "i", {@selection, "DeselectSelectedChild"} => "i", {@selection, "IsChildSelected"} => "i", {@selection, "SelectAll"} => "",
    {@selection, "ClearSelection"} => "", {@selection, "DeselectChild"} => "i",
    {@properties, "Get"} => "ss", {@properties, "GetAll"} => "s", {@properties, "Set"} => "ssv"
  }

  @doc false
  def methods, do: @methods

  # ---- The functions for `Vole.Access`

  # `asked` is the number of the question about the reader that has no answer yet, else nil, and `again` says that something changed since then.
  # `service` is the name that the bus gave to the program with the name `org.a11y.Bus`. A question to that one takes no answer from another program.
  # `bus` is the connection to the readers, `name` the one of Vole on it, and `parent` what the registry gave. `embed` is nil (there is nothing to show yet), `:out` (the registry has the question), `:done` or `:lost`.
  # `windows` has `%{tree: the last tree or nil, texts: %{id => counts}, active: has it the keyboard?}` for each handle, and `order` the handles as they came.
  def new, do: %{watch: false, service: nil, count: 0, asked: nil, again: false, pause: @pause, bus: nil, name: nil, parent: @null, embed: nil, id: 0, windows: %{}, order: []}

  def open(st, window) do
    st = %{st | windows: Map.put(st.windows, window, %{tree: nil, texts: %{}, active: false}), order: st.order ++ [window]}
    # A program without a window opens no connection at all.
    if(st.watch, do: st, else: watch(st))
  end

  def close(st, window) do
    st = hide(st, window)
    %{st | windows: Map.delete(st.windows, window), order: List.delete(st.order, window)}
  end

  # The registry hears of the program when its first tree is there. So a reader gets all nodes in one answer, and does not ask for each.
  # `{:active, window}` does not come while no reader is there. After the first tree only that message changes `active`, so the reader hears of each change.
  def update(st, window, tree, :new) do
    st = st |> hide(window) |> put(window, tree)
    put_in(st.windows[window].active, Names.focused?(window)) |> known() |> show(window)
  end
  def update(st, window, tree, changes) do
    old = st.windows[window].tree
    called = called(st)
    st = put(st, window, tree)
    if st.name do
      # A reader forgets a node first, and then its place under the parent, if this comes the other way around.
      {gone, changes} = Enum.split_with(changes, &(elem(&1, 0) == :gone))
      # The focus can change what a node can do, see `keys?/2`.
      focus = for({:focus, now} <- changes, id <- [old.focus, now], id != nil and old.numbers[id] == tree.numbers[id], do: id)
      states = Enum.uniq(focus ++ for({:state, id, which} <- changes, which != :help, do: id))
      for id <- for(change <- changes, elem(change, 0) in [:state, :value, :text, :part], uniq: true, do: elem(change, 1)), do: kind(st, old, tree, id)
      for id <- states, do: states(st, window, old, id)
      for id <- for({:state, id, :selected} <- changes, uniq: true, do: tree.nodes[id].parent), id != nil and tree.nodes[id].role in @holds, do: signal(st, path(tree, id), "SelectionChanged")
      for change <- changes, do: change(st, window, old, tree, change)
      if List.keymember?(changes, :children, 0), do: moved(st, old, tree)
      gone(st, for({:gone, id} <- gone, do: old.numbers[id]))
      if called(st) != called, do: signal(st, @root, "PropertyChange", "accessible-name", 0, 0, {"s", called(st)})
    end
    st
  end

  def say(st, window, text), do: (st = known(st); signal(st, source(st, window), "Announcement", "", 1, 0, {"s", clean(text)}); st)

  def event(st, {:dbus, Dbus, what}), do: session(st, what)
  def event(%{bus: bus} = st, {:dbus, bus, what}) when bus != nil, do: readers(st, what)
  def event(st, {__MODULE__, :look}), do: {[], if(st.bus == nil, do: look(st), else: st)}
  def event(%{bus: bus, embed: :lost, name: name} = st, {__MODULE__, :embed, bus}) when name != nil, do: {[], embed(st)}
  # The keyboard came to this window, or went away.
  def event(st, {:active, window}) do
    case st.windows do
      %{^window => %{active: was, tree: tree}} ->
        now = Names.focused?(window)
        st = put_in(st.windows[window].active, now)
        if(tree != nil and was != now, do: active(st, window))
        {[], st}
      _ -> {[], st}
    end
  end
  def event(st, _), do: {[], st}

  # ---- Is a reader there?

  defp watch(st) do
    Dbus.watch(Dbus, [
      [sender: @status, path: @status_path, interface: @properties, member: "PropertiesChanged", arg0: "org.a11y.Status"],
      [sender: @dbus, interface: @dbus, member: "NameOwnerChanged", arg0: @status]
    ])
    %{st | watch: true, asked: nil}
  end

  defp session(st, :new), do: {[], if(st.watch, do: watch(st), else: st)}
  defp session(st, {:up, _}), do: {[], look(%{st | asked: nil})}
  # The bus of the readers can live on without this one.
  defp session(%{bus: nil} = st, :down), do: off(st)
  # A signal only starts a new question, because each program of the person can send one.
  defp session(st, {:signal, %{member: member}}) when member in ["PropertiesChanged", "NameOwnerChanged"], do: {[], look(st)}
  defp session(%{asked: n} = st, {:answer, {what, n}, answer}) do
    case {what, answer} do
      # Only a program that looks for readers starts this service, so without it no reader is there.
      {:there, {:ok, [service]}} -> {[], ask(%{st | service: service}, :status, {service, @status_path, @properties, "GetAll"}, "s", ["org.a11y.Status"])}
      {:status, {:ok, [%{} = all]}} ->
        cond do
          not Enum.any?(["IsEnabled", "ScreenReaderEnabled"], &(all[&1] == {"b", true})) -> st |> done() |> off()
          st.bus != nil -> {[], done(st)}
          true -> {[], ask(st, :address, {st.service, @status_path, "org.a11y.Bus", "GetAddress"}, "", [])}
        end
      {:address, {:ok, [address]}} when is_binary(address) and address != "" ->
        {:ok, bus} = Dbus.start_link(address: address, owner: self())
        Dbus.watch(bus, [[sender: @dbus, interface: @dbus, member: "NameOwnerChanged", arg0: @registry]])
        {[], done(%{st | bus: bus, name: nil, embed: nil})}
      {:address, _} -> {[], st |> done() |> later()}
      # No answer says nothing about a reader that is there.
      {_, {:error, reason}} when reason in [:lost, :timeout] and st.bus != nil -> {[], done(st)}
      _ -> st |> done() |> off()
    end
  end
  defp session(st, _), do: {[], st}

  defp look(%{asked: nil} = st), do: ask(%{st | again: false}, :there, {@dbus, "/org/freedesktop/DBus", @dbus, "GetNameOwner"}, "s", [@status])
  defp look(st), do: %{st | again: true}
  defp ask(st, what, to, signature, args) do
    n = st.count + 1
    Dbus.ask(Dbus, {what, n}, to, signature, args, @start)
    %{st | count: n, asked: n}
  end
  defp done(st), do: (st = %{st | asked: nil}; if(st.again, do: look(st), else: st))
  defp later(st), do: (Process.send_after(self(), {__MODULE__, :look}, st.pause); %{st | pause: min(2 * st.pause, @longest)})

  # No reader any more. `Vole.Access` gives new trees when one comes.
  defp off(st) do
    if st.bus, do: (Process.unlink(st.bus); Process.exit(st.bus, :shutdown))
    windows = Map.new(st.windows, fn {window, w} -> {window, %{w | tree: nil, texts: %{}}} end)
    {[:off], %{st | bus: nil, name: nil, embed: nil, parent: @null, windows: windows}}
  end

  # ---- The bus of the readers

  # After a crash of `Vole.Access`, the trees can be here before the bus is.
  defp readers(st, {:up, name}) do
    st = %{st | name: name, pause: @pause}
    {[:on], Enum.reduce(shown(st), st, &(&2 |> known() |> show(&1)))}
  end
  # The next one can have another address.
  defp readers(st, :down), do: st |> later() |> off()
  defp readers(st, {:answer, :embed, {:ok, [{_, _} = parent]}}), do: {[], %{st | embed: :done, parent: parent}}
  defp readers(st, {:answer, :embed, _}), do: (Process.send_after(self(), {__MODULE__, :embed, st.bus}, @longest); {[], %{st | embed: :lost}})
  defp readers(st, {:signal, %{member: "NameOwnerChanged", args: [@registry, _, owner]}}) do
    cond do
      # The question itself started the registry.
      st.embed in [nil, :out] -> {[], st}
      owner == "" -> {[], %{st | embed: :lost, parent: @null}}
      true -> {[], embed(st)}
    end
  end
  defp readers(st, {:call, call}) do
    case answer(st, call) do
      {:ok, signature, args} -> Dbus.reply(st.bus, call, signature, args); {[], st}
      # `todo` for `Vole.Access`
      {:ok, signature, args, todo} -> Dbus.reply(st.bus, call, signature, args); {todo, st}
      {:id, id} -> Dbus.reply(st.bus, call); {[], %{st | id: id}}
      {:error, error, text} -> Dbus.fail(st.bus, call, "org.freedesktop.DBus.Error." <> error, text); {[], st}
    end
  end
  defp readers(st, _), do: {[], st}

  defp known(st), do: if(st.name != nil and st.embed == nil, do: embed(st), else: st)
  defp embed(st) do
    Dbus.ask(st.bus, :embed, {@registry, @root, @a <> "Socket", "Embed"}, "(so)", [{st.name, @root}], @start)
    %{st | embed: :out}
  end

  # ---- The trees, and what a reader hears of them

  defp put(st, window, tree) do
    w = st.windows[window]
    old = if(w.tree, do: w.tree.nodes, else: %{})
    texts = for id <- tree.texts, %{text: text} = tree.nodes[id], into: %{} do
      {id, (case old do %{^id => %{text: ^text}} when text != nil -> w.texts[id]; _ -> Text.counts(text) end)}
    end
    put_in(st.windows[window], %{w | tree: tree, texts: texts})
  end

  # The windows that have a tree, as the children of the program.
  defp shown(st), do: Enum.filter(st.order, &st.windows[&1].tree)
  defp place(st, window), do: Enum.find_index(shown(st), &(&1 == window))
  # The name of the program is that of its first window.
  defp called(st), do: (case shown(st) do [window | _] -> tree = st.windows[window].tree; clean(tree.nodes[tree.root].name); [] -> "" end)

  defp show(st, window) do
    %{tree: tree, active: active} = st.windows[window]
    signal(st, @root, "ChildrenChanged", "add", place(st, window), 0, {"(so)", ref(st, tree, tree.root)})
    signal(st, path(tree, tree.root), "Create", "", 0, 0, {"s", clean(tree.nodes[tree.root].name)}, @window)
    if active, do: active(st, window)
    st
  end
  defp hide(st, window) do
    case st.windows[window] do
      %{tree: tree} = w when tree != nil ->
        if w.active, do: active(put_in(st.windows[window].active, false), window)
        signal(st, path(tree, tree.root), "Destroy", "", 0, 0, {"s", clean(tree.nodes[tree.root].name)}, @window)
        signal(st, @root, "ChildrenChanged", "remove", place(st, window), 0, {"(so)", ref(st, tree, tree.root)})
        gone(st, Map.keys(tree.ids))
        put_in(st.windows[window], %{w | tree: nil, texts: %{}})
      _ -> st
    end
  end
  defp active(st, window) do
    %{tree: tree, active: active} = st.windows[window]
    signal(st, path(tree, tree.root), if(active, do: "Activate", else: "Deactivate"), "", 0, 0, {"s", clean(tree.nodes[tree.root].name)}, @window)
    state(st, tree, tree.root, :active, active)
    if tree.focus != nil, do: state(st, tree, tree.focus, :focused, active)
  end

  defp change(st, window, old, tree, change) do
    case change do
      {:children, id} -> children(st, old, tree, id)
      {:name, id} -> signal(st, path(tree, id), "PropertyChange", "accessible-name", 0, 0, {"s", clean(tree.nodes[id].name)})
      {:value, id} -> with({now, _, _} <- tree.nodes[id].value, do: signal(st, path(tree, id), "PropertyChange", "accessible-value", 0, 0, {"d", now / 1}))
      {:state, id, :help} -> signal(st, path(tree, id), "PropertyChange", "accessible-description", 0, 0, {"s", clean(tree.nodes[id].help || "")})
      # shortcut: only the node with the focus and the window say that they moved, because a list that scrolls moves all of its rows. A reader that wants the place of another node asks for it.
      {:state, id, :box} when id == tree.focus or id == tree.root -> signal(st, path(tree, id), "BoundsChanged", "", 0, 0, {"(iiii)", extents(tree.nodes[id].box, {0, 0})})
      {:focus, id} ->
        if st.windows[window].active do
          # The one of before can be gone, or be another thing now.
          if(old.focus != nil and tree.numbers[old.focus] == old.numbers[old.focus], do: state(st, tree, old.focus, :focused, false))
          if(id != nil, do: state(st, tree, id, :focused, true))
        end
      {:text, id, from, was, is} ->
        at = Text.chars(tree.nodes[id], st.windows[window].texts[id], from)
        if(was != "", do: signal(st, path(tree, id), "TextChanged", "delete", at, Text.count(was), {"s", clean(was)}))
        if(is != "", do: signal(st, path(tree, id), "TextChanged", "insert", at, Text.count(is), {"s", clean(is)}))
      {:selection, id} ->
        {was, now} = {old.nodes[id].selection, tree.nodes[id].selection}
        if(now != nil and (was == nil or elem(was, 1) != elem(now, 1)), do: signal(st, path(tree, id), "TextCaretMoved", "", Text.chars(tree.nodes[id], st.windows[window].texts[id], elem(now, 1)), 0))
        if(Enum.any?([was, now], &(&1 != nil and elem(&1, 0) != elem(&1, 1))), do: signal(st, path(tree, id), "TextSelectionChanged"))
      {:live, id} -> signal(st, path(tree, id), "Announcement", "", 1, 0, {"s", clean(sentence(tree.nodes[id]))})
      _ -> :ok
    end
  end

  defp sentence(node) do
    now = with({now, _, _} <- node.value, do: if(is_float(now), do: :erlang.float_to_binary(now, [:short]), else: to_string(now)))
    Enum.join(for(text <- [node.name, node.text && Access.Tree.cut(node.text), now], text not in [nil, ""], do: text), " ")
  end

  # A reader keeps a list of the children, so the places must fit after each signal.
  defp children(st, old, tree, id) do
    {was, now} = {for(child <- old.nodes[id].children, do: old.numbers[child]), for(child <- tree.nodes[id].children, do: tree.numbers[child])}
    {had, has} = {MapSet.new(was), MapSet.new(now)}
    out = for {n, i} <- Enum.with_index(was), n not in has, do: {i, n}
    come = for {n, i} <- Enum.with_index(now), n not in had, do: {i, n}
    say = fn what, at, n -> signal(st, path(tree, id), "ChildrenChanged", what, at, 0, {"(so)", {st.name, @here <> Integer.to_string(n)}}) end
    if now != [] and (length(out) + length(come) > @many or Enum.filter(was, &(&1 in has)) != Enum.filter(now, &(&1 in had))) do
      # With a wrong place, a reader forgets its list and asks for all of it.
      say.("add", -1, hd(now))
    else
      for {i, n} <- Enum.reverse(out), do: say.("remove", i, n)
      for {i, n} <- come, do: say.("add", i, n)
    end
  end
  # The nodes that stand in another one now. A new node says nothing of its children, so this looks at all. An item is another thing under a tree than under a list.
  defp moved(st, old, tree) do
    all = for {id, %{parent: parent}} <- tree.nodes, parent != nil, n = old.numbers[id], n == tree.numbers[id], old.numbers[old.nodes[id].parent] != tree.numbers[parent], do: {id, parent}
    for {id, parent} <- all do
      signal(st, path(tree, id), "PropertyChange", "accessible-parent", 0, 0, {"(so)", ref(st, tree, parent)})
      kind(st, old, tree, id)
    end
  end

  defp gone(st, numbers), do: if(st.name, do: for(n <- numbers, do: Dbus.emit(st.bus, {@items, @cache, "RemoveAccessible"}, "(so)", [{st.name, @here <> Integer.to_string(n)}])))

  # A node can become another kind of thing with the same number, such as a field that has more than one line now. A reader takes the interfaces only from the last value of a signal.
  defp kind(st, old, tree, id) do
    [was, {role, all} = now] = for tree <- [old, tree], do: {elem(role(tree, tree.nodes[id]), 0), interfaces(tree.nodes[id])}
    if(was != now, do: signal(st, path(tree, id), "PropertyChange", "accessible-role", 0, 0, {"u", role}, @object, %{"interfaces" => {"as", all}}))
  end
  defp states(st, window, old, id) do
    tree = st.windows[window].tree
    {was, now} = {state_set(old, id, false), state_set(tree, id, false)}
    for which <- was -- now, do: state(st, tree, id, which, false)
    for which <- now -- was, do: state(st, tree, id, which, true)
  end
  defp state(st, tree, id, which, on), do: signal(st, path(tree, id), "StateChanged", which |> Atom.to_string() |> String.replace("_", "-"), if(on, do: 1, else: 0))

  defp source(st, window), do: (case st.windows[window] do %{tree: tree} when tree != nil -> path(tree, tree.root); _ -> @root end)
  defp signal(st, path, member, detail \\ "", one \\ 0, two \\ 0, value \\ {"i", 0}, interface \\ @object, more \\ %{}) do
    if st.name, do: Dbus.emit(st.bus, {path, interface, member}, "siiva{sv}", [detail, one, two, value, more])
  end

  # ---- The answers

  # A call comes from any program of the person. All that does not fit gets an error, and nothing in it becomes an atom.
  defp answer(st, %{interface: interface, member: member, path: path, signature: signature, args: args}) do
    with {:object, object} when object != nil <- {:object, object(st, path)},
         {:method, takes} when takes != nil <- {:method, @methods[{interface, member}]},
         {:has, true} <- {:has, interface == @properties or interface in interfaces(object)},
         {:takes, true} <- {:takes, takes == signature} do
      if interface == @properties, do: property(st, object, member, args), else: method(st, object, interface, member, args)
    else
      {:object, _} -> {:error, "UnknownObject", "There is no such object, or it is gone"}
      {:method, _} -> {:error, "UnknownMethod", "There is no such method"}
      {:has, _} -> {:error, "UnknownInterface", "The object does not have this interface"}
      {:takes, _} -> {:error, "InvalidArgs", "The method takes other values"}
    end
  end

  defp object(_, @root), do: :root
  defp object(_, @items), do: :items
  defp object(st, @here <> digits) when byte_size(digits) <= 20 do
    with {number, ""} <- Integer.parse(digits), true <- Integer.to_string(number) == digits do
      Enum.find_value(st.windows, fn {window, %{tree: tree, texts: texts}} ->
        with(%{ids: %{^number => id}} <- tree, do: %{window: window, tree: tree, id: id, node: tree.nodes[id], number: number, counts: texts[id]}, else: (_ -> nil))
      end)
    else
      _ -> nil
    end
  end
  defp object(_, _), do: nil

  defp interfaces(:root), do: [@accessible, @application]
  defp interfaces(:items), do: [@cache]
  defp interfaces(%{node: node}), do: interfaces(node)
  defp interfaces(node) do
    [@accessible, @component] ++ if(node.role in @press, do: [@action], else: []) ++ if(node.text, do: [@text], else: []) ++ if(node.role == :text_field, do: [@editable], else: []) ++
      if(node.value, do: [@value], else: []) ++ if(node.role in @holds, do: [@selection], else: [])
  end

  defp property(st, object, "Get", [interface, name]) do
    with %{} = all <- properties(st, object, interface), value when value != nil <- all[name] do
      {:ok, "v", [value]}
    else
      _ -> {:error, "UnknownProperty", "There is no such property"}
    end
  end
  defp property(st, object, "GetAll", [interface]) do
    with(%{} = all <- properties(st, object, interface), do: {:ok, "a{sv}", [all]}, else: (_ -> {:error, "UnknownInterface", "The object does not have this interface"}))
  end
  defp property(_, :root, "Set", [@application, "Id", {"i", id}]), do: {:id, id}
  defp property(_, %{node: %{value: {_, _, _}, role: role, disabled: false}, number: number}, "Set", [@value, "CurrentValue", {"d", value}]) when is_number(value) and role != :progress, do: {:ok, "", [], [{:ask, number, {:value, value}}]}
  defp property(_, _, "Set", _), do: {:error, "PropertyReadOnly", "Nobody can set this property to this value"}

  defp properties(st, :root, @accessible), do: about(called(st), "", st.parent, length(shown(st)), "")
  defp properties(st, :root, @application), do: %{"ToolkitName" => {"s", "Vole"}, "Version" => {"s", version()}, "AtspiVersion" => {"s", "2.1"}, "Id" => {"i", st.id}}
  defp properties(st, %{tree: tree, node: node, id: id}, @accessible), do: about(clean(node.name), clean(node.help || ""), parent(st, tree, node), length(node.children), if(is_atom(id), do: clean(Atom.to_string(id)), else: ""))
  defp properties(_, %{node: node}, @action), do: if(node.role in @press, do: %{"NActions" => {"i", 1}})
  defp properties(_, %{node: %{text: text} = node, counts: counts}, @text) when text != nil do
    %{"CharacterCount" => {"i", Text.size(counts)}, "CaretOffset" => {"i", if(node.selection, do: Text.chars(node, counts, elem(node.selection, 1)), else: -1)}}
  end
  defp properties(_, %{node: %{value: {now, min, max}}}, @value), do: %{"MinimumValue" => {"d", min / 1}, "MaximumValue" => {"d", max / 1}, "MinimumIncrement" => {"d", 0.0}, "CurrentValue" => {"d", now / 1}, "Text" => {"s", ""}}
  defp properties(_, %{tree: tree, node: %{role: role} = node}, @selection) when role in @holds, do: %{"NSelectedChildren" => {"i", length(selected(tree, node))}}
  defp properties(_, object, interface), do: if(interface in interfaces(object), do: %{})

  defp about(name, help, parent, count, id) do
    %{"Name" => {"s", name}, "Description" => {"s", help}, "Parent" => {"(so)", parent}, "ChildCount" => {"i", count}, "Locale" => {"s", locale()}, "AccessibleId" => {"s", id}, "HelpText" => {"s", help}}
  end
  defp locale, do: Enum.find_value(["LC_ALL", "LC_MESSAGES", "LANG"], "C", &(with text when text not in [nil, ""] <- System.get_env(&1), true <- String.valid?(text), do: text, else: (_ -> nil)))
  defp version, do: to_string(Application.spec(:vole, :vsn) || "")

  # -- Accessible, Application and Cache

  defp method(st, object, @accessible, member, args) do
    case {member, args} do
      {"GetChildren", _} -> {:ok, "a(so)", [refs(st, object)]}
      {"GetChildAtIndex", [n]} -> {:ok, "(so)", [child(st, object, n) || @null]}
      {"GetIndexInParent", _} -> {:ok, "i", [index(st, object)]}
      {"GetRelationSet", _} -> {:ok, "a(ua(so))", [[]]}
      {"GetRole", _} -> {:ok, "u", [elem(role(object), 0)]}
      {name, _} when name in ["GetRoleName", "GetLocalizedRoleName"] -> {:ok, "s", [elem(role(object), 1)]}
      {"GetState", _} -> {:ok, "au", [bits(if(object == :root, do: [], else: state_set(object.tree, object.id, st.windows[object.window].active)))]}
      {"GetAttributes", _} -> {:ok, "a{ss}", [if(object != :root and object.node.live, do: %{"toolkit" => "Vole", "live" => "polite"}, else: %{"toolkit" => "Vole"})]}
      {"GetApplication", _} -> {:ok, "(so)", [{st.name, @root}]}
      {"GetInterfaces", _} -> {:ok, "as", [interfaces(object)]}
    end
  end
  defp method(_, _, @application, "GetLocale", _), do: {:ok, "s", [locale()]}
  # shortcut: each question makes the whole answer again (about 0.3 s with 10,000 nodes), and up to 1,000 calls can wait. Keep the answer until the next tree if a reader asks often.
  defp method(st, _, @cache, "GetItems", _) do
    trees = for window <- shown(st), do: {window, st.windows[window]}
    size = for {_, %{tree: tree}} <- trees, {_, node} <- tree.nodes, reduce: 0, do: (size -> size + byte_size(clean(node.name)) + byte_size(clean(node.help || "")) + 600)
    if size > @most do
      # A reader asks for each node by itself then.
      {:error, "LimitsExceeded", "The names of all objects are too long for one answer"}
    else
      app = {st.name, @root}
      nodes = for {window, %{tree: tree, active: active}} <- trees, {id, node} <- tree.nodes do
        {ref(st, tree, id), app, parent(st, tree, node), if(node.parent == nil, do: place(st, window), else: node.index), length(node.children), interfaces(node), clean(node.name), elem(role(tree, node), 0), clean(node.help || ""),
         bits(state_set(tree, id, active))}
      end
      {:ok, "a((so)(so)(so)iiassusau)", [[{app, app, st.parent, -1, length(trees), interfaces(:root), called(st), elem(role(:root), 0), "", bits([])} | nodes]]}
    end
  end

  # -- Component

  defp method(st, %{tree: tree, node: node, number: number} = object, @component, member, args) do
    case {member, args} do
      {"GetSize", _} -> {_, _, w, h} = extents(node.box, {0, 0}); {:ok, "ii", [w, h]}
      {"GetLayer", _} -> {:ok, "u", [if(node.parent == nil, do: 7, else: 3)]}
      {"GetMDIZOrder", _} -> {:ok, "n", [if(node.parent == nil, do: 0, else: -1)]}
      {"GetAlpha", _} -> {:ok, "d", [1.0]}
      {"GrabFocus", _} -> todo(keys?(tree, object.id), {:ask, number, :focus})
      {"ScrollTo", _} -> todo(true, {:ask, number, :show})
      {"GetExtents", [kind]} -> with_origin(object, kind, &{:ok, "(iiii)", [extents(node.box, &1)]})
      {"GetPosition", [kind]} -> with_origin(object, kind, fn origin -> {x, y, _, _} = extents(node.box, origin); {:ok, "ii", [x, y]} end)
      {"Contains", [x, y, kind]} -> with_origin(object, kind, &{:ok, "b", [&1 != nil and node.box != nil and inside?(node.box, moved({x, y}, &1))]})
      {"GetAccessibleAtPoint", [x, y, kind]} -> with_origin(object, kind, &{:ok, "(so)", [if(id = &1 && under(tree, object.id, moved({x, y}, &1)), do: ref(st, tree, id), else: @null)]})
      # Nobody but the program moves its things.
      _ -> {:ok, "b", [false]}
    end
  end

  # -- Action

  defp method(_, %{node: node, number: number}, @action, member, args) do
    case {member, args} do
      {"GetActions", _} -> {:ok, "a(sss)", [[{"click", "", ""}]]}
      {"DoAction", [0]} -> todo(not node.disabled, {:ask, number, :press})
      {"DoAction", _} -> {:ok, "b", [false]}
      {_, [n]} when n != 0 -> {:error, "InvalidArgs", "There is only the action 0"}
      {name, _} when name in ["GetName", "GetLocalizedName"] -> {:ok, "s", ["click"]}
      _ -> {:ok, "s", [""]}
    end
  end

  # -- Text and EditableText. A place out of the text is the nearest one in it, and -1 can mean the end.

  defp method(_, %{node: node, counts: counts, number: number} = object, @text, member, args) do
    size = Text.size(counts)
    byte = &Text.byte(node, counts, &1)
    select = fn from, to -> todo(from in 0..size and to in 0..size, {:ask, number, {:select, {byte.(from), byte.(to)}}}) end
    part = fn {from, to} -> {:ok, "sii", [clean(Text.slice(node, from, to)), Text.chars(node, counts, from), Text.chars(node, counts, to)]} end
    {from, to} = node.selection || {node.first, node.first}
    case {member, args} do
      {"GetText", [from, to]} -> {:ok, "s", [clean(Text.slice(node, byte.(from), byte.(if(to == -1, do: size, else: to))))]}
      {"GetCharacterAtOffset", [at]} -> {:ok, "i", [Text.char(node, byte.(at), at in 0..size)]}
      {"GetStringAtOffset", [at, kind]} -> with_unit([:letter, :word, :line, :row, :line], kind, &part.(Text.unit(node, byte.(at), &1)))
      {<<"GetText", where::binary>>, [at, kind]} ->
        with_unit([:letter, :word, :word, :line, :line, :row, :row], kind, fn unit ->
          {from, to} = Text.unit(node, byte.(at), unit)
          part.(case where do
            "AtOffset" -> {from, to}
            "BeforeOffset" -> if(from == node.first, do: {from, from}, else: Text.unit(node, Text.before(node, from), unit))
            "AfterOffset" -> if(to == node.first + byte_size(node.text), do: {to, to}, else: Text.unit(node, to, unit))
          end)
        end)
      {"SetCaretOffset", [at]} -> select.(at, at)
      {"GetNSelections", _} -> {:ok, "i", [if(from == to, do: 0, else: 1)]}
      {"GetSelection", [0]} when from != to -> {:ok, "ii", [Text.chars(node, counts, min(from, to)), Text.chars(node, counts, max(from, to))]}
      {"GetSelection", _} -> {:ok, "ii", [0, 0]}
      {"AddSelection", [a, b]} when from == to -> select.(a, b)
      {"SetSelection", [0, a, b]} -> select.(a, b)
      {"RemoveSelection", [0]} when from != to -> todo(true, {:ask, number, {:select, {to, to}}})
      {"GetCharacterExtents", [at, kind]} -> with_origin(object, kind, fn origin -> {a, b} = Text.unit(node, byte.(at), :letter); rectangle(node, a, b, origin) end)
      {"GetRangeExtents", [a, b, kind]} -> with_origin(object, kind, fn origin -> b = byte.(if(b == -1, do: size, else: b)); rectangle(node, min(byte.(a), b), b, origin) end)
      {"GetOffsetAtPoint", [x, y, kind]} ->
        with_origin(object, kind, fn origin ->
          at = origin && Text.at(node, moved({x, y}, origin))
          {:ok, "i", [if(at, do: Text.chars(node, counts, at), else: -1)]}
        end)
      {"ScrollSubstringTo", _} -> todo(true, {:ask, number, :show})
      # Vole knows no styles.
      {"GetAttributeValue", _} -> {:ok, "s", [""]}
      {name, _} when name in ["GetAttributes", "GetAttributeRun"] -> {:ok, "a{ss}ii", [%{}, 0, size]}
      {name, _} when name in ["GetDefaultAttributes", "GetDefaultAttributeSet"] -> {:ok, "a{ss}", [%{}]}
      {"GetBoundedRanges", _} -> {:ok, "a(iisv)", [[]]}
      _ -> {:ok, "b", [false]}
    end
  end
  defp method(_, %{node: node, number: number}, @editable, "SetTextContents", [text]), do: todo(not node.disabled, {:ask, number, {:text, text}})
  defp method(_, _, @editable, "CopyText", _), do: {:error, "NotSupported", "Only the program can copy"}
  # A program gets only the whole new text. One made here from the last tree could lose what the person wrote since then.
  defp method(_, _, @editable, _, _), do: {:ok, "b", [false]}

  # -- Selection: a reader can select one more, as a click does. What a click takes away, only the program knows.

  defp method(st, %{tree: tree, node: node}, @selection, member, args) do
    child = fn n -> id = if(n >= 0, do: Enum.at(node.children, n)); id != nil && {id, tree.nodes[id]} end
    case {member, args} do
      {"GetSelectedChild", [n]} -> id = if(n >= 0, do: Enum.at(selected(tree, node), n)); {:ok, "(so)", [if(id != nil, do: ref(st, tree, id), else: @null)]}
      {"IsChildSelected", [n]} -> {:ok, "b", [match?({_, %{selected: true}}, child.(n))]}
      {"SelectChild", [n]} ->
        case child.(n) do
          {_, %{selected: true}} -> {:ok, "b", [true]}
          {id, %{selected: false, disabled: false}} -> todo(true, {:ask, tree.numbers[id], :press})
          _ -> {:ok, "b", [false]}
        end
      _ -> {:ok, "b", [false]}
    end
  end

  # `true` says that the program hears it, and its next tree has what it did.
  defp todo(true, ask), do: {:ok, "b", [true], [ask]}
  defp todo(false, _), do: {:ok, "b", [false]}

  defp with_unit(units, kind, fun), do: if(unit = Enum.at(units, kind), do: fun.(unit), else: {:error, "InvalidArgs", "There is no such part of a text"})

  # ---- The parts of an answer

  defp path(tree, id), do: @here <> Integer.to_string(tree.numbers[id])
  defp ref(st, tree, id), do: {st.name, path(tree, id)}
  defp refs(st, :root), do: for(window <- shown(st), %{tree: tree} = st.windows[window], do: ref(st, tree, tree.root))
  defp refs(st, %{tree: tree, node: node}), do: for(id <- node.children, do: ref(st, tree, id))
  # One of 10,000 must not cost the texts of all.
  defp child(_, _, n) when n < 0, do: nil
  defp child(st, :root, n), do: Enum.at(refs(st, :root), n)
  defp child(st, %{tree: tree, node: node}, n), do: if((id = Enum.at(node.children, n)) != nil, do: ref(st, tree, id))
  defp parent(st, tree, node), do: if(node.parent == nil, do: {st.name, @root}, else: ref(st, tree, node.parent))
  defp index(_, :root), do: -1
  defp index(st, %{node: node, window: window}), do: if(node.parent == nil, do: place(st, window), else: node.index)
  defp selected(tree, node), do: Enum.filter(node.children, &(tree.nodes[&1].selected == true))

  defp role(:root), do: @roles.application
  defp role(%{tree: tree, node: node}), do: role(tree, node)
  defp role(tree, node) do
    @roles[case node do
      %{role: :item} -> if(over(tree, node.parent) == :tree, do: :tree_item, else: :item)
      %{role: :menu_item, checked: checked} when checked != nil -> :check_item
      %{role: :text_field, password: true} -> :password
      %{role: :text_field, lines: true} -> :page
      %{role: role} -> role
    end]
  end
  # An item can stand in another one, under a tree.
  defp over(tree, id), do: (case tree.nodes[id] do %{role: :item, parent: parent} -> over(tree, parent); %{role: role} -> role end)

  # `active` is true for the window with the keyboard. In another one, nothing has the focus.
  defp state_set(tree, id, active) do
    node = tree.nodes[id]
    on = not node.disabled
    for {which, true} <- [
      visible: true, showing: node.box != nil or node.parent == nil, enabled: on, sensitive: on, focusable: keys?(tree, id), focused: active and tree.focus == id, active: active and node.parent == nil,
      checkable: node.checked != nil, checked: node.checked == true, indeterminate: node.checked == :mixed, selectable: node.selected != nil, selected: node.selected == true,
      expandable: node.open != nil, expanded: node.open == true, collapsed: node.open == false, editable: on and node.role == :text_field, selectable_text: node.text != nil,
      multi_line: node.role == :text_field and node.lines, single_line: node.role == :text_field and not node.lines
    ], do: which
  end
  # Can it have the keyboard? A program can also give it to another node, such as a text that the person goes through.
  defp keys?(tree, id), do: (node = tree.nodes[id]; not node.disabled and (node.role in @keys or tree.focus == id))
  defp bits(states) do
    all = for which <- states, reduce: 0, do: (all -> Bitwise.bor(all, Bitwise.bsl(1, @states[which])))
    [Bitwise.band(all, 0xFFFFFFFF), Bitwise.bsr(all, 32)]
  end

  # Where the places of a question start: 1 is the window and 2 the parent. 0 is the screen, and nil then, because Wayland does not tell a program where its window is. AT-SPI wants -1 for what nobody knows.
  defp with_origin(%{tree: tree, node: node}, kind, fun) do
    case kind do
      0 -> fun.(nil)
      1 -> fun.({0, 0})
      2 -> fun.(with(parent when parent != nil <- node.parent, {x, y, _, _} <- tree.nodes[parent].box, do: {x, y}, else: (_ -> {0, 0})))
      _ -> {:error, "InvalidArgs", "There are no such coordinates"}
    end
  end
  defp extents(box, origin) when box == nil or origin == nil, do: {-1, -1, -1, -1}
  defp extents({x, y, w, h}, {ox, oy}), do: {whole(x - ox), whole(y - oy), whole(w), whole(h)}
  defp whole(n), do: n |> max(-0x80000000) |> min(0x7FFFFFFF) |> round()
  defp moved({x, y}, {ox, oy}), do: {x + ox, y + oy}
  defp inside?({x, y, w, h}, {px, py}), do: px >= x and px < x + w and py >= y and py < y + h

  # The smallest thing at a point. The last child is on top.
  defp under(tree, id, point) do
    node = tree.nodes[id]
    if(node.box == nil or inside?(node.box, point), do: node.children |> Enum.reverse() |> Enum.find_value(&under(tree, &1, point)) || if(node.box, do: id))
  end

  # The rectangle around a part of a text. Without its layout, only the place of the node is known.
  defp rectangle(node, from, to, origin) do
    box = case Access.Text.boxes(node, from, to) do
      [] -> node.box
      boxes ->
        {x, y} = {boxes |> Enum.map(&elem(&1, 0)) |> Enum.min(), boxes |> Enum.map(&elem(&1, 1)) |> Enum.min()}
        {x, y, (boxes |> Enum.map(&(elem(&1, 0) + elem(&1, 2))) |> Enum.max()) - x, (boxes |> Enum.map(&(elem(&1, 1) + elem(&1, 3))) |> Enum.max()) - y}
    end
    {:ok, "iiii", Tuple.to_list(extents(box, origin))}
  end

  # D-Bus has no zero byte in a text. The number of the characters stays.
  defp clean(text), do: String.replace(text, <<0>>, "\uFFFD")
end

defmodule Vole.Access.Linux.Text do
  @moduledoc false
  # The places of AT-SPI in the text of a node: characters (code points) from the start of the part that the systems get. Those of Vole are bytes from the start of the whole text.
  # `counts` has the number of characters before each 1024 bytes, and that of all. So a question looks at 1 KB, and not at the whole text.
  # shortcut: a part of a longer text starts at 0 too, because the characters before it are not counted. After `{:part, id}`, the same place has another number.
  alias Vole.Access
  @block 1024

  def counts(text), do: text |> counts(0, []) |> Enum.reverse() |> List.to_tuple()
  defp counts(<<block::binary-size(@block), rest::binary>>, n, out), do: counts(rest, n + count(block), [n | out])
  defp counts(rest, n, out), do: [n + count(rest), n | out]

  @doc "The characters that start in these bytes."
  def count(bytes), do: count(bytes, 0)
  defp count(<<a, b, c, d, rest::binary>>, n) when a < 0x80 and b < 0x80 and c < 0x80 and d < 0x80, do: count(rest, n + 4)
  defp count(<<2::2, _::6, rest::binary>>, n), do: count(rest, n)
  defp count(<<_, rest::binary>>, n), do: count(rest, n + 1)
  defp count("", n), do: n

  def size(counts), do: elem(counts, tuple_size(counts) - 1)

  @doc "The number of the character at a place of Vole."
  def chars(node, counts, at) do
    at = at - node.first
    block = div(at, @block)
    elem(counts, block) + count(binary_part(node.text, block * @block, at - block * @block))
  end

  @doc "The place of Vole for a character. One before the text is its start, and one after it its end."
  def byte(node, counts, char) do
    cond do
      char <= 0 -> node.first
      char >= size(counts) -> node.first + byte_size(node.text)
      true ->
        block = block(counts, char, 0, tuple_size(counts) - 2)
        node.first + walk(node.text, block * @block, char - elem(counts, block))
    end
  end
  # The last block with at most so many characters before it.
  defp block(_, _, low, low), do: low
  defp block(counts, char, low, high) do
    middle = div(low + high + 1, 2)
    if(elem(counts, middle) <= char, do: block(counts, char, middle, high), else: block(counts, char, low, middle - 1))
  end
  defp walk(text, at, left) do
    case :binary.at(text, at) do
      byte when byte in 0x80..0xBF -> walk(text, at + 1, left)
      _ when left == 0 -> at
      _ -> walk(text, at + 1, left - 1)
    end
  end

  def slice(node, from, to), do: if(from < to, do: binary_part(node.text, from - node.first, to - from), else: "")
  # A character, or 0 for one that is not there.
  def char(node, at, there), do: (case slice(node, at, node.first + byte_size(node.text)) do <<c::utf8, _::binary>> when there -> c; _ -> 0 end)
  @doc "The place of the character before `at`."
  def before(node, at), do: node.first + Access.Text.border(node.text, at - node.first - 1)

  @doc """
  The start and the end of the `:letter`, `:word`, `:row` or `:line` with the place `at`. At the end of the text there is no letter and no word, and the last row and the last line.
  shortcut: a sentence is the line around it, because Vole has no rules for sentences. The kinds of AT-SPI that go from one word end to the next one are as those from start to start.
  """
  def unit(node, at, unit) do
    stop = node.first + byte_size(node.text)
    case unit do
      :row ->
        n = Vole.Text.last(node.rows, &(&1 <= at))
        {elem(node.rows, n), if(n + 1 < tuple_size(node.rows), do: elem(node.rows, n + 1), else: stop)}
      :line ->
        from = case :binary.matches(node.text, "\n", scope: {0, at - node.first}) do [] -> node.first; all -> node.first + elem(List.last(all), 0) + 1 end
        {from, (case :binary.match(node.text, "\n", scope: {at - node.first, stop - at}) do {n, 1} -> node.first + n + 1; :nomatch -> stop end)}
      _ when at >= stop -> {stop, stop}
      _ -> to = Access.Text.next(node, at, unit); {min(Access.Text.prev(node, to, unit), at), to}
    end
  end

  @doc "The letter under a point of the window, or else the nearest place, and nil for a point that is not over the text."
  def at(%{box: box}, _) when box == nil, do: nil
  def at(%{box: {x, y, w, h}}, {px, py}) when px < x or px >= x + w or py < y or py >= y + h, do: nil
  def at(node, {px, py} = point) do
    Enum.find_value(Access.Text.letters(node), fn {from, _, x, y, w, h} -> if(px >= x and px < x + w and py >= y and py < y + h, do: from) end) || Access.Text.at(node, point)
  end
end
