# The windows of the door on Windows, with no Vulkan and no `Vole`. They need `VOLE_SCREEN`, as in vole_test.exs. No window takes the mouse here. A popup or a child can take the keyboard while it is open.
Process.whereis(ExUnit.Server) || ExUnit.start(timeout: 60_000)

defmodule Vole.WindowTest do
  use ExUnit.Case
  import Bitwise
  alias Vole.Vk.Door
  @moduletag skip: !(System.get_env("VOLE_SCREEN") && match?({:win32, _}, :os.type()))

  defp screen, do: System.get_env("VOLE_SCREEN") |> String.split(",") |> Enum.map(&String.to_integer/1)

  # A window that shows and does not come to the front. `to` gets its messages.
  defp open(to \\ self(), n \\ 0) do
    [x, y | _] = screen()
    {hwnd, instance} = Door.window_open(to, "Vole window test", x + 60 + 40 * n, y + 60 + 40 * n, 500, 400, 4)
    assert hwnd != 0 and instance != 0
    kept(hwnd)
  end
  defp child(parent, kind, to \\ self()) do
    [x, y | _] = screen()
    {hwnd, _} = Door.window_child(to, parent, kind, bytes(200, 100, x + 700, y + 90, "é"))
    assert hwnd != 0
    kept(hwnd)
  end
  defp kept(hwnd) do
    on_exit(fn -> Door.window_post(hwnd, 0x8001, 0, 0) end)
    hwnd
  end
  defp bytes(w, h, x \\ 0, y \\ 0, title \\ ""), do: <<w::little-32, h::little-32, x::little-signed-32, y::little-signed-32, 0::96, title::binary>>

  # A function of user32 with whole numbers. `:at` is the address of the bytes in `more`, and the call can write there.
  defp call(name, args, more \\ "") do
    f = Door.symbol("user32", name)
    assert f != 0, name
    n = length(args)
    places = for {:at, i} <- Enum.with_index(args), into: <<>>, do: <<i * 8::little-32, n * 8::little-32>>
    block = for(a <- args, into: <<>>, do: <<if(a == :at, do: 0, else: a)::little-64>>) <> more
    {<<result::little-64>>, block} = Door.play(<<f::little-64, n::little-32, 0::32>>, block, places)
    {result, binary_part(block, n * 8, byte_size(more))}
  end
  defp there?(hwnd), do: (elem(call("IsWindow", [hwnd]), 0) &&& 0xFFFFFFFF) != 0
  defp thread(hwnd), do: elem(call("GetWindowThreadProcessId", [hwnd, 0]), 0) &&& 0xFFFFFFFF
  defp rect(name, hwnd) do
    {_, <<l::little-signed-32, t::little-signed-32, r::little-signed-32, b::little-signed-32>>} = call(name, [hwnd, :at], <<0::128>>)
    {l, t, r - l, b - t}
  end
  defp inside(hwnd), do: with({0, 0, w, h} <- rect("GetClientRect", hwnd), do: {w, h})
  # Not in front of others, and it takes no focus.
  defp place(hwnd, x, y, w, h), do: call("SetWindowPos", [hwnd, 0, x, y, w, h, 0x14])

  # The window gives a posted WM_CAPTURECHANGED back. So it took all messages before this one. A move of the mouse does not do: a loop of Windows that moves a
  # window keeps those of all windows.
  defp answers(hwnd) do
    n = System.unique_integer([:positive]) &&& 0x7FFFFFFF
    assert Door.window_post(hwnd, 0x215, 0, n) == :ok
    assert_receive {:window, ^hwnd, 0x215, 0, ^n}, 5000
  end
  defp eventually(what, f, tries \\ 200) do
    cond do
      f.() -> :ok
      tries == 0 -> flunk(what)
      true -> Process.sleep(10); eventually(what, f, tries - 1)
    end
  end
  # A process that passes on what it gets, with a name.
  defp named(name) do
    test = self()
    spawn_link(fn -> pass_on(test, name) end)
  end
  defp pass_on(test, name) do
    receive do m -> send(test, {name, m}) end
    pass_on(test, name)
  end

  test "two windows and a popup get their own messages on one thread, and one can close" do
    a = open(named(:a))
    b = open(named(:b), 1)
    popup = child(a, :popup, named(:popup))
    assert length(Enum.uniq([a, b, popup])) == 3
    assert [t, t, t] = for(h <- [a, b, popup], do: thread(h))
    for {h, name, n} <- [{a, :a, 11}, {b, :b, 12}, {popup, :popup, 13}] do
      :ok = Door.window_post(h, 0x200, 0, n)
      assert_receive {^name, {:window, ^h, 0x200, 0, ^n}}, 5000
    end
    refute_received {_, {:window, _, 0x200, _, _}}
    :ok = Door.window_post(b, 0x8001, 0, 0)
    assert_receive {:b, {:window, ^b, 0x2, _, _}}, 5000
    refute there?(b)
    assert Door.window_post(b, 0x200, 0, 1) == :gone
    :ok = Door.window_post(a, 0x200, 0, 14)
    assert_receive {:a, {:window, ^a, 0x200, 0, 14}}, 5000
    # The popup ends with its owner, and its process hears it.
    :ok = Door.window_post(a, 0x8001, 0, 0)
    assert_receive {:a, {:window, ^a, 0x2, _, _}}, 5000
    assert_receive {:popup, {:window, ^popup, 0x2, _, _}}, 5000
    refute there?(popup)
  end

  test "a popup and a child have an owner, their place and the size of the inside" do
    a = open()
    [x, y | _] = screen()
    for kind <- [:popup, :child] do
      h = child(a, kind)
      assert elem(call("GetWindow", [h, 4]), 0) == a
      assert inside(h) == {200, 100}
      assert {l, t, w, _} = rect("GetWindowRect", h)
      assert {l, t} == {x + 700, y + 90}
      if kind == :popup, do: assert(w == 200), else: assert(w > 200)
      # A window that belongs to it belongs to `a` too.
      assert child(h, :popup) != 0
    end
  end

  test "wrong arguments are errors, and a wrong parent gives no window" do
    a = open()
    {desktop, _} = call("GetDesktopWindow", [0])
    for parent <- [2, 0xFFFF, desktop], do: assert(Door.window_child(self(), parent, :popup, bytes(10, 10)) == {0, 0})
    for {pid, parent, kind, bytes} <- [{nil, a, :popup, bytes(10, 10)}, {self(), 0, :popup, bytes(10, 10)}, {self(), nil, :popup, bytes(10, 10)}, {self(), a, :other, bytes(10, 10)},
          {self(), a, "popup", bytes(10, 10)}, {self(), a, :popup, bytes(0, 10)}, {self(), a, :popup, bytes(10, 0x10000)}, {self(), a, :popup, bytes(-1, 10)}, {self(), a, :popup, "short"},
          {self(), a, :popup, nil}, {self(), a, :popup, bytes(10, 10, 0, 0, <<0xFF>>)}] do
      assert_raise ArgumentError, fn -> Door.window_child(pid, parent, kind, bytes) end
    end
    for {h, m, w, l} <- [{nil, 0, 0, 0}, {a, 0x8002, 0, 0}, {a, 1 <<< 40, 0, 0}, {a, 0, "", 0}, {a, 0, 0, 1 <<< 70}], do: assert_raise(ArgumentError, fn -> Door.window_post(h, m, w, l) end)
    # The numbers that mean all windows, and a window of another program.
    for h <- [0, 0xFFFF, -1, desktop], do: assert(Door.window_post(h, 0, 0, 0) == :gone)
    answers(a)
  end

  test "a window whose process is gone closes by itself" do
    h = open(spawn(fn -> :ok end))
    assert Door.window_post(h, 0x10, 0, 0) == :ok
    eventually("the window stays", fn -> !there?(h) end)
    # With its process, it stays and asks.
    h = open()
    :ok = Door.window_post(h, 0x10, 0, 0)
    assert_receive {:window, ^h, 0x10, 0, 0}, 5000
    assert there?(h)
  end

  test "messages with false numbers end nothing" do
    h = open()
    other = open(self(), 1)
    false_numbers = [{0, 0}, {-1, -1}, {1, 1}, {0, 8}, {0xFFFF, 0x7FFF_FFFF_FFFF_FFFF}, {5, -8}]
    # The end of the thread and of the window, the raw mouse, the scale, the settings and the monitors.
    ends = [0x12, 0x2, 0x82, 0x8000, 0xFF, 0x2E0, 0x7E, 0x7, 0x8]
    ime = [0x10D, 0x10E, 0x10F] ++ Enum.to_list(0x281..0x288) ++ [0x290, 0x291]
    touch = [0x245, 0x246, 0x247, 0x24C]
    post = fn messages ->
      for m <- messages, {w, l} <- false_numbers do
        # A message that Windows does not let through cannot do harm.
        assert Door.window_post(h, m, w, l) in [:ok, :gone]
        answers(h)
      end
    end
    post.(ends ++ ime ++ touch)
    for on <- [1, 0, 1], do: (:ok = Door.window_post(h, 0x8006, on, 0); post.([0x7, 0x8 | ime]))
    for what <- [2, 3, 4, 5], do: (:ok = Door.window_post(h, 0x8006, what, -1); answers(h))
    :ok = Door.window_post(h, 0x8007, 1, 0)
    post.(touch)
    for m <- 0x8006..0x800D, {w, l} <- [{-1, -1} | false_numbers], do: (:ok = Door.window_post(h, m, w, l); answers(h))
    # These two hold an address that the door writes to.
    for m <- [0x24, 0x83], w <- [0, 1], do: assert(Door.window_post(h, m, w, 1) == :gone)
    answers(h)
    answers(other)
    refute_received {:window, _, 0x2, _, _}
  end

  test "the messages of the IME come only after the program asks for them" do
    h = open()
    :ok = Door.window_post(h, 0x10D, 0, 0)
    :ok = Door.window_post(h, 0x10F, 0, 0x1FF)
    :ok = Door.window_post(h, 0x10E, 0, 0)
    answers(h)
    for m <- [0x10D, 0x10E], do: refute_received({:window, _, ^m, _, _})
    refute_received {:window, _, 0x10F, _, _, _}
    :ok = Door.window_post(h, 0x8006, 1, 0)
    :ok = Door.window_post(h, 0x8006, 4, 20 <<< 48 ||| 2 <<< 32 ||| 50 <<< 16 ||| 40)
    :ok = Door.window_post(h, 0x10D, 7, 7)
    assert_receive {:window, ^h, 0x10D, 0, 0}, 5000
    # Nobody types, so all parts are empty.
    :ok = Door.window_post(h, 0x10F, 0, 0x800)
    assert_receive {:window, ^h, 0x10F, 0x800, 0, {"", "", "", "", -1}}, 5000
    :ok = Door.window_post(h, 0x10F, 0, 0x1FF)
    assert_receive {:window, ^h, 0x10F, 0x1FF, 0, {"", "", "", "", cursor}} when cursor in [0, -1], 5000
    :ok = Door.window_post(h, 0x10E, 7, 7)
    assert_receive {:window, ^h, 0x10E, 0, 0}, 5000
    :ok = Door.window_post(h, 0x8006, 0, 0)
    :ok = Door.window_post(h, 0x10D, 0, 0)
    answers(h)
    refute_received {:window, _, 0x10D, _, _}
  end

  test "a window says when it is maximized, fullscreen, minimized and normal" do
    [x, y, w, h] = screen()
    a = open()
    answers(a)
    refute_received {:window, _, 0x8008, _, _}
    {l, t, width, height} = rect("GetWindowRect", a)
    call("ShowWindow", [a, 3])
    assert_receive {:window, ^a, 0x8008, 1, 0}, 5000
    call("ShowWindow", [a, 7])
    assert_receive {:window, ^a, 0x8008, 3, 0}, 5000
    call("ShowWindow", [a, 1])
    # From minimized, Windows can go back to maximized first.
    call("ShowWindow", [a, 1])
    assert_receive {:window, ^a, 0x8008, 0, 0}, 5000
    place(a, x, y, w, h)
    assert_receive {:window, ^a, 0x8008, 2, 0}, 5000
    place(a, l, t, width, height)
    assert_receive {:window, ^a, 0x8008, 0, 0}, 5000
    # The numbers of a posted WM_SIZE do not count.
    :ok = Door.window_post(a, 0x5, 2, 0)
    answers(a)
    refute_received {:window, _, 0x8008, _, _}
    # The monitors and a setting. Windows sends them, and lets nobody post the second one.
    :ok = Door.window_post(a, 0x7E, 32, 0)
    assert_receive {:window, ^a, 0x800D, 2, 0}, 5000
    call("SendMessageW", [a, 0x1A, 0, 0])
    assert_receive {:window, ^a, 0x800D, 1, 0}, 5000
  end

  test "limits hold the size of the inside, with a frame and without one" do
    [x, y, w, h] = screen()
    a = open()
    pair = fn {w, h} -> h <<< 32 ||| w end
    limits = fn least, most -> :ok = Door.window_post(a, 0x800A, pair.(least), pair.(most)); answers(a) end
    for bare <- [0, 1] do
      :ok = Door.window_post(a, 0x800C, bare, 0)
      place(a, x + 60, y + 60, 400, 300)
      limits.({620, 510}, {0, 0})
      assert inside(a) == {620, 510}
      limits.({0, 0}, {300, 250})
      assert inside(a) == {300, 250}
      place(a, x + 60, y + 60, 900, 800)
      assert inside(a) == {300, 250}
      limits.({0, 0}, {0, 0})
      place(a, x + 60, y + 60, 900, 800)
      assert {iw, ih} = inside(a)
      if bare == 1, do: assert({iw, ih} == {900, 800}), else: assert(iw in 800..899 and ih in 700..799)
    end
    # The borders are still there for the mouse.
    part = fn px, py -> elem(call("SendMessageW", [a, 0x84, 0, (py &&& 0xFFFF) <<< 16 ||| (px &&& 0xFFFF)]), 0) end
    assert {l, t, 900, 800} = rect("GetWindowRect", a)
    assert for({px, py} <- [{0, 0}, {450, 0}, {899, 0}, {0, 400}, {450, 400}, {899, 400}, {0, 799}, {450, 799}, {899, 799}], do: part.(l + px, t + py)) == [13, 12, 14, 10, 1, 11, 16, 15, 17]
    # Maximized, it fills the screen up to the taskbar and has no borders.
    call("ShowWindow", [a, 3])
    {monitor, _} = call("MonitorFromWindow", [a, 2])
    {_, <<_::160, wl::little-signed-32, wt::little-signed-32, wr::little-signed-32, wb::little-signed-32, _::32>>} = call("GetMonitorInfoW", [monitor, :at], <<40::little-32, 0::288>>)
    assert inside(a) == {wr - wl, wb - wt} and part.(wl, wt) == 1
    assert wr - wl <= w and wb - wt <= h
    # With a limit, the inside is not larger than the window. Minimized, there is no inside.
    call("ShowWindow", [a, 1])
    limits.({0, 0}, {300, 250})
    call("ShowWindow", [a, 3])
    assert {_, _, ww, wh} = rect("GetWindowRect", a)
    assert {iw, ih} = inside(a)
    assert iw in 200..ww and ih in 150..wh and ww <= 300 and wh <= 250
    call("ShowWindow", [a, 7])
    assert inside(a) == {0, 0}
    call("ShowWindow", [a, 1])
    call("ShowWindow", [a, 1])
    limits.({0, 0}, {0, 0})
    place(a, x + 60, y + 60, 900, 800)
    :ok = Door.window_post(a, 0x800C, 0, 0)
    answers(a)
    assert elem(inside(a), 0) in 800..899
    # The limits do nothing for a popup.
    popup = child(a, :popup)
    :ok = Door.window_post(popup, 0x800A, pair.({300, 200}), 0)
    answers(popup)
    assert inside(popup) == {200, 100}
  end

  test "the cursor and a grab with no button down" do
    h = open()
    {before, box} = {rect("GetWindowRect", h), fn -> elem(call("SendMessageW", [h, 0x20, h, 0x200_0001]), 0) end}
    assert box.() == 1
    for cursor <- [0, elem(call("LoadCursorW", [0, 32513]), 0), -1], do: (:ok = Door.window_post(h, 0x800B, cursor, 0); answers(h); assert box.() == 1)
    for place <- [0, 1, 2, 9, 10, 17, 18, 20], do: (:ok = Door.window_post(h, 0x8009, place, 0); answers(h))
    refute moving?(h)
    assert rect("GetWindowRect", h) == before
  end

  test "a lock for a window with no focus is refused, and only its process hears it" do
    {a, b} = {open(named(:a)), open(named(:b), 1)}
    # A lock that starts would hold the real pointer.
    refute elem(call("GetForegroundWindow", [0]), 0) in [a, b]
    {keep, _} = Door.hold(56)
    assert Door.mouse_lock(a, keep, self()) == :ok
    assert_receive {:a, {:window, ^a, 0x8002, 0, 0}}, 5000
    refute_receive {:b, {:window, _, 0x8002, _, _}}, 100
  end

  # GUITHREADINFO of the thread, its flag for a loop that moves a window.
  defp moving?(hwnd) do
    {_, <<72::little-32, flags::little-32, _::binary>>} = call("GetGUIThreadInfo", [thread(hwnd), :at], <<72::little-32, 0::544>>)
    (flags &&& 2) != 0
  end

  test "while Windows moves one window, another one gets its messages, and a new one opens" do
    {a, b} = {open(), open(self(), 1)}
    # SC_SIZE for the right border, with the mouse. So the window does not leave its screen when a person moves the pointer now.
    {l, t, w, _} = rect("GetWindowRect", a)
    :ok = Door.window_post(a, 0x112, 0xF002, (t + 100 &&& 0xFFFF) <<< 16 ||| (l + w - 2 &&& 0xFFFF))
    eventually("no loop of Windows", fn -> moving?(a) end)
    answers(b)
    c = open(self(), 2)
    answers(c)
    assert moving?(a)
    :ok = Door.window_post(a, 0x1F, 0, 0)
    eventually("the loop does not end", fn -> !moving?(a) end)
    for h <- [a, b, c], do: answers(h)
  end
end
