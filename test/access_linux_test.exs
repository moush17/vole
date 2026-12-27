# The screen readers of Linux: AT-SPI on buses of this test, with a made-up service that says if a reader is there, a made-up registry, and this process as the reader. No window and no card.
Code.require_file("support/setup.ex", __DIR__)
Code.require_file("support/bus.ex", __DIR__)
Process.whereis(ExUnit.Server) || ExUnit.start()

defmodule Vole.AccessLinuxTest do
  use ExUnit.Case
  import ExUnit.CaptureLog
  alias Vole.{Access, Dbus}
  alias VoleTest.Bus
  @moduletag skip: (:os.type() != {:unix, :linux} && "only on Linux") || Bus.skip()

  @a "org.a11y.atspi."
  @here "/org/a11y/atspi/accessible/"
  @root @here <> "root"
  @bus {"org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus"}
  @properties "org.freedesktop.DBus.Properties"

  # ---- The made-up services

  # A program with this name on a bus. `answer` gets each call and gives `{signature, values}`, and the test hears of the call too.
  defp service(address, name, answer) do
    me = self()
    pid = spawn_link(fn ->
      {:ok, bus} = Dbus.start_link(address: address, owner: self())
      receive do {:dbus, ^bus, {:up, _}} -> :ok end
      {:ok, [1]} = Dbus.call(bus, Tuple.insert_at(@bus, 3, "RequestName"), "su", [name, 4])
      send(me, {:there, self()})
      serve(bus, answer, me)
    end)
    assert_receive {:there, ^pid}, 5000
    pid
  end
  defp serve(bus, answer, me) do
    receive do
      {:dbus, _, {:call, call}} -> {signature, values} = answer.(call); Dbus.reply(bus, call, signature, values); send(me, {:service, call.member, call.args, call.from})
      {:emit, args} -> apply(Dbus, :emit, [bus | args])
      {:answer, _} = new -> send(self(), new)
      _ -> :ok
    end
    serve(bus, (receive do {:answer, new} -> new after 0 -> answer end), me)
  end
  # `org.a11y.Bus`, as the launcher of AT-SPI has it.
  defp status(on, address) do
    fn
      %{member: "GetAll", args: ["org.a11y.Status"]} -> {"a{sv}", [%{"IsEnabled" => {"b", on}, "ScreenReaderEnabled" => {"b", false}}]}
      %{member: "GetAddress"} -> {"s", [address]}
    end
  end
  defp switch(pid, on, address) do
    send(pid, {:answer, status(on, address)})
    send(pid, {:emit, [{"/org/a11y/bus", @properties, "PropertiesChanged"}, "sa{sv}as", ["org.a11y.Status", %{"IsEnabled" => {"b", on}}, []]]})
  end
  defp registry(address), do: service(address, "org.a11y.atspi.Registry", fn %{member: "Embed"} -> {"(so)", [{":1.0", @root}]} end)

  defp folder do
    folder = Path.join(System.tmp_dir!(), "vole-access-#{System.pid()}-#{System.unique_integer([:positive])}")
    File.mkdir_p!(folder)
    on_exit(fn -> File.rm_rf!(folder) end)
    folder
  end
  defp put_address(address), do: System.put_env("DBUS_SESSION_BUS_ADDRESS", address)

  # The session bus, the bus of the readers, and Vole with a window `:main` that has the handle 7. The events come to this process, as `Vole` gets them.
  setup do
    old = System.get_env("DBUS_SESSION_BUS_ADDRESS")
    on_exit(fn -> put_address(old || "unix:path=/nowhere") end)
    {session, session_port} = Bus.start(folder())
    readers = folder()
    {address, port} = Bus.start(readers)
    put_address(session)
    :ets.new(Vole, [:named_table, :public])
    :ets.insert(Vole, {:window, 7})
    start_supervised!({Dbus, name: Dbus, tell: [Access]})
    start_supervised!({Access, {self(), Access.Linux}})
    :ets.delete(Vole, :access_starts)
    %{session: {session, session_port}, readers: {address, port}, folder: readers, address: address}
  end

  # A reader that is there, with its connection, and the name of Vole on that bus.
  defp reading(%{session: {session, _}, address: address}, tree) do
    service = service(session, "org.a11y.Bus", status(true, address))
    registry = registry(address)
    assert_receive {:window, 7, :access, :on}, 5000
    {bus, _} = client(address)
    :ok = Vole.access(:main, tree)
    assert_receive {:service, "Embed", [{vole, @root}], vole}, 5000
    %{bus: bus, vole: vole, service: service, registry: registry}
  end
  defp client(address) do
    {:ok, bus} = Dbus.start_link(address: address, owner: self())
    assert_receive {:dbus, ^bus, {:up, name}}, 5000
    Dbus.watch(bus, for(i <- ["Event.Object", "Event.Window", "Cache"], do: [interface: @a <> i]))
    assert_receive {:dbus, ^bus, {:up, ^name}}, 5000
    {bus, name}
  end

  defp ask(r, path, interface, member, signature \\ "", args \\ []), do: Dbus.call(r.bus, {r.vole, path, interface, member}, signature, args)
  defp items(r), do: (assert({:ok, [items]} = ask(r, "/org/a11y/atspi/cache", @a <> "Cache", "GetItems")); items)
  defp paths(r), do: Map.new(items(r), &{elem(&1, 6), elem(elem(&1, 0), 1)})
  defp children(r, path), do: (assert({:ok, [all]} = ask(r, path, @a <> "Accessible", "GetChildren")); Enum.map(all, &elem(&1, 1)))
  # What came until now. The question puts the signals that Vole sent before it into the mailbox first.
  defp signals(r), do: (ask(r, @root, @a <> "Accessible", "GetRole"); all(r.bus))
  defp all(bus), do: (receive do {:dbus, ^bus, {:signal, s}} -> [s | all(bus)] after 0 -> [] end)
  # The same for more signals than a mailbox takes, so this process reads them while they come.
  defp many(r) do
    task = Task.async(fn -> settled(); ask(r, @root, @a <> "Accessible", "GetRole") end)
    many(r.bus, task.ref)
  end
  defp many(bus, ref) do
    receive do
      {:dbus, ^bus, {:signal, s}} -> [s | many(bus, ref)]
      {^ref, _} -> Process.demonitor(ref, [:flush]); all(bus)
    end
  end
  defp told(r), do: for(%{args: [detail, one, _, value, _]} = s <- signals(r), do: {s.member, detail, one, value})
  # The process that a call or a crash must not change.
  defp settled, do: :sys.get_state(Access)
  # So many other connections has this bus.
  defp names(address) do
    {:ok, bus} = Dbus.start_link(address: address, owner: self())
    assert {:ok, [names]} = Dbus.call(bus, Tuple.insert_at(@bus, 3, "ListNames"))
    GenServer.stop(bus)
    Enum.count(names, &String.starts_with?(&1, ":")) - 1
  end
  defp until(fun), do: Enum.find_value(1..500, fn _ -> fun.() || (Process.sleep(10); nil) end) || flunk("it did not come")

  defp small(name \\ "Save"), do: {:window, :root, "W", [box: {0, 0, 300, 200}], [{:button, :save, name, [box: {10, 10, 80, 20}, focus: true]}, {:text_field, :field, "F", [text: "Grüße 👍🏽 x", selection: {0, 0}, lines: true]}, {:slider, :slider, "S", [value: {1, 0, 9}]}, {:list, :list, "L", [], [{:item, 1, "one", selected: true}, {:item, 2, "two", selected: false}]}]}

  # ---- When a reader is there

  test "without a reader, no connection to the bus of the readers opens", %{session: {session, _}, address: address} do
    settled()
    # Nobody has the service, and then it says that no reader is there.
    until(fn -> names(session) == 1 end)
    service = service(session, "org.a11y.Bus", status(false, address))
    assert_receive {:service, "GetAll", _, _}, 5000
    switch(service, false, address)
    assert_receive {:service, "GetAll", _, _}, 5000
    settled()
    assert Vole.access(:main, :no_tree) == :ok and not Access.on?()
    refute_received {:service, "GetAddress", _, _}
    refute_received {:window, _, :access, _}
    assert names(address) == 0
    # A reader comes later, goes, and comes again.
    registry(address)
    for _ <- 1..2 do
      switch(service, true, address)
      assert_receive {:window, 7, :access, :on}, 5000
      assert Access.on?() and names(address) == 2
      Vole.access(:main, small())
      assert_receive {:service, "Embed", _, _}, 5000
      switch(service, false, address)
      assert_receive {:window, 7, :access, :off}, 5000
      until(fn -> names(address) == 1 end)
      assert not Access.on?()
    end
    # The service ends while a reader is there.
    switch(service, true, address)
    assert_receive {:window, 7, :access, :on}, 5000
    Process.unlink(service)
    Process.exit(service, :kill)
    assert_receive {:window, 7, :access, :off}, 5000
  end

  test "a registry, a bus and a session bus that end and come back", %{session: session, readers: readers} = all do
    r = reading(all, small())
    Process.unlink(r.registry)
    Process.exit(r.registry, :kill)
    until(fn -> settled().sys.embed == :lost end)
    assert length(items(r)) == 8
    registry(all.address)
    assert_receive {:service, "Embed", _, _}, 5000
    refute_received {:window, 7, :access, _}
    log = capture_log(fn ->
      GenServer.stop(r.bus)
      Bus.stop(readers)
      assert_receive {:window, 7, :access, :off}, 5000
      # The next bus has another address.
      {address, port} = Bus.start(folder())
      send(r.service, {:answer, status(true, address)})
      assert_receive {:window, 7, :access, :on}, 10_000
      registry(address)
      Vole.access(:main, small("Again"))
      assert_receive {:service, "Embed", [{vole, _}], _}, 10_000
      {bus, _} = client(address)
      r = %{r | bus: bus, vole: vole}
      assert Map.has_key?(paths(r), "Again")
      # The session bus ends while a question about the reader waits. The reader is still there.
      Process.unlink(r.service)
      send(r.service, {:answer, fn _ -> Process.sleep(:infinity) end})
      send(r.service, {:emit, [{"/org/a11y/bus", @properties, "PropertiesChanged"}, "sa{sv}as", ["org.a11y.Status", %{}, []]]})
      until(fn -> settled().sys.asked != nil end)
      Bus.stop(session)
      settled()
      assert length(items(r)) == 8
      GenServer.stop(bus)
      Bus.stop({address, port})
      assert_receive {:window, 7, :access, :off}, 5000
    end)
    assert log =~ "D-Bus"
  end

  test "a second window that opens and closes, the keyboard, and a crash of Vole.Access", all do
    r = reading(all, small())
    [main] = children(r, @root)
    signals(r)
    :ets.insert(Vole, [{{:window, :two}, 8}, {{:name, :two}, true}])
    Access.open(:two, 8)
    assert_receive {:window, 8, :access, :on}
    Vole.access(:two, {:dialog, :root, "Two", [], [{:check, :c, "C", checked: false, focus: true}]})
    settled()
    assert [^main, two] = children(r, @root)
    assert told(r) == [{"ChildrenChanged", "add", 1, {"(so)", {r.vole, two}}}, {"Create", "", 0, {"s", "Two"}}]
    # The keyboard goes from one window to the other.
    key = fn window, m -> Vole.Names.hear({:window, window, m, 0, 0}); send(Access, {:active, window}); settled() end
    state = fn path -> {:ok, [[low, _]]} = ask(r, path, @a <> "Accessible", "GetState"); {Bitwise.band(low, 2) != 0, Bitwise.band(low, 0x1000) != 0} end
    [check] = children(r, two)
    assert {state.(two), state.(check)} == {{false, false}, {false, false}}
    key.(8, 0x0007)
    assert {state.(two), state.(check)} == {{true, false}, {false, true}}
    assert told(r) == [{"Activate", "", 0, {"s", "Two"}}, {"StateChanged", "active", 1, {"i", 0}}, {"StateChanged", "focused", 1, {"i", 0}}]
    key.(8, 0x0008)
    assert told(r) == [{"Deactivate", "", 0, {"s", "Two"}}, {"StateChanged", "active", 0, {"i", 0}}, {"StateChanged", "focused", 0, {"i", 0}}]
    # The keyboard comes while a tree waits. The reader hears of it all the same.
    :sys.suspend(Access)
    Vole.access(:two, {:dialog, :root, "Two", [], [{:check, :c, "C", checked: true, focus: true}]})
    Vole.Names.hear({:window, 8, 0x0007, 0, 0})
    send(Access, {:active, 8})
    :sys.resume(Access)
    settled()
    assert told(r) == [{"StateChanged", "checked", 1, {"i", 0}}, {"Activate", "", 0, {"s", "Two"}}, {"StateChanged", "active", 1, {"i", 0}}, {"StateChanged", "focused", 1, {"i", 0}}]
    key.(8, 0x0008)
    signals(r)
    # It closes, and nothing of it is there.
    :ets.delete(Vole, {:window, :two})
    Access.closed(8)
    Access.forget(:two)
    assert children(r, @root) == [main]
    assert {:error, {"org.freedesktop.DBus.Error.UnknownObject", _}} = ask(r, check, @a <> "Accessible", "GetRole")
    assert [{"Destroy", "", 0, _}, {"ChildrenChanged", "remove", 1, {"(so)", {_, ^two}}}] = told(r)
    # After a crash there is another connection, and the same tree has new numbers.
    capture_log(fn ->
      Process.exit(Process.whereis(Access), :kill)
      assert_receive {:window, 7, :access, :on}, 5000
      Vole.access(:main, small())
      assert_receive {:service, "Embed", [{vole, _}], _}, 5000
      r = %{r | vole: vole}
      assert [again] = children(r, @root)
      assert again != main and length(items(r)) == 8
      # The tree can be there before the bus is, and `:on` comes again for the next one.
      assert settled().sys.embed in [:out, :done]
    end)
  end

  # ---- Answers

  defp any(list), do: Enum.random(list)
  defp number, do: any([0, 0, 1, 2, 3, -1, -2, 7, 10, 11, 12, 1000, 0x7FFFFFFF, -0x80000000])
  defp value(type) do
    case type do
      "i" -> number()
      "u" -> any([0, 1, 2, 3, 4, 6, 7, 0xFFFFFFFF])
      "s" -> any(["", "a", "é👍", "Name", "Text", String.duplicate("x", 70_000), @a <> "Value", @a <> "Text", @a <> "Accessible"])
      "b" -> any([true, false])
      "v" -> any([{"i", number()}, {"d", any([:nan, :infinity, :minus_infinity, 1.0e300, -1.0, 5.0])}, {"s", "x"}, {"v", {"u", 1}}, {"ai", [1]}])
      "d" -> 0.5
      "ai" -> [1, 2]
    end
  end

  test "calls of a stranger get an answer or an error, and never end the process", all do
    r = reading(all, small())
    pid = Process.whereis(Access)
    old = Map.values(paths(r))
    methods = Access.Linux.methods()
    run = fn n ->
      for _ <- 1..n do
        {{interface, member}, takes} = any(methods)
        takes = any([takes, takes, takes, takes, any(["", "i", "s", "uuu", "v", "d", "ai"])])
        path = any([any(old), any(old), any(old), any(old), @root, "/org/a11y/atspi/cache", "/", @here <> any(["0", "x", "_1", "01", "99999999999999999999", "9999999999999999999999", "1/2"])])
        interface = any([interface, interface, interface, interface, interface, nil, "a.b"])
        assert (case ask(r, path, interface, any([member, member, member, member, "Nothing"]), takes, for(<<c <- String.replace(takes, "ai", "A")>>, do: value(if(c == ?A, do: "ai", else: <<c>>)))) do
          {:ok, _} -> true
          {:error, {"org.freedesktop.DBus.Error." <> _, text}} -> text != ""
        end)
      end
    end
    # A module brings its own atoms when it loads, such as the one with the rules of Unicode at the first word.
    Code.ensure_all_loaded(Application.spec(:vole, :modules))
    run.(300)
    atoms = :erlang.system_info(:atom_count)
    run.(8000)
    assert :erlang.system_info(:atom_count) - atoms < 20
    assert Process.whereis(Access) == pid
    # What came to the program is inside of the limits.
    settled()
    for {:window, 7, :access, event} <- drain() do
      assert (case event do
        {what, id} -> what in [:press, :focus, :show] and id in [:root, :save, :field, :slider, :list, 1, 2]
        {:value, :slider, v} -> v in [0, 5.0, 9]
        {:select, :field, {a, b}} -> a in 0..18 and b in 0..18
        {:text, :field, text} -> String.valid?(text)
      end)
    end
    # The nodes are gone, and all calls to their paths fail.
    Vole.access(:main, {:window, :other, "O", [], []})
    for path <- old -- [@root], {{interface, member}, takes} <- methods, takes == "" do
      assert {:error, {"org.freedesktop.DBus.Error.UnknownObject", _}} = ask(r, path, interface, member)
    end
  end
  defp drain, do: (receive do m -> [m | drain()] after 0 -> [] end)

  test "what a reader wants comes to the program", all do
    r = reading(all, small())
    paths = paths(r)
    does = fn name, interface, member, signature, args, event ->
      assert {:ok, [true]} = ask(r, paths[name], @a <> interface, member, signature, args)
      assert_receive {:window, 7, :access, ^event}
    end
    does.("Save", "Action", "DoAction", "i", [0], {:press, :save})
    does.("Save", "Component", "GrabFocus", "", [], {:focus, :save})
    does.("two", "Component", "ScrollTo", "u", [6], {:show, 2})
    does.("L", "Selection", "SelectChild", "i", [1], {:press, 2})
    # Two of the four letters before it have two bytes.
    does.("F", "Text", "SetCaretOffset", "i", [4], {:select, :field, {6, 6}})
    does.("F", "Text", "AddSelection", "ii", [6, 8], {:select, :field, {8, 16}})
    does.("F", "EditableText", "SetTextContents", "s", ["ö"], {:text, :field, "ö"})
    assert {:ok, []} = ask(r, paths["S"], @properties, "Set", "ssv", [@a <> "Value", "CurrentValue", {"d", 50.0}])
    assert_receive {:window, 7, :access, {:value, :slider, 9}}
    # A disabled button does nothing.
    Vole.access(:main, {:window, :root, "W", [], [{:button, :save, "Save", disabled: true}]})
    assert {:ok, [false]} = ask(r, paths["Save"], @a <> "Action", "DoAction", "i", [0])
  end

  # ---- The text

  @letters ["a", "b", " ", "\n", ".", "é", "م", "حبا ", "👍🏽", "👨‍👩‍👧", "日", "e\u0301", "\0"]
  test "characters and bytes, against a simple count" do
    alias Access.Linux.Text
    for _ <- 1..60 do
      text = Enum.map_join(1..any([1, 5, 500, 1500])//1, fn _ -> any(@letters) end)
      node = %{text: text, first: any([0, 777])}
      counts = Text.counts(text)
      points = String.codepoints(text)
      places = Enum.scan([0 | points], &(byte_size(&1) + &2)) |> Enum.map(&(&1 + node.first))
      assert Text.size(counts) == length(points)
      for {place, n} <- Enum.with_index(places), rem(n, 7) == 0 or n > length(points) - 3 do
        assert Text.byte(node, counts, n) == place
        assert Text.chars(node, counts, place) == n
      end
      assert {Text.byte(node, counts, -5), Text.byte(node, counts, length(points) + 5)} == {node.first, node.first + byte_size(text)}
    end
  end

  # ---- The signals

  # A random tree with the ids 1 to 12, each under a random one before it. Under a tree or a list, an item is another thing for a reader.
  defp random do
    ids = Enum.take_random(1..12, any(0..12))
    parents = Map.new(Enum.with_index(ids), fn {id, n} -> {id, any([0 | Enum.take(ids, n)])} end)
    build = fn build, parent -> for id <- Enum.shuffle(ids), parents[id] == parent, do: random(id, build.(build, id)) end
    {:window, 0, any(["W", "V"]), [], focus(build.(build, 0), any([nil | ids]))}
  end
  defp focus(nodes, id), do: for({role, i, name, opts, children} <- nodes, do: {role, i, name, [{:focus, i == id} | opts], focus(children, id)})
  defp random(id, children) do
    role = elem({:button, :list, :check, :menu_item, :text, :text_field, :slider}, rem(id, 7))
    more = if(role in [:text, :text_field], do: [text: any(["", "ab", "añb"] ++ if(role == :text, do: [nil], else: [])), lines: any([true, false])], else: [checked: any([nil, true, :mixed])])
    {role, id, any(["A", "B\0", "ü"]), more ++ [disabled: any([true, false]), selected: any([nil, true, false]), open: any([nil, true, false]), value: any([nil, {1, 0, 2}]), help: any([nil, "help"]), box: any([nil, {0, 0, 9, 9}])], children}
  end
  @states %{"active" => 1, "checked" => 4, "collapsed" => 5, "editable" => 7, "enabled" => 8, "expandable" => 9, "expanded" => 10, "focusable" => 11, "focused" => 12, "multi-line" => 17, "selectable" => 22, "selected" => 23, "sensitive" => 24,
            "showing" => 25, "single-line" => 26, "visible" => 30, "indeterminate" => 32, "selectable-text" => 38, "checkable" => 41}
  # The nodes as a reader keeps them: `%{path => map}`.
  defp kept(r) do
    items = items(r)
    lists = items |> Enum.filter(&(elem(&1, 3) >= 0)) |> Enum.group_by(&elem(elem(&1, 2), 1), &{elem(&1, 3), elem(elem(&1, 0), 1)}) |> Map.new(fn {parent, all} -> {parent, all |> Enum.sort() |> Enum.map(&elem(&1, 1))} end)
    Map.new(items, fn {{_, path}, _, {_, parent}, _, count, interfaces, name, role, help, [low, high]} ->
      assert length(lists[path] || []) == count
      {path, %{parent: parent, children: lists[path] || [], interfaces: interfaces, name: name, role: role, help: help, states: low + Bitwise.bsl(high, 32)}}
    end)
  end
  # As libatspi 2.52 does it with each signal.
  defp keep(%{member: "RemoveAccessible", args: [{_, path}]}, kept), do: Map.delete(kept, path)
  defp keep(%{path: path, member: member, args: [detail, one, _, {_, value}, more]}, kept) when is_map_key(kept, path) do
    node = kept[path]
    node = case more do %{"interfaces" => {"as", all}} -> %{node | interfaces: all}; _ -> node end
    %{kept | path => case {member, detail, value} do
      {"PropertyChange", "accessible-name", name} -> %{node | name: name}
      {"PropertyChange", "accessible-description", help} -> %{node | help: help}
      {"PropertyChange", "accessible-role", role} -> %{node | role: role}
      {"PropertyChange", "accessible-parent", {_, parent}} -> %{node | parent: parent}
      {"StateChanged", which, _} -> bit = Bitwise.bsl(1, Map.fetch!(@states, which)); %{node | states: if(one == 1, do: Bitwise.bor(node.states, bit), else: Bitwise.band(node.states, Bitwise.bnot(bit)))}
      {"ChildrenChanged", what, {_, child}} when node.children != nil ->
        rest = List.delete(node.children, child)
        cond do
          what == "remove" -> assert Enum.at(node.children, one) == child; %{node | children: rest}
          one < 0 or one > length(rest) -> %{node | children: nil}
          true -> %{node | children: List.insert_at(rest, one, child)}
        end
      _ -> node
    end}
  end
  # One that is new for the reader.
  defp keep(_, kept), do: kept

  test "what a reader keeps from the signals is what the answers say", all do
    r = reading(all, random())
    Vole.Names.hear({:window, 7, 0x0007, 0, 0})
    send(Access, {:active, 7})
    settled()
    signals(r)
    Enum.reduce(1..400, kept(r), fn _, kept ->
      Vole.access(:main, random())
      settled()
      kept = Enum.reduce(signals(r), kept, &keep/2)
      now = kept(r)
      assert Map.keys(kept) -- Map.keys(now) == []
      for {path, node} <- kept, do: assert({path, if(node.children == nil, do: %{node | children: now[path].children}, else: node)} == {path, now[path]})
      now
    end)
  end

  test "3,000 items in another list, under a tree, and gone", all do
    r = reading(all, {:window, 0, "W", [], []})
    items = for i <- 1..3000, do: {:item, i, "", []}
    signals(r)
    Enum.reduce([[{:list, :a, "", [], items}], [{:table, :b, "", [], items}], [{:tree, :c, "", [], items}], []], kept(r), fn children, kept ->
      Vole.access(:main, {:window, 0, "W", [], children})
      kept = Enum.reduce(many(r), kept, &keep/2)
      now = kept(r)
      assert Map.keys(kept) -- Map.keys(now) == []
      for {path, node} <- kept, do: assert({path, %{node | children: nil}} == {path, %{now[path] | children: nil}})
      now
    end)
  end

  test "names of zero bytes are not too long for an answer, and a text with the focus can have it", all do
    pid = Process.whereis(Access)
    zeros = :binary.copy(<<0>>, 16_000)
    r = reading(all, {:window, 0, "W", [], [{:text, :text, "T", [text: "a", focus: true]} | for(i <- 1..400, do: {:item, i, zeros, []})]})
    assert {:error, {"org.freedesktop.DBus.Error.LimitsExceeded", _}} = ask(r, "/org/a11y/atspi/cache", @a <> "Cache", "GetItems")
    assert Process.whereis(Access) == pid
    [text | _] = children(r, hd(children(r, @root)))
    assert {:ok, [[low, _]]} = ask(r, text, @a <> "Accessible", "GetState")
    assert Bitwise.band(low, 0x800) != 0
    assert {:ok, [true]} = ask(r, text, @a <> "Component", "GrabFocus")
    assert_receive {:window, 7, :access, {:focus, :text}}
  end

  test "a sentence, a value, a caret and a text as signals", all do
    r = reading(all, small())
    signals(r)
    Vole.say(:main, "a\0é")
    settled()
    assert told(r) == [{"Announcement", "", 1, {"s", "a\uFFFDé"}}]
    field = fn text, caret, value -> {:window, :root, "W", [], [{:text_field, :field, "F", [text: text, selection: {caret, caret}, focus: true]}, {:slider, :slider, "S", [value: {value, 0, 9}]}, {:status, :live, text, live: true}]} end
    Vole.access(:main, field.("äbc", 0, 1))
    settled()
    signals(r)
    Vole.access(:main, field.("äbc", 3, 2.5))
    settled()
    assert told(r) == [{"PropertyChange", "accessible-value", 0, {"d", 2.5}}, {"TextCaretMoved", "", 2, {"i", 0}}]
    Vole.access(:main, field.("äb👍c", 7, 2.5))
    settled()
    assert told(r) == [{"PropertyChange", "accessible-name", 0, {"s", "äb👍c"}}, {"TextChanged", "insert", 2, {"s", "👍"}}, {"TextCaretMoved", "", 3, {"i", 0}}, {"Announcement", "", 1, {"s", "äb👍c"}}]
  end
end
