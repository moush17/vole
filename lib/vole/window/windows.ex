defmodule Vole.Window.Windows do
  @moduledoc false
  # The state of a window as calls of user32 and as messages of `door/src/window.h`. Each call waits for the window thread, so the next one finds what the one before it made.
  # No call takes the focus but that of `focus: true`.
  # A window in fullscreen has a row `{{:place, hwnd}, {bytes, dpi}}` in the table of `Vole`: its WINDOWPLACEMENT from before, and the `units/1` that its size is for. `Vole.Names` deletes it with the window.
  import Bitwise
  alias Vole.{Units, Vk.Door, Window}

  # The messages of the door.
  @limits 0x800A
  @units 0x8014
  @bare 0x800C
  @grab 0x8009
  @cursor 0x800B
  @icon 0x8012
  # The names of LoadCursorW.
  @cursors %{arrow: 32512, text: 32513, wait: 32514, cross: 32515, left_up: 32642, right_up: 32643, left_right: 32644, up_down: 32645, move: 32646, no: 32648, hand: 32649, progress: 32650, help: 32651}
  # The places of WM_NCHITTEST for `@grab`.
  @places %{move: 2, left: 10, right: 11, top: 12, top_left: 13, top_right: 14, bottom: 15, bottom_left: 16, bottom_right: 17}
  # The styles WS_OVERLAPPEDWINDOW, which a window of the door has, and WS_MAXIMIZE.
  @overlapped 0x00CF0000
  @maximized 0x01000000
  @style -16
  @ex_style -20
  # For SetWindowPos.
  @no_size 0x01
  @no_move 0x02
  @no_order 0x04
  @no_focus 0x10
  @new_frame 0x20
  @topmost -1
  @not_topmost -2
  # How a window shows, for ShowWindow and WINDOWPLACEMENT. The first two are for a window with the focus and without it. The number that maximizes a window takes the focus, so it is not here.
  @minimize 6
  @minimize_no_focus 7
  @restore 4
  @as_it_is 8

  @doc "The whole window for a size of the inside, before the window opens at this place. `change/3` corrects it when Windows takes a screen with another scale."
  def whole(size, at), do: grown(size, frame(@overlapped, 0, at(at)))
  defp at({x, y}), do: (x > -0x80000000 && dpi(near({x, y, x + 1, y + 1}))) || int("GetDpiForSystem", [0])
  @doc "The scale of the screen for a window that will open at this place."
  def expected(at), do: at(at) / 96
  @doc "The scale of an open window."
  def factor(hwnd), do: max(int("GetDpiForWindow", [hwnd]), 24) / 96

  @doc "The screens for `Vole.screens/0`. One that goes between two of the calls is not in the list."
  def screens(i \\ 0) do
    {ok, answer} = call("EnumDisplayDevicesW", [0, i, {:at, 0}, 0], device())
    if low(ok) == 0, do: [], else: List.wrap(on(device(answer))) ++ screens(i + 1)
  end
  defp on(nil), do: nil
  defp on({name, _} = device) do
    with <<_::binary>> = mode <- settings(name), {_, _, _, _} = all <- mode(mode), monitor = near(all), {^all, work} <- parts(monitor), dpi when dpi != nil <- dpi(monitor) do
      screen(device, all, work, hertz(mode), dpi)
    else
      _ -> nil
    end
  end

  # 0: the scale that the person chose. The page tells a program like this one to ask a window, but not each screen has one.
  defp dpi(monitor) do
    with {result, <<dpi::little-32, _::32>>} <- call("GetDpiForMonitor", [monitor, 0, {:at, 0}, {:at, 4}], <<0::64>>, "shcore"), 0 <- low(result), do: dpi, else: (_ -> nil)
  end

  @doc "The theme for `Vole.theme/0`. No page of Microsoft promises this value, but its own programs read it too."
  def theme do
    {key, value} = {wide("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"), wide("AppsUseLightTheme")}
    # HKEY_CURRENT_USER, which is a negative number, and RRF_RT_REG_DWORD. The value has 4 bytes, and its size is after it.
    {result, <<light::binary-4, _::binary>>} =
      call("RegGetValueW", [-0x7FFFFFFF, {:at, 8}, {:at, 8 + byte_size(key)}, 0x10, 0, {:at, 0}, {:at, 4}], <<0::32, 4::little-32, key::binary, value::binary>>, "advapi32")
    theme(low(result), light)
  end

  def missing(hwnd, new, opts) do
    for {key, v} <- new, (case {key, v} do
      # A window with `parent:` takes the focus when it opens.
      {:focus, false} -> is_map_key(opts, :parent)
      {:screen, name} -> opts[:state] == :fullscreen and there?(hwnd) and screen(name) == nil
      _ -> false
    end), do: key
  end

  @doc "See `Vole.Window.now/1`."
  def now(hwnd) do
    with {_, _, w, h} when w > 0 and h > 0 <- rect("GetClientRect", hwnd), {x, y, _, _} <- rect("GetWindowRect", hwnd), do: %{at: {x, y}, size: {w, h}}, else: (_ -> %{})
  end

  def change(hwnd, changes, %{opts: opts, tops: tops}) do
    if there?(hwnd) do
      now = %{full: kept(hwnd) != nil, covers: rect("GetWindowRect", hwnd) == elem(monitor(hwnd), 0), tops: tops, front: front?(hwnd), shown: shown(hwnd)}
      for step <- steps(changes, opts, now), do: step(step, hwnd, opts)
    end
  end

  @doc """
  What to do for these changes, in this order. `now`: is the window in `full` screen for the program, does it have the size of its monitor (`covers`), is it in `front`, is it `shown` as `:normal`,
  `:maximized` or `:minimized`, and the handles `tops`, see `Vole.Window.change/3`.
  In fullscreen a window has no frame and no limits, and it gets them on the way back. The limits hold a maximized window too, so it gets them when it has its size.
  When the person ended fullscreen, the window gets them first.
  The pictures are last, because an error of Windows for one of them ends the change.
  """
  def steps(changes, opts, %{full: true, covers: false, shown: shown} = now) when shown != :minimized, do: [{:frame, opts[:frame] != false}, :forget, :limits] ++ steps(changes, opts, %{now | full: false})
  def steps(changes, opts, now) do
    limits = is_map_key(changes, :min) or is_map_key(changes, :max)
    to = changes[:state] || if(is_map_key(changes, :screen) and opts[:state] == :fullscreen, do: :fullscreen)
    for(key <- [:title, :on_top, :clear], {:ok, v} <- [Map.fetch(changes, key)], do: {key, v}) ++
      for(top <- now.tops, do: {:top, top}) ++
      if(is_map_key(changes, :frame) and not now.full, do: [{:frame, changes.frame}], else: []) ++
      if(limits and not now.full, do: [:limits], else: []) ++
      for(key <- [:at, :size], v = changes[key], do: {key, v}) ++
      state(to, opts, now) ++
      if(is_map_key(changes, :attention), do: [{:attention, changes.attention and not now.front}], else: []) ++
      if(changes[:focus], do: [:focus], else: []) ++
      for(place <- List.wrap(changes[:grab]), do: {:grab, place}) ++
      for(key <- [:cursor, :icon], {:ok, v} <- [Map.fetch(changes, key)], do: {key, v})
  end
  defp state(nil, _, _), do: []
  defp state(:minimized, _, %{shown: :minimized}), do: []
  defp state(:minimized, _, now), do: [{:minimize, now.front}]
  defp state(:fullscreen, _, %{full: true}), do: [:cover]
  defp state(:fullscreen, _, _), do: [:keep, :no_limits, {:frame, false}, :cover]
  # The limits come last. Before that they give a window that is not maximized another size, and that is one state more.
  defp state(to, opts, %{full: true}), do: [{:frame, opts[:frame] != false}, to, :limits]
  defp state(to, _, %{shown: to}), do: []
  defp state(:normal, _, _), do: [:normal]
  # A minimized window has no size to change, so it comes back first.
  defp state(:maximized, _, %{shown: :minimized}), do: [:normal, :no_limits, :maximized, :limits]
  defp state(:maximized, _, _), do: [:no_limits, :maximized, :limits]

  defp step({:title, text}, hwnd, _), do: call("SetWindowTextW", [hwnd, {:at, 0}], wide(text))
  # The first window of a program that opens without the focus is behind the one in use. Windows says yes there and does nothing. The second number brings it before that one, and then the first number works.
  defp step({:on_top, true}, hwnd, _) do
    order(hwnd, @topmost)
    if !on_top?(hwnd), do: (order(hwnd, @not_topmost); order(hwnd, @topmost))
  end
  defp step({:on_top, false}, hwnd, _), do: order(hwnd, @not_topmost)
  defp step({:cursor, :none}, hwnd, _), do: send_message(hwnd, @cursor, 0, 0)
  defp step({:cursor, name}, hwnd, _) when is_atom(name), do: send_message(hwnd, @cursor, image("LoadCursorW", [0, @cursors[name]]), 0)
  defp step({:cursor, {w, h, rgba, tip}}, hwnd, _), do: give(hwnd, @cursor, 1, {w, h, rgba}, tip)
  # The small and the large icon, and the numbers of their widths for GetSystemMetricsForDpi.
  defp step({:icon, icon}, hwnd, _) do
    for {large, width} <- [{0, 49}, {1, 11}] do
      if icon == nil, do: send_message(hwnd, @icon, 0, large), else: give(hwnd, @icon, large, best(List.wrap(icon), int("GetSystemMetricsForDpi", [width, int("GetDpiForWindow", [hwnd])])), nil)
    end
  end
  # The empty region means no blur, and the alpha of the window counts then. `Vole.Screen` asks Vulkan for its half of this.
  defp step({:clear, on}, hwnd, _) do
    {region, _} = call("CreateRectRgn", [0, 0, -1, -1], "", "gdi32")
    call("DwmEnableBlurBehindWindow", [hwnd, {:at, 0}], behind(on, region), "dwmapi")
    call("DeleteObject", [region], "", "gdi32")
  end
  # Windows takes the owners and the owned windows down too.
  defp step({:top, other}, _, _), do: step({:on_top, true}, other, nil)
  defp step({:frame, on}, hwnd, _), do: send_message(hwnd, @bare, if(on, do: 0, else: 1), 0)
  defp step(:limits, hwnd, opts), do: with(opts <- pixels(Map.take(opts, [:min, :max]), hwnd, opts), do: send_message(hwnd, @limits, pair(opts[:min]), pair(opts[:max])))
  defp step(:no_limits, hwnd, _), do: send_message(hwnd, @limits, 0, 0)
  defp step({:at, {x, y}}, hwnd, _) do
    held(hwnd, fn {l, t, r, b} ->
      at = {x, y, x + r - l, y + b - t}
      {all, work} = monitor(at)
      workspace(at, all, work)
    end) || call("SetWindowPos", [hwnd, 0, x, y, 0, 0, @no_size ||| @no_order ||| @no_focus])
  end
  # After `:at`, because the frame has the scale of the screen.
  defp step({:size, size}, hwnd, opts) do
    size = pixels(size, hwnd, opts)
    {w, h} = grown(size, edges(hwnd, opts))
    # With the right size there is no second event.
    held(hwnd, fn {l, t, _, _} -> {l, t, l + w, t + h} end, units(hwnd)) || rect("GetClientRect", hwnd) == {0, 0, elem(size, 0), elem(size, 1)} ||
      call("SetWindowPos", [hwnd, 0, 0, 0, w, h, @no_move ||| @no_order ||| @no_focus])
  end
  defp step({:minimize, front}, hwnd, _), do: call("ShowWindow", [hwnd, if(front, do: @minimize, else: @minimize_no_focus)])
  defp step(:forget, hwnd, _), do: :ets.delete(Vole, {:place, hwnd})
  defp step(:keep, hwnd, _), do: keep(hwnd, placement(hwnd), units(hwnd))
  defp step(:cover, hwnd, opts) do
    {all, work} = monitor((opts[:screen] && screen(opts.screen)) || hwnd)
    # Else the window is still maximized for Windows, and the way back to that does nothing. The next call brings the event.
    style(hwnd, &zoomed(&1, false))
    if shown(hwnd) == :minimized, do: place(hwnd, placed(placement(hwnd), @restore, workspace(all, all, work)))
    fill(hwnd, fn -> all end)
  end
  defp step(:normal, hwnd, opts) do
    {now, _} = kept = kept(hwnd) || {placement(hwnd), 0}
    place(hwnd, placed(now, @restore, normal(now)))
    # On the way to a screen with another scale, Windows changes the size.
    to = back(hwnd, kept, opts)
    if normal(placement(hwnd)) != to, do: place(hwnd, placed(now, @restore, to))
    :ets.delete(Vole, {:place, hwnd})
  end
  defp step(:maximized, hwnd, opts) do
    {now, _} = kept = kept(hwnd) || {placement(hwnd), 0}
    # ShowWindow does this too, but it takes the focus. The style brings no event, and the place brings the one of the state.
    style(hwnd, &zoomed(&1, true))
    # From fullscreen it goes back to the screen of before.
    {_, work} = monitor(if(kept(hwnd), do: normal(now), else: hwnd))
    fill(hwnd, fn -> around(work, frame(hwnd)) end)
    # The place that the button of the title bar brings the window back to.
    place(hwnd, placed(now, @as_it_is, back(hwnd, kept, opts)))
    :ets.delete(Vole, {:place, hwnd})
  end
  defp step({:attention, on}, hwnd, _), do: call("FlashWindowEx", [{:at, 0}], flash(hwnd, on))
  defp step(:focus, hwnd, _), do: call("SetForegroundWindow", [hwnd])
  # The door does nothing when the left button is up by now. The thread of the window is in a loop of Windows until the person lets go, so nothing waits for that.
  defp step({:grab, place}, hwnd, _), do: Door.window_post(hwnd, @grab, @places[place], 0)

  # Makes a cursor with this tip or an icon (nil), which belongs to the door when it answers 1.
  defp give(hwnd, message, l, picture, tip) do
    bytes = resource(picture, tip)
    Window.to_end(fn ->
      # 0x00030000 is the version of the format. The three zeros keep the size of the picture.
      image = image("CreateIconFromResourceEx", [{:at, 0}, byte_size(bytes), if(tip, do: 0, else: 1), 0x00030000, 0, 0, 0], bytes)
      if elem(send_message(hwnd, message, image, l), 0) != 1, do: call("DestroyIcon", [image])
    end)
  end
  # 0 would hide the pointer.
  defp image(name, args, bytes \\ "") do
    with {0, _} <- call(name, args, bytes), do: raise("#{name} of Windows gave no picture"), else: ({image, _} -> image)
  end

  defp order(hwnd, n), do: call("SetWindowPos", [hwnd, n, 0, 0, 0, 0, @no_size ||| @no_move ||| @no_focus])
  # WS_EX_TOPMOST
  defp on_top?(hwnd), do: (elem(call("GetWindowLongPtrW", [hwnd, @ex_style]), 0) &&& 8) != 0

  # The first call can bring the window to a screen with another scale, and Windows changes the size then. So there are two.
  defp fill(hwnd, all) do
    for _ <- 1..2, {l, t, r, b} = to = all.(), rect("GetWindowRect", hwnd) != to, do: call("SetWindowPos", [hwnd, 0, l, t, r - l, b - t, @no_order ||| @no_focus ||| @new_frame])
  end
  defp style(hwnd, change) do
    {style, _} = call("GetWindowLongPtrW", [hwnd, @style])
    if change.(style) != style, do: call("SetWindowLongPtrW", [hwnd, @style, change.(style)])
  end

  # Changes the place that a window comes back to. False for a window that is there now. `dpi` is for a new size.
  defp held(hwnd, change, dpi \\ nil) do
    kept = kept(hwnd)
    if kept || shown(hwnd) != :normal do
      {now, old} = kept || {placement(hwnd), 0}
      new = placed(now, @as_it_is, change.(normal(now)))
      if(kept, do: keep(hwnd, new, dpi || old), else: place(hwnd, new))
      true
    end
  end
  defp kept(hwnd), do: with([{_, kept}] <- :ets.lookup(Vole, {:place, hwnd}), do: kept, else: (_ -> nil))
  defp keep(hwnd, bytes, dpi), do: :ets.insert(Vole, {{:place, hwnd}, {bytes, dpi}})
  # The rectangle of `kept/1` for the scale of now. The screen can have another one than before fullscreen, and Windows changes only the size that shows.
  defp back(hwnd, {bytes, old}, opts) do
    now = units(hwnd)
    if(0 in [old, now] or old == now, do: normal(bytes), else: bytes |> normal() |> rescaled({old, edges(hwnd, opts, old)}, {now, edges(hwnd, opts)}))
  end
  # The frame of a window with these options, at this DPI or at the one of now.
  defp edges(hwnd, opts, dpi \\ nil), do: if(opts[:frame] == false, do: {0, 0, 0, 0}, else: frame(hwnd, dpi))
  @doc "The rectangle of a whole window with the same size in units at another DPI. Each DPI comes with the frame that it has."
  def rescaled({l, t, r, b}, {old, {left, top, right, bottom}}, {now, frame}) do
    {w, h} = {r - l - right + left, b - t - bottom + top} |> Units.out(old / 96) |> Units.into(now / 96) |> grown(frame)
    {l, t, l + w, t + h}
  end
  # The DPI that the units of this window have now, and 0 for one without `scale: true`. A step can bring the window to another screen, so only the window knows it.
  defp units(hwnd), do: low(elem(send_message(hwnd, @units, 1, 0), 0))
  # A size, or the limits, of a program in pixels.
  defp pixels(what, hwnd, %{scale: true}), do: Units.into(what, units(hwnd) / 96)
  defp pixels(what, _, _), do: what
  defp place(hwnd, bytes), do: call("SetWindowPlacement", [hwnd, {:at, 0}], bytes)
  defp placement(hwnd), do: elem(call("GetWindowPlacement", [hwnd, {:at, 0}], <<44::little-32, 0::320>>), 1)

  @doc "The rectangle of the window when it is normal, from the bytes of WINDOWPLACEMENT."
  def normal(<<44::little-32, _::binary-24, rect::binary-16>>), do: read(rect)
  @doc "These bytes with another number for ShowWindow and another rectangle, and no flags."
  def placed(<<44::little-32, _::binary-8, places::binary-16, _::binary-16>>, show, rect), do: <<44::little-32, 0::little-32, show::little-32, places::binary, bytes(rect)::binary>>
  @doc "A rectangle of the screen as WINDOWPLACEMENT has it: it counts from the part of the monitor that is free, and not from the monitor."
  def workspace({l, t, r, b}, {left, top, _, _}, {work_left, work_top, _, _}) do
    {x, y} = {work_left - left, work_top - top}
    {l - x, t - y, r - x, b - y}
  end
  @doc "The size with a frame, which is the rectangle around an inside of 0 x 0."
  def grown({w, h}, {l, t, r, b}), do: {w + r - l, h + b - t}
  @doc "The style of a window that is maximized, or not."
  def zoomed(style, on), do: if(on, do: style ||| @maximized, else: style &&& bnot(@maximized))
  @doc "A maximized window goes past the free part of the monitor by its border, and the title bar has one too. The border is the left side of the frame."
  def around({l, t, r, b}, {edge, _, _, _}), do: {l + edge, t + edge, r - edge, b - edge}
  @doc "Two sizes of a limit are one number each, with the width in the low half."
  def pair(size), do: with({w, h} <- size || {0, 0}, do: h <<< 32 ||| w)
  @doc "The smallest picture that is as wide as an icon of this width, or else the largest one. Windows changes its size."
  def best(pictures, width) do
    pictures = Enum.sort_by(pictures, &side/1)
    Enum.find(pictures, List.last(pictures), &(side(&1) >= width))
  end
  defp side({w, h, _}), do: max(w, h)
  @doc "The bytes for CreateIconFromResourceEx: of a cursor with the tip `{x, y}`, or with nil of an icon, which is square with the picture in its middle."
  def resource({w, h, rgba}, {x, y}), do: <<x::little-16, y::little-16, dib(w, h, rgba)::binary>>
  def resource({w, h, rgba} = picture, nil) do
    side = side(picture)
    {left, top} = {div(side - w, 2), div(side - h, 2)}
    rows = for row <- rows(w, rgba), do: [<<0::size(left * 32)>>, row, <<0::size((side - left - w) * 32)>>]
    dib(side, side, IO.iodata_to_binary([<<0::size(top * side * 32)>>, rows, <<0::size((side - top - h) * side * 32)>>]))
  end
  # BITMAPINFOHEADER with the height of the colors and the mask together, then both from the last row up. A 1 in the mask is an empty pixel, and its color must be 0.
  # A row of the mask has whole 32 bits.
  defp dib(w, h, rgba) do
    rows = Enum.reverse(rows(w, rgba))
    colors = for row <- rows, <<r, g, b, a <- row>>, into: "", do: if(a == 0, do: <<0::32>>, else: <<b, g, r, a>>)
    mask = for row <- rows, into: "", do: <<for(<<_::24, a <- row>>, into: <<>>, do: <<if(a == 0, do: 1, else: 0)::1>>)::bitstring, 0::size(Integer.mod(-w, 32))>>
    <<40::little-32, w::little-32, h * 2::little-32, 1::little-16, 32::little-16, 0::192, colors::binary, mask::binary>>
  end
  defp rows(w, rgba), do: for(y <- 0..(div(byte_size(rgba), w * 4) - 1), do: binary_part(rgba, y * w * 4, w * 4))
  @doc "FLASHWINFO: the title and the button in the taskbar, until the window is in front, or the end of that."
  def flash(hwnd, on), do: <<32::little-32, 0::32, hwnd::little-64, if(on, do: 0x0F, else: 0)::little-32, 0::96>>
  @doc "DEVMODEW as a question, and the rectangle of the screen in the answer. A screen that is off has no size."
  def mode, do: <<0::size(68 * 8), 220::little-16, 0::size(150 * 8)>>
  def mode(<<_::binary-76, x::little-signed-32, y::little-signed-32, _::binary-88, w::little-32, h::little-32, _::binary>>), do: if(w > 0 and h > 0, do: {x, y, x + w, y + h})
  @doc "The pictures in one second from the same answer. 0 and 1 are a rate that Windows does not know."
  def hertz(<<_::binary-184, n::little-32, _::binary>>), do: if(n > 1, do: n / 1)
  @doc "DISPLAY_DEVICEW as a question, and `{name, main}` from the answer. nil for a screen that is off (no flag 1), and for one that nobody sees (8)."
  def device, do: <<840::little-32, 0::size(836 * 8)>>
  def device(<<_::32, name::binary-64, _::binary-256, flags::little-32, _::binary>>) do
    if (flags &&& 9) == 1, do: {for(<<c::little-16 <- name>>, do: c) |> Enum.take_while(&(&1 != 0)) |> List.to_string(), (flags &&& 4) != 0}
  end
  @doc "One screen of `Vole.screens/0` from its rectangle, the free part of that, its rate and its scale, where 96 is 1.0."
  def screen({name, main}, {l, t, r, b}, {left, top, right, bottom}, hz, dpi),
    do: %{name: name, at: {l, t}, size: {r - l, b - t}, work: {left, top, right - left, bottom - top}, scale: dpi / 96, hz: hz, main: main}
  @doc "The theme from the result (0 is good) and the 4 bytes of the value. A Windows with no such value is light."
  def theme(result, light), do: if(result == 0 and light == <<0::32>>, do: :dark, else: :light)
  def wide(text), do: :unicode.characters_to_binary(text, :utf8, {:utf16, :little}) <> <<0::16>>

  defp frame(hwnd, dpi \\ nil), do: frame(int("GetWindowLongPtrW", [hwnd, @style]), int("GetWindowLongPtrW", [hwnd, @ex_style]), dpi || int("GetDpiForWindow", [hwnd]))
  defp frame(style, ex, dpi), do: read(elem(call("AdjustWindowRectExForDpi", [{:at, 0}, style, 0, ex, dpi], <<0::128>>), 1))
  # The rectangle of a screen by its name, or nil.
  defp screen(name), do: with(<<_::binary>> = mode <- settings(name), do: mode(mode))
  # The DEVMODEW of a screen, or nil. -1: the mode of now.
  defp settings(name) do
    question = mode()
    {ok, answer} = call("EnumDisplaySettingsExW", [{:at, byte_size(question)}, -1, {:at, 0}, 0], question <> wide(name))
    if low(ok) != 0, do: answer
  end
  # All of a monitor and its free part.
  defp monitor(at), do: parts(near(at))
  # 2: the nearest one. A minimized window has the one that it comes back to.
  defp near(at), do: elem(if(is_tuple(at), do: call("MonitorFromRect", [{:at, 0}, 2], bytes(at)), else: call("MonitorFromWindow", [at, 2])), 0)
  defp parts(monitor) do
    {_, <<_::32, all::binary-16, work::binary-16, _::32>>} = call("GetMonitorInfoW", [monitor, {:at, 0}], <<40::little-32, 0::288>>)
    {read(all), read(work)}
  end
  defp shown(hwnd) do
    cond do
      int("IsIconic", [hwnd]) != 0 -> :minimized
      int("IsZoomed", [hwnd]) != 0 -> :maximized
      true -> :normal
    end
  end
  defp there?(hwnd), do: int("IsWindow", [hwnd]) != 0
  defp front?(hwnd), do: elem(call("GetForegroundWindow", [0]), 0) == hwnd
  defp rect(name, hwnd), do: read(elem(call(name, [hwnd, {:at, 0}], <<0::128>>), 1))
  defp read(<<l::little-signed-32, t::little-signed-32, r::little-signed-32, b::little-signed-32>>), do: {l, t, r, b}
  defp bytes({l, t, r, b}), do: <<l::little-signed-32, t::little-signed-32, r::little-signed-32, b::little-signed-32>>

  defp send_message(hwnd, message, w, l), do: call("SendMessageW", [hwnd, message, w, l])
  defp int(name, args), do: low(elem(call(name, args), 0))
  # A result of the kind `int` fills only the low half.
  defp low(result), do: result &&& 0xFFFFFFFF
  # `{:at, n}` is the address of byte `n` of `bytes`, which come back.
  defp call(name, args, bytes \\ "", library \\ "user32") do
    {calls, block, places} = layout(Door.symbol(library, name), args, bytes)
    {<<result::little-64>>, block} = Door.play(calls, block, places)
    {result, binary_part(block, length(args) * 8, byte_size(bytes))}
  end
  @doc "The limits of this window are units: at another scale of the screen they change before the window gets its new size."
  def in_units(hwnd), do: send_message(hwnd, @units, 0, 0)
  @doc "DWM_BLURBEHIND with DWM_BB_ENABLE and DWM_BB_BLURREGION."
  def behind(on, region), do: <<3::little-32, if(on, do: 1, else: 0)::little-32, region::little-64, 0::64>>
  @doc "The three inputs of `Vole.Vk.Door.play/3` for one call."
  def layout(address, args, bytes) do
    n = length(args)
    {<<address::little-64, n::little-32, 0::32>>, for(a <- args, into: <<>>, do: <<if(is_tuple(a), do: 0, else: a)::little-64>>) <> bytes,
     for({{:at, at}, i} <- Enum.with_index(args), into: <<>>, do: <<i * 8::little-32, n * 8 + at::little-32>>)}
  end
end
