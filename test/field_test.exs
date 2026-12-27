# The text field with no window: random events against a string and a caret, the tree of its text, the keys, the mouse, the input method, the undo and several fields.
Code.require_file("support/setup.ex", __DIR__)
Code.ensure_loaded?(Vole.Test.Fonts) || Code.require_file("support/fonts.ex", __DIR__)
Code.require_file("support/look.ex", __DIR__)
Code.require_file("support/compositor.ex", __DIR__)

defmodule Vole.FieldTest do
  use ExUnit.Case, async: true
  alias Vole.Field
  alias Vole.Field.Text, as: Tree

  @file_name Path.join(__DIR__, "fonts/DejaVuSans.ttf")
  @box {10, 20, 412, 212}
  @nothing %{delete: {0, 0}, insert: "", draft: "", marks: [], caret: {0, 0}}

  setup_all do
    %{font: Vole.Text.font!(@file_name)}
  end

  defp new(font, opts), do: Field.new(Keyword.merge([font: font, focus: true, id: :f], opts))
  # Many events, each 100 ms after the one before. A pair of modifiers and a key is all of its events.
  defp play(f, events, box \\ @box) do
    {f, todo, _} = Enum.reduce(List.wrap(events), {f, [], 0}, fn event, state ->
      Enum.reduce(press(event), state, fn event, {f, todo, now} -> ({f, more} = Field.event(f, event, box, now); {f, todo ++ steady(more), now + 100}) end)
    end)
    {f, todo}
  end
  # Without the times for the blink of the caret, which have a test of their own.
  defp steady(todo), do: Enum.reject(todo, &match?({:wait, _, {:field, _, :blink}}, &1))
  defp press({mods, key}) when is_list(mods), do: for(m <- mods, do: {:key, :down, m}) ++ press(key) ++ for(m <- mods, do: {:key, :up, m})
  defp press(key) when is_atom(key) and key != :new_card, do: [{:key, :down, key}, {:key, :up, key}]
  defp press(<<c, _::binary>> = key) when c in ?A..?Z, do: [{:key, :down, key}, {:key, :up, key}]
  defp press(text) when is_binary(text), do: for(c <- String.codepoints(text), do: {:char, c})
  defp press(event), do: [event]
  defp after_(f, events), do: f |> play(events) |> elem(0)
  defp state(f), do: {Field.text(f), Field.selection(f)}
  defp at(f, byte), do: Field.select(f, {byte, byte})
  defp borders(text), do: Enum.scan([0 | String.graphemes(text)], &(byte_size(&1) + &2))
  # The caret in the window, as the input method hears it.
  defp caret(f), do: f.told[:caret]

  # ---- Random events against a slow field

  # The slow field: a text, the two ends of the selection, the texts of before, and what the last step was.
  defmodule Slow do
    def new(text), do: %{text: text, a: 0, c: 0, done: [], again: [], open: nil, draft: nil}
    defp borders(text), do: Enum.scan([0 | String.graphemes(text)], &(byte_size(&1) + &2))
    # A joiner has a key of its own, so it goes alone. The random steps can leave one behind the half of an emoji.
    def before(m), do: if(String.ends_with?(binary_part(m.text, 0, m.c), "\u200D"), do: m.c - 3, else: m.text |> borders() |> Enum.filter(&(&1 < m.c)) |> List.last(0))
    def later(m), do: m.text |> borders() |> Enum.find(m.c, &(&1 > m.c))
    def snap(m, at), do: m.text |> borders() |> Enum.filter(&(&1 <= at)) |> List.last()
    def move(m, to, shift), do: %{m | c: to, a: if(shift, do: m.a, else: to), open: nil}
    def range(m), do: {min(m.a, m.c), max(m.a, m.c)}

    def change(m, from, to, new, kind, now) do
      if binary_part(m.text, from, to - from) == new do
        if new == "", do: m, else: %{m | c: from + byte_size(new), a: from + byte_size(new)}
      else
        joined = case {kind, m.open} do
          {:draft, {:draft, _, {start, stop}}} -> from <= stop and to >= start
          {:letters, {:letters, time, at}} -> now - time <= 1000 and from == to and from == at
          {:back, {:back, time, at}} -> now - time <= 1000 and to == at
          {:delete, {:delete, time, at}} -> now - time <= 1000 and from == at
          _ -> false
        end
        text = binary_part(m.text, 0, from) <> new <> binary_part(m.text, to, byte_size(m.text) - to)
        stop = from + byte_size(new)
        caret = if(stop > 0 and stop < byte_size(text) and binary_part(text, stop - 1, 2) == "\r\n", do: stop + 1, else: stop)
        %{m | text: text, a: caret, c: caret, done: if(joined, do: m.done, else: [{m.text, m.a, m.c} | m.done]), again: [], open: {kind, now, if(kind == :draft, do: part(joined && m.open, from, to, stop), else: stop)}}
      end
    end

    # The bytes that the input method has written up to now.
    defp part({_, _, {start, last}}, from, to, stop), do: {min(start, from), max(last, to) - to + stop}
    defp part(false, from, _, stop), do: {from, stop}

    def finish(%{draft: nil} = m, _), do: m
    def finish(m, now) do
      {from, to} = range(m)
      %{change(m, from, to, m.draft, :draft, now) | draft: nil, open: nil}
    end
    def undo(%{done: []} = m), do: m
    def undo(%{done: [{text, a, c} | done]} = m), do: %{m | text: text, a: a, c: c, done: done, again: [{m.text, a, c} | m.again], open: nil}
  end

  @letters ["a", "b", "o", " ", " ", "é", "e", "\u0301", "👩‍💻", "🇩🇪", "ß", "x", ".", "7"]
  @pastes ["one\ntwo\nthree", "\n", "a\r\nb", "\r", "end\n\n", "e\u0301\u0316", "", "a\u0000b\u007Fc\td", String.duplicate("a line of text\n", 12)]

  defp any(n), do: :rand.uniform(n) - 1

  # {events, the same in the slow field}
  defp chance(f, m, now) do
    size = byte_size(m.text)
    {from, to} = Slow.range(m)
    shift = any(4) == 0
    mods = if shift, do: [:shift], else: []
    case any(if(size > 5000, do: 34, else: 30)) do
      n when n < 9 ->
        c = Enum.random(@letters)
        # A sequence comes as one text. With a draft open it goes in at the caret too.
        {[{:char, c}], &Slow.change(&1, from, to, c, :letters, now)}
      n when n < 11 -> {press({mods, :left}), fn m -> m = Slow.finish(m, now); {a, b} = Slow.range(m); Slow.move(m, if(a != b and not shift, do: a, else: Slow.before(m)), shift) end}
      n when n < 13 -> {press({mods, :right}), fn m -> m = Slow.finish(m, now); {a, b} = Slow.range(m); Slow.move(m, if(a != b and not shift, do: b, else: Slow.later(m)), shift) end}
      13 -> {press({mods, :home}), fn m -> m = Slow.finish(m, now); Slow.move(m, line_start(m.text, m.c), shift) end}
      14 -> {press({mods, :end}), fn m -> m = Slow.finish(m, now); Slow.move(m, line_stop(m.text, m.c), shift) end}
      n when n < 18 -> {press(:backspace), fn m -> m = Slow.finish(m, now); {a, b} = Slow.range(m); if(a != b, do: Slow.change(m, a, b, "", :other, now), else: Slow.change(m, Slow.before(m), m.c, "", :back, now)) end}
      n when n < 20 -> {press(:delete), fn m -> m = Slow.finish(m, now); {a, b} = Slow.range(m); if(a != b, do: Slow.change(m, a, b, "", :other, now), else: Slow.change(m, m.c, Slow.later(m), "", :delete, now)) end}
      20 -> {press(:enter), fn m -> m = Slow.finish(m, now); {a, b} = Slow.range(m); Slow.change(m, a, b, f.eol, :other, now) end}
      21 ->
        text = Enum.random(@pastes)
        clean = text |> String.replace("\r\n", "\n") |> String.replace("\r", "\n") |> String.replace("\n", f.eol) |> String.replace(["\u0000", "\u007F"], "")
        {[{:clipboard, :f, {:ok, text}}], fn m -> if clean == "" and (text != "" or from == to), do: m, else: Slow.change(m, from, to, clean, :other, now) end}
      n when n < 24 ->
        {a, b} = {any(size + 3), any(size + 3)}
        {[{:access, :select, :f, {a, b}}], fn m -> m = Slow.finish(m, now); %{m | a: Slow.snap(m, a), c: Slow.snap(m, b), open: nil} end}
      n when n < 26 -> {press({[:ctrl], "Z"}), fn m -> m |> Slow.finish(now) |> Slow.undo() end}
      n when n < 29 ->
        draft = Enum.random(["", "に", "にほ", "e\u0301"])
        insert = Enum.random(["", "", "日本", "가"])
        back = if from == to and any(3) == 0, do: from - Enum.max([0 | Enum.filter(borders(m.text), &(&1 < from))]), else: 0
        {[{:typing, %{@nothing | insert: insert, draft: draft, delete: {back, 0}, caret: {byte_size(draft), byte_size(draft)}}}], fn m ->
          m = if m.draft == nil and draft != "", do: %{m | open: nil}, else: m
          plain = m.draft == nil and draft == "" and insert == "" and back == 0
          m = if plain, do: m, else: Slow.change(m, from - back, to, insert, if(m.draft == nil and draft == "", do: :letters, else: :draft), now)
          if draft != "", do: %{m | draft: draft}, else: if(m.draft != nil, do: %{m | draft: nil, open: nil}, else: m)
        end}
      29 -> {[Enum.random([{:wheel, :up_down, any(9) - 4}, {:mouse, :move, any(500), any(300)}, {:focus, false}, :new_card, {:key, :up, "A"}, {:key, :down, "Q"}, {:theme, :dark}])], & &1}
      _ -> {press({[:ctrl], "X"}), &if(from != to, do: Slow.change(&1, from, to, "", :other, now), else: &1)}
    end
  end
  defp line_start(text, at), do: text |> binary_part(0, at) |> :binary.matches("\n") |> List.last({-1, 1}) |> elem(0) |> Kernel.+(1)
  defp line_stop(text, at) do
    case :binary.match(text, ["\r\n", "\n"], scope: {at, byte_size(text) - at}) do
      {stop, _} -> stop
      :nomatch -> byte_size(text)
    end
  end

  test "20,000 random events against a slow field, the undo back to the start and the redo to the end", %{font: font} do
    for {eol, count} <- [{"\n", 10_000}, {"\r\n", 10_000}] do
      start = Enum.map_join(1..300, &"line #{&1}#{eol}")
      {f, m, _} = Enum.reduce(1..count, {new(font, text: start, lines: true, wrap: false), Slow.new(start), 0}, fn n, {f, m, now} ->
        now = now + Enum.random([30, 80, 80, 80, 1500])
        {events, slow} = chance(f, m, now)
        old = {state(f), m.draft}
        f = Enum.reduce(events, f, fn event, f -> f |> Field.event(event, @box, now) |> elem(0) end)
        m = slow.(m)
        # The draft of the slow field shows at the caret only.
        if state(f) != {m.text, {m.a, m.c}} or (f.draft && f.draft.draft) != m.draft do
          flunk("event #{n} #{inspect(events)} on #{inspect(old, printable_limit: :infinity)} gave\n#{inspect(state(f), printable_limit: :infinity)}\nand not\n#{inspect({m.text, {m.a, m.c}}, printable_limit: :infinity)}")
        end
        if rem(n, 50) == 0, do: assert(Tree.wrong(f.doc) == nil)
        {f, m, now}
      end)
      f = after_(f, [:left])
      stop = Field.text(f)
      # 1,000 steps stay, so the start is the text before the oldest one of them.
      steps = f.undo.n
      f = Enum.reduce(1..steps, f, fn _, f -> after_(f, {[:ctrl], "Z"}) end)
      m = Slow.finish(m, 0)
      assert Field.text(f) == m.done |> Enum.at(steps - 1) |> elem(0)
      assert f.undo.n == 0
      f = Enum.reduce(1..steps, f, fn _, f -> after_(f, {[:ctrl, :shift], "Z"}) end)
      assert Field.text(f) == stop
    end
  end

  test "the undo goes back to the start of a text, and the redo to its end", %{font: font} do
    start = "one two\nthree"
    f = new(font, text: start, lines: true)
    changed = after_(f, [{:char, "V"}, "ole ", :enter, {[:ctrl], :end}, :backspace, :backspace, {[:ctrl], :backspace}, {[:ctrl], "A"}, {:char, "x"}])
    assert Field.text(changed) == "x"
    back = Enum.reduce(1..20, changed, fn _, f -> after_(f, {[:ctrl], "Z"}) end)
    assert Field.text(back) == start
    assert back |> after_(List.duplicate({[:ctrl], "Y"}, 20)) |> Field.text() == "x"
  end

  # ---- The calls of an editor against the same slow field

  @editor [{"\n", [wrap: true], 1}, {"\r\n", [wrap: false, pad: 40], 2}, {"\n", [wrap: true, pad: 0, direction: :rtl], 2}]

  # Marks that say a lot: letters of each line, one that depends on the number, and one that goes over the end.
  defp marks(text, number) do
    [{0, byte_size(text), color: "c#{rem(number, 10)}"}, {20, byte_size(text), size: 9}, {max(byte_size(text) - 1, 0), byte_size(text) + 9, line: :under}] ++ for([{at, n}] <- Regex.scan(~r/"[^"]*"|[aé]/u, text, return: :index), do: {at, at + n, back: "q"})
  end
  # The same marks for a part of the line, cut by hand.
  defp marks(text, number, from, to) do
    for {a, b, look} <- marks(text, number), a = floor_(text, a), b = floor_(text, b), a < b and a < to and b > from, do: {max(a, from) - from, min(b, to) - from, look}
  end
  defp floor_(text, at), do: if(at >= byte_size(text), do: byte_size(text), else: Enum.find(at..0//-1, &(:binary.at(text, &1) not in 0x80..0xBF)))

  # {number, start, text with no line end} of each line, the slow way.
  defp all_lines(text) do
    {lines, at, n} = for {at, size} <- :binary.matches(text, Tree.ends()), reduce: {[], 0, 1}, do: ({out, from, n} -> {[{n, from, binary_part(text, from, at - from)} | out], at + size, n + 1})
    Enum.reverse([{n, at, binary_part(text, at, byte_size(text) - at)} | lines])
  end

  # What shows is right: each layout has the marks of its line, the rows fill the box with no gap, and lines/2 says the same places.
  defp right!(f, {_, y, _, h} = box, arity) do
    f = if f.box == box, do: f, else: Field.settle(f, box)
    lines = all_lines(Field.text(f))
    caret = elem(f.caret, 0)
    shown = for {_, y, layout, byte} <- f.view do
      {number, start, line} = Enum.find(Enum.reverse(lines), fn {_, start, _} -> start <= byte end)
      {n, ^byte, piece} = Tree.find(f.doc, byte, :after)
      plain = byte_size(piece) - Tree.line_end(piece)
      draft = if f.draft && caret in start..(start + byte_size(line)), do: f.draft.draft, else: ""
      whole = binary_part(line, 0, min(caret - start, byte_size(line)) |> max(0)) |> then(&if(draft == "", do: line, else: &1 <> draft <> binary_part(line, byte_size(&1), byte_size(line) - byte_size(&1))))
      from = byte - start + if(draft != "" and (caret < byte or (caret == byte and byte_size(layout.text) == plain)), do: byte_size(draft), else: 0)
      assert layout.text == binary_part(whole, from, byte_size(layout.text))
      spans = if arity, do: marks(whole, if(arity == 2, do: number, else: 0), from, from + byte_size(layout.text)), else: []
      wanted = Vole.Text.layout(layout.text, font: f.font, size: f.size, line: f.line, direction: f.direction, width: if(f.wrap, do: f.width), spans: spans)
      assert {number, %{layout | ref: nil}} == {number, %{wanted | ref: nil}}
      %{number: number, byte: start, y: y, high: elem(Vole.Text.size(layout), 1), first: byte == start, last: n + 1 == Tree.lines(f.doc) or Tree.line_end(piece) > 0, base: y + (layout |> Vole.Text.rows() |> hd() |> elem(4))}
    end
    for [a, b] <- Enum.chunk_every(shown, 2, 1, :discard), do: assert(a.y + a.high == b.y)
    {top, bottom} = {hd(shown), List.last(shown)}
    assert top.y <= y or (top.byte == 0 and top.first)
    assert bottom.y + bottom.high >= y + h or (bottom.last and bottom.number == length(lines))
    said = Field.lines(f, box)
    parts = Enum.chunk_by(shown, & &1.number)
    assert Enum.map(said, &{&1.number, &1.byte}) == Enum.map(parts, &{hd(&1).number, hd(&1).byte})
    for {line, parts} <- Enum.zip(said, parts), hd(parts).first do
      assert {line.y, line.baseline} == {hd(parts).y, hd(parts).base}
      if List.last(parts).last, do: assert(line.height == Enum.sum_by(parts, & &1.high))
    end
    # The end of a line is the start of the next one, also when its first pieces are above the box.
    for [a, b] <- Enum.chunk_every(said, 2, 1, :discard), do: assert_in_delta(a.y + a.height, b.y, 0.001)
    # The picture has the same places, and its clip is all of the box.
    [{:group, [clip: {:rect, _, ^y, _, ^h}], items}] = for {:group, _, _} = one <- Field.items(f, box), do: one
    assert for({:layout, _, y, layout, _, _} <- items, do: {y, layout}) == for({_, y, layout, _} <- f.view, layout.text != "", do: {y, layout})
  end

  defp menu(name, f), do: apply(Field, name, [f])
  @menu [undo: "Z", redo: "Y", cut: "X", copy: "C", paste: "V"]

  # Where two texts differ first, with what is there.
  defp near(a, b) do
    at = :binary.longest_common_prefix([a, b])
    inspect({at, binary_part(a, at, min(byte_size(a) - at, 40)), binary_part(b, at, min(byte_size(b) - at, 40))})
  end
  # What the program hears of a change: {field, todo} of one event.
  defp heard({f, todo}), do: if({:changed, :f} in todo, do: Field.changes(f), else: [])
  defp give(f, events, now), do: Enum.reduce(events, {f, []}, fn event, {f, said} -> with({f, _} = new <- Field.event(f, event, @box, now), do: {f, said ++ heard(new)}) end)
  # {the new field, what the program heard, the new slow field}
  defp more(f, m, now) do
    size = byte_size(m.text)
    {from, to} = Slow.range(m)
    case any(24) do
      n when n < 6 ->
        name = Enum.random([:undo, :undo, :redo, :cut, :copy, :paste])
        {g, todo} = menu(name, f)
        # The key does the same.
        {key, said} = play(f, {[:ctrl], @menu[name]})
        assert state(g) == state(key)
        # What waits from before comes with the first event, which is that of Ctrl here.
        if f.todo == [] do
          assert Field.changes(g) == Field.changes(key)
          assert Enum.reject(steady(todo), &match?({:typing, _}, &1)) == Enum.reject(said, &match?({:typing, _}, &1))
        end
        does = Enum.any?(todo, &match?({what, _} when what in [:copy, :paste], &1)) or {state(g), g.draft} != {state(f), f.draft}
        # With a draft, Ctrl+Y only ends it.
        assert Field.can?(f, name) == (does and not (name == :redo and f.draft != nil))
        m = if name in [:undo, :redo, :paste] or from != to, do: Slow.finish(m, now), else: m
        m = case name do
          :undo -> Slow.undo(m)
          :redo when m.again != [] ->
            [{text, a, c} | again] = m.again
            # The slow field does not know where the change was, so the caret of the other one counts.
            assert {^text, {at, at}} = state(g)
            %{m | text: text, a: at, c: at, again: again, done: [{m.text, a, c} | m.done], open: nil}
          :cut when from != to -> assert({:copy, binary_part(m.text, from, to - from)} in todo); Slow.change(m, from, to, "", :other, now)
          _ -> m
        end
        # The clipboard is gone, empty, or has a text.
        if name == :paste do
          text = Enum.random([nil, "", "שלום (abc)\nعالم", "\"one two\" "])
          {h, more} = Field.event(g, {:clipboard, :f, if(text, do: {:ok, text}, else: {:error, :no_clipboard})}, @box, now)
          {a, b} = Slow.range(m)
          {h, heard({g, todo}) ++ heard({h, more}), if(text in [nil, ""] , do: if(text == "" and a != b, do: Slow.change(m, a, b, "", :other, now), else: m), else: Slow.change(m, a, b, String.replace(text, "\n", f.eol), :other, now))}
        else
          {g, heard({g, todo}), m}
        end
      n when n < 9 ->
        text = Enum.random(["", "é\u0301", "a \"b\nc\" d", "ש", String.duplicate("long \"line é\" ", 400)])
        clean = String.replace(text, "\n", f.eol)
        f = Field.insert(f, text)
        {f, Field.changes(f), if(clean == "" and from == to, do: m, else: Slow.change(m, from, to, clean, :other, now))}
      n when n < 12 ->
        edge = fn at -> Enum.find(at..0//-1, &(&1 == size or :binary.at(m.text, &1) not in 0x80..0xBF)) end
        [a, b] = Enum.sort([edge.(any(size + 1)), edge.(any(size + 1))])
        b = if any(3) == 0, do: b, else: edge.(min(a + any(6), size)) |> max(a)
        text = Enum.random(["", "\r", "\n", "x\u2028y", "👩‍💻", "one \"two\nthree\" four", "עולם"])
        move = &if(&1 <= a, do: &1, else: a + byte_size(text) + max(&1 - b, 0))
        same = binary_part(m.text, a, b - a) == text
        new = %{m | text: binary_part(m.text, 0, a) <> text <> binary_part(m.text, b, size - b), open: nil}
        new = %{new | a: Slow.snap(new, move.(m.a)), c: Slow.snap(new, move.(m.c)), done: if(same, do: m.done, else: [{m.text, m.a, m.c} | m.done]), again: if(same, do: m.again, else: [])}
        f = Field.replace(f, {a, b}, text)
        {f, Field.changes(f), new}
      n when n < 14 ->
        {a, b} = {any(size + 1), any(size + 1)}
        m = Slow.finish(m, now)
        {Field.select(f, {a, b}), [], %{m | a: Slow.snap(m, a), c: Slow.snap(m, b), open: nil}}
      n when n < 17 ->
        opts = Enum.random([[size: 9 + any(20)], [wrap: any(2) == 0], [pad: any(50)], [scale: 1 + any(3)], [direction: Enum.random([:auto, :ltr, :rtl])], [size: 14, wrap: true], [spans: f.spans], [max: nil], []])
        {Field.set(f, opts), [], m}
      17 ->
        read = Field.set(f, read_only: true)
        m = Slow.finish(m, now)
        assert state(read) == {m.text, {m.a, m.c}}
        assert for({name, _} <- @menu, Field.can?(read, name), do: name) == if(m.a != m.c, do: [:copy], else: [])
        tries = [{:char, "x"}, :backspace, :enter, {:typing, %{@nothing | insert: "x", draft: "y"}}, {:clipboard, :f, {:ok, "x"}}] ++ for({name, key} <- @menu, name != :copy, do: {[:ctrl], key})
        assert read |> after_(tries) |> Field.text() == m.text
        for name <- [:undo, :redo, :cut, :paste], {_, todo} = menu(name, read), do: assert(steady(todo) -- [{:typing, nil}, {:changed, :f}] == [])
        assert read |> Field.insert("x") |> Field.text() == m.text
        {Field.set(read, read_only: false), [], m}
      n when n < 21 ->
        {f, said} = give(f, [{:mouse, :move, 100, 100}, {:wheel, :up_down, Enum.random([-3, -1, -0.3, 0.4, 2, 1])}], now)
        {f, said, m}
      _ ->
        {events, slow} = chance(f, m, now)
        # The slow field knows no rows and no text from right to left.
        if Enum.any?(events, &(match?({:key, _, key} when key in [:left, :right, :home, :end], &1))) do
          more(f, m, now)
        else
          {f, said} = give(f, events, now)
          {f, said, slow.(m)}
        end
    end
  end

  test "the calls of an editor: 2,100 random steps against the slow field, a copy of the text by changes/1, and all that shows", %{font: font} do
    start = Enum.map_join(1..30, "\n", &"line #{&1} \"é#{&1}\" and more") <> "\n\nשלום \"עולם\" abc\n" <> String.duplicate("so \"many words\" é ", 300) <> "\nend\n"
    # Until the fonts of the system are known, the same line can have two layouts.
    VoleTest.Look.wait(fn -> not Enum.any?("#{Enum.join(@letters)}שلに日가" |> Vole.Text.layout(font: font) |> Vole.Text.missing(), &(elem(&1, 2) == :indexing)) end)
    for {eol, opts, arity} <- @editor do
      start = String.replace(start, "\n", eol)
      f0 = new(font, [text: start, lines: true, spans: if(arity == 1, do: &marks(&1, 0), else: &marks/2)] ++ opts)
      Enum.reduce(1..700, {f0, Slow.new(start), 0, start}, fn n, {f, m, now, copy} ->
        now = now + Enum.random([30, 80, 1500])
        {new, said, slow} = more(f, m, now)
        size = byte_size(slow.text)
        if {state(new), new.draft && new.draft.draft} != {{slow.text, {slow.a, slow.c}}, slow.draft},
          do: flunk("step #{n} from #{inspect({Field.selection(f), m.draft, size})} #{near(Field.text(new), Field.text(f))} gave #{inspect({Field.selection(new), new.draft})} and not #{inspect({slow.a, slow.c, slow.draft})} #{near(Field.text(new), slow.text)}")
        copy = Enum.reduce(said, copy, fn {from, to, text}, copy -> binary_part(copy, 0, from) <> text <> binary_part(copy, to, byte_size(copy) - to) end)
        # What a call ended comes with the next event.
        if {:changed, :f} not in new.todo, do: assert(copy == slow.text)
        byte = any(size + 9) - 4
        {number, from, _} = slow.text |> all_lines() |> Enum.reverse() |> Enum.find(fn {_, from, _} -> from <= max(min(byte, size), 0) end)
        assert Field.line(new, byte) == {number, from}
        assert new |> Field.line(:last) |> elem(0) == length(all_lines(slow.text))
        assert Field.byte(new, number) == from
        if rem(n, 5) == 0, do: right!(new, @box, arity)
        # The text does not grow without an end.
        if size > 30_000, do: {f0, Slow.new(start), now, start}, else: {new, slow, now, copy}
      end)
    end
  end

  # ---- The calls of an editor, one by one

  @quotes ~r/"[^"]*"/
  defp quotes(line), do: for([{at, n}] <- Regex.scan(@quotes, line, return: :index), do: {at, at + n, color: "a31515"})
  # The function of `spans:` that tells the test each line it gets.
  defp asked(fun), do: if(is_function(fun, 1), do: fn line -> send(self(), {:asked, line}); fun.(line) end, else: fn line, n -> send(self(), {:asked, n, line}); fun.(line, n) end)
  defp heard(), do: (receive do {:asked, line} -> [line | heard()]; {:asked, n, line} -> [{n, line} | heard()] after 0 -> [] end)
  defp colors(f), do: for({_, _, layout, _} <- f.view, do: {layout.text, for({from, to, %{color: _}} <- layout.paints, do: binary_part(layout.text, from, to - from))})

  test "spans: asks for the lines that show, for one after a letter, and for those below when it takes the number", %{font: font} do
    text = Enum.map_join(1..1000, "\n", &"say \"#{&1}\"")
    f = new(font, text: text, lines: true, spans: asked(&quotes/1)) |> after_({:theme, :dark})
    first = heard()
    assert length(first) in 9..13 and hd(first) == "say \"1\"" and Enum.uniq(first) == first
    assert {"say \"1\"", ["\"1\""]} = hd(colors(f))
    {f, _} = play(f, ["x", {:mouse, :move, 50, 50}, {:theme, :light}, :right])
    assert heard() == ["xsay \"1\""]
    # Enter moves the others, and only their number is new.
    after_(f, :enter)
    assert heard() == ["xs", "ay \"1\""]
    n = new(font, text: text, lines: true, spans: asked(fn line, n -> if(n == 3, do: [], else: quotes(line)) end)) |> after_({:theme, :dark})
    assert [{1, "say \"1\""}, {2, _}, {3, _} | _] = heard()
    assert {_, []} = Enum.at(colors(n), 2)
    n = after_(n, [:down, :enter])
    assert [{2, ""}, {3, "say \"2\""}, {4, "say \"3\""} | _] = heard()
    assert [_, _, {"say \"2\"", []}, {_, ["\"3\""]} | _] = colors(n)
  end

  test "set/2 with other spans: asks again, a line with the same answer keeps its layout, and a draft goes on", %{font: font} do
    f = new(font, text: "say \"one\"\nsay two\n\n\"long", lines: true, spans: asked(&quotes/1)) |> after_({:theme, :dark})
    heard()
    f = after_(f, {:typing, %{@nothing | draft: "に\"", caret: {4, 4}}})
    assert heard() == ["に\"say \"one\""]
    refs = for {_, _, layout, _} <- f.view, do: layout.ref
    {g, todo} = f |> Field.set(spans: asked(fn line -> if(line == "say two", do: [{0, 3, color: "0000ff"}], else: quotes(line)) end)) |> play({:theme, :dark})
    assert heard() == ["に\"say \"one\"", "say two", "", "\"long"]
    assert todo == [] and g.draft == f.draft
    assert [true, false, true, true] = for({{_, _, layout, _}, ref} <- Enum.zip(g.view, refs), do: layout.ref == ref)
    # A field to read only takes no draft, so it is a part of the text then.
    {g, todo} = g |> Field.set(read_only: true) |> play({:theme, :dark})
    assert Field.text(g) =~ ~r/^に"say/ and g.draft == nil and {:changed, :f} in todo and {:typing, nil} in todo and Field.changes(g) == [{0, 0, "に\""}]
    # No function, no colors.
    assert g |> Field.set(spans: nil) |> after_({:theme, :dark}) |> colors() |> Enum.all?(&(elem(&1, 1) == []))
  end

  test "spans: gets a long line in one piece, none over 64 KB, and no password", %{font: font} do
    long = String.duplicate("some words, ", 200) <> "\"" <> String.duplicate("é inside ", 400) <> "\"" <> String.duplicate(" and more", 300)
    for wrap <- [true, false] do
      f = new(font, text: "a\n" <> long <> "\nb", lines: true, wrap: wrap, spans: asked(&quotes/1), size: 5) |> after_({:theme, :dark})
      assert ["a", ^long | _] = lines = heard()
      assert lines -- ["b"] == ["a", long]
      [_ | pieces] = colors(f)
      if not wrap, do: assert(length(f.view) == 5 and Enum.map_join(pieces, fn {_, parts} -> Enum.join(parts) end) == @quotes |> Regex.run(long) |> hd())
    end
    huge = String.duplicate("\"words\" ", 8193)
    f = new(font, text: "\"a\"\n" <> huge, lines: true, spans: asked(&quotes/1)) |> after_({:theme, :dark})
    assert heard() == ["\"a\""]
    assert [{_, ["\"a\""]}, {_, []} | _] = colors(f)
    # One byte less than that.
    new(font, text: binary_part(huge, 0, 65_536), lines: true, spans: asked(&quotes/1)) |> after_({:theme, :dark})
    assert [line] = heard()
    assert byte_size(line) == 65_536
    new(font, text: "\"secret\"", kind: :password, spans: asked(&quotes/1)) |> after_([{:theme, :dark}, "x"])
    assert heard() == []
  end

  test "spans: places of before are cut, and a wrong answer raises and leaves the field as it was", %{font: font} do
    f = new(font, text: "aéb", lines: true, spans: fn _ -> [{2, 90, color: "ff0000"}, {50, 60, color: "00ff00"}, {0, 2, line: :under}, {1, 1, color: "0000ff"}] end) |> after_({:theme, :dark})
    assert [{_, _, %{paints: [{0, 1, %{line: :under}}, {1, 4, %{color: "ff0000"}}]}, 0}] = f.view
    f = new(font, text: "ab", lines: true) |> after_("x")
    for wrong <- [nil, :none, [{0, 1}], [{-1, 1, []}], [{2, 1, []}], [{0, 1.0, []}], [{0, 1, [:bold]}], [{0, 1, %{color: "ff0000"}}], [{0, 1, []} | :x], [{0, 1, [{:color, "ff0000"} | :x]}]], call <- [&after_(&1, "y"), &Field.items(&1, @box), &Field.lines(&1, @box), &Field.access(&1, @box, "Text")] do
      assert_raise ArgumentError, ~r/^the function of spans: gives a list of \{from, to, options\}/, fn -> f |> Field.set(spans: fn _ -> wrong end) |> call.() end
    end
    assert_raise ArgumentError, ~r/^a span has font:, size:/, fn -> f |> Field.set(spans: fn _ -> [{0, 1, colour: "ff0000"}] end) |> after_("y") end
    # The program that catches its own error has a field that works.
    bad = f |> Field.set(spans: fn line -> if(line =~ "y", do: raise("mine"), else: []) end) |> after_({:theme, :dark})
    assert_raise RuntimeError, "mine", fn -> after_(bad, "y") end
    assert bad |> after_("z") |> state() == {"xzab", {2, 2}}
    assert bad |> Field.insert("y") |> Field.set(spans: nil) |> after_("z") |> state() == {"xyzab", {3, 3}}
  end

  test "set/2 keeps the undo, the selection and the row at the top, in a paragraph too, before the first event and two times in a row", %{font: font} do
    words = Enum.map_join(1..3000, " ", &"w#{&1}")
    for text <- ["one\n\n" <> words <> "\n" <> words, Enum.map_join(1..500, "\n", &"line #{&1} of them")] do
      f = new(font, text: text, lines: true) |> after_(["ab", {:mouse, :move, 100, 100}, {:wheel, :up_down, -17}]) |> Field.select({3, 9}) |> after_({[:shift], :right}) |> after_([{:wheel, :up_down, -17}])
      seen = first_row(f)
      for opts <- [[size: 25], [size: 7], [pad: 30], [scale: 2.0], [direction: :rtl], [font: font], [spans: &quotes/1], [read_only: true], [max: 3], [tab: :leave], []] do
        g = f |> Field.set(opts) |> after_({:theme, :dark})
        assert {opts, state(g), g.focus} == {opts, state(f), true}
        assert String.starts_with?(Field.text(g), "ab")
        # With another width a row has other words, and the row at the top has the word that was the first one.
        if hd(Keyword.keys(opts) ++ [nil]) in [:size, :pad, :scale] and seen =~ "w4", do: assert({opts, first_row(g) =~ hd(String.split(seen))} == {opts, true}), else: assert({opts, first_row(g)} == {opts, seen})
        assert g |> Field.set(read_only: false) |> after_({[:ctrl], "Z"}) |> Field.text() == text
      end
      twice = f |> Field.set(size: 25) |> Field.set(size: 16) |> after_({:theme, :dark})
      assert {twice.top, state(twice)} == {f.top, state(f)}
      # No row wraps, and back.
      off = f |> Field.set(wrap: false) |> after_({:theme, :dark})
      assert {off.wrap, state(off)} == {false, state(f)}
    end
    early = new(font, text: "a\nb", lines: true) |> Field.set(size: 30, tab: :leave) |> Field.set(wrap: false) |> after_("x")
    assert {early.size, early.wrap, early.tab, state(early)} == {30, false, :leave, {"xa\nb", {1, 1}}}
    # A field of one line stays one, and Tab comes back with the right to write.
    assert %{wrap: false, tab: :leave} = new(font, text: "a") |> Field.set(wrap: true, tab: :insert)
    read = new(font, text: "a", lines: true, read_only: true)
    assert {_, [_, {:leave, :next}]} = play(read, :tab) |> then(fn {f, todo} -> {f, [:cursor | Enum.filter(todo, &match?({:leave, _}, &1))]} end)
    assert read |> Field.set(read_only: false) |> after_(:tab) |> Field.text() == "\ta"
    for {wrong, said} <- [{[size: 0], ~r/size: is/}, {[lines: true], ~r/lines/}, {[text: "a"], ~r/text/}, {[wrap: nil], ~r/^wrap: is true or false/}, {[spans: 5], ~r/^spans: is a function/}, {[spans: fn -> [] end], ~r/^spans: is a function/}, {[kind: :email, pad: -1], ~r/^pad:/}],
      do: assert_raise(ArgumentError, said, fn -> Field.set(read, wrong) end)
  end
  # The letters of the row at the top. Those above it are in the pad.
  defp first_row(f) do
    rows = for {_, y, layout, _} <- f.view, {from, to, top, high, _, _} <- Vole.Text.rows(layout), y + top + high > 20 + f.pad, do: binary_part(layout.text, from, to - from)
    hd(rows)
  end

  test "changes/1: nothing of before after a call that changes nothing, and one time what a call has told", %{font: font} do
    f = new(font, text: "abcd", lines: true) |> after_("x")
    assert Field.changes(f) == [{0, 0, "x"}]
    for same <- [Field.insert(f, ""), Field.replace(f, {1, 2}, "a"), f |> Field.set(read_only: true) |> Field.insert("y"), f |> Field.set(max: 5) |> Field.insert("y")], do: assert(Field.changes(same) == [])
    draft = after_(f, {:typing, %{@nothing | draft: "に", caret: nil}})
    # The selection ended the draft, and insert/2 tells both. The next event has no more to say.
    g = draft |> Field.select({5, 6}) |> Field.insert("z")
    assert Field.changes(g) == [{1, 1, "に"}, {5, 6, "z"}] and Field.text(g) == "xにazcd"
    {g, todo} = play(g, {:theme, :dark})
    assert {:changed, :f} in todo and Field.changes(g) == []
    # Without the call, the event has it, before its own.
    {g, todo} = draft |> Field.select({5, 6}) |> play({:char, "z"})
    assert {:changed, :f} in todo and Field.changes(g) == [{1, 1, "に"}, {5, 6, "z"}]
  end

  test "a menu: with no focus, before the first event, and for a password", %{font: font} do
    f = new(font, text: "one two", focus: false, lines: true)
    all = [:undo, :redo, :cut, :copy, :paste]
    can = fn f -> for what <- all, Field.can?(f, what), do: what end
    assert can.(f) == [:paste]
    for name <- [:undo, :redo, :cut, :copy], do: assert({^f, []} = menu(name, f))
    f = Field.select(f, {0, 3})
    assert can.(f) == [:cut, :copy, :paste]
    assert {_, [copy: "one"]} = Field.copy(f)
    {f, [{:copy, "one"}, {:changed, :f}]} = Field.cut(f)
    assert {state(f), can.(f), Field.changes(f)} == {{" two", {0, 0}}, [:undo, :paste], [{0, 3, ""}]}
    {f, [paste: :f]} = Field.paste(f)
    {f, todo} = Field.event(f, {:clipboard, :f, {:ok, "1"}}, @box, 0)
    assert {:changed, :f} in todo and Field.text(f) == "1 two"
    {f, todo} = Field.undo(f)
    assert {:changed, :f} in todo
    {f, _} = Field.undo(f)
    assert {state(f), can.(f)} == {{"one two", {0, 3}}, [:redo, :cut, :copy, :paste]}
    assert f |> Field.redo() |> elem(0) |> state() == {" two", {0, 0}}
    refute f.focus
    secret = new(font, text: "one", kind: :password) |> Field.select(:all)
    assert can.(secret) == [:paste]
    for name <- [:cut, :copy], do: assert({^secret, []} = menu(name, secret))
    assert_raise ArgumentError, ~r/^a menu has/, fn -> Field.can?(f, "undo") end
  end

  test "line/2, byte/2 and lines/2 at the edges: an empty text, a field of one line, the end, and a wrong place", %{font: font} do
    empty = new(font, lines: true)
    assert {Field.line(empty, 0), Field.line(empty, 9), Field.line(empty, :last)} == {{1, 0}, {1, 0}, {1, 0}}
    assert [%{number: 1, byte: 0, y: y, height: high}] = Field.lines(empty, @box)
    assert y == 26 and high == empty.line
    assert [%{number: 1, byte: 0}] = new(font, text: "one two", kind: :password) |> Field.lines(@box)
    f = new(font, text: "é\r\nb\n", lines: true)
    assert (for at <- [-1, 0, 1, 3, 4, 5, 6, 7], do: Field.line(f, at)) == [{1, 0}, {1, 0}, {1, 0}, {1, 0}, {2, 4}, {2, 4}, {3, 6}, {3, 6}]
    assert (for l <- Field.lines(f, @box), do: {l.number, l.byte, l.y}) == [{1, 0, 26}, {2, 4, 26 + f.line}, {3, 6, 26 + 2 * f.line}]
    assert (for n <- [-1, 0, 1, 2, 3, 4, 1_000_000_000_000], do: Field.byte(f, n)) == [0, 0, 0, 4, 6, 6, 6]
    # Lines in pieces, and the last one is such a line too.
    long = String.duplicate("word ", 4000)
    assert (for n <- 1..4, do: Field.byte(new(font, text: "a\n" <> long <> "\n" <> long, lines: true), n)) == [0, 2, 20_003, 20_003]
    for wrong <- [1.0, nil, :first], do: assert_raise(ArgumentError, ~r/^a place in the text/, fn -> Field.line(f, wrong) end)
    for wrong <- [1.0, nil, :last], do: assert_raise(ArgumentError, ~r/^a line has a whole number/, fn -> Field.byte(f, wrong) end)
    assert_raise ArgumentError, ~r/^the box of a field/, fn -> Field.lines(f, {0, 0}) end
  end

  # ---- The tree

  test "the tree of the text: 4,000 random changes with lines, long lines and lines that wrap" do
    parts = ["a", "\n", "\r\n", "\r", "é", "\u2028", "word word\n", String.duplicate("long line ", 300), String.duplicate("x", 5000), String.duplicate("short\n", 200), "e\u0301"]
    for per <- [nil, 20] do
      start = String.duplicate("some text here\n", 2000)
      Enum.reduce(1..2000, {start |> Tree.new(false) |> Tree.wrap(per), start}, fn n, {d, text} ->
        size = byte_size(text)
        edge = fn at -> Enum.find(at..0//-1, &(&1 == size or :binary.at(text, &1) not in 0x80..0xBF)) end
        from = edge.(any(size + 1))
        to = edge.(min(from + Enum.random([0, 0, 1, 5, 100, if(size > 40_000, do: 9000, else: 0)]), size)) |> max(from)
        new = if any(3) == 0, do: "", else: Enum.random(parts)
        d = Tree.replace(d, from, to, new)
        text = binary_part(text, 0, from) <> new <> binary_part(text, to, size - to)
        line = any(Tree.lines(d))
        d = Tree.measure(d, line, 1 + any(4))
        above = Tree.above(d, line)
        assert Tree.at_row(d, above) == {line, above}
        assert Tree.size(d) == byte_size(text)
        if rem(n, 20) == 0 do
          assert Tree.wrong(d) == nil
          assert Tree.all(d) == text
          assert Tree.above(d, Tree.lines(d) - 1) < Tree.rows(d)
          {n, start, line} = Tree.find(d, from, :after)
          assert {start, line} == Tree.line(d, n) and from in start..(start + byte_size(line))
        end
        {d, text}
      end)
    end
  end

  test "a line that gets short again is one line, and a small tree has few blocks" do
    text = String.duplicate("word ", 4000)
    d = Tree.new(text, false)
    assert Tree.lines(d) in 5..10
    d = Enum.reduce(1..3990, d, fn _, d -> Tree.replace(d, 20, 25, "") end)
    assert Tree.all(d) == String.duplicate("word ", 10)
    assert Tree.lines(d) == 1
    assert Tree.new("x" <> text, true) |> Tree.lines() == 1
  end

  # ---- Options and calls of the program

  test "options, wrong bytes and wrong places", %{font: font} do
    assert_raise ArgumentError, ~r/UTF-8 at byte 2/, fn -> new(font, text: "ab\xFFc") end
    assert_raise ArgumentError, ~r/UTF-8 at byte 1/, fn -> font |> new([]) |> Field.insert("a\xE9") end
    assert_raise ArgumentError, ~r/kind: is one of .*, and not :pin/, fn -> new(font, kind: :pin) end
    assert_raise ArgumentError, fn -> new(font, color: "red") end
    f = new(font, text: "aéb")
    assert_raise ArgumentError, ~r/no character of the text starts at byte 2/, fn -> Field.replace(f, {0, 2}, "") end
    assert_raise ArgumentError, ~r/starts at byte 5/, fn -> Field.replace(f, {0, 5}, "") end
    assert f |> Field.select({2, 99}) |> Field.selection() == {1, 4}
    assert f |> Field.select({-5, 1}) |> Field.selection() == {0, 1}
    assert_raise ArgumentError, ~r/the place is {from, to}/, fn -> apply(Field, :replace, [f, 3, ""]) end
    # Nothing of the text comes into a log.
    for wrong <- [fn -> apply(Field, :new, [%{text: "secret"}]) end, fn -> apply(Field, :new, [[{"text", "secret"}]]) end, fn -> apply(Field, :insert, [f, ~c"secret"]) end, fn -> apply(Field, :replace, [f, {0, 1}, ~c"secret"]) end, fn -> apply(Field, :replace, [f, 3, "secret"]) end] do
      e = assert_raise ArgumentError, wrong
      refute Exception.message(e) =~ ~r/secret|115, 101/
    end
    refute inspect(new(font, text: "secret", kind: :password)) =~ "secret"
  end

  test "a change by the program is one step, moves the caret with its letters, and leaves control characters as they are", %{font: font} do
    f = font |> new(text: "one two three", lines: true, read_only: true) |> Field.select({4, 7})
    f = Field.replace(f, {0, 3}, "a\fb\n")
    assert state(f) == {"a\fb\n two three", {5, 8}}
    assert f |> Field.replace({5, 7}, "") |> Field.selection() == {5, 6}
    f = new(font, text: "one two") |> Field.replace({0, 3}, "1") |> Field.replace({1, 1}, "\n0")
    assert Field.text(f) == "10 two"
    assert {%{}, todo} = play(f, {[:ctrl], "Z"})
    assert {:changed, :f} in todo
    assert f |> after_([{[:ctrl], "Z"}, {[:ctrl], "Z"}]) |> Field.text() == "one two"
  end

  test "line ends: a new one is as those of the text, CR LF is one place, and a field of one line has none", %{font: font} do
    f = new(font, text: "a\r\nb", lines: true)
    assert f |> at(1) |> after_(:right) |> state() == {"a\r\nb", {3, 3}}
    assert f |> at(3) |> after_([:left, :enter]) |> state() == {"a\r\n\r\nb", {3, 3}}
    assert f |> at(3) |> after_(:backspace) |> state() == {"ab", {1, 1}}
    assert f |> at(1) |> after_(:delete) |> state() == {"ab", {1, 1}}
    assert f |> Field.insert("x\ny\r") |> Field.text() == "x\r\ny\r\na\r\nb"
    # The two halves come together, and are one line end then.
    assert new(font, text: "a\rx\nb", lines: true) |> Field.replace({2, 3}, "") |> at(1) |> after_(:right) |> Field.selection() == {3, 3}
    one = new(font, text: "a\nb\u2028c")
    assert Field.text(one) == "abc"
    assert one |> Field.insert("1\r\n2\v3") |> Field.text() == "123abc"
    assert play(one, [:enter, :up, :down, :page_up]) |> elem(1) |> Enum.reject(&match?({:typing, _}, &1)) == []
    assert new(font, lines: true) |> after_(["a", :enter, "b"]) |> Field.text() == "a\nb"
  end

  test "max: takes whole letters, and what does not fit stays out", %{font: font} do
    f = new(font, max: 6)
    assert f |> Field.insert("abc👩‍💻") |> Field.text() == "abc"
    assert f |> after_("aéöüx") |> Field.text() == "aéö" <> "x"
    full = Field.insert(f, "abcdef")
    assert full |> after_("g") |> Field.text() == "abcdef"
    assert full |> Field.select({1, 3}) |> after_("ghi") |> Field.text() == "aghdef"
    assert full |> Field.select({1, 2}) |> Field.insert("€") |> state() == {"abcdef", {1, 2}}
    assert full |> Field.replace({6, 6}, "more") |> Field.text() == "abcdefmore"
  end

  test "a field to read only: select and copy, and nothing else", %{font: font} do
    f = new(font, text: "one two", lines: true, read_only: true)
    events = ["x", :backspace, :delete, :enter, {[:ctrl], "V"}, {[:ctrl], "X"}, {[:shift], :delete}, {[:shift], :insert}, {:typing, %{@nothing | insert: "y"}}, {:clipboard, :f, {:ok, "z"}}, {:access, :text, :f, "w"}, {[:ctrl], "Z"}]
    {f, todo} = play(f, events)
    assert {Field.text(f), todo} == {"one two", []}
    assert f |> Field.insert("x") |> Field.text() == "one two"
    assert {_, [{:copy, "one two"}, {:leave, :next}]} = play(f, [{[:ctrl], "A"}, {[:ctrl], "C"}, :tab])
  end

  test "a password: dots, no copy, no text for the input method, and no words", %{font: font} do
    f = new(font, text: "my pass", kind: :password, lines: true)
    {f, todo} = play(f, [{[:ctrl], "A"}, {[:ctrl], "C"}, {[:ctrl], "X"}, :end, {[:ctrl], :left}, {[:ctrl], :right}])
    refute Enum.any?(todo, &match?({:copy, _}, &1))
    refute inspect(todo) =~ "my"
    assert state(f) == {"my pass", {7, 7}}
    assert f |> after_({[:ctrl], :backspace}) |> Field.text() == ""
    assert [{_, _, %{text: "•••••••"}, 0}] = f.view
    # The places count in dots, and the text has letters of any size.
    f = new(font, text: "aé👩‍💻b", kind: :password) |> after_({:theme, :dark})
    xs = for at <- borders("aé👩‍💻b"), do: f |> at(at) |> after_({:theme, :dark}) |> caret() |> elem(0)
    assert xs == Enum.uniq(xs)
    for {x, at} <- Enum.zip(xs, borders("aé👩‍💻b")), do: assert(f |> after_([{:mouse, :down, :left, x, 126}]) |> Field.selection() == {at, at})
  end

  # ---- Keys

  test "words, rows, and the keys that are not for the field", %{font: font} do
    text = "one  two, three\nfour"
    f = new(font, text: text, lines: true)
    walk = fn f, key -> Enum.map_reduce(1..7, f, fn _, f -> f = after_(f, {[:ctrl], key}); {elem(Field.selection(f), 1), f} end) |> elem(0) end
    assert walk.(f, :right) == [5, 8, 10, 15, 16, 20, 20]
    assert walk.(at(f, 20), :left) == [16, 15, 10, 8, 5, 0, 0]
    assert f |> at(10) |> after_({[:ctrl], :backspace}) |> Field.text() == "one  twothree\nfour"
    assert f |> after_({[:ctrl], :delete}) |> Field.text() == "two, three\nfour"
    assert f |> at(3) |> after_({[:shift, :ctrl], :end}) |> Field.selection() == {3, 20}
    assert f |> at(18) |> after_([:home, {[:shift], :end}]) |> Field.selection() == {16, 20}
    # Letters come one time. Keys with Alt, and letters while Ctrl is down, do nothing.
    assert f |> after_([{:key, :down, "A"}, {:char, "a"}, {:key, :up, "A"}, {[:ctrl], {:char, " "}}, {[:alt], :right}, {[:alt], "A"}, {:key, :down, :escape}]) |> state() == {"a" <> text, {1, 1}}
    # AltGr of Windows is Ctrl and Alt: the key V there is a letter and no paste.
    assert {g, todo} = play(f, [{:key, :down, :ctrl}, {:key, :down, :alt}, {:key, :down, "V"}, {:char, "@"}])
    assert Field.text(g) == "@" <> text and not List.keymember?(todo, :paste, 0)
    # The modifiers are up when the window comes back.
    assert f |> after_([{:key, :down, :ctrl}, {:focus, false}, {:focus, true}, "a"]) |> Field.text() == "a" <> text
  end

  test "an event that is not for the field changes nothing", %{font: font} do
    f = new(font, text: "one", lines: true) |> after_(:right)
    for event <- [{:key, :up, "A"}, {:key, :down, {:f, 5}}, {:key, :down, :escape}, {:key, :up, :alt}, {:mouse, :down, :right, 20, 30}, {:mouse, :down, :left, 0, 0}, {:mouse, :up, :left, 20, 30}, {:mouse, :free},
                  {:mouse, :move, 0, 0}, {:wheel, :up_down, 1.0}, {:access, :press, :other}, {:access, :on}, {:access, :select, :other, {0, 1}}, {:clipboard, :other, {:ok, "x"}}, {:clipboard, :f, {:error, :empty}},
                  {:field, :f, :scroll}, {:theme, :dark}, :close, {:scale, 1.0}, {:touch, :cancel}, {:typing, @nothing}, {:drop, :leave}, :closed] do
      assert {event, Field.event(f, event, @box, 0)} == {event, {f, []}}
    end
    away = f |> Field.focus(false, @box) |> elem(0)
    for event <- [{:key, :down, "A"}, {:key, :down, :left}, {:char, "x"}, {:typing, %{@nothing | insert: "x"}}], do: assert(Field.event(away, event, @box, 0) == {away, []})
  end

  test "Backspace takes one mark off an Arabic, Hindi or Javanese letter and all of another one, and Delete all of each", %{font: font} do
    for {text, left} <- [{"بَ", "ب"}, {"कि", "क"}, {"שׁ", "ש"}, {"කි", "ක"}, {"ꦏꦶ", "ꦏ"}, {"ᬓᬶ", "ᬓ"}, {"𑄇𑄨", "𑄇"}, {"ߞ߫", "ߞ"}, {"𞤀𞥄", "𞤀"}, {"ᠭ᠋", "ᠭ"}, {"e\u0301", ""}, {"👩‍💻", ""}, {"🇩🇪", ""}, {"가", ""}] do
      f = new(font, text: "a" <> text <> "b")
      assert f |> at(1 + byte_size(text)) |> after_(:backspace) |> Field.text() == "a" <> left <> "b"
      assert f |> at(1) |> after_(:delete) |> Field.text() == "ab"
    end
  end

  test "a key inside of a letter leaves the caret where it wrote, so the next key goes behind it", %{font: font} do
    # In Hindi the virama makes one letter of both sides.
    f = font |> new(text: "कत") |> at(3) |> after_("्")
    assert state(f) == {"क्त", {6, 6}}
    assert f |> after_("ष") |> Field.text() == "क्षत"
    assert f |> after_([:backspace, :backspace]) |> Field.text() == "त"
    assert font |> new(text: "क्षत") |> at(9) |> after_([:backspace, :backspace]) |> state() == {"कत", {3, 3}}
    # The joiners have keys too.
    assert font |> new(text: "र्\u200D") |> at(9) |> after_(:backspace) |> Field.text() == "र्"
    assert f |> after_([:left]) |> Field.selection() == {0, 0} and f |> after_([:right]) |> Field.selection() == {9, 9}
    # It shows between the two sides of the letter.
    {left, middle, right} = {f |> after_(:left) |> caret(), caret(f), f |> after_(:right) |> caret()}
    assert elem(left, 0) < elem(middle, 0) and elem(middle, 0) < elem(right, 0)
  end

  @mixed ["abc שלום def 123 אב", "שלום abc 12 سلام x", "سلام عليكم", "bَيْت e\u0301\u0316 👩‍💻 fi", "", "123 (אב) 45", "\tab\tאב"]
  test "left and right in both directions meet each place, and the other way comes back", %{font: font} do
    for wrap <- [false, true], eol <- ["\n", "\r\n"] do
      text = Enum.join(@mixed, eol)
      f = new(font, text: text, lines: true, wrap: wrap, size: 30)
      # In a line from right to left, the left key goes on.
      way = fn f, ahead -> if((f.view |> Enum.filter(&(elem(&1, 3) <= elem(f.caret, 0))) |> List.last() |> elem(2) |> Vole.Text.caret(0, :before) |> elem(3) == :ltr) == ahead, do: :right, else: :left) end
      go = fn f, ahead -> Stream.iterate(f, &after_(&1, way.(&1, ahead))) |> Enum.take(byte_size(text)) end
      box_all = fn f -> f |> Field.event({:theme, :dark}, {10, 20, 412, 2000}, 0) |> elem(0) end
      there = go.(box_all.(f), true)
      assert there |> Enum.map(&elem(Field.selection(&1), 1)) |> Enum.uniq() |> Enum.sort() == borders(text)
      assert there |> List.last() |> Field.selection() == {byte_size(text), byte_size(text)}
      assert there |> List.last() |> go.(false) |> List.last() |> Field.selection() == {0, 0}
    end
  end

  test "Home, End and a selection between two directions", %{font: font} do
    f = new(font, text: "שלום abc", lines: true) |> at(4)
    right = f |> after_(:home) |> caret() |> elem(0)
    left = f |> after_(:end) |> caret() |> elem(0)
    assert right > 380 and left < right - 50
    assert f |> after_(:home) |> Field.selection() == {0, 0}
    assert f |> after_(:end) |> Field.selection() == {12, 12}
    # With a selection, a key goes to the end that is on its side.
    assert f |> Field.select({2, 6}) |> after_(:left) |> Field.selection() == {6, 6}
    assert f |> Field.select({2, 6}) |> after_(:right) |> Field.selection() == {2, 2}
    assert f |> at(0) |> after_({[:ctrl], :left}) |> Field.selection() == {9, 9}
  end

  test "up, down and a page keep the wanted place, over short lines and rows that wrap", %{font: font} do
    text = "a long line at the start\n\nx\nanother long line here\n" <> String.duplicate("many words that go on in the next row ", 6)
    f = new(font, text: text, lines: true) |> at(12) |> after_({:theme, :dark})
    x = f |> caret() |> elem(0)
    downs = Enum.scan(1..12, f, fn _, f -> after_(f, :down) end)
    ys = Enum.map(downs, &(&1 |> caret() |> elem(1)))
    assert ys |> Enum.take(5) |> Enum.chunk_every(2, 1, :discard) |> Enum.all?(fn [a, b] -> b - a == f.line end)
    assert_in_delta downs |> Enum.at(2) |> caret() |> elem(0), x, 8
    assert_in_delta downs |> Enum.at(4) |> caret() |> elem(0), x, 8
    assert downs |> List.last() |> Field.selection() == {byte_size(text), byte_size(text)}
    ups = Enum.reduce(1..4, Enum.at(downs, 3), fn _, f -> after_(f, :up) end)
    assert Field.selection(ups) == {12, 12}
    assert f |> after_([:up, :up]) |> Field.selection() == {0, 0}
    long = new(font, text: Enum.map_join(1..500, "\n", &"line #{&1}"), lines: true)
    paged = after_(long, [:page_down, :page_down])
    rows = div(200, paged.line) - 1
    assert_in_delta Tree.find(paged.doc, elem(paged.caret, 0), :after) |> elem(0), 2 * rows, 1
    assert paged |> after_([:page_up, :page_up]) |> Field.selection() == {0, 0}
    assert long |> after_([{[:ctrl], :end}, {[:shift], :page_up}]) |> Field.selection() |> elem(0) == Tree.size(long.doc)
  end

  # ---- The mouse

  test "a click, a drag, words by two clicks, a line by three, and Shift", %{font: font} do
    f = new(font, text: "hello brave world\nnext line", lines: true) |> after_({:theme, :dark})
    x = fn byte -> f |> at(byte) |> after_({:theme, :dark}) |> caret() |> elem(0) end
    down = fn x, y -> [{:mouse, :down, :left, x, y}] end
    up = [{:mouse, :up, :left, 0, 0}, {:mouse, :free}]
    assert f |> after_(down.(x.(7) + 1, 30)) |> Field.selection() == {7, 7}
    assert f |> after_(down.(x.(7), 30) ++ [{:mouse, :move, x.(3), 30}] ++ up ++ [{:mouse, :move, x.(9), 30}]) |> Field.selection() == {7, 3}
    # In the last half of the last letter it is still that word.
    two = down.(x.(11) - 1, 30) ++ up ++ down.(x.(11) - 1, 30)
    assert f |> after_(two) |> Field.selection() == {6, 11}
    assert f |> after_(two ++ [{:mouse, :move, x.(14), 30}]) |> Field.selection() == {6, 17}
    assert f |> after_(two ++ [{:mouse, :move, x.(2), 30}]) |> Field.selection() == {11, 0}
    assert f |> after_(two ++ up ++ down.(x.(11), 30)) |> Field.selection() == {0, 18}
    # The fourth click is the first again, and so is one after a pause.
    assert f |> after_(two ++ up ++ down.(x.(11), 30) ++ up ++ down.(x.(11), 30)) |> Field.selection() == {11, 11}
    assert f |> after_(down.(x.(2), 30) ++ up ++ List.duplicate({:key, :up, "A"}, 6) ++ down.(x.(2), 30)) |> Field.selection() == {2, 2}
    assert f |> at(3) |> after_({[:shift], {:mouse, :down, :left, x.(8), 30}}) |> Field.selection() == {3, 8}
    # Below the text it is the end, and a line from right to left has its words too.
    assert f |> after_(down.(400, 200)) |> Field.selection() == {27, 27}
    he = new(font, text: "שלום עולם", lines: true) |> after_({:theme, :dark})
    hx = he |> at(8) |> after_({:theme, :dark}) |> caret() |> elem(0)
    assert he |> after_(down.(hx + 1, 30) ++ up ++ down.(hx + 1, 30)) |> Field.selection() == {0, 8}
  end

  test "the selection goes on while the mouse is outside, the wheel, and the bar", %{font: font} do
    f = new(font, text: Enum.map_join(1..500, "\n", &"line #{&1}"), lines: true) |> after_({:theme, :dark})
    {f, todo} = play(f, [{:mouse, :down, :left, 20, 30}, {:mouse, :move, 20, 260}])
    assert {:wait, 50, tick} = List.keyfind(todo, :wait, 0)
    {g, more} = play(f, [tick, tick, {:mouse, :move, 21, 261}])
    assert List.keymember?(more, :wait, 0)
    assert elem(Field.selection(g), 1) > elem(Field.selection(f), 1) and elem(g.top, 0) > elem(f.top, 0)
    assert {^g, []} = g |> after_([{:mouse, :free}, tick]) |> Field.event(tick, @box, 0) |> then(fn {h, todo} -> {%{h | press: g.press, ticking: g.ticking, mouse: g.mouse}, todo} end)
    # The wheel only over the box, three rows for one step, and never past an end.
    f = new(font, text: Enum.map_join(1..500, "\n", &"line #{&1}"), lines: true) |> after_({:theme, :dark})
    assert after_(f, {:wheel, :up_down, -1.0}).top == {0, 0}
    over = after_(f, [{:mouse, :move, 30, 30}, {:wheel, :up_down, -1.0}])
    assert over.top == {3, 0}
    assert after_(over, {:wheel, :up_down, 9.0}).top == {0, 0}
    stop = after_(over, {:wheel, :up_down, -999.0})
    assert stop.view |> List.last() |> then(fn {_, y, _, _} -> y + stop.line end) |> ceil() == 20 + 212 - 6
    # A key brings the caret back.
    assert after_(stop, :right).top == {0, 0}
    # The bar: its handle, and a click beside it.
    {{x, _, w, _}, {_, _, _, h}} = Field.bar(f, @box)
    held = after_(f, [{:mouse, :down, :left, x + 5, 25}, {:mouse, :move, x + 5, 25 + (212 - h) / 2}])
    assert_in_delta held.top |> elem(0), 250 - 5, 6
    assert Field.selection(held) == {0, 0} and x + w == 10 + 412
    assert_in_delta after_(f, {:mouse, :down, :left, x + 5, 20 + 211}).top |> elem(0), stop.top |> elem(0), 1
    assert Field.bar(new(font, text: "one", lines: true) |> after_({:theme, :dark}), @box) == nil
  end

  test "the shape of the mouse, and a long text of one line goes to the caret", %{font: font} do
    f = new(font, text: String.duplicate("word ", 100)) |> after_({:theme, :dark})
    assert {f, [{:cursor, :text}]} = play(f, [{:mouse, :move, 30, 30}, {:mouse, :move, 31, 30}])
    assert {_, [{:cursor, :arrow}]} = play(f, [{:mouse, :move, 0, 0}])
    f = after_(f, :end)
    {x, _, _, _} = caret(f)
    assert x > 390 and x <= 416
    assert f.left > 1000
    assert after_(f, [{[:ctrl], "A"}, "x"]).left == 0
    assert after_(f, {:wheel, :left_right, -2.0}).left < f.left
  end

  # ---- The input method, the clipboard and screen readers

  test "a draft is no part of the text, and all of one input is one step of undo", %{font: font} do
    f = new(font, text: "abcd") |> Field.select({1, 3})
    {f, _} = play(f, [{:typing, %{@nothing | draft: "に", caret: {3, 3}}}])
    assert state(f) == {"ad", {1, 1}}
    assert [{_, _, %{text: "aにd"}, 0}] = f.view
    x = f |> caret() |> elem(0)
    {f, todo} = play(f, [{:typing, %{@nothing | draft: "にほ", caret: {6, 6}}}])
    assert [{:typing, opts}] = todo
    assert opts[:before] == "a" and opts[:after] == "d" and elem(opts[:caret], 0) > x
    f = after_(f, [{:typing, %{@nothing | insert: "日本", draft: "ご", caret: {3, 3}}}, {:typing, %{@nothing | insert: "語"}}])
    assert state(f) == {"a日本語d", {10, 10}} and f.draft == nil
    f = after_(f, "x")
    assert f |> after_({[:ctrl], "Z"}) |> state() == {"a日本語d", {10, 10}}
    assert f |> after_([{[:ctrl], "Z"}, {[:ctrl], "Z"}]) |> state() == {"abcd", {1, 3}}
    # What it deletes at the sides, with a place that is wrong by one byte.
    assert f |> after_({:typing, %{@nothing | delete: {4, 1}, insert: "é"}}) |> Field.text() == "a日本é"
    # An empty change is no change of a selection.
    assert f |> Field.select({0, 1}) |> after_({:typing, @nothing}) |> state() == {"a日本語xd", {0, 1}}
  end

  test "a click or a key finishes the draft, and the input method starts again", %{font: font} do
    f = new(font, text: "abcd") |> at(2) |> after_({:typing, %{@nothing | draft: "にほ", caret: nil}})
    {g, todo} = play(f, [{:mouse, :down, :left, 17, 126}])
    assert state(g) == {"abにほcd", {0, 0}}
    assert [{:typing, nil}, {:typing, [_ | _]}] = Enum.filter(todo, &match?({:typing, _}, &1))
    assert {:changed, :f} in todo
    assert f |> after_(:home) |> state() == {"abにほcd", {0, 0}}
    {g, todo} = Field.focus(f, false, @box)
    assert Field.text(g) == "abにほcd"
    assert todo == [{:typing, nil}, {:changed, :f}]
  end

  test "a call of the program that finishes the draft tells the change with the next event, one time", %{font: font} do
    f = new(font, text: "abcd") |> after_({:typing, %{@nothing | draft: "に", caret: nil}}) |> Field.select({0, 3})
    assert Field.text(f) == "にabcd"
    for {event, text} <- [{{:theme, :dark}, "にabcd"}, {{:char, "x"}, "xabcd"}] do
      {g, todo} = play(f, event)
      assert Field.text(g) == text and Enum.count(todo, &(&1 == {:changed, :f})) == 1
      assert {_, []} = play(g, {:theme, :dark})
    end
  end

  test "a late paste replaces only what was selected at Ctrl+V", %{font: font} do
    f = new(font, text: "one two", lines: true) |> Field.select({0, 3})
    paste = &{:clipboard, :f, &1}
    keys = {[:ctrl], "V"}
    assert f |> after_([keys, paste.({:ok, "1"})]) |> state() == {"1 two", {1, 1}}
    assert f |> after_([keys, {[:ctrl], "A"}, paste.({:ok, "1"})]) |> state() == {"one two1", {8, 8}}
    # Two pastes on their way: the first one takes the selection. An error is an answer too.
    assert f |> after_([keys, keys, paste.({:ok, "1"}), paste.({:ok, "2"})]) |> state() == {"12 two", {2, 2}}
    late = after_(f, [keys, {[:ctrl], "A"}, paste.({:error, :empty})])
    assert late |> after_([keys, paste.({:ok, "1"})]) |> state() == {"1", {1, 1}}
    # A field that does not show loses the paste, and the next one is right.
    {[f: hidden], []} = Field.form([f: after_(f, keys)], paste.({:ok, "1"}), %{}, 0)
    assert hidden |> after_([keys, paste.({:ok, "2"})]) |> state() == {"2 two", {1, 1}}
  end

  test "a reader does not set a text of which it got only a part", %{font: font} do
    long = String.duplicate("line\n", 60_000)
    assert {f, []} = new(font, text: long, lines: true) |> after_({:theme, :dark}) |> play({:access, :text, :f, "short"})
    assert Field.text(f) == long
  end

  test "another kind keeps the text and the selection, and a password that shows loses its undo", %{font: font} do
    f = new(font, kind: :password) |> after_(["secret", {:typing, %{@nothing | draft: "s", caret: nil}}]) |> Field.kind(:text)
    assert state(f) == {"secrets", {7, 7}}
    assert [%{text: "secrets"}] = for({:layout, _, _, l, _, _} <- f |> Field.items(@box) |> inside(), do: l)
    {f, todo} = play(f, {[:ctrl], "Z"})
    assert Field.text(f) == "secrets" and {:changed, :f} in todo and List.last(Keyword.get_values(todo, :typing))[:kind] == :text
    f = f |> after_("!") |> Field.kind(:password)
    assert Field.access(f, @box, "Password") |> elem(3) |> Keyword.get(:text) == "••••••••"
    assert f |> after_({[:ctrl], "Z"}) |> Field.text() == "secrets"
    assert_raise ArgumentError, ~r/kind: is one of .*, and not :pin/, fn -> apply(Field, :kind, [f, :pin]) end
    assert_raise ArgumentError, ~r/one line/, fn -> font |> new(lines: true) |> Field.kind(:password) end
  end

  test "copy, cut and paste", %{font: font} do
    f = new(font, text: "one two", lines: true) |> Field.select({0, 3})
    for keys <- [{[:ctrl], "C"}, {[:ctrl], :insert}], do: assert({:copy, "one"} in elem(play(f, keys), 1))
    for keys <- [{[:ctrl], "X"}, {[:shift], :delete}] do
      {g, todo} = play(f, keys)
      assert {:copy, "one"} in todo and {:changed, :f} in todo and Field.text(g) == " two"
    end
    for keys <- [{[:ctrl], "V"}, {[:shift], :insert}], do: assert({:paste, :f} in elem(play(f, keys), 1))
    assert {_, []} = f |> at(2) |> after_({:theme, :dark}) |> play({[:ctrl], "C"})
    {f, todo} = play(f, {:clipboard, :f, {:ok, "1\r\n2"}})
    assert state(f) == {"1\n2 two", {3, 3}} and {:changed, :f} in todo
    assert f |> after_({[:ctrl], "Z"}) |> state() == {"one two", {0, 3}}
  end

  test "what a screen reader wants", %{font: font} do
    f = new(font, text: "one two", focus: false)
    {f, _} = Field.focus(f, false, @box)
    {f, todo} = play(f, {:access, :focus, :f})
    assert f.focus
    assert [{:typing, [_ | _]}] = todo
    assert f |> after_({:access, :select, :f, {1, 900}}) |> Field.selection() == {1, 7}
    assert f |> after_([{:access, :text, :f, "new\ntext"}]) |> state() == {"newtext", {7, 7}}
    assert f |> after_([{:access, :text, :f, "new"}, {[:ctrl], "Z"}]) |> Field.text() == "one two"
    assert f |> after_([{:access, :text, :f, ""}]) |> Field.text() == ""
  end

  test "undo: letters are one step up to a pause or a move, and the steps have a limit", %{font: font} do
    f = new(font, lines: true) |> after_("one")
    assert f |> after_({[:ctrl], "Z"}) |> Field.text() == ""
    slow = Enum.reduce([0, 900, 2500], new(font, []), fn now, f -> f |> Field.event({:char, "a"}, @box, now) |> elem(0) end)
    assert slow |> after_({[:ctrl], "Z"}) |> Field.text() == "aa"
    assert f |> after_([:left, :right, "two", {[:ctrl], "Z"}]) |> Field.text() == "one"
    assert f |> after_([:backspace, :backspace, {[:ctrl], "Z"}]) |> state() == {"one", {3, 3}}
    # A new change ends the way forward.
    assert f |> after_([{[:ctrl], "Z"}, "x", {[:ctrl], "Y"}]) |> Field.text() == "x"
    many = Enum.reduce(1..1100, f, fn _, f -> Field.insert(f, "x") end)
    assert many.undo.n == 1000
    big = String.duplicate("x", 30_000_000)
    u = Enum.reduce(1..4, Vole.Field.Undo.new(), fn n, u -> Vole.Field.Undo.push(u, %{at: n, out: "", in: big, before: {0, 0}, kind: :other, time: 0}) end)
    assert u.n == 2 and u.bytes == 60_000_000
    # Letters over a large selection do not copy it.
    u = Enum.reduce(0..2, Vole.Field.Undo.new(), fn n, u -> Vole.Field.Undo.push(u, %{at: n, out: if(n == 0, do: big, else: ""), in: "x", before: {0, 0}, kind: :letters, time: 0}) end)
    assert {%{out: out, in: "xxx"}, _} = Vole.Field.Undo.undo(u)
    assert :erts_debug.same(out, big)
  end

  # ---- Several fields

  test "a form: Tab, a click and the order of the typing", %{font: font} do
    fields = [name: new(font, text: "Ann"), note: Field.new(font: font, lines: true, tab: :leave), mail: Field.new(font: font, kind: :email)]
    boxes = %{name: {10, 10, 200, 30}, note: {10, 50, 200, 100}, mail: {10, 160, 200, 30}}
    go = fn fields, events -> Enum.reduce(events, {fields, []}, fn event, {fields, todo} -> ({fields, more} = Field.form(fields, event, boxes, 0); {fields, todo ++ steady(more)}) end) end
    has = fn fields -> for {id, %{focus: true}} <- fields, do: id end
    assert has.(fields) == [:name]
    {fields, todo} = go.(fields, [{:key, :down, :tab}, {:key, :up, :tab}])
    assert has.(fields) == [:note]
    assert [{:typing, [_ | _]}, {:typing, nil}, {:typing, [_ | _]}] = todo
    # Shift is known also in the field that did not have the focus when it went down.
    {back, _} = go.(fields, [{:key, :down, :shift}, {:key, :down, :tab}, {:key, :up, :tab}, {:key, :down, :tab}])
    assert has.(back) == [:mail]
    {back, _} = go.(back, [{:key, :up, :shift}, {:key, :down, :tab}])
    assert has.(back) == [:name] and Field.selection(back[:name]) == {0, 3}
    # From the last to the first by the mouse. The first one stands before it in the list, and its typing comes last.
    {mail, _} = go.(fields, [{:mouse, :move, 20, 170}, {:mouse, :down, :left, 20, 170}, {:mouse, :up, :left, 20, 170}, {:char, "é"}])
    assert has.(mail) == [:mail] and Field.text(mail[:mail]) == "é"
    {name, todo} = go.(mail, [{:mouse, :move, 20, 20}, {:mouse, :down, :left, 200, 20}])
    assert [{:cursor, :arrow}, {:cursor, :text}, {:typing, nil}, {:typing, opts}] = todo
    assert opts[:before] == "Ann" and has.(name) == [:name]
    {name, todo} = go.(name, [{:char, "a"}, {:access, :focus, :note}])
    assert has.(name) == [:note] and {:changed, :name} in todo and Field.text(name[:name]) == "Anna"
    # A field that does not show gets nothing, and Tab goes over it.
    {two, _} = Field.form(fields, {:key, :down, :tab}, Map.delete(boxes, :mail), 0)
    assert has.(two) == [:name]
  end

  test "a form with a button: Tab, Shift, a click and a reader", %{font: font} do
    fields = [name: new(font, text: "Ann"), send: false, mail: Field.new(font: font)]
    boxes = %{name: {10, 10, 200, 30}, send: {10, 50, 80, 30}, mail: {10, 90, 200, 30}}
    go = fn fields, events -> Enum.reduce(events, {fields, []}, fn event, {fields, todo} -> ({fields, more} = Field.form(fields, event, boxes, 0); {fields, todo ++ steady(more)}) end) end
    has = fn fields -> for {id, f} <- fields, f == true or match?(%{focus: true}, f), do: id end
    tab = [{:key, :down, :tab}, {:key, :up, :tab}]
    {on, todo} = go.(fields, tab)
    # The input method ends with the field.
    assert has.(on) == [:send] and List.last(todo) == {:typing, nil}
    {same, []} = go.(on, [{:char, "a"}, {:key, :down, :space}, {:key, :up, :space}, {:mouse, :move, 1, 1}])
    assert has.(same) == [:send] and Field.text(same[:name]) == "Ann"
    {next, todo} = go.(on, tab)
    assert has.(next) == [:mail] and match?([{:typing, [_ | _]}], todo)
    assert has.(elem(go.(next, [{:key, :down, :shift} | tab]), 0)) == [:send]
    assert has.(elem(go.(on, [{:key, :down, :shift} | tab]), 0)) == [:name]
    {click, _} = go.(fields, [{:mouse, :down, :left, 20, 60}])
    assert has.(click) == [:send]
    assert has.(elem(go.(click, [{:mouse, :down, :left, 20, 20}]), 0)) == [:name]
    assert has.(elem(go.(fields, [{:access, :focus, :send}]), 0)) == [:send]
    {away, _} = Field.form(on, {:key, :down, :tab}, Map.delete(boxes, :mail), 0)
    assert has.(away) == [:name]
    # The one with the focus is not in the window any more.
    for {from, id} <- [{on, :send}, {fields, :name}] do
      gone = Map.delete(boxes, id)
      [first, last] = for {id, _} <- fields, is_map_key(gone, id), do: id
      {next, _} = Field.form(from, {:key, :down, :tab}, gone, 0)
      assert has.(next) == [first]
      {shift, _} = Field.form(from, {:key, :down, :shift}, gone, 0)
      assert has.(elem(Field.form(shift, {:key, :down, :tab}, gone, 0), 0)) == [last]
      {none, _} = Field.form(from, {:key, :down, :tab}, %{}, 0)
      assert has.(none) == [id]
    end
  end

  test "a field that does not show hears which keys are down", %{font: font} do
    fields = [one: new(font, []), two: Field.new(font: font)]
    boxes = %{one: {10, 10, 200, 30}, two: {10, 50, 200, 30}}
    go = fn fields, events, boxes -> Enum.reduce(events, fields, fn event, fields -> fields |> Field.form(event, boxes, 0) |> elem(0) end) end
    fields = fields |> go.([{:key, :down, :ctrl}], boxes) |> go.([{:key, :up, :ctrl}, {:key, :down, "S"}, {:char, "s"}], Map.delete(boxes, :one))
    assert Field.held(fields[:one]) == [] and Field.text(fields[:one]) == ""
    assert fields |> go.([{:char, "a"}], boxes) |> then(&Field.text(&1[:one])) == "a"
    fields = go.(fields, [{:key, :down, :shift}, {:focus, false}], Map.delete(boxes, :one))
    assert Field.held(fields[:one]) == []
  end

  test "two fields with no id: do not share a paste", %{font: font} do
    [a, b] = for kind <- [:text, :password], do: Field.new(font: font, kind: kind)
    {b, _} = Field.focus(b, true, @box, 0)
    {b, todo} = play(b, {[:shift], :insert})
    paste = {:clipboard, todo[:paste], {:ok, "secret"}}
    assert for(f <- [a, b], do: f |> Field.event(paste, @box, 0) |> elem(0) |> Field.text()) == ["", "secret"]
  end

  # ---- The picture and the screen readers

  # The items in the clip of the field.
  defp inside(items), do: Enum.find_value(items, fn {:group, _, items} -> items; _ -> nil end)
  defp rects(items, color), do: for({:rect, x, y, w, h, opts} <- items, opts[:fill] == color, do: {x, y, w, h})
  @seen [colors: [select: "0000aa", caret: "00aa00", text: "aa0000", bar: "aaaa00", hint: "00aaaa"]]

  test "the caret blinks after a change, one time is on its way at most, and it rests after 10 seconds", %{font: font} do
    shows = fn f -> f |> Field.items(@box, @seen) |> inside() |> rects("00aa00") |> length() end
    {f, todo} = Field.event(new(font, text: "one"), :screens, @box, 0)
    assert {:wait, 500, {:field, :f, :blink}} in todo and shows.(f) == 1
    {f, []} = Field.event(f, {:mouse, :move, 0, 0}, @box, 100)
    # The key comes in the middle, so the next time is only the rest of its half second.
    {f, todo} = Field.event(f, {:key, :down, :right}, @box, 300)
    assert steady(todo) == todo
    assert {f, [{:wait, 300, blink}]} = Field.event(f, {:field, :f, :blink}, @box, 500)
    assert shows.(f) == 1
    assert {f, [{:wait, 500, ^blink}]} = Field.event(f, blink, @box, 800)
    assert shows.(f) == 0 and shows.(Field.insert(f, "x")) == 1
    assert {_, []} = Field.event(f, {:focus, false}, @box, 900) |> then(fn {f, _} -> Field.event(f, blink, @box, 1300) end)
    assert {f, []} = Field.event(f, blink, @box, 10_300)
    assert shows.(f) == 1
    assert {_, [_ | _]} = Field.event(f, {:key, :down, :left}, @box, 60_000)
  end

  test "a field that got no events for a while asks for its next blink again", %{font: font} do
    blink = {:field, :f, :blink}
    {f, todo} = Field.event(new(font, text: "one"), :screens, @box, 0)
    assert {:wait, 500, blink} in todo
    # Another file is open now, and the message goes to the field of that one.
    assert {f, []} = Field.event(f, {:mouse, :move, 0, 0}, @box, 900)
    assert {f, [{:wait, 500, ^blink}]} = Field.event(f, {:mouse, :move, 1, 0}, @box, 1000)
    assert {_, [{:wait, 500, ^blink}]} = Field.event(f, blink, @box, 1500)
    # The old message was only late. It starts no second row of times.
    assert {f, []} = Field.event(f, blink, @box, 1010)
    assert {_, [{:wait, 500, ^blink}]} = Field.event(f, blink, @box, 1500)
  end

  test "scale: the bar and the way of two clicks grow with it, and the field hears another one", %{font: font} do
    long = [text: String.duplicate("one two\n", 100), lines: true]
    twice = fn f, away -> f |> after_([{:mouse, :down, :left, 30, 40}, {:mouse, :up, :left, 30, 40}, {:mouse, :down, :left, 30 + away, 40}]) |> Field.selection() end
    f = new(font, long)
    assert {{410, 20, 12, 212}, _} = Field.bar(f, @box)
    assert {a, a} = twice.(f, 6)
    for g <- [new(font, long ++ [scale: 2]), after_(f, {:scale, 2.0}), f |> then(&Field.form([f: &1], {:scale, 2.0}, %{}, 0)) |> elem(0) |> Keyword.get(:f)] do
      assert {{398, 20, 24, 212}, {_, _, 24, high}} = Field.bar(g, @box)
      assert high >= 48 and twice.(g, 6) == {0, 3}
      assert [{404, _, 12, _}] = g |> Field.items(@box, @seen) |> rects("aaaa00")
      assert {_, _, 376, _} = g |> after_({:theme, :dark}) |> then(&{0, 0, &1.width, 0})
    end
    assert_raise ArgumentError, ~r/scale: is a number over 0, and not 0/, fn -> new(font, scale: 0) end
  end

  test "an event that changes nothing gives the same items, so Vole.show/2 draws nothing", %{font: font} do
    f = new(font, text: "one\ntwo", lines: true) |> Field.select({1, 5})
    {f, _} = Field.event(f, :screens, @box, 0)
    {g, _} = Field.event(f, {:mouse, :move, 30, 40}, @box, 10)
    assert Field.items(f, @box) === Field.items(g, @box)
    {g, _} = Field.event(g, {:key, :down, :right}, @box, 20)
    assert Field.items(f, @box) !== Field.items(g, @box)
  end

  test "run/2 sends what comes later as an event of its window, and leaves the rest to the program" do
    assert :ok = Field.run([{:changed, :f}, {:leave, :next}, {:wait, 0, {:field, :f, :blink}}])
    assert_receive {:vole, {:field, :f, :blink}}
    Field.run([{:wait, 0, {:field, :f, :blink}}], :other)
    assert_receive {:vole, :other, {:field, :f, :blink}}
    refute_received _
  end

  test "the picture: a hint, the selection with its line ends, the draft, the bar, and only the lines that show", %{font: font} do
    f = new(font, lines: true)
    assert [{:layout, 16.0, _, %{text: "Write"}, "00aaaa", []}] = for {:layout, x, _, _, _, _} = l <- f |> Field.items(@box, [hint: "Write"] ++ @seen) |> inside(), do: put_elem(l, 1, x / 1)
    f = Field.insert(f, "one\n\ntwo")
    items = f |> Field.select({1, 6}) |> Field.items(@box, [hint: "Write"] ++ @seen) |> inside()
    assert [%{text: "one"}, %{text: "two"}] = for({:layout, _, _, layout, "aa0000", _} <- items, do: layout)
    # The line end of the first line and the empty one are there too.
    lines = items |> rects("0000aa") |> Enum.group_by(&elem(&1, 1))
    assert [2, 1, 1] = for {_, boxes} <- Enum.sort(lines), do: length(boxes)
    assert Enum.all?(lines, fn {_, boxes} -> Enum.all?(boxes, &(elem(&1, 2) > 0)) end)
    {f, _} = f |> at(5) |> play({:typing, %{@nothing | draft: "abc", marks: [{0, 1, :line}, {1, 3, :strong}], caret: {3, 3}}})
    items = f |> Field.items(@box, @seen) |> inside()
    assert [1, 2] = for {_, _, _, h} <- rects(items, "aa0000"), do: h
    # The caret behind the draft is where the input method has it.
    {x, y, _, _} = caret(f)
    assert [{cx, ^y, 2, _}] = rects(items, "00aa00")
    assert abs(cx + 1 - x) <= 0.5
    assert [] = Field.items(f, @box, colors: [text: nil, back: nil, edge: nil, focus: nil, caret: nil]) |> List.keydelete(:group, 0)
    long = new(font, lines: true, text: String.duplicate("line\n", 1000)) |> after_([{[:ctrl], :end}])
    items = Field.items(long, @box, @seen)
    assert length(for {:layout, _, _, _, _, _} = l <- inside(items), do: l) in 9..12 and length(rects(items, "aaaa00")) == 1
    # All of it can be drawn.
    for {f, opts} <- [{f, []}, {long, [theme: :dark]}, {new(font, []), [hint: "é", theme: :unknown]}], do: assert %Vole.Drawing{} = Vole.Drawing.make(Field.items(f, @box, opts), fonts: %{})
    assert_raise ArgumentError, fn -> Field.items(f, @box, colors: [ink: "000000"]) end
  end

  test "the node for a screen reader has what shows, and its places come back right", %{font: font} do
    check = fn node -> Vole.Access.Tree.check!({:window, :root, "W", [], [node]}).nodes[:f] end
    f = new(font, text: "one\ntwo\nthree", lines: true) |> Field.select({9, 5})
    assert {:text_field, :f, "Text", opts} = Field.access(f, @box, "Text")
    assert opts[:text] == "one\ntwo\nthree" and opts[:selection] == {9, 5} and length(opts[:layout]) == 3 and opts[:focus]
    check.({:text_field, :f, "Text", opts})
    {f, _} = f |> at(5) |> play({:typing, %{@nothing | draft: "é!", marks: [], caret: {2, 2}}})
    {_, _, _, opts} = node = Field.access(f, @box, "Text")
    assert opts[:text] == "one\nté!wo\nthree" and opts[:selection] == {7, 7} and length(opts[:layout]) == 3
    check.(node)
    assert f |> after_({:access, :select, :f, {0, 9}}) |> state() == {"one\nté!wo\nthree", {0, 9}}
    assert {:text, :f, "Text", _} = Field.access(new(font, text: "a", read_only: true), @box, "Text")
    # Of a long text only a part, which stays while a person writes.
    long = new(font, lines: true, text: String.duplicate("some words in a line\n", 50_000)) |> at(600_000)
    parts = for f <- [long, Field.insert(long, "x")], do: Field.access(f, @box, "Text") |> tap(check) |> elem(3)
    assert [%{first: first, text: a}, %{first: first, text: b}] = Enum.map(parts, &Map.new/1)
    assert byte_size(a) in 393_000..394_000 and byte_size(b) == byte_size(a) + 1 and rem(first, 21) == 0
    assert Enum.all?(parts, &(length(&1[:layout]) > 5))
  end

  test "a password is in no picture, no node and no error", %{font: font} do
    f = new(font, text: "sécret", kind: :password) |> Field.select({3, 4})
    {_, _, _, opts} = node = Field.access(f, @box, "Password")
    assert opts[:password] and opts[:text] == "••••••" and opts[:selection] == {6, 9}
    # One to read only is still a password for the reader, and the tree takes it.
    only = {:text_field, :f, _, _} = Field.access(new(font, text: "sécret", kind: :password, read_only: true), @box, "Password")
    assert Vole.Access.Tree.check!({:window, :root, "W", [], [only]}).nodes[:f].password
    f = after_(f, {:access, :select, :f, {3, 6}})
    assert Field.selection(f) == {1, 3}
    drafting = after_(f, {:typing, %{@nothing | draft: "geheim", marks: [], caret: {2, 2}}})
    {_, _, _, draft} = Field.access(drafting, @box, "Password")
    assert draft[:text] == String.duplicate("•", 11) and draft[:selection] == {9, 9}
    seen = inspect([node, draft, Field.items(f, @box), Field.items(drafting, @box), f], limit: :infinity, printable_limit: :infinity, structs: false) |> String.replace(inspect(f, structs: false, limit: :infinity, printable_limit: :infinity), "")
    for secret <- ["cret", "gehe"], do: refute seen =~ secret
    for opts <- [[text: ~c"secret"], [text: "secret", kin: :password], [text: "secret" <> <<255>>], [text: "secret", kind: :passwort]] do
      e = assert_raise ArgumentError, fn -> Field.new(opts) end
      refute Exception.message(e) =~ ~r/secret|115, 101/
    end
  end

  # ---- Large texts

  test "a text of 100,000 lines", %{font: font} do
    text = Enum.map_join(1..100_000, "\n", &"line #{&1} with some words in it")
    f = new(font, text: text, lines: true) |> after_({:theme, :dark})
    f = after_(f, [{[:ctrl], :end}, "!", :up, :home, "x"])
    assert String.ends_with?(Field.text(f), "\nxline 99999 with some words in it\nline 100000 with some words in it!")
    assert length(f.view) < 20
    f = after_(f, [{[:ctrl], "A"}, {[:ctrl], "X"}])
    assert Field.text(f) == ""
    f = after_(f, [{[:ctrl], "Z"}, {[:ctrl], "Z"}, {[:ctrl], "Z"}])
    assert Field.text(f) == text
    # The box is narrow now, so most lines have two rows, and the guess is wrong for them. The caret is still in the box.
    for keys <- [{[:ctrl], :end}, {[:ctrl], :home}] do
      {f, _} = Field.event(f, {:theme, :dark}, {0, 0, 200, 150}, 0)
      {f, _} = play(f, keys, {0, 0, 200, 150})
      {_, y, _, h} = caret(f)
      assert y >= 0 and y + h <= 150
    end
  end

  test "one line of 1 MB", %{font: font} do
    text = String.duplicate("some words of a very long line, ", 32_768)
    for wrap <- [true, false] do
      f = new(font, text: text, lines: true, wrap: wrap) |> after_({:theme, :dark})
      f = after_(f, [{[:ctrl], :end}, "!", {[:ctrl], :home}, "x", :down, {[:shift], :right}])
      assert Field.text(f) == "x" <> text <> "!"
      # From piece to piece, each place comes one time.
      {_, stop, _} = Tree.line(f.doc, 0) |> then(fn {start, line} -> {start, start + byte_size(line), line} end)
      assert f |> at(stop - 1) |> after_([:right, :right]) |> Field.selection() == {stop + 1, stop + 1}
      assert f |> at(stop + 1) |> after_([:left, :left]) |> Field.selection() == {stop - 1, stop - 1}
      assert f |> at(stop) |> after_(:backspace) |> Field.selection() == {stop - 1, stop - 1}
      assert f |> at(stop + 50) |> after_([{:mouse, :down, :left, 20, 30}, {:mouse, :up, :left, 20, 30}, {:mouse, :down, :left, 20, 30}, {:mouse, :up, :left, 20, 30}, {:mouse, :down, :left, 20, 30}]) |> Field.selection() == {0, byte_size(text) + 2}
    end
  end
end

# With a card: the form in the docs of `Vole.Field`, word for word.
# The clipboard of another program that holds it for a while. It has the name of the real one, so no other test runs beside it.
defmodule VoleTest.Clipboard do
  use GenServer
  def init(answers), do: {:ok, answers}
  def handle_call(_, _, [:stop | rest]), do: {:stop, :normal, rest}
  def handle_call(_, _, [answer | rest]), do: {:reply, answer, rest}
end

defmodule Vole.FieldWindowTest do
  use ExUnit.Case
  import VoleTest.Look, only: [wait: 1]
  alias Vole.Test.Fonts
  alias VoleTest.Compositor
  @skip Vole.TestSetup.skip()
  @files for {name, file} <- [dejavu: "DejaVuSans", emoji: "NotoColorEmoji-paints"], do: {name, File.read!(Path.join(__DIR__, "fonts/#{file}.ttf"))}

  defp color({w, _, pixels}, {x, y}), do: with(<<r, g, b, _>> <- binary_part(pixels, (y * w + x) * 4, 4), do: Base.encode16(<<r, g, b>>, case: :lower))
  # The events, and then the picture after them.
  defp give(pid, events), do: for(e <- events, do: send(pid, {:vole, e}))
  defp look(pid) do
    Process.sleep(20)
    if Process.info(pid, [:status, :message_queue_len]) == [status: :waiting, message_queue_len: 0], do: Vole.read(), else: look(pid)
  end

  test "run/2 asks a clipboard again that is busy, says when a copy failed, and lives when the clipboard ends" do
    Vole.TestSetup.no_demo()
    busy = {:error, :busy}
    for {answers, said} <- [{[busy, busy, :ok], :ok}, {List.duplicate(busy, 6), busy}, {[:stop], {:error, :no_clipboard}}, {[{:error, :no_input}], {:error, :no_input}}] do
      {:ok, pid} = GenServer.start(VoleTest.Clipboard, answers, name: Vole.Clipboard)
      # What stands behind the copy happens too.
      assert Vole.Field.run([{:copy, "one"}, {:wait, 0, :later}]) == said
      assert_receive {:vole, :later}
      if Process.alive?(pid), do: GenServer.stop(pid)
    end
    {:ok, pid} = GenServer.start(VoleTest.Clipboard, [busy, {:ok, "one"}, :stop], name: Vole.Clipboard)
    for _ <- 1..2, do: Vole.Field.run([{:paste, :f}])
    assert_receive {:vole, {:clipboard, :f, {:ok, "one"}}}, 1000
    assert_receive {:vole, {:clipboard, :f, {:error, :no_clipboard}}}, 1000
    refute Process.alive?(pid)
  end

  @tag skip: @skip
  test "a box with no room raises nothing, in the picture and in the tree" do
    Vole.TestSetup.no_demo()
    {:ok, _} = start_supervised(%{id: Narrow, start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: Narrow]]}, type: :supervisor})
    file = Path.join(__DIR__, "fonts/DejaVuSans.ttf")
    {:ok, _} = Vole.open(supervisor: Narrow, window: false, size: {60, 60}, fonts: %{reg: file, bold: file})
    font = Vole.Text.font!(file)
    events = [{:mouse, :down, :left, 5, 5}, {:mouse, :move, 30, 90}, {:mouse, :up, :left, 30, 90}, {:key, :down, :shift}, {:key, :down, :end}, {:key, :up, :shift}, {:wheel, :up_down, -1.0}, {:char, "a"},
              {:typing, %{delete: {0, 0}, insert: "", draft: "b", marks: [], caret: {1, 1}}}]
    for w <- [0, 1, 2, 3, 4, 12, 13, 20], h <- [0, 1, 4, 100], opts <- [[lines: true], [lines: true, wrap: false], []] do
      box = {5, 5, w, h}
      f = Vole.Field.new([font: font, focus: true, text: String.duplicate("one two ", 9) <> String.duplicate("\nx", 40)] ++ opts)
      f = Enum.reduce(events, f, fn event, f -> f |> Vole.Field.event(event, box) |> elem(0) end)
      assert :ok = Vole.show(Vole.Field.items(f, box))
      if f.lines, do: assert([_ | _] = Vole.Field.lines(f, box))
      # There is no input method here, and that is no error.
      assert :ok = Vole.Field.run([{:typing, nil}, {:typing, [kind: :text]}, {:cursor, :text}])
      assert %{nodes: _} = Vole.Access.Tree.check!({:window, :root, "W", [], [Vole.Field.access(f, box, "Text")]})
    end
  end

  @tag skip: @skip
  test "the form of the guide runs: two fields, Tab, a reader and a button" do
    Fonts.system(@files)
    Vole.TestSetup.no_demo()
    {:docs_v1, _, _, _, %{"en" => guide}, _, _} = Code.fetch_docs(Vole.Field)
    [program] = Regex.run(~r/^    defmodule Letter do\n.*?^    end\n/ms, guide)
    assert length(String.split(program, "\n", trim: true)) < 40
    Code.eval_string(program)
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    font = Path.join(__DIR__, "fonts/DejaVuSans.ttf")
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: {300, 208}, fonts: %{reg: font, bold: font}, layer: System.get_env("VOLE_LAYER") == "1")
    # The tree of the form is right also when a reader is there.
    for {last, reason} <- [{{:mouse, :down, :left, 30, 170}, :button}, {{:key, :down, :enter}, :enter}, {{:access, :press, :send}, :reader}, {{:key, :down, :space}, :space}] do
      form = Task.async(Letter, :main, [])
      # The name has the focus and the caret, and the button is blue.
      picture = look(form.pid)
      assert {color(picture, {25, 170}), color(picture, {150, 41}), color(picture, {150, 105})} == {"1a66c9", "1a66c9", "ffffff"}
      give(form.pid, for(c <- String.codepoints("Åsa 👋"), do: {:char, c}) ++ [{:key, :down, :tab}, {:char, "a"}, {:mouse, :move, 40, 50}, {:char, "@"}])
      picture = look(form.pid)
      assert {color(picture, {150, 41}), color(picture, {150, 105})} == {"ffffff", "1a66c9"}
      # A second Tab goes to the button, and it gets an edge.
      if reason == :space do
        give(form.pid, [{:char, " "}, {:key, :down, :space}, {:key, :down, :backspace}, {:key, :down, :tab}])
        picture = look(form.pid)
        assert {color(picture, {65, 156}), color(picture, {150, 105})} == {"1f1f1f", "ffffff"}
      end
      # The person sends the form with the last syllable still open in the input method.
      draft = if reason == :space, do: "", else: "녕"
      if draft != "", do: give(form.pid, [{:typing, %{delete: {0, 0}, insert: "안", draft: draft, marks: [], caret: {3, 3}}}])
      give(form.pid, [last])
      mail = if draft == "", do: "a@", else: "a@안녕"
      assert {reason, Task.await(form)} == {reason, [name: "Åsa 👋", mail: mail]}
      # It ends with the task, or here.
      try do Supervisor.stop(Letter) catch :exit, _ -> :ok end
    end
    Vole.close()
  end

  @tag skip: @skip
  test "the editor of the guide runs: numbers, words in quotes, and a comment over many lines" do
    Fonts.system(@files)
    Vole.TestSetup.no_demo()
    {:docs_v1, _, _, _, %{"en" => guide}, _, _} = Code.fetch_docs(Vole.Field)
    [program] = Regex.run(~r/^    defmodule Pad do\n.*?^    end\n/ms, guide)
    Code.eval_string(program)
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    font = Path.join(__DIR__, "fonts/DejaVuSans.ttf")
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: {640, 400}, fonts: %{reg: font, bold: font}, layer: System.get_env("VOLE_LAYER") == "1")
    text = "say /* one\n" <> String.duplicate("two\n", 1000) <> "three */ \"four\" five"
    pad = Task.async(Pad, :main, [text])
    # The colors in the rows of a picture: green for a comment, red for words in quotes, and dark for the rest.
    seen = fn {w, h, pixels} ->
      line = 19
      for row <- 0..div(h - 7, line)//1 do
        found = for y <- (6 + row * line)..(5 + (row + 1) * line)//1, y < h, <<r, g, b, _ <- binary_part(pixels, (y * w + 60) * 4, 500 * 4)>>, uniq: true, do: cond(do: (g > r + 80 and g > b + 30 -> :green; r > g + 80 and r > b + 80 -> :red; r < 60 and g < 60 and b < 60 -> :dark; true -> nil))
        Enum.sort(found -- [nil])
      end
    end
    assert [[:dark, :green], [:green], [:green] | _] = seen.(look(pad.pid))
    give(pad.pid, [{:key, :down, :ctrl}, {:key, :down, :end}, {:key, :up, :ctrl}])
    # The first row is one that the edge cuts, so this looks at the numbers of the whole picture.
    end_of = fn picture -> picture |> seen.() |> List.flatten() |> Enum.uniq() |> Enum.sort() end
    assert end_of.(look(pad.pid)) == [:dark, :green, :red]
    # Without its start there is no comment, and with it, the line below has its color again.
    give(pad.pid, [{:access, :select, :pad, {4, 6}}, {:key, :down, :delete}])
    assert [[:dark], [:dark], [:dark] | _] = seen.(look(pad.pid))
    give(pad.pid, [{:char, "/"}, {:char, "*"}, {:key, :down, :enter}])
    # The caret is in the second row.
    assert [[:dark, :green], [:dark, :green], [:green] | _] = seen.(look(pad.pid))
    give(pad.pid, [:close])
    assert Task.await(pad) == String.replace_prefix(text, "say /* one", "say /*\n one")
    try do Supervisor.stop(Pad) catch :exit, _ -> :ok end
    Vole.close()
  end

  # What the editor of the next test calls in the place of `Vole.theme/0` and `Vole.access/2`.
  def theme, do: Application.get_env(:vole, :editor_theme, :light)
  def tree(name, tree) do
    :ok = Vole.access(name, tree, always: true)
    send(:editor_test, {:tree, tree})
  end

  test "the editor: numbers, colors in both themes, the size of the letters and the menu" do
    folder = Path.join(System.tmp_dir!(), "vole-field-#{System.pid()}-#{System.unique_integer([:positive])}")
    File.mkdir_p!(folder)
    Fonts.system(@files)
    Vole.TestSetup.no_demo()
    Process.register(self(), :editor_test)
    on_exit(fn -> Application.delete_env(:vole, :editor_theme); File.rm_rf!(folder) end)
    File.write!(Path.join(folder, "a.txt"), "say \"one\" two\n" <> String.duplicate("line\n", 97) <> "end")
    File.write!(Path.join(folder, "b.txt"), "\"b\"")
    source = File.read!("demo/editor.exs") |> String.replace(~r/^Editor\.main.*$/m, "") |> String.replace("Vole.theme()", "Vole.FieldWindowTest.theme()") |> String.replace("Vole.access(", "Vole.FieldWindowTest.tree(")
    Code.eval_string(source)
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    font = Path.join(__DIR__, "fonts/DejaVuSans.ttf")
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: {700, 400}, fonts: %{reg: font, bold: font}, layer: System.get_env("VOLE_LAYER") == "1")
    editor = spawn_link(fn -> apply(Editor, :main, [folder]) end)
    # The picture, and the last tree as {the line, the text, the entries of the menu that do something, or nil}.
    see = fn events ->
      give(editor, events)
      picture = look(editor)
      {:window, :root, "Editor", [], nodes} = last_tree(nil)
      [place] = for {:status, :place, text, _} <- nodes, do: text
      [text] = for {:text_field, _, _, o} <- nodes, do: o[:text]
      rows = for {:menu, :menu, "Edit", _, rows} <- nodes, do: for({:menu_item, {:menu, what}, _, o} <- rows, not o[:disabled], do: what)
      {picture, place, text, List.first(rows)}
    end
    # The first and the last place from left to right in a part of the picture that has such a color.
    span = fn {w, _, pixels}, {x, y, wide, high}, color? ->
      for row <- y..(y + high - 1), at <- x..(x + wide - 1), <<r, g, b, _>> = binary_part(pixels, (row * w + at) * 4, 4), color?.(r, g, b), reduce: nil, do: (nil -> {at, at}; {from, to} -> {min(from, at), max(to, at)})
    end
    red = fn r, g, b -> r > g + 40 and r > b + 40 end
    gray = fn r, g, b -> abs(r - 0x80) < 12 and r == g and g == b end
    ctrl = fn key -> [{:key, :down, :ctrl}, {:key, :down, key}, {:key_at, :down, key}, {:key, :up, :ctrl}] end

    {first, "Line 1 of 99", _, nil} = see.([{:size, 700, 400}])
    # The number 1 ends at the right side of its room of two digits, and the text starts at 180 + 24 + 18.
    {_, right} = span.(first, {180, 6, 42, 19}, gray)
    assert right in 206..209
    {from, to} = span.(first, {222, 6, 400, 19}, red)
    assert from in 250..265 and to in 285..305
    # One more line has three digits, so the text goes 9 pixels to the right.
    {more, "Line 100 of 100", _, nil} = see.(ctrl.(:end) ++ [{:key, :down, :enter}])
    {_, right} = span.(more, {180, 6, 51, 380}, gray)
    assert right in 215..218

    # The menu. Its entries do what the keys do, and a gray one leaves it open.
    {menu, _, _, [:undo, :paste]} = see.([{:mouse, :down, :right, 690, 390}])
    # It stays inside of the window: Undo is at 580, 260, and Redo below it is gray.
    dark = fn r, _, _ -> r < 0x50 end
    assert span.(menu, {590, 295, 100, 15}, gray) != nil and span.(menu, {590, 295, 100, 15}, dark) == nil and span.(menu, {590, 266, 100, 15}, dark) != nil
    {_, "Line 100 of 100", _, [:undo, :paste]} = see.([{:mouse, :down, :left, 600, 300}])
    {_, "Line 99 of 99", _, nil} = see.([{:mouse, :down, :left, 600, 270}, {:mouse, :up, :left, 600, 270}])
    {_, _, _, [:redo, :paste]} = see.([{:mouse, :down, :right, 300, 100}])
    {_, "Line 100 of 100", _, nil} = see.([{:access, :press, {:menu, :redo}}])
    # A click beside it only closes it, and so does Escape.
    for close <- [{:mouse, :down, :left, 20, 40}, {:key, :down, :escape}], do: assert({_, "Line 100 of 100", _, nil} = see.([{:mouse, :down, :right, 300, 100}, close]))

    # Another theme and another size count for the files that do not show too, and for those that open later.
    Application.put_env(:vole, :editor_theme, :dark)
    {dark, _, _, nil} = see.(ctrl.(:home) ++ [{:theme, :dark}])
    # The red of the dark theme has more light than that of the light one.
    assert span.(dark, {231, 6, 400, 19}, fn r, g, b -> r > 180 and g > 120 and b > 90 and r > b + 60 end) != nil
    {big, _, _, nil} = see.(List.flatten(List.duplicate(ctrl.("="), 8)))
    {from_big, to_big} = span.(big, {231, 6, 400, 28}, red)
    assert_in_delta to_big - from_big, 1.5 * (to - from), 3
    {b, "Line 1 of 1", "\"b\"", nil} = see.([{:mouse, :down, :left, 20, 40}, {:mouse, :up, :left, 20, 40}])
    assert {_, _} = span.(b, {213, 6, 400, 28}, red)
    {_, _, _, nil} = see.(List.flatten(List.duplicate(ctrl.({:pad, "-"}), 8)))
    {again, "Line 1 of 100", _, nil} = see.([{:mouse, :down, :left, 20, 10}, {:mouse, :up, :left, 20, 10}])
    {from_again, to_again} = span.(again, {231, 6, 400, 19}, red)
    assert_in_delta to_again - from_again, to - from, 2
    Process.unlink(editor)
    ref = Process.monitor(editor)
    # The first file has a change, so the editor asks once.
    give(editor, [:close, :close])
    assert_receive {:DOWN, ^ref, _, _, _}, 5000
    # It has closed Vole too.
    try do Supervisor.stop(Editor) catch :exit, _ -> :ok end
  end
  defp last_tree(tree), do: (receive do {:tree, new} -> last_tree(new) after 0 -> tree end)

  # ---- demo/editor.exs with a made-up compositor, which sends the keys, the mouse and the input method. So the clipboard is that of no person.

  @globals [{"wl_compositor", 6}, {"wl_shm", 1}, {"xdg_wm_base", 6}, {"wl_seat", 9}, {"zxdg_decoration_manager_v1", 1}, {"wp_cursor_shape_manager_v1", 1}, {"wl_data_device_manager", 3}, {"zwp_text_input_manager_v3", 1}]
  # The numbers of Linux + 8.
  @codes %{"1" => 10, "2" => 11, "a" => 38, "c" => 54, "f" => 41, "g" => 42, "s" => 39, "v" => 55, "w" => 25, enter: 36, home: 110, end: 115, right: 114, down: 116, shift: 50, ctrl: 37}
  @signs %{enter: "Return", home: "Home", end: "End", right: "Right", down: "Down", shift: "Shift_L", ctrl: "Control_L"}
  @keymap """
  xkb_keymap {
    xkb_keycodes { minimum = 8; maximum = 255; #{for {k, n} <- @codes, do: "<#{String.upcase("#{k}")}> = #{n}; "} };
    xkb_types {
      type "ONE_LEVEL" { modifiers = none; level_name[Level1] = "Any"; };
      type "TWO_LEVEL" { modifiers = Shift; map[Shift] = Level2; level_name[Level1] = "Base"; level_name[Level2] = "Shift"; };
    };
    xkb_compatibility { interpret Any+AnyOf(all) { action = SetMods(modifiers=modMapMods,clearLocks); }; };
    xkb_symbols {
      #{for {k, _} <- @codes, is_binary(k), do: "key <#{String.upcase(k)}> { type = \"TWO_LEVEL\", [ #{k}, #{String.upcase(k)} ] };"}
      #{for {k, sign} <- @signs, do: "key <#{String.upcase("#{k}")}> { type = \"ONE_LEVEL\", [ #{sign} ] };"}
    };
  };
  """ <> <<0>>

  defp press(server, key) do
    {mods, key} = if is_tuple(key), do: key, else: {[], key}
    mask = Enum.sum(for m <- mods, do: %{shift: 1, ctrl: 4}[m])
    send_key = &Compositor.event(server, "wl_keyboard", "key", [1, 0, @codes[&1] - 8, &2])
    for m <- mods, do: send_key.(m, 1)
    Compositor.event(server, "wl_keyboard", "modifiers", [1, mask, 0, 0, 0])
    send_key.(key, 1); send_key.(key, 0)
    for m <- mods, do: send_key.(m, 0)
    Compositor.event(server, "wl_keyboard", "modifiers", [1, 0, 0, 0, 0])
  end

  # The editor in a BEAM of its own, with the two files a.txt and b.txt.
  defp editor do
    folder = Path.join(System.tmp_dir!(), "vole-field-#{System.pid()}-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(folder) end)
    File.mkdir_p!(Path.join(folder, "texts"))
    File.mkdir_p!(Path.join(folder, "fonts"))
    for {name, bytes} <- @files, do: File.write!(Path.join(folder, "fonts/#{name}.ttf"), bytes)
    for {name, text} <- [a: "one\r\n", b: "word\n" <> String.duplicate("line\n", 2000) <> "word"], do: File.write!(Path.join(folder, "texts/#{name}.txt"), text)
    file = &File.read!(Path.join(folder, "texts/#{&1}.txt"))
    server = Compositor.start(Path.join(folder, "w"), @globals, draws: true)
    peer = Compositor.Peer.start({Client, elem(Code.compile_string("defmodule Client do end") |> hd(), 1)}, folder, "w")
    for {name, value} <- [XDG_DATA_HOME: folder, XDG_CACHE_HOME: folder, FONTCONFIG_FILE: "/nowhere"], do: :ok = :peer.call(peer, System, :put_env, ["#{name}", value])
    {:ok, _} = :peer.call(peer, Application, :ensure_all_started, [:elixir])
    :ok = :peer.call(peer, System, :argv, [[Path.join(folder, "texts")]])
    editor = :peer.call(peer, Kernel, :spawn, [Code, :require_file, [Path.expand("../demo/editor.exs", __DIR__)]])
    # It listens to its window from here on.
    wait(fn -> :peer.call(peer, Process, :info, [editor, :current_function]) == {:current_function, {Editor, :loop, 1}} end)
    [window] = Compositor.objects(server, "wl_surface")
    Compositor.event(server, "wl_seat", "capabilities", [3])
    wait(fn -> Compositor.objects(server, "wl_keyboard") != [] end)
    File.write!(Path.join(folder, "keymap"), @keymap)
    Compositor.event(server, "wl_keyboard", "keymap", [1, 0, byte_size(@keymap)], Path.join(folder, "keymap"))
    enter = &Compositor.event(server, "wl_keyboard", "enter", [1, &1, ""])
    mouse = &Compositor.event(server, "wl_pointer", &1, &2)
    enter.(window)
    # A click on a file of the list, and then the mouse is over the text.
    open = fn y -> mouse.("enter", [1, window, 20, y]); mouse.("button", [2, 0, 0x110, 1]); mouse.("button", [2, 0, 0x110, 0]); mouse.("motion", [0, 400, 100]); mouse.("frame", []) end
    %{folder: folder, file: file, server: server, peer: peer, editor: editor, window: window, enter: enter, open: open}
  end

  @tag skip: @skip || (:os.type() != {:unix, :linux} && "the made-up compositor is for Wayland")
  test "the editor keeps the text: a change by another program, a file that changes in one step, a Ctrl that comes up elsewhere, and the end of the window" do
    %{folder: folder, file: file, server: server, peer: peer, editor: editor, open: open} = editor()
    text = "word\n" <> String.duplicate("line\n", 2000) <> "word"
    path = Path.join(folder, "texts/b.txt")
    old = Path.join(folder, "old")
    File.ln!(path, old)
    File.chmod!(path, 0o600)
    # Ctrl goes down in one file and comes up in the other one.
    open.(40)
    Compositor.event(server, "wl_keyboard", "key", [1, 0, @codes.ctrl - 8, 1])
    open.(10)
    Compositor.event(server, "wl_keyboard", "key", [1, 0, @codes.ctrl - 8, 0])
    open.(40)
    press(server, "a")
    press(server, {[:ctrl], "s"})
    wait(fn -> file.(:b) == "a" <> text end)
    # The old file is another one, so no moment has a half of the text.
    assert File.read!(old) == text and Bitwise.band(File.stat!(path).mode, 0o777) == 0o600
    File.write!(path, "other")
    press(server, "a")
    press(server, {[:ctrl], "s"})
    Process.sleep(500)
    assert file.(:b) == "other"
    press(server, {[:ctrl], "s"})
    wait(fn -> file.(:b) == "aa" <> text end)
    press(server, "s")
    Process.sleep(300)
    Compositor.stop(server)
    wait(fn -> not :peer.call(peer, Process, :alive?, [editor]) end)
    :peer.stop(peer)
    assert file.(:b) == "aa" <> text and File.read!(path <> ".unsaved") == "aas" <> text
    assert Enum.sort(File.ls!(Path.join(folder, "texts"))) == ["a.txt", "b.txt", "b.txt.unsaved"]
  end

  @tag skip: @skip || (:os.type() != {:unix, :linux} && "the made-up compositor is for Wayland")
  test "the editor: a file, a selection, copy and paste, a draft, a word to find and the end" do
    %{file: file, server: server, peer: peer, editor: editor, window: window, enter: enter, open: open} = editor()

    # A click opens the second file, and over the text the mouse has the shape for text (9).
    open.(40)
    assert_receive {:request, "wp_cursor_shape_device_v1", "set_shape", [_, 9]}, 5000
    # The input method hears of the text before the click.
    assert_receive {:request, "zwp_text_input_manager_v3", "get_text_input", _}, 5000
    Compositor.event(server, "zwp_text_input_v3", "enter", [window])
    assert_receive {:request, "zwp_text_input_v3", "set_surrounding_text", ["word\n" <> _, 0, 0]}, 5000

    # Type, select and copy, and another program gets the copy.
    for key <- ["a", {[:shift], "w"}, {[:shift, :ctrl], :home}, {[:ctrl], "c"}], do: press(server, key)
    assert_receive {:request, "wl_data_device", "set_selection", _}, 5000
    {read, write} = Vole.Pipe.open()
    Compositor.event(server, "wl_data_source", "send", ["text/plain;charset=utf-8", 0], write)
    assert Vole.Pipe.read(read, 100) == {:ok, "aW"}
    # A paste of this copy, and then one from another program.
    for key <- [{[:ctrl], :end}, {[:ctrl], "v"}], do: press(server, key)
    save = fn text ->
      # The paste comes from another process, so it can be later than the key.
      wait(fn -> press(server, {[:ctrl], "s"}); Process.sleep(50); file.(:b) == text end)
    end
    lines = String.duplicate("line\n", 2000)
    save.("aWword\n" <> lines <> "wordaW")
    Compositor.event(server, "wl_data_device", "data_offer", [{:new, "wl_data_offer"}])
    Compositor.event(server, "wl_data_offer", "offer", ["text/plain;charset=utf-8"])
    Compositor.event(server, "wl_data_source", "cancelled")
    Compositor.event(server, "wl_data_device", "selection", [0xFF000000])
    press(server, {[:ctrl], "v"})
    assert_receive {:request, "wl_data_offer", "receive", [_, fd]}, 5000
    Vole.Pipe.write(fd, "é\r\n")
    save.("aWword\n" <> lines <> "wordaWé\n")

    # What the input method still has open is saved too.
    say = &Compositor.event(server, "zwp_text_input_v3", &1, &2)
    say.("preedit_string", ["にほ", 6, 6]); say.("done", [1])
    save.("aWword\n" <> lines <> "wordaWé\nにほ")

    # The second window finds the word, first at the end of the text and then from its start.
    press(server, {[:ctrl], "f"})
    second = wait(fn -> Compositor.objects(server, "wl_surface") |> Enum.find(&(&1 != window)) end)
    [main, find] = server |> Compositor.objects("xdg_toplevel") |> Enum.sort()
    Compositor.event(server, "wl_keyboard", "leave", [1, window]); enter.(second)
    for key <- [{[:shift], "w"}, :enter], do: press(server, key)
    Compositor.event(server, {"xdg_toplevel", find}, "close")
    assert_receive {:request, "xdg_toplevel", "destroy", []}, 5000
    enter.(window)
    press(server, "s")
    save.("asword\n" <> lines <> "wordaWé\nにほ")

    # Ctrl+G and 2 go to the second line.
    press(server, {[:ctrl], "g"})
    second = wait(fn -> Compositor.objects(server, "wl_surface") |> Enum.find(&(&1 != window)) end)
    Compositor.event(server, "wl_keyboard", "leave", [1, window]); enter.(second)
    for key <- ["2", :enter], do: press(server, key)
    Compositor.event(server, "wl_keyboard", "leave", [1, second]); enter.(window)
    press(server, "w")
    save.("asword\nw" <> lines <> "wordaWé\nにほ")

    # Cut and paste in the menu of the right button (0x111) at 400, 100. Each entry has 28 pixels.
    press(server, {[:shift], :home})
    pick = fn n ->
      for {button, y} <- [{0x111, 100}, {0x110, 114 + 28 * n}], do: (Compositor.event(server, "wl_pointer", "motion", [0, 400 + n, y]); for(down <- [1, 0], do: Compositor.event(server, "wl_pointer", "button", [2, 0, button, down])))
      Compositor.event(server, "wl_pointer", "frame", [])
    end
    pick.(2)
    save.("asword\n" <> lines <> "wordaWé\nにほ")
    for _ <- 1..2, do: pick.(4)
    save.("asword\nww" <> lines <> "wordaWé\nにほ")

    # It does not lose a change without a word.
    press(server, "a")
    Compositor.event(server, {"xdg_toplevel", main}, "close")
    Process.sleep(300)
    assert :peer.call(peer, Process, :alive?, [editor])
    Compositor.event(server, {"xdg_toplevel", main}, "close")
    wait(fn -> not :peer.call(peer, Process, :alive?, [editor]) end)
    assert :peer.call(peer, Process, :whereis, [Vole]) == nil
    :peer.stop(peer)
    assert file.(:b) == "asword\nww" <> lines <> "wordaWé\nにほ"
    assert file.(:a) == "one\r\n"
  end
end
