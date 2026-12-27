# Gamepads. No test needs a real one: on Linux the files are pipes in a folder of the test, and a function stands in for XInput.
defmodule Vole.PadTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog
  alias Vole.Pad

  @linux :os.type() == {:unix, :linux}
  # From real pads, in `test/testevdev.c` of SDL: Xbox 360, Xbox Series with Bluetooth, DualSense and DualShock 3.
  @xbox {"045e", "7cdb000000000000 0 0 0 0", "3003f"}
  @bluetooth {"045e", "7fff000000000000 0 8000000000 0 0", "30627"}
  @dualsense {"054c", "7fdb000000000000 0 0 0 0", "3003f"}
  @dualshock3 {"054c", "f00000000 0 0 0 7fdb000000000000 0 0 0 0", "3f"}
  @free %{left_x: 0.0, left_y: 0.0, right_x: 0.0, right_y: 0.0, left_trigger: 0.0, right_trigger: 0.0}

  defp map({vendor, keys, axes}), do: Pad.Linux.map(keys <> "\n", axes <> "\n", vendor)
  defp in_order(all), do: for({_, meaning} <- Enum.sort(all), do: meaning)

  test "the numbers of an Xbox pad and of a PlayStation pad" do
    {buttons, axes} = map(@xbox)
    assert in_order(buttons) == for(b <- [:south, :east, :west, :north, :left_shoulder, :right_shoulder, :back, :start, :guide, :left_stick, :right_stick], do: {:button, b})
    assert in_order(axes) == [axis: :left_x, axis: :left_y, trigger: :left_trigger, axis: :right_x, axis: :right_y, trigger: :right_trigger, cross: {:left, :right}, cross: {:up, :down}] |> Enum.map(fn {:cross, {a, b}} -> {:cross, a, b}; other -> other end)

    # Its triggers are buttons too, and those say nothing.
    {buttons, ^axes} = map(@dualsense)
    assert in_order(buttons) == [button: :south, button: :east, button: :north, button: :west, button: :left_shoulder, button: :right_shoulder] ++ [:nothing, :nothing] ++ for(b <- [:back, :start, :guide, :left_stick, :right_stick], do: {:button, b})

    # The number 2 has no place: BTN_C.
    {buttons, axes} = map(@bluetooth)
    assert %{0 => {:button, :south}, 3 => {:button, :west}, 4 => {:button, :north}, 10 => {:button, :back}} = buttons
    refute is_map_key(buttons, 2)
    assert Enum.take(in_order(axes), 6) == [axis: :left_x, axis: :left_y, axis: :right_x, axis: :right_y, trigger: :right_trigger, trigger: :left_trigger]
  end

  test "a cross and triggers that are buttons, buttons before BTN_JOYSTICK, and files that are no pad" do
    {buttons, _} = map(@dualshock3)
    assert Enum.take(in_order(buttons), -4) == [button: :up, button: :down, button: :left, button: :right]
    # The Pro Controller of Nintendo, as `hid-nintendo` has it.
    {buttons, axes} = map({"057e", "7fdb000000000000 0 0 0 0", "3001b"})
    assert %{2 => {:button, :north}, 3 => {:button, :west}, 6 => {:trigger, :left_trigger}, 7 => {:trigger, :right_trigger}} = buttons
    assert Enum.take(in_order(axes), 4) == [axis: :left_x, axis: :left_y, axis: :right_x, axis: :right_y]
    # 0x101 comes after 0x130.
    assert {%{0 => {:button, :south}} = buttons, %{}} = map({"", "1000000000002 0 0 0 0", "0"})
    assert map_size(buttons) == 1
    assert map({"054c", "0", "3f"}) == nil
    # The receiver of a mouse, with its buttons and a key for media, is no pad.
    assert map({"046d", "100000000 0 1f0000 0 0 0 0", "3"}) == nil
    # A flight stick with 24 buttons and no hat: those from 0x2C0 on have numbers. With BTN_SOUTH they are the cross.
    {buttons, _} = map({"", "ff 0 0 0 0 0 0 ffff00000000 0 0 0 0", "3"})
    refute Enum.any?(buttons, fn {_, meaning} -> meaning in [button: :left, button: :up] end)
    assert %{11 => {:button, :left}, 14 => {:button, :down}} = elem(map({"045e", "f 0 0 0 0 0 0 7cdb000000000000 0 0 0 0", "3f"}), 0)
    # The wireless Xbox 360 pad has a hat too.
    assert %{11 => :nothing, 14 => :nothing} = elem(map({"045e", "f 0 0 0 0 0 0 7cdb000000000000 0 0 0 0", "3003f"}), 0)
    assert map({"", "no hex", "zz 1"}) == nil
  end

  test "a stick that sent nothing yet is in its middle, and a trigger is free" do
    start = fn n -> <<0::32, -32767::native-16, 0x82, n>> end
    assert {[{:axis, "a", :left_x, +0.0}, {:axis, "a", :left_trigger, +0.0}], ""} = Pad.Linux.events(start.(0) <> start.(2), "a", map(@xbox), [])
    assert Pad.child_spec(self()).restart == :transient
  end

  test "bytes of the kernel that are cut or of an unknown kind" do
    map = map(@xbox)
    assert Pad.Linux.events(button(0, 1) <> <<1, 2, 3>>, "a", map, []) == {[{:button, "a", :south, true}], <<1, 2, 3>>}
    assert Pad.Linux.events(<<0::32, 1::native-16, 4, 0, 0::32, 1::native-16, 0x80, 0>>, "a", map, []) == {[], ""}
    assert Pad.Linux.events(button(200, 1) <> axis(9, -32768), "a", map, []) == {[{:button, "a", {:button, 200}, true}, {:axis, "a", {:axis, 9}, -1.0}], ""}
    all = for t <- 0..255, n <- [0, 7, 255], v <- [-32768, 0, 32767], into: "", do: <<0::32, v::native-16, t, n>>
    assert {events, ""} = Pad.Linux.events(all, "a", map, [])
    for {:axis, _, _, v} <- events, do: assert(v >= -1.0 and v <= 1.0)
  end

  # These events of the pad 0 come, in any order.
  defp come(events), do: for(e <- events, message = {:vole, List.to_tuple([:pad, 0 | Tuple.to_list(e)])}, do: assert_receive(^message, 1000))
  defp button(n, v), do: <<7::32, v::native-16, 1, n>>
  defp axis(n, v), do: <<7::32, v::native-16, 2, n>>

  describe "Linux" do
    @describetag skip: not @linux && "it needs pipes of Linux"
    setup do
      d = Path.join(System.tmp_dir!(), "vole-pad-#{System.unique_integer([:positive])}")
      File.mkdir_p!("#{d}/dev")
      on_exit(fn -> File.rm_rf!(d) end)
      %{d: d, opts: [dev: "#{d}/dev", sys: "#{d}/sys"]}
    end

    defp plug(d, file, {vendor, keys, axes}, name) do
      about = "#{d}/sys/#{file}/device"
      for {to, text} <- [{"name", name}, {"id/vendor", vendor}, {"capabilities/key", keys}, {"capabilities/abs", axes}], do: (File.mkdir_p!(Path.dirname("#{about}/#{to}")); File.write!("#{about}/#{to}", text <> "\n"))
      # It has a name only when it is ready, because the look for new files can come at any moment.
      {_, 0} = System.cmd("mkfifo", ["#{d}/new"])
      {:ok, pad} = :file.open("#{d}/new", [:read, :write, :raw, :binary, :device])
      File.rename!("#{d}/new", "#{d}/dev/#{file}")
      pad
    end
    defp unplug(d, file, pad), do: (File.rm!("#{d}/dev/#{file}"); :ok = :file.close(pad))
    defp open(d, file), do: Enum.count(File.ls!("/proc/self/fd"), &(File.read_link("/proc/self/fd/#{&1}") == {:ok, "#{d}/dev/#{file}"}))

    test "a pad comes, moves and goes", %{d: d, opts: opts} do
      pad = plug(d, "js0", @xbox, "Microsoft X-Box 360 pad")
      # The state at the start, as the kernel sends it. A trigger is free at the lowest value.
      :ok = :file.write(pad, [<<7::32, 1::native-16, 0x81, 1>>, <<7::32, -32767::native-16, 0x82, 2>>, <<7::32, -32767::native-16, 0x82, 5>>])
      {:ok, pid} = Pad.start_link(self(), opts)
      assert_receive {:vole, {:pad, 0, :on, "Microsoft X-Box 360 pad"}}, 3000
      assert_receive {:vole, {:pad, 0, :down, :east}}, 1000
      assert Pad.state(pid) == %{0 => %{name: "Microsoft X-Box 360 pad", down: [:east], axes: @free}}
      :ok = :file.write(pad, button(1, 0) <> button(0, 1) <> axis(1, -32767) <> axis(5, 32767) <> axis(7, 32767))
      come([{:up, :east}, {:down, :south}, {:axis, :left_y, -1.0}, {:axis, :right_trigger, 1.0}, {:down, :down}])
      assert %{0 => %{down: down, axes: %{left_y: -1.0, right_trigger: 1.0}}} = Pad.state(pid)
      assert Enum.sort(down) == [:down, :south]
      unplug(d, "js0", pad)
      # The end is the last event.
      all = for _ <- 1..5, do: (receive do {:vole, event} -> event after 1000 -> nil end)
      assert {rest, [{:pad, 0, :off}]} = Enum.split(all, 4)
      assert Enum.sort(rest) == Enum.sort([{:pad, 0, :up, :south}, {:pad, 0, :up, :down}, {:pad, 0, :axis, :left_y, 0.0}, {:pad, 0, :axis, :right_trigger, 0.0}])
      refute_received {:vole, _}
      assert Pad.state(pid) == %{}
      # It comes back with another number of the system.
      plug(d, "js3", @xbox, "Microsoft X-Box 360 pad")
      assert_receive {:vole, {:pad, 0, :on, _}}, 3000
    end

    test "two pads, and a file for the motion of one", %{d: d, opts: opts} do
      first = plug(d, "js0", @dualsense, "Wireless Controller")
      plug(d, "js1", {"054c", "0", "3f"}, "Wireless Controller Motion Sensors")
      second = plug(d, "js10", @xbox, "bad \xFF name")
      {:ok, _} = Pad.start_link(self(), opts)
      assert_receive {:vole, {:pad, 0, :on, "Wireless Controller"}}, 3000
      assert_receive {:vole, {:pad, 1, :on, "bad \uFFFD name"}}, 1000
      :ok = :file.write(first, button(2, 1))
      :ok = :file.write(second, button(2, 1))
      assert_receive {:vole, {:pad, 0, :down, :north}}, 1000
      assert_receive {:vole, {:pad, 1, :down, :west}}, 1000
      unplug(d, "js0", first)
      assert_receive {:vole, {:pad, 0, :off}}, 1000
      :ok = :file.write(second, button(2, 0))
      assert_receive {:vole, {:pad, 1, :up, :west}}, 1000
      plug(d, "js0", @dualsense, "Third")
      assert_receive {:vole, {:pad, 0, :on, "Third"}}, 3000
    end

    test "many moves at one time are one event, and a short press is two", %{d: d, opts: opts} do
      pad = plug(d, "js0", @xbox, "one")
      {:ok, _} = Pad.start_link(self(), opts)
      assert_receive {:vole, {:pad, 0, :on, _}}, 3000
      # One write of a pipe with up to 4096 bytes comes whole.
      :ok = :file.write(pad, [button(0, 1), button(0, 0) | for(i <- 1..60, do: axis(0, 20000 + i))])
      assert_receive {:vole, {:pad, 0, :axis, :left_x, v}}, 1000
      assert_in_delta v, 20060 / 32767, 1.0e-9
      assert_received {:vole, {:pad, 0, :down, :south}}
      assert_received {:vole, {:pad, 0, :up, :south}}
      # The dead zone is a circle. Nothing changes in it.
      :ok = :file.write(pad, axis(0, 4000) <> axis(1, 4000))
      assert_receive {:vole, {:pad, 0, :axis, :left_x, +0.0}}, 1000
      :ok = :file.write(pad, axis(1, 4100))
      refute_receive {:vole, _}, 50
      # An event in two parts.
      <<a::binary-size(5), b::binary>> = axis(1, 32767)
      :ok = :file.write(pad, a)
      refute_receive {:vole, _}, 50
      :ok = :file.write(pad, b)
      assert_receive {:vole, {:pad, 0, :axis, :left_y, 1.0}}, 1000
    end

    test "a listener with a full mailbox gets the rest later", %{d: d, opts: opts} do
      pad = plug(d, "js0", @xbox, "one")
      {:ok, pid} = Pad.start_link(self(), [dead: 0] ++ opts)
      assert_receive {:vole, {:pad, 0, :on, _}}, 3000
      for i <- 1..1001, do: send(self(), {:junk, i})
      for v <- [1, 2, 3, 4], do: (:ok = :file.write(pad, axis(0, v) <> button(0, 1) <> button(0, 0) <> button(1, 1)); Process.sleep(10))
      assert %{0 => %{down: [:east]}} = Pad.state(pid)
      assert {:message_queue_len, 1001} = Process.info(self(), :message_queue_len)
      for i <- 1..1001, do: assert_received({:junk, ^i})
      assert_receive {:vole, {:pad, 0, :axis, :left_x, v}}, 1000
      assert v == 4 / 32767
      come([{:down, :south}, {:up, :south}, {:down, :east}])
      refute_receive {:vole, _}, 50
    end

    test "a pad that sends faster than Vole reads is gone for a moment", %{d: d, opts: opts} do
      pad = plug(d, "js0", @xbox, "one")
      {:ok, pid} = Pad.start_link(self(), opts)
      assert_receive {:vole, {:pad, 0, :on, _}}, 3000
      true = :erlang.suspend_process(pid)
      Enum.find(Stream.cycle([0, 1]), fn v -> :ok = :file.write(pad, button(0, v)); match?({_, n} when n > 10_001, Process.info(pid, :message_queue_len)) end)
      :erlang.resume_process(pid)
      assert_receive {:vole, {:pad, 0, :off}}, 1000
      assert_receive {:vole, {:pad, 0, :on, _}}, 3000
      assert {_, n} = Process.info(pid, :message_queue_len)
      assert n < 10
    end

    test "a file that ends in the middle of an event", %{d: d, opts: opts} do
      pad = plug(d, "js0", @xbox, "one")
      # Without /sys the buttons have no names.
      File.rm_rf!("#{d}/sys")
      {:ok, pid} = Pad.start_link(self(), opts)
      assert_receive {:vole, {:pad, 0, :on, "Gamepad"}}, 1000
      :ok = :file.write(pad, button(3, 1) <> <<1, 2, 3>>)
      assert_receive {:vole, {:pad, 0, :down, {:button, 3}}}, 1000
      unplug(d, "js0", pad)
      assert_receive {:vole, {:pad, 0, :off}}, 1000
      assert Pad.state(pid) == %{}
    end

    test "no right to read: one line in the log, and the pad comes when the right does", %{d: d, opts: opts} do
      pad = plug(d, "js0", @xbox, "one")
      File.chmod!("#{d}/dev/js0", 0)
      if match?({:ok, _}, File.stat("/root/.")), do: flunk("the test needs a user without the rights of root")
      log = capture_log(fn ->
        {:ok, pid} = Pad.start_link(self(), opts)
        Process.sleep(3300)
        assert Pad.state(pid) == %{}
        File.chmod!("#{d}/dev/js0", 0o600)
        assert_receive {:vole, {:pad, 0, :on, "one"}}, 3000
      end)
      assert length(String.split(log, "js0 does not open")) == 2
      :file.close(pad)
    end

    test "it ends with its listener, and the file closes also after a kill", %{d: d, opts: opts} do
      pad = plug(d, "js0", @xbox, "one")
      before = open(d, "js0")
      for way <- [:listener, :kill] do
        test = self()
        listener = spawn(fn -> receive do {:vole, {:pad, 0, :on, _}} -> send(test, :on) end; Process.sleep(:infinity) end)
        {:ok, pid} = Pad.start_link(listener, opts)
        Process.unlink(pid)
        assert_receive :on, 3000
        assert open(d, "js0") == before + 1
        life = Process.monitor(pid)
        Process.exit(if(way == :kill, do: pid, else: listener), :kill)
        reason = if way == :kill, do: :killed, else: :normal
        assert_receive {:DOWN, ^life, _, _, ^reason}, 1000
        Process.sleep(50)
        assert open(d, "js0") == before
      end
      :file.close(pad)
    end
  end

  defp state(packet, buttons, lt, rt, lx, ly, rx, ry), do: <<packet::little-32, buttons::little-16, lt, rt, lx::little-16, ly::little-16, rx::little-16, ry::little-16>>

  test "the state of XInput" do
    me = self()
    {:ok, places} = Agent.start_link(fn -> %{} end)
    put = fn i, state -> Agent.update(places, &Map.put(&1, i, {0, state})) end
    ask = fn i -> Agent.get(places, &Map.get(&1, i, {1167, <<0::128>>})) end
    put.(2, state(1, 0x1000, 0, 0, 0, 0, 0, 0))
    {:ok, pid} = Pad.start_link(self(), system: Pad.Windows, ask: ask, fine: &send(me, {:fine, &1}))
    assert_receive {:fine, true}, 1000
    assert_receive {:vole, {:pad, 0, :on, "Xbox controller"}}, 1000
    assert_receive {:vole, {:pad, 0, :down, :south}}, 1000
    # Up is above 0 in XInput and below 0 here.
    put.(2, state(2, 0x8001, 255, 51, -32768, -32768, 100, 32767))
    come([{:up, :south}, {:down, :north}, {:down, :up}, {:axis, :left_trigger, 1.0}, {:axis, :right_trigger, 0.2}, {:axis, :left_x, -1.0}, {:axis, :left_y, 1.0}, {:axis, :right_y, -1.0}])
    # All buttons.
    put.(2, state(3, 0xF3FF, 0, 0, 0, 0, 0, 0))
    Process.sleep(50)
    assert %{0 => %{down: down, axes: axes}} = Pad.state(pid)
    assert axes == @free
    assert Enum.sort(down) == Enum.sort(~w(south east west north left_shoulder right_shoulder back start left_stick right_stick up down left right)a)
    put.(0, state(1, 0, 0, 0, 0, 0, 0, 0))
    assert_receive {:vole, {:pad, 1, :on, _}}, 3000
    Agent.update(places, &Map.delete(&1, 2))
    assert_receive {:vole, {:pad, 0, :off}}, 1000
    assert Map.keys(Pad.state(pid)) == [1]
    # The finer waits end with the last pad.
    refute_received {:fine, _}
    Agent.update(places, fn _ -> %{} end)
    assert_receive {:fine, false}, 1000
    GenServer.stop(pid)
    refute_received {:fine, _}
  end

  test "wrong options" do
    assert_raise ArgumentError, ~r/dead:/, fn -> Pad.start_link(self(), dead: 2) end
    assert_raise ArgumentError, fn -> Pad.start_link(self(), ded: 0.1) end
  end

  @tag skip: @linux && "it needs Windows"
  test "the real XInput" do
    ask = Pad.Windows.system()
    for i <- 0..3 do
      assert {result, <<_::binary-size(16)>>} = ask.(i)
      assert result in [0, 1167]
    end
  end
end
