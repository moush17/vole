defmodule Vole.Typing.Wayland do
  @moduledoc false
  # The input method of Wayland (`zwp_text_input_v3`, version 1 and 2).
  alias Vole.{Event, Typing}
  alias Vole.Vk.Door

  @interface "zwp_text_input_v3"
  @manager "zwp_text_input_manager_v3"
  # What came since the last `done`: the start values of the protocol.
  @next %{delete: {0, 0}, insert: "", draft: {"", 0, 0}, hints: []}
  # More parts of one draft are not from a person.
  @hints 100
  # Milliseconds, see `old?/2`.
  @old 1000
  @purposes %{text: 0, number: 3, url: 5, email: 6, password: 8}

  # `input` is the object of the protocol, one for all windows, and `seat` says for which seat it is. `focus` is the window that has the input method. `on` is the window of the last `enable`,
  # `:gone` when that one closed, and nil after `disable`. `window` is the window that this state is for, nil when no window of ours has the input method.
  # `sent` is what it knows, `serial` the number of `commit`. `late`: the last `done` was for an older state. `held`: the program said something new since then.
  # `field`: {number of the first `commit` of this field, until when an older number is for the field before it}.
  # `mine`: the next text of the program is its answer to a change of the input method. `other`: its last one was not.
  def new, do: %{opts: nil, shown: {"", [], {0, 0}}, input: nil, seat: nil, version: 1, window: nil, scale: 120, focus: nil, on: nil, sent: nil, serial: 0, late: false, held: false, field: nil, mine: false, other: false, next: @next}

  @doc "The keys that each window has for itself."
  def own, do: [:opts, :shown, :scale, :held, :mine, :other]
  @doc "The window that a message is for. `enter` names it, and all other events of the protocol are for the window with the input method."
  def window({:window, window, _, _, _}, _), do: window
  def window({:wayland, _, @interface, "enter", [surface]}, _), do: surface
  def window({:wayland, _, @interface, _, _}, all), do: all[:focus]
  def window(_, _), do: nil
  @doc "The window is gone, and the next one can have the same handle."
  def closed(all, window), do: %{all | focus: if(all.focus != window, do: all.focus), on: if(all.on == window, do: :gone, else: all.on)}

  @doc "The state with an object for the seat of now, or nil when there is no input method."
  # shortcut: a new seat counts from the next `Vole.typing/2` on. Look at the events of `wl_registry` when a program needs it before.
  def ready(state, nil, _), do: state
  def ready(state, _, window) do
    with %{seat: seat} = o when seat != nil <- Door.wayland_objects(window), {number, _, version} <- List.keyfind(o.globals, @manager, 1) do
      # A new seat can get the number of the old object.
      key = {seat, for({n, "wl_seat", _} <- o.globals, do: n)}
      if state.seat == key, do: state, else: renew(state, key, o, window, number, min(version, 2))
    else
      _ -> nil
    end
  end

  defp renew(state, {seat, _} = key, o, window, number, version) do
    if state.input do
      Door.wayland(window, state.input, "destroy", [])
      forget(state.input)
    end
    with {:ok, manager} <- Door.wayland(window, o.registry, "bind", [number, @manager, version, {:new, @manager}]),
         made = Door.wayland(window, manager, "get_text_input", [{:new, @interface}, seat]),
         Door.wayland(window, manager, "destroy", []),
         {:ok, input} <- made do
      %{new() | window: window, shown: state.shown, scale: state.scale, input: input, seat: key, version: version}
    else
      _ -> nil
    end
  end
  defp forget(object), do: (receive do {:wayland, ^object, _, _, _} -> forget(object) after 0 -> :ok end)

  def set(state, opts) do
    state = %{state | opts: opts, held: state.late, other: not state.mine, mine: false}
    # The person ends the typing, or the window has no input method now.
    {events, state} = if opts == nil or not focus?(state), do: Typing.change(state, Typing.nothing()), else: {[], state}
    tell(events, %{state | next: if(opts || not focus?(state), do: state.next, else: @next)})
  end
  defp focus?(state), do: state.window != nil and state.focus == state.window

  def run(requests, state, window) do
    for {name, args} <- requests, do: Door.wayland(window, state.input, name, args)
    # From version 2 on, the rectangle counts with the next picture. The window thread asks for one in the same way.
    if List.keymember?(requests, "set_cursor_rectangle", 0), do: send(self(), {:window, window, 0x000F, 0, 0})
  end

  # The compositor says the scale before the program types, so it stays here.
  def event(state, {:window, window, 0x8005, w, l}, window) do
    {event, _} = Event.decode(0x8005, w, l)
    {[event], [], %{state | scale: max(w, 1)}}
  end
  def event(%{input: input} = state, {:wayland, input, @interface, name, args}, window), do: input(name, args, state, window)
  # Of an object that is gone.
  def event(state, {:wayland, _, @interface, _, _}, _), do: {[], [], state}
  def event(_, _, _), do: :pass

  defp input("enter", [surface], state, window), do: tell([], %{state | focus: if(surface == window, do: window), sent: nil, next: @next})
  defp input("leave", _, state, _) do
    {events, state} = Typing.change(%{state | focus: nil, sent: nil, next: @next}, Typing.nothing())
    {events, [], state}
  end
  defp input("preedit_string", [text, from, to], state, _), do: {[], [], put_in(state.next.draft, {text || "", from, to})}
  defp input("commit_string", [text], state, _), do: {[], [], put_in(state.next.insert, text || "")}
  defp input("delete_surrounding_text", [before, later], state, _), do: {[], [], put_in(state.next.delete, {before, later})}
  defp input("preedit_hint", [from, to, hint], state, _), do: {[], [], update_in(state.next.hints, &Enum.take([{from, to, if(hint == 2, do: :strong, else: :line)} | &1], @hints))}
  defp input("done", [serial], %{next: next} = state, _) do
    next = if old?(state.field, serial), do: @next, else: next
    state = %{state | next: @next, late: serial != state.serial}
    {events, state} = if focus?(state) and state.opts, do: Typing.change(state, change(next)), else: {[], state}
    state = %{state | mine: state.mine or events != []}
    if state.held and not state.late, do: tell(events, %{state | held: false}), else: {events, [], state}
  end
  # The language and the actions of version 2. Vole offers no action.
  defp input(_, _, state, _), do: {[], [], state}

  # The text of a `done` that is older than the first `enable` of a new field was for the field before it, so it does not count. This ends after one second,
  # because a compositor that counts in another way can send such a number for ever, and no new `commit` goes out until the number is right.
  defp old?({first, until}, serial), do: Integer.mod(first - serial, 0x100000000) in 1..0x7FFFFFFF and System.monotonic_time(:millisecond) < until
  defp old?(nil, _), do: false

  defp change(%{draft: {draft, from, to}} = next) do
    size = byte_size(draft)
    marks = cond do
      next.hints != [] -> next.hints
      from < to -> [{0, from, :line}, {from, to, :strong}, {to, size, :line}]
      true -> [{0, size, :line}]
    end
    %{delete: next.delete, insert: next.insert, draft: draft, marks: marks, caret: if({from, to} != {-1, -1}, do: {from, to})}
  end

  # The requests for all that the compositor does not know yet.
  defp tell(events, %{focus: focus, window: window} = state) when focus == nil or focus != window, do: {events, [], state}
  defp tell(events, %{opts: nil, on: nil} = state), do: {events, [], state}
  defp tell(events, %{opts: nil} = state), do: commit(events, [{"disable", []}], %{state | on: nil, sent: nil})
  defp tell(events, %{opts: %{text: text, caret: caret} = opts, sent: sent} = state) do
    now = %{form: {opts.kind, opts.lines, text != nil, caret != nil}, text: text, caret: caret && units(caret, state.scale)}
    text = if text && now.text != sent[:text], do: [surrounding(text)], else: []
    caret = if caret && now.caret != sent[:caret], do: [{"set_cursor_rectangle", Tuple.to_list(now.caret)}], else: []
    cond do
      now == sent -> {events, [], %{state | held: false}}
      # Only after a new `enable` can the kind change, and what was not there before.
      sent == nil or now.form != sent.form ->
        all = [{"enable", []}] ++ if(opts.text, do: [surrounding(opts.text)], else: []) ++ [{"set_content_type", kind(opts, state.version)}] ++ if(now.caret, do: [{"set_cursor_rectangle", Tuple.to_list(now.caret)}], else: [])
        # After `disable`, in another window or with another kind, this is another field.
        new = state.serial > 0 and (state.on != state.window or (sent != nil and elem(sent.form, 0) != opts.kind))
        {events, requests, state} = commit(events, all, %{state | on: state.window, sent: now, late: false, held: false})
        {events, requests, if(new, do: %{state | field: {state.serial, System.monotonic_time(:millisecond) + @old}}, else: state)}
      state.late -> {events, [], state}
      true -> commit(events, text ++ if(text != [] and state.other, do: [{"set_text_change_cause", [1]}], else: []) ++ caret, %{state | sent: now})
    end
  end

  defp commit(events, requests, state), do: {events, requests ++ [{"commit", []}], %{state | serial: rem(state.serial + 1, 0x100000000)}}

  defp surrounding({before, later, selected}), do: {"set_surrounding_text", [before <> selected <> later, byte_size(before <> selected), byte_size(before)]}

  # hidden_text and sensitive_data, multiline, and from version 2 on preedit_shown.
  defp kind(opts, version), do: [if(opts.kind == :password, do: 0xC0, else: 0) + if(opts.lines, do: 0x200, else: 0) + if(version > 1, do: 0x1000, else: 0), @purposes[opts.kind]]

  # Pixels as units of the surface. The scale is that of a window x 120.
  defp units({x, y, w, h}, scale), do: {Integer.floor_div(x * 120, scale), Integer.floor_div(y * 120, scale), -Integer.floor_div(-w * 120, scale), -Integer.floor_div(-h * 120, scale)}
end
