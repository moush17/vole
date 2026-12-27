# D-Bus and the theme of Linux. The bytes need no bus. The other tests have a `dbus-daemon` of their own, or a made-up bus that breaks the rules.
Code.require_file("support/setup.ex", __DIR__)
Code.require_file("support/bus.ex", __DIR__)
Process.whereis(ExUnit.Server) || ExUnit.start()

defmodule Vole.DbusTest do
  use ExUnit.Case
  import ExUnit.CaptureLog
  alias Vole.{Dbus, Dbus.Wire}
  alias VoleTest.Bus

  # Made with `Gio.DBusMessage` of GLib: the bytes in the little order, and in the big one.
  @bytes [
    {"y", [200], "c8", "c8"},
    {"b", [true], "01000000", "00000001"},
    {"n", [-2], "feff", "fffe"},
    {"q", [65000], "e8fd", "fde8"},
    {"i", [-70000], "90eefeff", "fffeee90"},
    {"u", [4_000_000_000], "00286bee", "ee6b2800"},
    {"x", [-5_000_000_000], "000efad5feffffff", "fffffffed5fa0e00"},
    {"t", [18_000_000_000_000_000_000], "000008c5a1d8ccf9", "f9ccd8a1c5080000"},
    {"d", [-1.5], "000000000000f8bf", "bff8000000000000"},
    {"s", ["hé"], "0300000068c3a900", "0000000368c3a900"},
    {"o", ["/a/b_1"], "060000002f612f625f3100", "000000062f612f625f3100"},
    {"g", ["a{sv}"], "05617b73767d00", "05617b73767d00"},
    {"h", [3], "03000000", "00000003"},
    {"ay", [<<1, 2, 255>>], "030000000102ff", "000000030102ff"},
    {"ax", [[5]], "08000000000000000500000000000000", "00000008000000000000000000000005"},
    {"ax", [[]], "0000000000000000", "0000000000000000"},
    {"as", [["a", "bc"]], "0f000000010000006100000002000000626300", "0000000f000000016100000000000002626300"},
    {"aas", [[["a"], []]], "1000000006000000010000006100000000000000", "0000001000000006000000016100000000000000"},
    {"(yi)", [{1, -2}], "01000000feffffff", "01000000fffffffe"},
    {"a(yv)", [[{1, {"s", "x"}}]], "0a0000000000000001017300010000007800", "0000000a0000000001017300000000017800"},
    {"a{sv}", [%{"k" => {"u", 2}}], "1000000000000000010000006b0001750000000002000000", "0000001000000000000000016b0001750000000000000002"},
    {"a{sv}", [%{}], "0000000000000000", "0000000000000000"},
    {"v", [{"x", 5}], "01780000000000000500000000000000", "01780000000000000000000000000005"},
    {"v", [{"v", {"(is)", {1, "a"}}}], "0176000428697329000000000000000001000000010000006100", "0176000428697329000000000000000000000001000000016100"},
    # Each type at a place that does not fit it.
    {"ynyqyiyxydybysyoygyayy", [1, -2, 3, 4, 5, -6, 7, -8, 9, 0.25, 10, true, 11, "s", 12, "/", 13, "ai", 14, <<9>>, 15],
     "0100feff0300040005000000faffffff0700000000000000f8ffffffffffffff0900000000000000000000000000d03f0a000000010000000b0000000100000073000c00010000002f000d026169000e01000000090f",
     "0100fffe0300000405000000fffffffa0700000000000000fffffffffffffff809000000000000003fd00000000000000a000000000000010b0000000000000173000c00000000012f000d026169000e00000001090f"}
  ]
  @messages [
    {%{type: :call, flags: 2, path: "/x/y", interface: "org.a.I", member: "Do", to: "org.a.B", signature: "sau", args: ["hi", [1, 2]]},
     "6c01020114000000070000004b00000001016f00040000002f782f790000000002017300070000006f72672e612e490006017300070000006f72672e612e4200080167000373617500000000000000000301730002000000446f0000000000000200000068690000080000000100000002000000",
     "4201020100000014000000070000004b01016f00000000042f782f790000000002017300000000076f72672e612e490006017300000000076f72672e612e4200080167000373617500000000000000000301730000000002446f0000000000000000000268690000000000080000000100000002"},
    {%{type: :return, flags: 1, reply_to: 7, to: ":1.9", signature: "b", args: [true]},
     "6c02010104000000070000002000000006017300040000003a312e39000000000801670001620000050175000700000001000000",
     "4202010100000004000000070000002006017300000000043a312e39000000000801670001620000050175000000000700000001"},
    {%{type: :error, flags: 1, error: "org.a.No", reply_to: 7, to: ":1.9", signature: "s", args: ["no"]},
     "6c03010107000000070000003800000004017300080000006f72672e612e4e6f000000000000000006017300040000003a312e390000000008016700017300000501750007000000020000006e6f00",
     "4203010100000007000000070000003804017300000000086f72672e612e4e6f000000000000000006017300000000043a312e390000000008016700017300000501750000000007000000026e6f00"},
    {%{type: :signal, flags: 1, path: "/x", interface: "org.a.I", member: "Now"},
     "6c04010100000000070000002c00000001016f00020000002f7800000000000002017300070000006f72672e612e490003017300030000004e6f770000000000",
     "4204010100000000000000070000002c01016f00000000022f7800000000000002017300000000076f72672e612e490003017300000000034e6f770000000000"}
  ]
  @orders [little: 0, big: 1]
  @none %{path: nil, interface: nil, member: nil, error: nil, reply_to: nil, to: nil, from: nil, signature: "", args: []}
  @bus {"org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus"}

  defp hex(text), do: Base.decode16!(text, case: :lower)

  test "the bytes of each type and of each message are those of another program, in both orders" do
    for {signature, values, little, big} <- @bytes, {order, i} <- @orders, bytes = hex(elem({little, big}, i)) do
      assert {signature, Wire.encode(signature, values, order)} == {signature, bytes}
      assert {signature, Wire.decode(signature, bytes, order)} == {signature, {:ok, values}}
    end
    for {message, little, big} <- @messages, {order, i} <- @orders, bytes = hex(elem({little, big}, i)) do
      message = Map.merge(@none, Map.put(message, :serial, 7))
      assert Wire.next(bytes <> "more") == {:ok, message, "more"}
      # GLib has the fields in another order.
      assert byte_size(Wire.message(message, order)) == byte_size(bytes) and Wire.next(Wire.message(message, order)) == {:ok, message, ""}
      for n <- 0..(byte_size(bytes) - 1), do: assert(Wire.next(binary_part(bytes, 0, n)) == :more)
    end
    for v <- [:nan, :infinity, :minus_infinity], do: assert(Wire.decode("d", Wire.encode("d", [v])) == {:ok, [v]})
  end

  # A random type, and a value of it.
  defp type(deep) do
    case :rand.uniform(if(deep > 3, do: 13, else: 18)) do
      n when n <= 13 -> <<Enum.at(~c"ybnqiuxtdsogh", n - 1)>>
      14 -> "v"
      15 -> "a{" <> type(9) <> type(deep + 1) <> "}"
      16 -> "(" <> Enum.map_join(1..:rand.uniform(3), fn _ -> type(deep + 1) end) <> ")"
      _ -> "a" <> type(deep + 1)
    end
  end
  defp value(<<c>>, _) when c in ~c"nix", do: (bits = %{?n => 16, ?i => 32, ?x => 64}[c]; <<v::signed-size(^bits)>> = :rand.bytes(div(bits, 8)); v)
  defp value(<<c>>, _) when c in ~c"yquth", do: (bits = %{?y => 8, ?q => 16, ?u => 32, ?t => 64, ?h => 32}[c]; <<v::size(^bits)>> = :rand.bytes(div(bits, 8)); v)
  defp value("b", _), do: Enum.random([true, false])
  defp value("d", _), do: :rand.normal()
  defp value("s", _), do: Enum.random(["", "a", "né", "日本 text", String.duplicate("x", 50)])
  defp value("o", _), do: Enum.random(["/", "/a", "/org/a_1/B"])
  defp value("g", _), do: Enum.random(["", "ai", "a{sv}(ii)"])
  defp value("v", deep), do: (t = type(deep + 1); {t, value(t, deep + 1)})
  defp value("ay", _), do: :rand.bytes(:rand.uniform(9) - 1)
  defp value("a{" <> <<key::binary-1, rest::binary>>, deep), do: (t = binary_part(rest, 0, byte_size(rest) - 1); for(_ <- 1..:rand.uniform(4)//1, into: %{}, do: {value(key, deep), value(t, deep + 1)}))
  defp value("a" <> t, deep), do: for(_ <- 1..(:rand.uniform(4) - 1)//1, do: value(t, deep + 1))
  defp value("(" <> types, deep), do: types |> parts() |> Enum.map(&value(&1, deep + 1)) |> List.to_tuple()
  # The types of a struct, as texts.
  defp parts(")"), do: []
  defp parts(s), do: (n = long(s); [binary_part(s, 0, n) | parts(binary_part(s, n, byte_size(s) - n))])
  defp long("a" <> s), do: 1 + long(s)
  defp long(<<c, _::binary>> = s) when c in ~c"({", do: Enum.find(1..byte_size(s), fn n -> part = binary_part(s, 0, n); count(part, "(") + count(part, "{") == count(part, ")") + count(part, "}") end)
  defp long(_), do: 1
  defp count(s, c), do: length(:binary.matches(s, c))

  defp random do
    types = for _ <- 1..:rand.uniform(4), do: type(0)
    %{type: :signal, serial: :rand.uniform(0xFFFFFFFF), path: "/a/b", interface: "a.b", member: "C", signature: Enum.join(types), args: Enum.map(types, &value(&1, 0))}
  end

  test "random values there and back, and 3,000 changed messages in a few seconds" do
    messages = for _ <- 1..1500, m = random(), byte_size(m.signature) < 256, order <- [:little, :big] do
      bytes = Wire.message(m, order)
      assert Wire.next(bytes) == {:ok, Map.merge(%{@none | path: nil} |> Map.put(:flags, 0), m), ""}
      bytes
    end
    atoms = :erlang.system_info(:atom_count)
    {time, right} = :timer.tc(fn ->
      Enum.count(Enum.take(messages, 3000), fn bytes ->
        bytes = Vole.TestSetup.changed(bytes)
        bytes = if(:rand.uniform(4) == 1, do: binary_part(bytes, 0, :rand.uniform(byte_size(bytes))), else: bytes)
        case Wire.next(bytes) do
          # What is right goes out again.
          {:ok, m, _} when is_atom(m.type) -> assert is_binary(Wire.message(m)); true
          {:ok, _, _} -> true
          :more -> false
          {:error, reason} when is_atom(reason) -> false
        end
      end)
    end)
    assert right in 1..2900 and time < 5_000_000
    # Those of the code of this test.
    assert :erlang.system_info(:atom_count) - atoms < 50
  end

  test "what does not fit raises, and wrong bytes give an error" do
    for {signature, values} <- [{"y", [256]}, {"n", [-32769]}, {"u", [-1]}, {"b", [1]}, {"d", ["1"]}, {"s", [<<255>>]}, {"s", ["a\0"]}, {"s", [:a]}, {"o", ["a"]}, {"o", ["/a/"]}, {"o", ["/a//b"]}, {"o", ["/é"]}, {"g", ["a"]},
                                {"ay", [[1]]}, {"as", ["a"]}, {"(ii)", [{1}]}, {"a{sv}", [[]]}, {"v", [{"ii", 1}]}, {"v", [5]}, {"i", []}, {"i", [1, 2]}, {"()", [{}]}, {"a", [[]]}, {"{sv}", [%{}]}, {"a{vs}", [%{}]}, {"a{sss}", [%{}]},
                                {"(i", [{1}]}, {"i)", [1]}, {"r", [1]}, {"z", [1]}, {String.duplicate("i", 256), List.duplicate(1, 256)}, {String.duplicate("a", 33) <> "i", [[]]}, {String.duplicate("(", 33) <> "i" <> String.duplicate(")", 33), [1]}] do
      assert_raise ArgumentError, ~r/^D-Bus: /, fn -> Wire.encode(signature, values) end
    end
    assert Wire.decode(String.duplicate("a", 32) <> "i", <<0::32>>) == {:ok, [[]]}
    call = %{type: :call, path: "/", member: "A"}
    for wrong <- [%{path: nil}, %{member: "a.b"}, %{member: "1"}, %{interface: "a"}, %{interface: "a.b\n"}, %{to: "a"}, %{to: ".a.b"}, %{to: ":1"}, %{path: "x"}, %{interface: "a." <> String.duplicate("b", 254)}],
        do: assert_raise(ArgumentError, ~r/^D-Bus: /, fn -> Wire.message(Map.merge(call, wrong)) end)
    # A sign that is not 0 between two values, a sign too much, a wrong end, and no text.
    for {signature, bytes, reason} <- [{"yu", <<1, 9, 0, 0, 1, 0, 0, 0>>, :padding}, {"y", <<1, 2>>, :length}, {"b", <<2, 0, 0, 0>>, :boolean}, {"s", <<1, 0, 0, 0, ?a, 1>>, :length}, {"s", <<1, 0, 0, 0, 255, 0>>, :text},
                                       {"s", <<255, 255, 255, 255, ?a, 0>>, :length}, {"ai", <<6, 0, 0, 0, 1, 0, 0, 0, 2, 0>>, :length}, {"au", <<6, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0>>, :length}, {"v", <<2, ?i, ?i, 0, 0::64>>, :signature}],
        do: assert({signature, Wire.decode(signature, bytes)} == {signature, {:error, reason}})
    deep = fn n -> Enum.reduce(1..n, <<1, ?y, 0, 7>>, fn _, bytes -> <<1, ?v, 0, bytes::binary>> end) end
    assert {:ok, _} = Wire.decode("v", deep.(63))
    assert Wire.decode("v", deep.(64)) == {:error, :depth}
    assert Wire.decode("ab", <<4_000_000::little-32, 0::size(4_000_000 * 8)>>) == {:error, :values}
    # The size counts before the bytes are there. Then a number of 0, another version, and no order.
    assert Wire.next(<<?l, 1, 0, 1, 16 * 1024 * 1024::little-32, 1::little-32, 0::32>>) == {:error, :size}
    assert Wire.next(<<?l, 1, 0, 1, 0::32, 1::little-32, 0xFFFFFFFF::32>>) == {:error, :size}
    assert Wire.next(<<?l, 1, 0, 1, 0::96>>) == {:error, :serial}
    assert Wire.next(<<?l, 1, 0, 2>>) == {:error, :header} and Wire.next("HTTP/1.1") == {:error, :header}
    # A message without a field that it needs, and one of a kind that nobody knows.
    assert Wire.next(<<?l, 1, 0, 1, 0::32, 1::little-32, 0::32>>) == {:error, :field}
    assert {:ok, %{type: 9}, ""} = Wire.next(<<?l, 9, 0, 1, 0::32, 1::little-32, 0::32>>)
  end

  test "the addresses of a bus, and those that are left out" do
    assert Wire.addresses("unix:path=/run/user/1000/bus") == ["/run/user/1000/bus"]
    assert Wire.addresses("tcp:host=a,port=1;unix:abstract=/tmp/dbus-X%20y,guid=0123;unix:guid=1,path=/a%2cb;unix:path=/b") == [<<0, "/tmp/dbus-X y">>, "/a,b", "/b"]
    for wrong <- ["", ";", "unix", "unix:", "unix:path=", "unix:path=a", "unix:path=/a b", "unix:path=/a%2", "unix:path=/a%zz", "unix:tmpdir=/tmp", "unix:path=/a,abstract=b", "unix:path=/" <> String.duplicate("a", 107)], do: assert(Wire.addresses(wrong) == [])
    folder = System.get_env("XDG_RUNTIME_DIR")
    on_exit(fn -> address("unix:path=/nowhere"); if(folder, do: System.put_env("XDG_RUNTIME_DIR", folder), else: System.delete_env("XDG_RUNTIME_DIR")) end)
    System.put_env("XDG_RUNTIME_DIR", "/run/user/7")
    assert Dbus.session() == ["/nowhere"]
    for empty <- [&System.delete_env/1, &System.put_env(&1, "")], do: (empty.("DBUS_SESSION_BUS_ADDRESS"); assert(Dbus.session() == ["/run/user/7/bus"]))
    System.delete_env("XDG_RUNTIME_DIR")
    assert Dbus.session() == []
  end

  defp address(address), do: System.put_env("DBUS_SESSION_BUS_ADDRESS", address)
  defp folder do
    folder = Path.join(System.tmp_dir!(), "vole-bus-#{System.pid()}-#{System.unique_integer([:positive])}")
    File.mkdir_p!(folder)
    on_exit(fn -> File.rm_rf!(folder) end)
    folder
  end
  defp daemon(folder) do
    bus = {address, _} = Bus.start(folder)
    {address, fn -> Bus.stop(bus) end}
  end
  # A connection of the test process, with its name on the bus.
  defp client(address) do
    {:ok, bus} = Dbus.start_link(address: address, owner: self())
    assert_receive {:dbus, ^bus, {:up, name}}, 5000
    {bus, name}
  end
  # The next call for this connection.
  defp called(bus), do: (assert_receive({:dbus, ^bus, {:call, call}}, 5000); call)

  # A bus of the test that does `work.(socket)` for each connection, one after the other.
  defp made_up(works) do
    path = Path.join(folder(), "bus")
    {:ok, server} = :socket.open(:local, :stream)
    :ok = :socket.bind(server, %{family: :local, path: path})
    :ok = :socket.listen(server)
    me = self()
    pid = spawn_link(fn ->
      for {work, i} <- Enum.with_index(works) do
        {:ok, socket} = :socket.accept(server)
        {:ok, <<0, "AUTH EXTERNAL ", _::binary>>} = :socket.recv(socket)
        send(me, {:connection, i})
        work.(socket)
        # Until the other side ends it.
        _ = drain(socket)
      end
      receive do :end -> :ok end
    end)
    # The server ends with the process that opened it, and that is the test.
    {"unix:path=" <> path, pid}
  end
  defp drain(socket), do: (case :socket.recv(socket, 0, 20_000) do {:ok, _} -> drain(socket); _ -> :socket.close(socket) end)
  defp hello(socket) do
    :ok = :socket.send(socket, "OK 1234\r\n")
    {:ok, "BEGIN\r\n" <> bytes} = :socket.recv(socket)
    {:ok, %{member: "Hello", serial: serial}, _} = Wire.next(bytes)
    :ok = :socket.send(socket, Wire.message(%{type: :return, reply_to: serial, signature: "s", args: [":1.1"]}))
  end

  @linux :os.type() == {:unix, :linux} || "only on Linux"
  @tag skip: @linux != true && @linux
  test "a bus that breaks the rules, says nothing or takes nothing ends its connection, and costs one line in the log" do
    say = fn bytes -> &:socket.send(&1, bytes) end
    large = Wire.message(%{type: :signal, path: "/", interface: "a.b", member: "C", signature: "ay", args: [:binary.copy("x", 12_000_000)]})
    {address, server} = made_up([
      fn _ -> :nothing end, say.("REJECTED DBUS_COOKIE_SHA1\r\n"), say.(:binary.copy("x", 20_000)), say.("OK 1\r\nno message"), &:socket.shutdown(&1, :read_write),
      fn socket -> hello(socket); :socket.send(socket, <<?l, 1, 0, 1, 0xFFFFFFFF::32, 1::little-32, 0::32>>) end,
      # It never reads.
      fn socket -> hello(socket); receive do :read -> :ok end end,
      &hello/1
    ])
    log = capture_log(fn ->
      {:ok, bus} = Dbus.start_link(address: address)
      Dbus.watch(bus)
      # It waits for the connection, up to its own time.
      assert Dbus.call(bus, Tuple.insert_at(@bus, 3, "GetId"), "", [], 100) == {:error, :timeout}
      assert_receive {:dbus, ^bus, :down}, 5000
      assert Dbus.call(bus, Tuple.insert_at(@bus, 3, "GetId")) == {:error, :lost}
      assert_receive {:dbus, ^bus, {:up, ":1.1"}}, 15_000
      assert_receive {:dbus, ^bus, :down}, 5000
      assert_receive {:dbus, ^bus, {:up, ":1.1"}}, 5000
      Dbus.ask(bus, :waits, Tuple.insert_at(@bus, 3, "GetId"))
      for _ <- 1..4, do: GenServer.cast(bus, {:send, large})
      assert_receive {:dbus, ^bus, {:answer, :waits, {:error, :lost}}}, 5000
      assert_receive {:dbus, ^bus, :down}, 5000
      send(server, :read)
      assert_receive {:dbus, ^bus, {:up, ":1.1"}}, 5000
      refute_received {:dbus, ^bus, _}
      GenServer.stop(bus)
    end)
    for i <- 0..7, do: assert_received({:connection, ^i})
    assert length(String.split(log, "D-Bus")) == 2, log
    send(server, :end)
  end

  @tag skip: Bus.skip()
  test "two programs call each other, and one of the system calls them" do
    {address, stop} = daemon(folder())
    {a, me} = client(address)
    {b, other} = client(address)
    assert {:ok, [names]} = Dbus.call(a, Tuple.insert_at(@bus, 3, "ListNames"))
    assert me in names and other in names
    args = [%{"é" => {"(ax)", {[1, -2]}}}, <<0, 1>>, 0.5]
    Dbus.ask(a, :there, {other, "/b", "a.b.I", "Echo"}, "a{sv}ayd", args)
    assert %{from: ^me, path: "/b", interface: "a.b.I", member: "Echo", signature: "a{sv}ayd", args: ^args} = call = called(b)
    Dbus.ask(b, :back, {me, "/a", "a.b.I", "No"})
    Dbus.reply(b, call, "a{sv}ayd", args)
    assert_receive {:dbus, ^a, {:answer, :there, {:ok, ^args}}}, 5000
    Dbus.fail(a, called(a), "a.b.Error", "no é")
    assert_receive {:dbus, ^b, {:answer, :back, {:error, {"a.b.Error", "no é"}}}}, 5000
    # An answer that comes too late goes nowhere. Each number of a question has its own answer.
    Dbus.ask(a, :late, {other, "/", "a.b.I", "Slow"}, "", [], 50)
    Dbus.ask(a, :next, {other, "/", "a.b.I", "Next"})
    assert_receive {:dbus, ^a, {:answer, :late, {:error, :timeout}}}, 5000
    for _ <- 1..2, do: (call = called(b); Dbus.reply(b, call, "s", [call.member]))
    assert_receive {:dbus, ^a, {:answer, :next, {:ok, ["Next"]}}}, 5000
    refute_received {:dbus, _, _}
    assert {:error, {"org.freedesktop.DBus.Error.ServiceUnknown", _}} = Dbus.call(a, {"a.b.Nobody", "/", "a.b.I", "X"})
    # An answer of a third program does not count.
    {c, _} = client(address)
    Dbus.ask(a, :mine, {other, "/", "a.b.I", "Mine"})
    call = called(b)
    GenServer.cast(c, {:send, Wire.message(%{type: :return, reply_to: call.serial, to: me, signature: "s", args: ["false"]})})
    # `a` has it when the answer to this is here.
    assert Dbus.call(c, {me, "/", "org.freedesktop.DBus.Peer", "Ping"}) == {:ok, []}
    refute_received {:dbus, ^a, _}
    Dbus.reply(b, call, "s", ["true"])
    assert_receive {:dbus, ^a, {:answer, :mine, {:ok, ["true"]}}}, 5000
    GenServer.stop(c)
    # 15 MB go through, in both directions.
    large = :rand.bytes(15_000_000)
    Dbus.ask(a, :large, {other, "/", "a.b.I", "Large"}, "ay", [large], 20_000)
    assert_receive {:dbus, ^b, {:call, %{args: [^large]} = call}}, 20_000
    Dbus.reply(b, call, "ay", [large])
    assert_receive {:dbus, ^a, {:answer, :large, {:ok, [^large]}}}, 20_000

    # A program that is not ours, with the other calls that each program answers.
    send = fn to, name, args -> System.cmd("dbus-send", ["--bus=#{address}", "--print-reply", "--dest=#{to}", "/a", name | args], stderr_to_stdout: true) end
    task = Task.async(fn -> send.(me, "a.b.I.Echo", ["int16:-5", "string:é", "array:string:x,y", "dict:string:int32:one,1", "variant:double:2.5", "objpath:/z"]) end)
    assert %{signature: "nsasa{si}vo", args: [-5, "é", ["x", "y"], %{"one" => 1}, {"d", 2.5}, "/z"]} = call = called(a)
    Dbus.reply(a, call, "(nb)a{sv}", [{-7, true}, %{"k" => {"ao", ["/q"]}}])
    assert {text, 0} = Task.await(task)
    for part <- ["int16 -7", "boolean true", ~s(string "k"), ~s(object path "/q")], do: assert(text =~ part)
    assert {_, 0} = send.(me, "org.freedesktop.DBus.Peer.Ping", [])
    assert {text, 0} = send.(me, "org.freedesktop.DBus.Peer.GetMachineId", [])
    assert text =~ ~r/string "[0-9a-f]{32}"/
    for bus <- [a, b], do: GenServer.stop(bus)
    stop.()
  end

  @tag skip: Bus.skip()
  test "a process hears the signals of its rules, one that does not read gets no more, and a connection ends with its owner" do
    {address, stop} = daemon(folder())
    {a, me} = client(address)
    {b, other} = client(address)
    signal = fn path, member, signature, args -> Dbus.emit(b, {path, "a.b.I", member}, signature, args) end
    Dbus.watch(a, [[interface: "a.b.I", member: "One", arg0: "x"], [path: "/two", sender: other]])
    assert_receive {:dbus, ^a, {:up, ^me}}, 5000
    for {path, member, signature, args} <- [{"/", "One", "s", ["y"]}, {"/", "One", "s", ["x"]}, {"/two", "Two", "", []}, {"/two", "One", "s", ["x"]}, {"/", "Two", "", []}], do: signal.(path, member, signature, args)
    # One that is for this connection alone, and no rule wants it.
    Dbus.emit(b, {"/", "a.b.I", "Two"}, "", [], me)
    Dbus.emit(b, {"/two", "a.b.I", "End"}, "", [], me)
    got = for _ <- 1..4, do: (assert_receive({:dbus, ^a, {:signal, s}}, 5000); {s.path, s.member, s.from})
    assert got == [{"/", "One", other}, {"/two", "Two", other}, {"/two", "One", other}, {"/two", "End", other}]
    # New rules take the place of the old ones.
    Dbus.watch(a, [[member: "Three"]])
    assert_receive {:dbus, ^a, {:up, ^me}}, 5000
    for member <- ["One", "Three"], do: signal.("/two", member, "s", ["x"])
    assert_receive {:dbus, ^a, {:signal, %{member: "Three"}}}, 5000
    refute_received {:dbus, ^a, _}
    assert_raise ArgumentError, ~r/arg0/, fn -> Dbus.watch(a, [[arg0: "it's"]]) end

    # The owner of `c` never reads.
    test = self()
    owner = spawn(fn -> {:ok, c} = Dbus.start_link(address: address, owner: self()); receive do {:dbus, ^c, {:up, name}} -> send(test, {c, name}) end; Dbus.watch(c, [[interface: "a.b.I"]]); receive do :end -> :ok end end)
    assert_receive {c, third}, 5000
    ref = Process.monitor(c)
    # After this answer the bus knows the rule.
    Dbus.call(c, Tuple.insert_at(@bus, 3, "GetId"))
    for _ <- 1..3000, do: signal.("/", "Many", "s", [String.duplicate("x", 200)])
    Dbus.ask(b, :full, {third, "/", "a.b.I", "X"})
    assert_receive {:dbus, ^b, {:answer, :full, {:error, {"org.freedesktop.DBus.Error.LimitsExceeded", _}}}}, 10_000
    assert Process.info(owner, :message_queue_len) == {:message_queue_len, 1000}
    send(owner, :end)
    assert_receive {:DOWN, ^ref, _, _, :normal}, 5000
    for bus <- [a, b], do: GenServer.stop(bus)
    stop.()
  end

  @tag skip: Bus.skip()
  test "a bus that ends and comes back is found again in 5 s, with the rules" do
    folder = folder()
    {address, stop} = daemon(folder)
    {a, _} = client(address)
    Dbus.watch(a, [[member: "Now"]])
    assert_receive {:dbus, ^a, {:up, _}}, 5000
    capture_log(fn ->
      last = Enum.reduce([0, 4000], stop, fn pause, stop ->
        stop.()
        assert_receive {:dbus, ^a, :down}, 5000
        Process.sleep(pause)
        refute_received {:dbus, ^a, _}
        {_, stop} = daemon(folder)
        assert_receive {:dbus, ^a, {:up, _}}, 5000
        {b, _} = client(address)
        Dbus.emit(b, {"/", "a.b.I", "Now"})
        assert_receive {:dbus, ^a, {:signal, %{member: "Now"}}}, 5000
        GenServer.stop(b)
        stop
      end)
      GenServer.stop(a)
      last.()
    end)
  end

  # `Vole.Screens` with a window that no compositor knows. The test is in the place of `Vole`.
  defp screens do
    Vole.TestSetup.no_demo()
    :ets.new(Vole, [:named_table, :public])
    :ets.insert(Vole, {:window, 1})
    start_supervised!({Dbus, name: Dbus, tell: [Vole.Screens]})
    start_supervised!({Vole.Screens, self()})
  end
  defp hears(theme), do: assert_receive({:window, 1, :system, {:theme, ^theme}}, 5000)
  defp quiet, do: refute_receive({:window, 1, :system, _}, 200)

  @tag skip: Bus.skip()
  test "the theme comes from the portal, also from an old one, and after each of the processes came again" do
    on_exit(fn -> address("unix:path=/nowhere") end)
    folder = folder()
    {address, stop} = daemon(folder)
    address(address)
    portal = Bus.portal(address, 1)
    screens()
    # The first word is no change.
    assert Vole.theme() == :dark
    quiet()
    for {number, theme} <- [{2, :light}, {0, :unknown}, {1, :dark}], do: (send(portal, {:set, number}); hears(theme); assert(Vole.theme() == theme))
    # Any program can send such a signal, so only the portal counts.
    {b, _} = client(address)
    Dbus.emit(b, {"/org/freedesktop/portal/desktop", "org.freedesktop.portal.Settings", "SettingChanged"}, "ssv", ["org.freedesktop.appearance", "color-scheme", {"u", 2}])
    quiet()
    GenServer.stop(b)
    # Changes in a row: the last one counts.
    for number <- [2, 1, 2, 1, 2], do: send(portal, {:set, number})
    hears(:light)
    Process.sleep(200)
    assert Vole.theme() == :light
    drop()
    for name <- [Dbus, Vole.Screens] do
      old = Process.whereis(name)
      capture_log(fn ->
        Process.exit(old, :kill)
        Enum.find(1..100, fn _ -> Process.whereis(name) not in [nil, old] || Process.sleep(10) != :ok end)
        Process.sleep(50)
      end)
      assert Vole.theme() == :light
      # The new connection is there when the bus has its rules.
      Dbus.call(Dbus, Tuple.insert_at(@bus, 3, "GetId"))
      send(portal, {:set, 1})
      hears(:dark)
      send(portal, {:set, 2})
      hears(:light)
    end
    # Another portal takes the place of this one.
    Process.unlink(portal)
    Process.exit(portal, :kill)
    portal = Bus.portal(address, 1, 1)
    hears(:dark)
    capture_log(fn ->
      Process.unlink(portal)
      Process.exit(portal, :kill)
      stop.()
      quiet()
      assert Vole.theme() == :dark
      {_, stop} = daemon(folder)
      portal = Bus.portal(address, 2)
      hears(:light)
      assert Vole.theme() == :light
      Process.unlink(portal)
      Process.exit(portal, :kill)
      stop_supervised!(Dbus)
      stop.()
    end)
  end
  defp drop, do: (receive do {:window, 1, _, _} -> drop() after 0 -> :ok end)

  @tag skip: Bus.skip()
  test "without a bus or a portal the theme is :unknown at once, and one that is slow brings the event later" do
    on_exit(fn -> address("unix:path=/nowhere") end)
    folder = folder()
    pid = screens()
    {time, theme} = :timer.tc(&Vole.theme/0)
    assert theme == :unknown and time < 500_000
    stop_supervised!(Vole.Screens)
    refute Process.alive?(pid)
    {address, stop} = daemon(folder)
    address(address)
    # The setting is not known, and then nobody has the name.
    portal = Bus.portal(address, nil)
    stop_supervised!(Dbus)
    start_supervised!({Dbus, name: Dbus, tell: [Vole.Screens]})
    pid = start_supervised!({Vole.Screens, self()})
    assert Vole.theme() == :unknown
    Process.unlink(portal)
    Process.exit(portal, :kill)
    send(pid, {:dbus, Dbus, {:up, ":1.1"}})
    assert Vole.theme() == :unknown
    quiet()
    portal = Bus.portal(address, 1)
    hears(:dark)
    # It answers after 2 s. The call waits for one second only, and nothing else waits.
    send(portal, {:late, 2000})
    stop_supervised!(Vole.Screens)
    pid = start_supervised!({Vole.Screens, self()})
    task = Task.async(fn -> :timer.tc(&Vole.theme/0) end)
    {time, []} = :timer.tc(fn -> List.wrap(Process.alive?(pid) && Enum.reject(Vole.screens(), & &1)) end)
    assert time < 500_000
    assert {time, :unknown} = Task.await(task)
    assert time in 500_000..1_500_000
    hears(:dark)
    Process.unlink(portal)
    Process.exit(portal, :kill)
    stop_supervised!(Dbus)
    stop.()
  end
end
