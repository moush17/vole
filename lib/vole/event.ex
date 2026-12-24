defmodule Vole.Event do
  @moduledoc """
  Turns a message of Windows into an Elixir term. Places are in pixels from the top left of the window.

  - `{:size, w, h}`: the inside of the window, `{:size, 0, 0}` when it is minimized
  - `{:key, :down | :repeat | :up, key}`: `"A"`, `"7"`, `:enter`, `:left`, `{:f, 5}`, `{:pad, "+"}`, or `{:code, n}` with the number of Windows
  - `{:char, "é"}`: what the keyboard writes. Enter, Tab, Escape and Backspace come only as keys.
  - `{:mouse, :move, x, y}`, `{:mouse, :down | :up, :left | :right | :middle | :x1 | :x2, x, y}`
  - `{:mouse, :free}`: the window no longer holds the mouse. It comes after the last button is up, and also when Windows takes the mouse
    away and no `:up` comes.
  - `{:mouse, :locked}`, `{:mouse, :unlocked}`: the answers to `Vole.mouse/1`. `:unlocked` also comes when Windows did not give the mouse, and
    when the window loses the focus, just before `{:focus, false}`. Ask again after `{:focus, true}`.
  - `{:wheel, :up_down | :left_right, n}`: 1.0 is one step, away from the hand or to the right
  - `{:focus, true | false}`, `{:scale, 1.5}` (the window came to a screen with another scale), `:close`
  - `:new_card`: the card was lost, or `Vole` crashed, and all of it is new. The scene is over, and the program makes its buffers again (`Vole.card/2`).
  - `{:scene, :failed, fun}`: only for the owner of the scene. Its function `fun` raised in a later run, and this scene is over (`Vole.scene/2`).
  - `:lost`: the card was lost too often and `Vole` ended, see there
  """
  import Bitwise

  @keys %{8 => :backspace, 9 => :tab, 13 => :enter, 16 => :shift, 17 => :ctrl, 18 => :alt, 19 => :pause, 20 => :caps_lock, 27 => :escape,
          32 => :space, 33 => :page_up, 34 => :page_down, 35 => :end, 36 => :home, 37 => :left, 38 => :up, 39 => :right, 40 => :down,
          44 => :print_screen, 45 => :insert, 46 => :delete, 0x5B => :windows, 0x5C => :windows, 0x5D => :menu,
          0x6A => {:pad, "*"}, 0x6B => {:pad, "+"}, 0x6D => {:pad, "-"}, 0x6E => {:pad, "."}, 0x6F => {:pad, "/"}}
  @buttons %{0x201 => {:down, :left}, 0x202 => {:up, :left}, 0x204 => {:down, :right}, 0x205 => {:up, :right},
             0x207 => {:down, :middle}, 0x208 => {:up, :middle}, 0x20B => {:down, :x}, 0x20C => {:up, :x}}

  @doc "`{event or nil, half}`. `half` is the first half of a character that comes in two messages. Start with nil and give it back."
  def decode(message, w, l, half \\ nil)
  def decode(0x0102, high, _, _) when high in 0xD800..0xDBFF, do: {nil, high}
  def decode(0x0102, low, _, high) when low in 0xDC00..0xDFFF, do: {high && {:char, <<0x10000 + ((high &&& 0x3FF) <<< 10) + (low &&& 0x3FF)::utf8>>}, nil}
  def decode(0x0102, c, _, _), do: {if(c >= 32 and c != 127, do: {:char, <<c::utf8>>}), nil}
  def decode(message, w, l, half), do: {event(message, w, l), half}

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
  defp event(_, _, _), do: nil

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
