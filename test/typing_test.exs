# The input method with no window: the messages of both systems, and the changes and requests that come out. test/wayland_test.exs has the same with a made-up compositor.
defmodule Vole.TypingTest do
  use ExUnit.Case, async: true
  alias Vole.Typing
  alias Vole.Typing.{Wayland, Windows}

  @commit {"commit", []}

  # The events and the requests of many messages.
  defp all(module, state, messages), do: Enum.reduce(messages, {[], [], state}, fn m, {events, requests, state} ->
    {e, r, state} = module.event(state, m, 1)
    {events ++ for({:typing, change} <- e, do: change), requests ++ r, state}
  end)
  defp wl(state, messages), do: all(Wayland, state, for({name, args} <- messages, do: {:wayland, 9, "zwp_text_input_v3", name, args}))
  # A window with the input method on, after its first `commit`.
  defp field(opts, version \\ 1) do
    {[], [], state} = Wayland.set(%{Wayland.new() | window: 1, input: 9, version: version}, Typing.check(opts))
    {[], requests, state} = wl(state, [{"enter", [1]}])
    {requests, state}
  end
  defp plain(change), do: Map.merge(Typing.nothing(), change)

  test "the options" do
    check = &Typing.check(&1)
    assert check.(nil) == nil
    assert check.([]) == %{kind: :text, lines: false, caret: nil, text: nil}
    assert check.(caret: {-1.5, 2, 1, 19.2}, before: "é", kind: :url, lines: true) == %{kind: :url, lines: true, caret: {-2, 2, 1, 20}, text: {"é", "", ""}}
    assert check.(caret: {1.0e300, -1.0e300, 1.0e300, 0}).caret == {0x7FFF, -0x8000, 0xFFFF, 0}
    # Nothing of a password, not even to the graphics process.
    assert check.(before: "secret", kind: :password).text == nil
    # 1,900 bytes, and no half character: 633 x 3 = 1899.
    long = String.duplicate("に", 700)
    {before, later, ""} = check.(before: long, after: long, selected: long).text
    assert before == String.duplicate("に", 633) and later == before
    # A small text of a large document does not keep the document.
    {before, _, _} = check.(before: String.duplicate("a", 1_000_000)).text
    assert :binary.referenced_byte_size(before) == 1900
    assert check.(before: "a", selected: String.duplicate("a", 3999)).text == {"a", "", String.duplicate("a", 3999)}
    assert check.(before: "a", selected: String.duplicate("a", 4000)).text == {"a", "", ""}
    # A zero byte ends a text of Wayland.
    assert check.(before: "a\0b", after: "c\0d", selected: "e\0").text == {"b", "c", ""}
    for bad <- [[before: <<0xFF>>], [after: 5], [before: :a], [caret: {1, 2, 3}], [caret: {1, 2, -3, 4}], [kind: :number_pad], [lines: 1], [other: 1]], do: assert_raise(ArgumentError, fn -> check.(bad) end)
  end

  test "the requests of Wayland" do
    {requests, state} = field([caret: {15, 30, 1, 30}, before: "ab", selected: "é", after: "c", lines: true])
    assert requests == [{"enable", []}, {"set_surrounding_text", ["abéc", 4, 2]}, {"set_content_type", [0x200, 0]}, {"set_cursor_rectangle", [15, 30, 1, 30]}, @commit]
    set = fn state, opts -> Wayland.set(state, Typing.check(opts)) end
    # The same again is nothing. A move of the person says so.
    assert {[], [], ^state} = set.(state, caret: {15, 30, 1, 30}, before: "ab", selected: "é", after: "c", lines: true) |> put_elem(2, state)
    {[], requests, state} = set.(state, caret: {16, 30, 1, 30}, before: "a", after: "bc", lines: true)
    assert requests == [{"set_surrounding_text", ["abc", 1, 1]}, {"set_text_change_cause", [1]}, {"set_cursor_rectangle", [16, 30, 1, 30]}, @commit]
    # The answer to a change of the input method does not.
    {[_], [], state} = wl(state, [{"commit_string", ["x"]}, {"done", [2]}])
    {[], requests, state} = set.(state, caret: {16, 30, 1, 30}, before: "ax", after: "bc", lines: true)
    assert requests == [{"set_surrounding_text", ["axbc", 2, 2]}, @commit]
    # Another kind of field starts again, also one that says less.
    {[], requests, state} = set.(state, before: "secret", kind: :password)
    assert requests == [{"enable", []}, {"set_content_type", [0xC0, 8]}, @commit]
    # The units of the surface at the scale 1.5, with all of the caret inside.
    assert {[{:scale, 1.5}], [], state} = Wayland.event(state, {:window, 1, 0x8005, 180, 0}, 1)
    assert {[], [_, _, {"set_cursor_rectangle", [-7, 20, 1, 14]}, _], state} = set.(state, caret: {-10, 31, 1, 20})
    assert {[], [{"disable", []}, @commit], %{serial: 6} = state} = set.(state, nil)
    assert {[], [], state} = set.(state, nil)
    # Nothing goes out without the focus, and all of it when the focus comes back. The window 2 is another one.
    {[], [], state} = wl(state, [{"leave", [1]}])
    {[], [], state} = set.(state, before: "a")
    assert {[], [], state} = wl(state, [{"enter", [2]}, {"leave", [2]}])
    assert {[], [{"enable", []}, {"set_surrounding_text", ["a", 1, 1]}, {"set_content_type", [0, 0]}, @commit], state} = wl(state, [{"enter", [1]}])
    # Switched off while away.
    {[], [], state} = wl(state, [{"leave", [1]}])
    {[], [], state} = set.(state, nil)
    assert {[], [{"disable", []}, @commit], _} = wl(state, [{"enter", [1]}])
    assert {[{"enable", []}, {"set_content_type", [0x1000, 3]}, @commit], _} = field([kind: :number], 2)
  end

  test "the changes of version 1, in each order" do
    {_, start} = field(before: "aé", after: "b")
    parts = [{"preedit_string", ["にほ", 3, 6]}, {"commit_string", ["日"]}, {"delete_surrounding_text", [2, 1]}]
    want = %{delete: {2, 1}, insert: "日", draft: "にほ", marks: [{0, 3, :line}, {3, 6, :strong}], caret: {3, 6}}
    for a <- parts, b <- parts -- [a], c <- parts -- [a, b] do
      assert {[^want], [], state} = wl(start, [a, b, c, {"done", [1]}])
      # The text follows, for the next change.
      assert state.opts.text == {"a日", "", ""}
      # The next one has other values only where something came, so the open draft ends.
      assert {[%{delete: {3, 0}, insert: "", draft: "", marks: [], caret: {0, 0}}], [], _} = wl(state, [{"delete_surrounding_text", [3, 0]}, {"done", [1]}])
      assert {[%{delete: {0, 0}, insert: "x", draft: ""}], [], _} = wl(state, [{"commit_string", ["x"]}, {"done", [1]}])
    end
    # The last one of each kind counts, and nothing counts before `done`.
    assert {[], [], state} = wl(start, [{"preedit_string", ["x", 0, 0]}, {"preedit_string", ["yz", 2, 2]}])
    assert {[change], [], state} = wl(state, [{"done", [1]}])
    assert change == plain(%{draft: "yz", marks: [{0, 2, :line}], caret: {2, 2}})
    # The same draft again is no event. A hidden caret and a caret from right to left.
    assert {[], [], _} = wl(state, [{"preedit_string", ["yz", 2, 2]}, {"done", [1]}])
    assert {[%{caret: nil, marks: [{0, 2, :line}]}, %{caret: {0, 2}, marks: [{0, 2, :line}]}], [], state} = wl(state, [{"preedit_string", ["yz", -1, -1]}, {"done", [1]}, {"preedit_string", ["yz", 2, 0]}, {"done", [1]}])
    # No text (nil) ends the draft, and so does the end of the focus and of the typing, one time each.
    nothing = Typing.nothing()
    assert {[^nothing], [], _} = wl(state, [{"preedit_string", [nil, 0, 0]}, {"commit_string", [nil]}, {"done", [1]}, {"done", [1]}])
    assert {[^nothing], [], _} = wl(state, [{"leave", [1]}, {"done", [1]}])
    assert {[{:typing, ^nothing}], [{"disable", []}, @commit], off} = Wayland.set(state, nil)
    # What comes after the end is for nobody.
    assert {[], [], _} = wl(off, [{"commit_string", ["x"]}, {"done", [1]}])
    # The parts from before the focus do not stay.
    assert {[], _, _} = wl(start, [{"commit_string", ["x"]}, {"leave", [1]}, {"enter", [1]}, {"done", [2]}])
  end

  test "a window that does not have the input method changes nothing for the one that has it" do
    {_, state} = field(before: "a")
    {[], [], state} = wl(state, [{"commit_string", ["x"]}])
    # The second window with its own options, as `Vole.Typing` puts it together.
    for opts <- [nil, [before: "b"]] do
      assert {[], [], other} = Wayland.set(%{state | window: 2, opts: nil}, Typing.check(opts))
      assert Map.drop(other, Wayland.own() ++ [:window]) == Map.drop(state, Wayland.own() ++ [:window])
    end
  end

  test "each window has a part of the state, and it goes when the window closes" do
    st = %{windows: %{main: %{hwnd: 5}, b: %{hwnd: 6}}, route: %{}}
    # The scale on Linux, and a key for the input method on Windows.
    message = if match?({:win32, _}, :os.type()), do: {0x100, 229, 0}, else: {0x8005, 240, 0}
    st = Enum.reduce([5, 6], st, fn hwnd, st -> {:done, _, state} = Typing.event(Tuple.insert_at(message, 0, hwnd) |> Tuple.insert_at(0, :window), st); put_in(st.route[Typing], state) end)
    assert {_, %{5 => one, 6 => _}} = st.route[Typing]
    assert {[], %{Typing => {_, each}}} = Typing.closed(:b, st)
    assert each == %{5 => one}
  end

  test "the parts of a draft in version 2, in each order" do
    {_, start} = field([], 2)
    parts = [{"preedit_string", ["にほん", 3, 3]}, {"preedit_hint", [3, 6, 2]}, {"preedit_hint", [6, 9, 5]}, {"preedit_hint", [0, 3, 4]}, {"language", ["ja"]}, {"action", [1, 1]}]
    for a <- parts, b <- parts -- [a] do
      assert {[change], [], state} = wl(start, [a, b] ++ (parts -- [a, b]) ++ [{"done", [1]}])
      assert change == plain(%{draft: "にほん", marks: [{0, 3, :line}, {3, 6, :strong}, {6, 9, :line}], caret: {3, 3}})
      # The parts are gone after `done`.
      assert {[%{marks: [{0, 1, :line}]}], [], _} = wl(state, [{"preedit_string", ["x", 0, 0]}, {"done", [1]}])
    end
    # A flood of parts, and one that is empty.
    assert {[%{marks: marks}], [], _} = wl(start, [{"preedit_string", ["ab", 0, 0]}, {"preedit_hint", [1, 1, 2]} | List.duplicate({"preedit_hint", [0, 1, 1]}, 5000)] ++ [{"done", [1]}])
    assert length(marks) == 100
  end

  test "a wrong serial" do
    {_, state} = field(before: "a", caret: {1, 1, 1, 1})
    set = fn state, opts -> Wayland.set(state, Typing.check(opts)) end
    # The change counts, but the compositor hears nothing until it knows the last state.
    assert {[%{insert: "b"}], [], state} = wl(state, [{"commit_string", ["b"]}, {"done", [0]}])
    assert {[], [], state} = set.(state, before: "ab", caret: {2, 1, 1, 1})
    assert {[%{insert: "c"}], [], state} = wl(state, [{"commit_string", ["c"]}, {"done", [4_000_000_000]}])
    assert {[], [], state} = set.(state, before: "abc", caret: {3, 1, 1, 1})
    assert {[], [{"set_surrounding_text", ["abc", 3, 3]}, {"set_cursor_rectangle", [3, 1, 1, 1]}, @commit], state} = wl(state, [{"done", [1]}])
    # Only one time, and the next state goes out at once.
    assert {[], [], state} = wl(state, [{"done", [2]}])
    assert {[], [_, {"set_text_change_cause", [1]}, _, @commit], state} = set.(state, before: "ab", caret: {2, 1, 1, 1})
    # The end and another kind of field do not wait.
    {[], [], state} = wl(state, [{"done", [0]}])
    assert {[], [{"enable", []}, {"set_content_type", [0xC0, 8]}, @commit], _} = set.(state, kind: :password)
    assert {[], [{"disable", []}, @commit], _} = set.(state, nil)
  end

  test "late text for the old field" do
    {_, old} = field(before: "a")
    set = fn state, opts -> Wayland.set(state, Typing.check(opts)) end
    late = [{"preedit_string", ["x", 1, 1]}, {"commit_string", ["old"]}, {"done", [1]}]
    {[], _, off} = set.(old, nil)
    for {{[], _, new}, serial} <- [{set.(off, before: "b"), 3}, {set.(old, kind: :password), 2}] do
      assert {[], [], state} = wl(new, late)
      assert state.late
      assert {[%{insert: "new", draft: ""}], [], _} = wl(state, [{"commit_string", ["new"]}, {"done", [serial]}])
    end
    # The same field that only says more keeps its text.
    {[], [{"enable", []} | _], same} = set.(old, before: "a", caret: {1, 1, 1, 1})
    assert {[%{insert: "old"}], [], _} = wl(same, late)
    # A compositor that counts in another way loses the text of one second, and not all.
    {[], _, new} = set.(off, before: "b")
    Process.sleep(1000)
    assert {[%{insert: "old"}], [], _} = wl(new, late)
  end

  test "wrong text and wrong places from Wayland" do
    {_, state} = field([before: "aé", after: "éb"], 2)
    # An open draft ends, and nothing else happens.
    {[_], [], state} = wl(state, [{"preedit_string", ["x", 1, 1]}, {"done", [1]}])
    nothing = Typing.nothing()
    for bad <- [
      [{"delete_surrounding_text", [1, 0]}], [{"delete_surrounding_text", [0, 1]}], [{"delete_surrounding_text", [4, 0]}], [{"delete_surrounding_text", [0xFFFFFFFF, 0xFFFFFFFF]}],
      [{"preedit_string", ["é", 1, 2]}], [{"preedit_string", ["é", 0, 1]}], [{"preedit_string", ["é", 0, 3]}], [{"preedit_string", ["é", -1, 0]}], [{"preedit_string", ["é", 0, -5]}], [{"preedit_string", ["é", 0x7FFFFFFF, -0x80000000]}],
      [{"preedit_string", [<<0xC3>>, 0, 0]}], [{"commit_string", [<<"a", 0xED, 0xA0, 0x80>>]}], [{"preedit_string", ["é", 0, 0]}, {"preedit_hint", [0, 1, 2]}], [{"preedit_string", ["é", 0, 0]}, {"preedit_hint", [2, 0xFFFFFFFF, 2]}]] do
      assert {[^nothing], [], after_bad} = wl(state, [{"commit_string", ["lost"]}] ++ bad ++ [{"done", [1]}])
      assert after_bad.opts.text == {"aé", "éb", ""}
      assert {[%{insert: "ok", delete: {2, 2}}], [], _} = wl(after_bad, [{"commit_string", ["ok"]}, {"delete_surrounding_text", [2, 2]}, {"done", [1]}])
    end
    # The text of a program that says none, and that of a password, stays whole.
    for opts <- [[], [kind: :password, before: "abc"]], {_, state} = field(opts), do: assert({[], [], _} = wl(state, [{"delete_surrounding_text", [1, 0]}, {"done", [1]}]))
    # Much text does not collect.
    {_, _, state} = wl(state, List.duplicate({"commit_string", [String.duplicate("é", 1000)]}, 1) ++ [{"done", [1]}])
    state = Enum.reduce(1..100, state, fn _, state -> elem(wl(state, [{"commit_string", [String.duplicate("é", 1000)]}, {"done", [1]}]), 2) end)
    assert byte_size(elem(state.opts.text, 0)) == 1900 and :binary.referenced_byte_size(elem(state.opts.text, 0)) == 1900
    # An event of an object that is gone.
    assert {[], [], ^state} = Wayland.event(state, {:wayland, 8, "zwp_text_input_v3", "done", [1]}, 1)
    assert Wayland.event(state, {:wayland, 8, "wl_registry", "global", [1, "wl_output", 2]}, 1) == :pass
    assert Wayland.event(state, {:window, 1, 0x0005, 0, 0}, 1) == :pass
  end

  # The bytes of `ImmGetCompositionStringW` for text, draft, attributes and clauses, then the cursor. They are not a recording of a real input method. They are made by hand from the documents of
  # Microsoft: https://learn.microsoft.com/en-us/windows/win32/intl/composition-string and the page of the function. The texts are UTF-16, with one attribute (8 bits) for each unit,
  # and the clauses are 32 bits each: the start of each one, and then the length of the draft.
  defp bytes(hex), do: hex |> String.replace(" ", "") |> Base.decode16!()
  defp ime(flags, text, draft, attributes, clauses, cursor), do: {:window, 1, 0x010F, flags, 0, {bytes(text), bytes(draft), bytes(attributes), bytes(clauses), cursor}}
  @start {:window, 1, 0x010D, 0, 0}
  @stop {:window, 1, 0x010E, 0, 0}

  test "Japanese, Chinese and Korean on Windows" do
    {[], [], state} = {[], [], Windows.new()}
    # Japanese: the letters, a choice in the second part of two, and the text.
    assert {[one, two, three], [], state} = all(Windows, state, [@start,
      ime(0x1BF, "", "6B30 7B30 4EFF", "000000", "00000000 03000000", 3),
      ime(0x1BF, "", "CA4E E565 6F30 E896", "02020201", "00000000 03000000 04000000", 3),
      ime(0x1E00, "CA4E E565 6F30 E896", "", "", "", -1), @stop])
    assert one == plain(%{draft: "にほｎ", marks: [{0, 9, :line}], caret: {9, 9}})
    assert two == plain(%{draft: "今日は雨", marks: [{0, 9, :line}, {9, 12, :strong}], caret: {9, 9}})
    assert three == plain(%{insert: "今日は雨"})
    # Chinese: Pinyin with no table of clauses. The text has a character of two units.
    assert {[one, two], [], state} = all(Windows, state, [@start, ime(0x1B8, "", "6E00 6900 2700 6800 6100 6F00", "000000000000", "", 6), ime(0x800, "604F 7D59 42D8 B7DF", "", "", "", -1), @stop])
    assert one == plain(%{draft: "ni'hao", marks: [{0, 6, :line}], caret: {6, 6}})
    assert two == plain(%{insert: "你好𠮷"})
    # Korean: the end of one character and the start of the next one in the same message.
    assert {changes, [], _} = all(Windows, state, [@start, ime(0x1B8, "", "58D5", "00", "00000000 01000000", 0), ime(0x1B8, "", "5CD5", "00", "00000000 01000000", 0),
      ime(0x9B8, "5CD5", "F8AD", "00", "00000000 01000000", 0), ime(0x800, "F8AD", "", "", "", -1), @stop])
    assert Enum.map(changes, &{&1.insert, &1.draft, &1.caret}) == [{"", "하", {0, 0}}, {"", "한", {0, 0}}, {"한", "그", {0, 0}}, {"그", "", {0, 0}}]
  end

  test "wrong bytes on Windows" do
    nothing = Typing.nothing()
    {[_], [], state} = all(Windows, Windows.new(), [@start, ime(0x1B8, "", "6B30", "00", "", 1)])
    # The person stops, or Windows takes the draft away. A message with no draft in it changes nothing.
    assert {[^nothing], [], _} = all(Windows, state, [@stop, @stop])
    assert {[^nothing], [], _} = all(Windows, state, [ime(0, "", "", "", "", -1)])
    assert {[], [], ^state} = all(Windows, state, [ime(0x4000, "", "", "", "", -1), ime(1, "", "", "", "", -1)])
    # Half of a pair, alone and at the end, and half of a unit.
    assert {[%{insert: "\uFFFDa\uFFFD\uFFFD"}], [], _} = all(Windows, state, [ime(0x800, "42D8 6100 B7DF 61", "", "", "", -1)])
    assert {[%{draft: "a\uFFFD", caret: {4, 4}}], [], _} = all(Windows, state, [ime(0x1B8, "", "6100 42D8", "0000", "", 2)])
    # A caret behind the end, and one in the middle of a pair. A clause that cuts a pair.
    for message <- [ime(0x1B8, "", "6100", "00", "", 2), ime(0x1B8, "", "6100", "00", "", 0x7FFFFFFF), ime(0x1B8, "", "42D8 B7DF", "0000", "", 1), ime(0x1B8, "", "42D8 B7DF", "0101", "00000000 01000000 02000000", 0)], do:
      assert({[^nothing], [], _} = all(Windows, state, [message]))
    # Tables with a wrong length or wrong places are no tables.
    for {attributes, clauses} <- [{"", "00000000 02000000 01000000 03000000"}, {"", "000000"}, {"", "FFFFFFFF"}, {"", "01000000 03000000"}, {"", "00000000 FFFFFFFF"}, {"00", ""}, {"00000000000000", "00000000 03000000 00"}], do:
      assert({[%{draft: "abc", marks: [{0, 3, :line}]}], [], _} = all(Windows, state, [ime(0x1B8, "", "6100 6200 6300", attributes, clauses, 3)]))
    # A part of 200 MB is not even read.
    huge = :binary.copy("a\0", 100_000_000)
    for i <- 0..3 do
      {:window, 1, 0x010F, _, 0, parts} = ime(0x9B8, "", "", "", "", -1)
      {time, result} = :timer.tc(fn -> all(Windows, state, [{:window, 1, 0x010F, 0x9B8, 0, put_elem(parts, i, huge)}]) end)
      assert {[^nothing], [], _} = result
      assert time < 100_000
    end
  end

  test "the requests and the keys on Windows" do
    set = fn state, opts -> Windows.set(state, Typing.check(opts)) end
    assert {[], [{1, 0}, {4, 0x0014_0002_0032_0028}], state} = set.(Windows.new(), caret: {40, 50, 2, 20}, before: "a")
    assert {[], [], state} = set.(state, caret: {40, 50, 2, 20}, before: "ab")
    assert {[], [{4, l}], state} = set.(state, caret: {-1, -2, 2, 0xFFFF})
    assert <<l::64>> == <<0xFFFF::16, 2::16, -2::16, -1::16>>
    # Nobody sees the draft of a password.
    assert {[], [{0, 0}], state} = set.(state, kind: :password)
    assert {[], [], state} = set.(state, nil)
    assert {[], [{1, 0}], state} = set.(state, [])
    # Before the first call, Windows has the input method on. So nil is a request too.
    assert {[], [{0, 0}], _} = set.(Windows.new(), nil)
    key = fn state, m, w, scan -> Windows.event(state, {:window, 1, m, w, Bitwise.bsl(scan, 16)}, 1) end
    # The input method takes A (0x1E), and Space goes to the program.
    {[], [], state} = key.(state, 0x100, 229, 0x1E)
    assert key.(state, 0x100, 0x20, 0x39) == :pass
    assert key.(state, 0x101, 0x20, 0x39) == :pass
    assert {[], [], up} = key.(state, 0x101, 0x41, 0x1E)
    assert key.(up, 0x101, 0x41, 0x1E) == :pass
    # A key that went up somewhere else.
    assert {[{:key, :down, "A"}, {:key_at, :down, "A"}], [], up} = key.(state, 0x100, 0x41, 0x1E)
    assert key.(up, 0x101, 0x41, 0x1E) == :pass
    assert Windows.event(state, {:window, 2, 0x010E, 0, 0}, 1) == :pass
  end
end
