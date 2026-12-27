defmodule Vole.Event do
  @moduledoc """
  What a program hears from a window, the same on Windows and on Linux. Places are in pixels from the top left of the window, or in units with `scale: true` of `Vole.open/1`.

  - `{:size, w, h}`: the inside of the window, `{:size, 0, 0}` when it is minimized
  - `{:key, :down | :repeat | :up, key}`: `"A"`, `"7"`, `:enter`, `:left`, `{:f, 5}`, `{:pad, "+"}`, or `{:code, n}`. See "The names of the keys".
    A letter is the one that the keyboard of the person writes, and not a place: W, A, S and D stand in other places on a French keyboard. The arrows are the same on each one
  - `{:key_at, :down | :repeat | :up, place}`: the same key by its place, with the name that this place has on a US keyboard. It comes right after `{:key, ...}`,
    with each key that has a place. A key from another program can have none. See "The place of a key"
  - `{:char, "é"}`: what the keyboard writes. Enter, Tab, Escape and Backspace come only as keys.
  - `{:typing, change}`: the input method changed the text or its draft, only after `Vole.typing/2`, which describes it
  - `{:drop, :over, x, y, kinds}`, `{:drop, kind, x, y, data}`, `{:drop, :leave}`: a person drags something onto the window, see `Vole.accept/2`
  - `{:mouse, :move, x, y}`, `{:mouse, :down | :up, :left | :right | :middle | :x1 | :x2, x, y}`
  - `{:mouse, :free}`: the window no longer holds the mouse. It comes after the last button is up, and also when the system takes the mouse
    away and no `:up` comes, as after `Vole.grab/2`.
  - `{:mouse, :locked}`, `{:mouse, :unlocked}`: the answers to `Vole.mouse/1`. `:unlocked` also comes when the system did not give the mouse, and
    when the window loses the focus, just before `{:focus, false}`. Ask again after `{:focus, true}`.
  - `{:touch, :down | :move | :up, id, x, y}`, `{:touch, :cancel}` (all fingers are gone): only for a window that asks for touch. In another one the first finger is the left mouse button.
  - `{:wheel, :up_down | :left_right, n}`: 1.0 is one step, away from the hand or to the right
  - `{:focus, true | false}`, `{:scale, 1.5}` (the window came to a screen with another scale), `:close`. A window with `scale: true` gets `{:factor, 1.5}` in its place, also right after its first `{:size, w, h}`: a unit has 1.5 pixels now.
    A key that is down when the window loses the focus gives no `:up`. So forget all keys at `{:focus, false}`, or a figure in a game walks on.
    A window keeps the focus while a popup over it has the keyboard. When the keyboard goes to another program then, `{:focus, false}` comes up to 0.1 s later for each of them.
  - `{:state, :normal | :maximized | :fullscreen | :minimized}`: the window changed to it, by `Vole.set/2` or by the person. A new listener hears it when it is not `:normal`. Linux never says `:minimized`.
  - `:screens`: a screen came, went or changed, see `Vole.screens/0`. Only `:main` hears it.
  - `{:theme, :light | :dark | :unknown}`: the person chose another theme, see `Vole.theme/0`. Only `:main` hears it. `:unknown` comes only on Linux.
  - `{:access, :on | :off}`, `{:access, :press | :focus | :show, id}`, `{:access, :value, id, number}`, `{:access, :select, id, {from, to}}`, `{:access, :text, id, text}`:
    a screen reader is there or not, and what it wants from a node of the window, see `Vole.access/2`
  - `:new_card`: the card was lost, or `Vole` crashed, and all of it is new. The scene is over, and the program makes its buffers again (`Vole.card/2`).
  - `{:scene, :failed, fun}`: only for the owner of the scene. Its function `fun` raised in a later run, and this scene is over (`Vole.scene/2`).
  - `:closed`: only for a window of `Vole.window/2`. It is gone, because its owner or its parent went, the person left a popup, the system did not open it, or `Vole` ended.
  - `:lost`: the card was lost too often, or the Wayland compositor ended, and `Vole` ended too, see there

  A gamepad needs no window: `Vole.Pad` has its events.

  ## The names of the keys

  This table has all names, and they are the same on Windows and on Linux. A pattern with another name gives no error: the key only does nothing.

  | Key | in `{:key, ...}` | in `{:key_at, ...}` |
  |---|---|---|
  | a letter | `"A"` to `"Z"` | `"A"` to `"Z"` |
  | a digit above the letters | `"0"` to `"9"` | `"0"` to `"9"` |
  | a function key | `{:f, 1}` to `{:f, 24}` | `{:f, 1}` to `{:f, 24}` |
  | Enter, Space, Tab | `:enter`, `:space`, `:tab` | `:enter`, `:space`, `:tab` |
  | Escape, Backspace | `:escape`, `:backspace` | `:escape`, `:backspace` |
  | the arrows | `:left`, `:right`, `:up`, `:down` | `:left`, `:right`, `:up`, `:down` |
  | Home, End, Page Up, Page Down | `:home`, `:end`, `:page_up`, `:page_down` | `:home`, `:end`, `:page_up`, `:page_down` |
  | Insert, Delete | `:insert`, `:delete` | `:insert`, `:delete` |
  | Shift, left and right | `:shift` | `:left_shift`, `:right_shift` |
  | Ctrl, left and right | `:ctrl` | `:left_ctrl`, `:right_ctrl` |
  | Alt, and at the right Alt or AltGr | `:alt` | `:left_alt`, `:right_alt` |
  | the Windows key (Super), left and right | `:windows` | `:left_windows`, `:right_windows` |
  | the menu key | `:menu` | `:menu` |
  | Caps Lock, Pause, Print Screen | `:caps_lock`, `:pause`, `:print_screen` | `:caps_lock`, `:pause`, `:print_screen` |
  | Num Lock, Scroll Lock | `{:code, 144}`, `{:code, 145}` | `:num_lock`, `:scroll_lock` |
  | a digit of the keypad | `{:pad, "0"}` to `{:pad, "9"}` | `{:pad, "0"}` to `{:pad, "9"}` |
  | the 5 of the keypad without Num Lock | `{:code, 12}` | `{:pad, "5"}` |
  | the signs of the keypad | `{:pad, "+"}`, `{:pad, "-"}`, `{:pad, "*"}`, `{:pad, "/"}`, `{:pad, "."}` | `{:pad, "+"}`, `{:pad, "-"}`, `{:pad, "*"}`, `{:pad, "/"}`, `{:pad, "."}` |
  | Enter of the keypad | `:enter` | `{:pad, :enter}` |
  | the signs `-`, `=`, `[`, `]` of a US keyboard | `{:code, 189}`, `{:code, 187}`, `{:code, 219}`, `{:code, 221}` | `"-"`, `"="`, `"["`, `"]"` |
  | the signs `;`, `'`, `\\`, `` ` `` | `{:code, 186}`, `{:code, 222}`, `{:code, 220}`, `{:code, 192}` | `";"`, `"'"`, `"\\\\"`, ``"`"`` |
  | the signs `,`, `.`, `/` | `{:code, 188}`, `{:code, 190}`, `{:code, 191}` | `","`, `"."`, `"/"` |
  | the key beside the left Shift that a US keyboard does not have | `{:code, 226}` | `:intl_backslash` |

  - A sign has no name in `:key`, and on another keyboard its number can be another one, also between Windows and Linux. For a sign that the person writes, take `{:char, "+"}`. With Ctrl no `:char` comes, so take the place, `{:key_at, :down, "="}`.
  - Without Num Lock, the other keys of the keypad have the names of the arrows, `:home`, `:end`, `:page_up`, `:page_down`, `:insert` and `:delete` in `:key`.
  - A key that is not in the table has `{:code, n}`. In `:key`, `n` is the number of Windows (`VK_...`), and on Linux that of the keysym for a key that Windows does not know, or for a letter such as `ö`.
    In `:key_at`, it is the scan code of Windows, or the number of `input-event-codes.h` on Linux.
  - Most systems with Linux give some of the keys F13 to F24 another meaning, and then `:key` has `{:code, n}`. Their place in `:key_at` stays.
  - The system can take a key for itself, such as Print Screen or the Windows key. On Windows, Pause together with Ctrl is `{:code, 3}` in `:key`.

  ## The place of a key

  `{:key, :down, "W"}` is the key with the letter W. On a French keyboard this letter stands where a US keyboard has the Z. So a program that moves something with W, A, S and D asks for the place:

      receive do
        {:vole, {:key_at, :down, "W"}} -> go(:up)
        {:vole, {:key_at, :up, "W"}} -> stop(:up)
        {:vole, {:focus, false}} -> stop_all()
        {:vole, {:key, :down, "P"}} -> pause()
      end

  Take `:key` for a command that has its name from a letter, `:key_at` for a hand that lies on the keys, and `{:char, c}` for text. Take only one of `:key` and `:key_at` for one action, because each key gives both.
  A key that is down while the window loses the focus gives no `:up`, so `{:focus, false}` must end what it began.

  - Num Lock and Shift change nothing: the 4 of the keypad is always `{:pad, "4"}`.
  - Windows sends `:left_ctrl` before `:right_alt` when that key is AltGr.
  - A key that the input method takes (`Vole.typing/2`) has none of the two events.
  """
  import Bitwise

  @keys %{8 => :backspace, 9 => :tab, 13 => :enter, 16 => :shift, 17 => :ctrl, 18 => :alt, 19 => :pause, 20 => :caps_lock, 27 => :escape,
          32 => :space, 33 => :page_up, 34 => :page_down, 35 => :end, 36 => :home, 37 => :left, 38 => :up, 39 => :right, 40 => :down,
          44 => :print_screen, 45 => :insert, 46 => :delete, 0x5B => :windows, 0x5C => :windows, 0x5D => :menu,
          0x6A => {:pad, "*"}, 0x6B => {:pad, "+"}, 0x6D => {:pad, "-"}, 0x6E => {:pad, "."}, 0x6F => {:pad, "/"}}
  # The numbers of Windows for the keysyms of Linux (xkbcommon-keysyms.h).
  @syms Map.merge(%{0xFF08 => 8, 0xFF09 => 9, 0xFF0D => 13, 0xFF8D => 13, 0xFF13 => 19, 0xFFE5 => 20, 0xFF1B => 27, 0x20 => 32, 0xFF61 => 44, 0xFF67 => 0x5D, 0xFF7F => 144, 0xFF14 => 145,
          0xFFE1 => 16, 0xFFE2 => 16, 0xFFE3 => 17, 0xFFE4 => 17, 0xFFE9 => 18, 0xFFEA => 18, 0xFE03 => 18, 0xFFEB => 0x5B, 0xFFEC => 0x5C,
          0xFF55 => 33, 0xFF56 => 34, 0xFF57 => 35, 0xFF50 => 36, 0xFF51 => 37, 0xFF52 => 38, 0xFF53 => 39, 0xFF54 => 40, 0xFF63 => 45, 0xFFFF => 46,
          # The keypad without Num Lock, and then its signs.
          0xFF9A => 33, 0xFF9B => 34, 0xFF9C => 35, 0xFF95 => 36, 0xFF96 => 37, 0xFF97 => 38, 0xFF98 => 39, 0xFF99 => 40, 0xFF9E => 45, 0xFF9F => 46, 0xFF9D => 12,
          0xFFAA => 0x6A, 0xFFAB => 0x6B, 0xFFAC => 0x6E, 0xFFAD => 0x6D, 0xFFAE => 0x6E, 0xFFAF => 0x6F},
          for({c, n} <- Enum.zip(~c";=,-./`[\\]'<", [0xBA, 0xBB, 0xBC, 0xBD, 0xBE, 0xBF, 0xC0, 0xDB, 0xDC, 0xDD, 0xDE, 0xE2]), into: %{}, do: {c, n}))
  @buttons %{0x201 => {:down, :left}, 0x202 => {:up, :left}, 0x204 => {:down, :right}, 0x205 => {:up, :right},
             0x207 => {:down, :middle}, 0x208 => {:up, :middle}, 0x20B => {:down, :x}, 0x20C => {:up, :x}}

  @doc false
  # `{event or nil, half}`. `half` is the first half of a character that comes in two messages. Start with nil and give it back.
  def decode(message, w, l, half \\ nil)
  def decode(0x0102, high, _, _) when high in 0xD800..0xDBFF, do: {nil, high}
  def decode(0x0102, low, _, high) when low in 0xDC00..0xDFFF, do: {high && {:char, <<0x10000 + ((high &&& 0x3FF) <<< 10) + (low &&& 0x3FF)::utf8>>}, nil}
  def decode(0x0102, c, _, _), do: {if(c >= 32 and c != 127, do: {:char, <<c::utf8>>}), nil}
  def decode(message, w, l, half), do: {event(message, w, l), half}

  # The number that Linux has for the place of a key (input-event-codes.h), and its name on a US keyboard. The scan codes 1 to 88 of Windows are the same numbers but for one.
  @places (for {names, first} <- [{~w(1 2 3 4 5 6 7 8 9 0 - =), 2}, {~w(Q W E R T Y U I O P [ ]), 16}, {~w(A S D F G H J K L ; ' `), 30}, {~w(\\ Z X C V B N M , . /), 43}],
               {name, n} <- Enum.with_index(names, first), into: %{}, do: {n, name})
          |> Map.merge(Map.new(1..10, &{58 + &1, {:f, &1}})) |> Map.merge(Map.new(13..24, &{170 + &1, {:f, &1}}))
          |> Map.merge(for({names, first} <- [{~w(7 8 9 - 4 5 6 + 1 2 3 0 .), 71}], {name, n} <- Enum.with_index(names, first), into: %{}, do: {n, {:pad, name}}))
          |> Map.merge(%{1 => :escape, 14 => :backspace, 15 => :tab, 28 => :enter, 29 => :left_ctrl, 42 => :left_shift, 54 => :right_shift, 55 => {:pad, "*"}, 56 => :left_alt, 57 => :space,
               58 => :caps_lock, 69 => :num_lock, 70 => :scroll_lock, 86 => :intl_backslash, 87 => {:f, 11}, 88 => {:f, 12}, 96 => {:pad, :enter}, 97 => :right_ctrl, 98 => {:pad, "/"}, 99 => :print_screen,
               100 => :right_alt, 102 => :home, 103 => :up, 104 => :page_up, 105 => :left, 106 => :right, 107 => :end, 108 => :down, 109 => :page_down, 110 => :insert, 111 => :delete, 119 => :pause,
               125 => :left_windows, 126 => :right_windows, 127 => :menu})
  # The other scan codes of Windows, with 0x100 for the keys that the first keyboards did not have. Pause has two, the second one with Ctrl.
  @scans Map.merge(%{0x45 => 119, 0x145 => 69, 0x146 => 119, 0x54 => 99, 0x136 => 54, 0x11C => 96, 0x11D => 97, 0x135 => 98, 0x137 => 99, 0x138 => 100, 0x147 => 102, 0x148 => 103, 0x149 => 104, 0x14B => 105, 0x14D => 106,
                     0x14F => 107, 0x150 => 108, 0x151 => 109, 0x152 => 110, 0x153 => 111, 0x15B => 125, 0x15C => 126, 0x15D => 127, 0x76 => 194}, Map.new(0x64..0x6E, &{&1, &1 + 83}))

  @doc false
  # `{:key_at, what, place}` for the message of a key, or nil. A message without the number of the place, from another program, has none.
  def key_at(message, w, l)
  def key_at(m, _, l) when m in [0x100, 0x101, 0x104, 0x105] do
    scan = l >>> 16 &&& 0x1FF
    what = cond do m in [0x101, 0x105] -> :up; (l >>> 30 &&& 1) == 1 -> :repeat; true -> :down end
    # A scan code above 88 has a meaning of its own, so its number is not one of Linux.
    n = Map.get(@scans, scan, if(scan <= 88, do: scan))
    if (scan &&& 0xFF) != 0, do: {:key_at, what, Map.get(@places, n, {:code, scan})}
  end
  def key_at(0x8004, _, l) when l > 0xFF, do: {:key_at, elem({:up, :down, :repeat}, l &&& 0xFF), Map.get(@places, l >>> 8, {:code, l >>> 8})}
  def key_at(_, _, _), do: nil

  @doc false
  # A finger (the message 0x8007) for a program that does not want touch: `{events, down}`. The first finger on a window is the left mouse button, and the others are nothing.
  # `down` has the fingers on the window, each with true when it is the mouse. Start with an empty map and give it back.
  def finger(w, l, down) do
    case event(0x8007, w, l) do
      {:touch, :down, id, x, y} when down == %{} -> {[{:mouse, :move, x, y}, {:mouse, :down, :left, x, y}], %{id => true}}
      {:touch, :down, id, _, _} -> {[], Map.put(down, id, false)}
      {:touch, :move, id, x, y} -> {if(down[id], do: [{:mouse, :move, x, y}], else: []), down}
      {:touch, :up, id, x, y} -> {if(down[id], do: [{:mouse, :free}, {:mouse, :up, :left, x, y}], else: []), Map.delete(down, id)}
      {:touch, :cancel} -> {for({_, true} <- down, do: {:mouse, :free}), %{}}
    end
  end

  # The low half of l is x or the width, the high half is y or the height.
  defp event(0x0005, _, l), do: {:size, l &&& 0xFFFF, l >>> 16 &&& 0xFFFF}
  defp event(0x0007, _, _), do: {:focus, true}
  defp event(0x0008, _, _), do: {:focus, false}
  defp event(0x0010, _, _), do: :close
  # Alt and the keys with it have messages of their own (0x104, 0x105). Bit 30: the key was down before.
  defp event(m, w, l) when m in [0x100, 0x104], do: {:key, if((l >>> 30 &&& 1) == 1, do: :repeat, else: :down), key(w)}
  defp event(m, w, _) when m in [0x101, 0x105], do: {:key, :up, key(w)}
  defp event(0x0200, _, l), do: {:mouse, :move, low(l), low(l >>> 16)}
  defp event(m, w, l) when is_map_key(@buttons, m) do
    {what, button} = @buttons[m]
    {:mouse, what, if(button == :x, do: if(w >>> 16 == 1, do: :x1, else: :x2), else: button), low(l), low(l >>> 16)}
  end
  defp event(0x020A, w, _), do: {:wheel, :up_down, low(w >>> 16) / 120}
  defp event(0x020E, w, _), do: {:wheel, :left_right, low(w >>> 16) / 120}
  defp event(0x0215, _, _), do: {:mouse, :free}
  defp event(0x8002, w, _), do: {:mouse, if(w == 1, do: :locked, else: :unlocked)}
  defp event(0x02E0, w, _), do: {:scale, (w &&& 0xFFFF) / 96}
  defp event(0x8007, w, l) do
    case w >>> 32 do
      3 -> {:touch, :cancel}
      what -> {:touch, elem({:up, :down, :move}, what), w &&& 0xFFFFFFFF, low(l), low(l >>> 16)}
    end
  end
  # The two of Linux with a meaning of their own, see door/src/window.h.
  defp event(0x8004, w, l), do: {:key, elem({:up, :down, :repeat}, l &&& 0xFF), key(code(w &&& 0xFFFFFFFF, w >>> 32))}
  defp event(0x8005, w, _), do: {:scale, w / 120}
  # Another program can send it too, with a false number.
  defp event(0x8008, w, _) when w in 0..3, do: {:state, elem({:normal, :maximized, :fullscreen, :minimized}, w)}
  defp event(_, _, _), do: nil

  # A keysym as a number of Windows. The digits of a French keyboard need Shift, and Windows names the key by them too.
  # For a letter that is not Latin, the door sends the Latin one of that key.
  defp code(s, _) when s in ?a..?z, do: s - 32
  defp code(s, _) when s in ?0..?9, do: s
  defp code(_, shifted) when shifted in ?0..?9, do: shifted
  defp code(s, _) when s in 0xFFB0..0xFFB9, do: s - 0xFFB0 + 0x60
  defp code(s, _) when s in 0xFFBE..0xFFD5, do: s - 0xFFBE + 0x70
  # The numbers of other keysyms are those of other keys on Windows, so they never go through `@keys`.
  defp code(s, _), do: Map.get(@syms, s, {:code, s})

  defp key({:code, _} = k), do: k
  defp key(k) when k in ?0..?9 or k in ?A..?Z, do: <<k>>
  defp key(k) when k in 0x60..0x69, do: {:pad, <<k - 0x60 + ?0>>}
  defp key(k) when k in 0x70..0x87, do: {:f, k - 0x6F}
  defp key(k), do: Map.get(@keys, k, {:code, k})

  # A place left of or above the window is negative.
  defp low(n) do
    <<v::signed-16>> = <<n::16>>
    v
  end
end
