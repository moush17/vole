defmodule Vole.Field do
  @moduledoc """
  A place where a person writes text: a search box, a form, or an editor of 100,000 lines. It is a value and not a process. The program keeps it, gives it each event of its window, and does what
  comes back:

      field = Vole.Field.new(id: :page, text: File.read!("notes.txt"), lines: true, focus: true)
      box = {20, 50, 760, 500}

      receive do
        {:vole, event} ->
          {field, todo} = Vole.Field.event(field, event, box)
          Vole.Field.run(todo)
          Vole.show(Vole.Field.items(field, box, theme: Vole.theme()))
          Vole.access(:main, {:window, :root, "Notes", [], [Vole.Field.access(field, box, "Text")]})
      end

  All rules are in `event/3`: the keys, the mouse, the input method, the clipboard, the undo and what a screen reader wants. It draws nothing and calls no window, so a test needs none.
  `run/2` does what the window has to do then, `items/3` is the picture, and `access/3` is the node for a screen reader.

  A program does these five steps after each event, also when the mouse only moved. `Vole.show/2` draws nothing for the items of the last time, and `Vole.access/2` tells nobody the same tree again.
  `box` is the place of the field in the window: `{x, y, width, height}` in the numbers of the picture. These are pixels, or units with `scale: true` of `Vole.open/1`. It can be another one each time, such as after `{:size, w, h}`.

  Below is a form that you can copy. `demo/editor.exs` is an editor for the files of a folder, with a second window to find a word. Start it with `mix run demo/editor.exs`.

  ## What the program does then

  `run/2` does all of this. `todo` is a list, and these are its entries, in their order, for a program that wants to do one of them in its own way. `id` is the `id:` of the field.

  | Entry | What to do |
  |---|---|
  | `{:copy, text}` | `Vole.copy(text: text)` |
  | `{:paste, id}` | read the clipboard with `Vole.paste(:text)` and give the field the event `{:clipboard, id, result}`, also for an error. It can wait for another program, so do it in another process |
  | `{:typing, options}` | `Vole.typing(window, options)`. The options can be nil |
  | `{:cursor, shape}` | `Vole.set(window, cursor: shape)`. It is `:text` or `:arrow` |
  | `{:wait, ms, event}` | give the field this event after so many milliseconds |
  | `{:changed, id}` | the text is a new one now. `changes/1` says what changed |
  | `{:leave, :next}`, `{:leave, :prev}` | the person wants to go to the next field or to the one before. `form/3` does it itself |

  Give the field all events of its window, also when it does not have the focus. It hears then which keys are down and where the mouse is. An event that is not for the field changes nothing.
  For a field that does not show for a while, such as that of another file, use `form/3` also with one field: it gives it the keys that count.
  Enter is not for a field of one line, and no field takes Escape, so the program sees to them.

  ## A form

  `form/3` is `event/3` for a list of fields, each with its id. A click or Tab moves the focus, and Tab comes back to the first field after the last one. The button is no field, so the list has only
  `true` or `false` for it: does it have the focus? This is a whole program, and `Letter.main()` gives what the person wrote:

      defmodule Letter do
        alias Vole.Field
        @boxes %{name: {20, 40, 260, 32}, mail: {20, 104, 260, 32}, send: {20, 156, 90, 32}}

        def main do
          {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Letter)
          {:ok, _} = Vole.open(supervisor: Letter, title: "Letter", size: {300, 208}, scale: true)
          loop(name: Field.new(id: :name, max: 1000, focus: true), mail: Field.new(id: :mail, max: 1000, kind: :email), send: false)
        end

        defp loop(fields) do
          show(fields, Vole.theme())
          button = fields[:send]
          receive do
            {:vole, :close} -> nil
            {:vole, {:key, :down, key}} when key == :enter or (key == :space and button) -> done(fields)
            {:vole, {:mouse, :down, :left, x, y}} when x in 20..109 and y in 156..187 -> done(fields)
            {:vole, {:access, :press, :send}} -> done(fields)
            {:vole, event} ->
              {fields, todo} = Field.form(fields, event, @boxes)
              Field.run(todo)
              loop(fields)
          end
        end

        # What the input method still has open is a part of the text only after focus/3.
        defp done(fields), do: for({id, %Field{} = f} <- fields, do: {id, f |> Field.focus(false, @boxes[id]) |> elem(0) |> Field.text()})

        defp show(fields, theme) do
          {back, text} = if theme == :dark, do: {"2b2b2b", "e8e8e8"}, else: {"f3f3f3", "1f1f1f"}
          names = [{:name, "Name", 32}, {:mail, "Mail", 96}]
          words = for {_, name, y} <- names, do: {:text, 20, y, 14, text, name, []}
          edge = if fields[:send], do: [stroke: {2, text}], else: []
          button = [{:rect, 20, 156, 90, 32, [fill: "1a66c9", radius: 4] ++ edge}, {:text, 47, 177, 15, "ffffff", "Send", []}]
          boxes = for {id, _, _} <- names, do: Field.items(fields[id], @boxes[id], theme: theme)
          Vole.show([{:rect, 0, 0, 300, 208, fill: back}, words, button, boxes])
          nodes = for {id, name, _} <- names, do: Field.access(fields[id], @boxes[id], name)
          Vole.access(:main, {:window, :root, "Letter", [], nodes ++ [{:button, :send, "Send", [box: @boxes.send, focus: fields[:send]]}]})
        end
      end

  ## An editor

  An editor needs line numbers and colors. `lines/2` says which lines show and where, and `spans:` in `new/1` is a function that gives the colors of a line. This program has both, with a comment that can go over
  many lines, and `Pad.main("say /* one\\ntwo */ \\"three\\"")` gives the text at the end:

      defmodule Pad do
        alias Vole.Field

        def main(text) do
          {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Pad)
          {:ok, _} = Vole.open(supervisor: Pad, title: "Pad", size: {640, 400}, scale: true)
          loop(colors(Field.new(id: :pad, text: text, lines: true, wrap: false, focus: true)))
        end

        defp loop(field) do
          show(field, box(field), Vole.theme())
          receive do
            {:vole, :close} -> field |> Field.focus(false, box(field)) |> elem(0) |> Field.text()
            {:vole, event} ->
              {field, todo} = Field.event(field, event, box(field))
              Field.run(todo)
              loop(if({:changed, :pad} in todo, do: colors(field), else: field))
          end
        end

        # The numbers get more room when there are more of them.
        defp box(field), do: with({count, _} <- Field.line(field, :last), left <- 24 + 9 * length(Integer.digits(count)), do: {left, 0, 640 - left, 400})

        defp colors(field) do
          # A comment without an end goes to the end of the text.
          comments = for [{at, size}] <- Regex.scan(~r{/\\*.*?(?:\\*/|\\z)}s, Field.text(field), return: :index), do: {place(field, at), place(field, at + size)}
          Field.set(field, spans: fn line, number ->
            words = for [{at, size}] <- Regex.scan(~r/"[^"]*"/, line, return: :index), do: {at, at + size, color: "c0504d"}
            # Where two meet, the later one in the list wins.
            words ++ for {{first, from}, {last, to}} <- comments, number in first..last, do: {if(number == first, do: from, else: 0), if(number == last, do: to, else: byte_size(line)), color: "2e8b57"}
          end)
        end
        defp place(field, byte), do: with({number, start} <- Field.line(field, byte), do: {number, byte - start})

        defp show(field, {left, y, _, h} = box, theme) do
          numbers = for line <- Field.lines(field, box), do: {:text, 12, line.baseline, 14, "808080", "\#{line.number}", []}
          back = if theme == :dark, do: "2b2b2b", else: "f3f3f3"
          Vole.show([{:rect, 0, 0, 640, 400, fill: back}, {:group, [clip: {:rect, 0, y, left, h}], numbers}, Field.items(field, box, theme: theme, colors: [edge: nil, focus: nil])])
          Vole.access(:main, {:window, :root, "Pad", [], [Field.access(field, box, "Text")]})
        end
      end

  The function of `spans:` sees one line, and a comment can start 1,000 lines above it. So `colors/1` looks for the comments in all of the text after each change, and `set/2` gives the field a function that knows them.
  Only the lines that show are asked again, and those with the same colors as before keep their layout. In a text of 3.5 MB with 4,000 comments, this takes about 40 ms. When that is too long for each letter, look for them
  in another process, and call `set/2` when its answer comes. Until then, the field shows the colors of before.

  `event/3` asks for the line that the person changes, and the program hears of the change after that. So the function can have places that are too old for the line. The field cuts those behind its end, and the picture after `set/2` is right.

  For the rest of an editor:

  - a menu: `undo/1`, `redo/1`, `cut/1`, `copy/1` and `paste/1` do what the keys do, and `can?/2` says which of them do something now
  - a larger text, another font, or lines that do not wrap: `set/2`. The undo, the selection and the place stay
  - the line and the column of the caret: `line/2`
  - a jump to a line by its number: `byte/2` and `select/2`
  - a copy of the text in another program, such as a language server: `changes/1`

  ## The text

  Places are bytes, as in `Vole.Text`, and the field never puts a caret inside of a letter. A text that is not UTF-8 raises an `ArgumentError`, and a program that reads old files turns them into UTF-8 first.
  The line ends of a file stay as they are. CR LF is one place for the caret, and a new line gets the line end that the text has already.

  What a person writes or pastes loses its control characters but tab and line ends. `new/1` and `replace/3` keep them, so a file does not change when a person opens and saves it.

  The field is made for 200 MB of text. A line of more than 4 KB is on the screen in pieces of about 3 KB, and each piece starts a new row. The text has no line end there. In a field of one line
  the time of a key grows with the text, so give it a `max:` when a stranger can fill it.
  """
  alias Vole.Field.{Text, Undo}
  alias Vole.Names
  alias Vole.Text, as: Rows
  alias Vole.Text.{Shape, Unicode}

  # The bar to scroll at the right side, the least height of its handle, and the milliseconds between two moves while the mouse holds a selection outside of the box.
  @bar 12
  @handle 24
  @tick 50
  # A text over this comes to a reader only in part, as in Vole.Access.Text.
  @part 262_144
  # Two clicks are one after the other within so many milliseconds and pixels. @bar, @handle and @near are for a scale of 1.
  @again 500
  @near 4
  # Vole.typing/2 takes so many bytes of each side, and so many of a selection.
  @side 1900
  @most 4000
  # The layouts that stay: two halves, each with so many lines or bytes.
  @kept 250
  @heavy 1_000_000
  # A line of so many bytes can be a piece of a longer one. One over @whole has no spans.
  @piece 1024
  @whole 65_536
  @ends Text.ends()
  @kinds [:text, :password, :number, :url, :email]
  # What set/2 can change, with the kind.
  @sets [:max, :font, :size, :direction, :wrap, :read_only, :tab, :pad, :scale, :spans]
  @takes %{spans: "a function with the text of a line, or with that and its number, or nil", kind: "one of #{inspect(@kinds)}", max: "a whole number of bytes, or nil", tab: ":insert or :leave", pad: "a number that is not under 0", scale: "a number over 0"}
  # The caret shows and hides for so long each. After @idle with no change it stays, so a window that nobody uses draws nothing.
  @blink 500
  @idle 10_000
  # A text over this gives a screen reader only the lines around the caret, from borders that stay while the person writes.
  @far 131_072
  @themes %{
    light: %{text: "1f1f1f", hint: "6b6b6b", back: "ffffff", edge: "858585", focus: "1a66c9", select: "b5d5ff", caret: "1f1f1f", bar: "858585"},
    dark: %{text: "e8e8e8", hint: "a0a0a0", back: "1e1e1e", edge: "808080", focus: "6aa9ff", select: "264f78", caret: "ffffff", bar: "808080"}
  }
  @modifiers [:shift, :ctrl, :alt, :windows]

  # caret is {byte, side} and anchor the byte at the other end of the selection. top is {line, pixels of it above the box} and left the pixels at the left of the box.
  # box is that of the last time when all below it was right, or nil. width is that of the layouts. view has what shows, [{x, y, layout, byte}] in pixels of the window. told and shape went to the window last.
  # pasting has {edits, selection} of each paste that did not come yet, the oldest first.
  # hold is what the first row had before set/2, {byte in the layout of the line, part of the row above the box}, or nil. asked grows when spans: is a new function, so all lines are asked again.
  # changes has what the last change of the text was, the newest first, and stale says that the next change starts a new list.
  # lit is the time of the last change that a person sees at the caret, dark says that the caret hides now, and blinking is the time at which the {:wait, ...} for it ends, or nil.
  @derive {Inspect, only: [:id, :kind, :focus]}
  defstruct [:id, :doc, :font, :size, :line, :wrap, :direction, :kind, :lines, :max, :read_only, :tab, :pad, :scale, :focus, :undo, :eol, :box, :want, :draft, :mouse, :press, :told, :width, :spans, :hold,
             caret: {0, :before}, anchor: 0, top: {0, 0}, left: 0, active: true, mods: [], click: {0, -@again, {0, 0}}, shape: :arrow, view: [], layouts: {%{}, %{}, 0}, reveal: false, ticking: false,
             edits: 0, lit: nil, dark: false, blinking: nil, pasting: [], todo: [], asked: 0, changes: [], stale: true]

  @doc """
  A new field.

  - `text: ""`: UTF-8
  - `lines: false`: true for a text with more than one line. A field of one line takes the line ends out of each text that it gets
  - `id:`: any term, and without it a reference that no other field has. It is in `todo`, and it is the id of the node in `Vole.access/2`. `form/3` gives each field the one of its list
  - `focus: false`: true when the keys go to it from the start
  - `font: :default`, `size: 16`, `direction: :auto`: as in `Vole.Text.layout/2`. The direction counts for each line
  - `wrap: true`: a line that is too long goes on in the next row. A field of one line does not wrap
  - `kind: :text`: `:password`, `:number`, `:url` or `:email`, for the input method. The field does not check what a person writes. A `:password` has one line, shows dots, and gives no
    text to the clipboard or the input method
  - `max: nil`: the most bytes that a person can write. What is too much of a paste stays out
  - `read_only: false`: true for a text that a person can select and copy only
  - `tab: :insert`: Tab writes a tab, and Shift and Tab leave the field. `:leave`: Tab leaves too. A field of one line, and one to read only, always has `:leave`
  - `pad: 6`: the pixels or units between the box and the text
  - `scale: 1.0`: only for a window without `scale: true`. It is 2.0 for a screen that shows all things at 200 %, as `scale` in `Vole.screens/0`. The bar to scroll is wider then, and two clicks can be further apart. The field takes the event `{:scale, s}`
    by itself. `size:`, `pad:` and the box are real pixels there. In a window with `scale: true` all of the field has the right size by itself, so do not give it. Its caret and its border can be soft at 125 % and 150 %
  - `spans: nil`: the looks for parts of the text, such as the colors of a program. It is a function that gets the text of a line and gives `[{from, to, look}]`, with places in the bytes of that line and the looks of
    `spans:` in `Vole.Text.layout/2`:

        Vole.Field.new(lines: true, spans: fn line ->
          for [{at, size}] <- Regex.scan(~r/"[^"]*"/, line, return: :index), do: {at, at + size, color: "a31515"}
        end)

    A function of two arguments gets the number of the line too, and 1 is the first one. It hears of a line only when that shows and is new, so one letter asks for one line, also in a text of 100,000 lines. With the
    number, a new line also asks for those below it. For colors that depend on more than the line, see "An editor" above.

    The line has no line end, and the draft of an input method is in it. A line over 64 KB and a password have no spans. The function runs inside of `event/3`, `items/3`, `lines/2` and `access/3`, so it must be fast, and when it
    raises, that call raises. The field that the program has then is still good. Places behind the end of the line are cut, and a wrong answer raises an `ArgumentError`. A `back:` covers the color of the selection
  """
  def new(opts \\ []) do
    # The text can be a password, so no error shows it.
    Keyword.keyword?(opts) || raise(ArgumentError, "the options of a field are a list such as [text: \"\", lines: true]")
    is_binary(opts[:text] || "") || raise(ArgumentError, "text: is UTF-8 text")
    {text, opts} = Keyword.pop(opts, :text, "")
    o = opts |> Vole.Options.check!(id: nil, max: nil, lines: false, focus: false, font: :default, size: 16, direction: :auto, wrap: true, kind: :text, read_only: false, tab: :insert, pad: 6, scale: 1.0, spans: nil) |> Map.new() |> Map.put(:text, text || "")
    # Two fields with one id would both take the same paste.
    o = if o.id == nil, do: %{o | id: make_ref()}, else: o
    good!(o)
    utf8!(o.text)
    lines = o.lines and o.kind != :password
    font = if is_map(o.font), do: o.font, else: Rows.font!(o.font)
    text = if lines, do: o.text, else: join(o.text)
    struct!(__MODULE__, %{Map.delete(o, :text) | font: font, lines: lines, wrap: o.wrap and lines, tab: if(lines, do: o.tab, else: :leave)}
      |> Map.merge(%{doc: Text.new(text, not lines), line: row(%{o | font: font}), undo: Undo.new(), eol: eol(text) || "\n"}))
  end

  defp good!(o) do
    good = %{lines: &is_boolean/1, focus: &is_boolean/1, wrap: &is_boolean/1, read_only: &is_boolean/1, kind: &(&1 in @kinds), max: &(&1 == nil or (is_integer(&1) and &1 >= 0)), tab: &(&1 in [:insert, :leave]),
      pad: &(is_number(&1) and &1 >= 0), scale: &(is_number(&1) and &1 > 0), spans: &(&1 == nil or is_function(&1, 1) or is_function(&1, 2))}
    for {key, good?} <- good, is_map_key(o, key), not good?.(o[key]), do: raise(ArgumentError, "#{key}: is #{@takes[key] || "true or false"}, and not #{inspect(o[key], limit: 5, printable_limit: 80)}")
  end
  # The height of a row.
  defp row(o), do: "" |> Rows.layout(font: o.font, size: o.size, direction: o.direction) |> Rows.size() |> elem(1) |> ceil()

  defp utf8!(text) do
    is_binary(text) || raise(ArgumentError, "the new text is not UTF-8 text")
    if not String.valid?(text), do: raise(ArgumentError, "the text is not UTF-8 at byte #{text |> :unicode.characters_to_binary() |> elem(1) |> byte_size()}")
  end
  defp join(text), do: :binary.replace(text, @ends, "", [:global])
  defp eol(text), do: with({at, n} <- :binary.match(text, ["\r\n", "\n", "\r"]), do: binary_part(text, at, n), else: (_ -> nil))

  @doc """
  The whole text, without the draft of an input method, which a person can have open also when they click "Send". A program that wants all of it calls `focus(field, false, box)` first, which makes the draft a part of the text.
  """
  def text(%__MODULE__{} = f), do: Text.all(f.doc)

  @doc "The selection as `{from, to}` in bytes, with the caret at `to`. So `from` can be the larger one, and without a selection both are the same."
  def selection(%__MODULE__{} = f), do: {f.anchor, elem(f.caret, 0)}

  @doc "Selects `{from, to}` with the caret at `to`, or `:all`. The field shows the caret then. A place outside of the text counts as its end, and one inside of a letter as the start of it."
  def select(%__MODULE__{} = f, :all), do: select(f, {0, Text.size(f.doc)})
  def select(%__MODULE__{} = f, {from, to}) when is_integer(from) and is_integer(to) do
    f = finished(f)
    %{go(f, {snap(f, to), :after}, snap(f, from)) | box: nil}
  end
  def select(%__MODULE__{}, other), do: raise(ArgumentError, "a selection is :all or {from, to} in bytes, and not #{inspect(other, limit: 5)}")
  # The draft becomes text in a call of the program, so the next event tells it.
  defp finished(f) do
    new = finish(f, 0)
    if new.edits == f.edits, do: new, else: todo(new, {:changed, f.id})
  end

  @doc """
  Another `kind:`, such as for a button "Show the password". The text, the caret and the selection stay. A `:password` that becomes another kind loses its undo, because the steps have what the person did not want to show.
  """
  def kind(%__MODULE__{} = f, kind) do
    kind in @kinds || raise(ArgumentError, "kind: is #{@takes.kind}, and not #{inspect(kind, limit: 5, printable_limit: 80)}")
    if kind == :password and f.lines, do: raise(ArgumentError, "a password has one line, and this field has lines: true")
    f = finished(f)
    %{f | kind: kind, undo: if(f.kind == :password and kind != :password, do: Undo.new(), else: Undo.close(f.undo)), layouts: {%{}, %{}, 0}, view: [], box: nil, reveal: true}
  end

  @doc """
  Other options for a field that is there, such as a larger text: `Vole.Field.set(field, size: 18)`. The text, the undo, the selection and the row at the top of the box stay.

  It takes `font:`, `size:`, `direction:`, `wrap:`, `max:`, `read_only:`, `tab:`, `pad:`, `scale:`, `spans:` and `kind:` as `new/1`, and leaves all others as they are. `kind:` does the same as `kind/2`.

  A `spans:` asks for the colors of all lines that show again, also when it is the same function. A line that gets the same spans as before keeps its layout, so this is cheap.
  An input method goes on with its draft. Only `read_only: true` and another kind make the draft a part of the text, and then the next event has `{:changed, id}`.
  """
  def set(%__MODULE__{} = f, opts) do
    o = opts |> Vole.Options.check!([:kind | @sets]) |> Map.new()
    good!(o)
    {kind, o} = Map.pop(o, :kind, f.kind)
    # An input method goes on writing its draft, also when each change brings new colors.
    new = Map.merge(if(o[:read_only], do: finished(f), else: f), o)
    new = %{new | font: if(is_map(new.font), do: new.font, else: Rows.font!(new.font)), wrap: new.wrap and f.lines, tab: if(f.lines, do: new.tab, else: :leave), asked: if(is_map_key(o, :spans), do: f.asked + 1, else: f.asked), box: nil}
    # The pad and the scale change the width, and so the rows.
    shape = &Map.take(&1, [:font, :size, :direction, :wrap, :pad, :scale])
    new = if shape.(new) == shape.(f), do: new, else: shaped(new, f)
    if kind == f.kind, do: new, else: kind(new, kind)
  end
  # The letters have another size or place, so no layout stays. `settle/2` puts the row that was at the top there again.
  defp shaped(new, f) do
    hold = cond do
      f.hold != nil or f.width == nil -> f.hold
      true ->
        {n, down} = f.top
        {_, _, _, layout} = lay(f, n)
        {from, _, _, _, _, _} = layout |> Rows.rows() |> Enum.at(div(down, f.line), {0, 0, 0, 0, 0, 0})
        {from, rem(down, f.line) / f.line}
    end
    doc = if new.wrap, do: new.doc, else: Text.wrap(new.doc, nil)
    %{new | line: row(new), doc: doc, layouts: {%{}, %{}, 0}, view: [], width: nil, want: nil, hold: hold, left: if(new.wrap, do: 0, else: round(f.left * new.size / f.size)), reveal: f.reveal or not f.lines}
  end

  @doc """
  The line of a byte: `{number, byte}`, with the byte where the line starts. The first line is 1. With `:last`, it is the last line, so its number is the number of lines.

      {_, caret} = Vole.Field.selection(field)
      {number, start} = Vole.Field.line(field, caret)
      {count, _} = Vole.Field.line(field, :last)

  So the caret is in column `caret - start` of its line, in bytes. A place behind the text counts as its end. The time does not grow with the text.
  Each line end of Unicode counts, so a text with U+2028 or a form feed has more lines here than in a compiler.
  """
  def line(%__MODULE__{} = f, :last), do: line(f, Text.size(f.doc))
  def line(%__MODULE__{} = f, byte) when is_integer(byte) do
    {n, _, _} = Text.find(f.doc, byte |> max(0) |> min(Text.size(f.doc)), :after)
    {number, _, start} = whole(f, n)
    {number, start}
  end
  def line(%__MODULE__{}, other), do: raise(ArgumentError, "a place in the text is a byte or :last, and not #{inspect(other, limit: 5, printable_limit: 80)}")

  @doc """
  The byte where the line with this number starts, for "go to line" or the place in an error of a compiler. It is the other way of `line/2`, and the first line is 1:

      byte = Vole.Field.byte(field, 1200)
      field = Vole.Field.select(field, {byte, byte})

  The field shows the line then. A number after the last line counts as that one, and one under 1 as the first. The time does not grow with the text.
  """
  def byte(%__MODULE__{} = f, number) when is_integer(number), do: f.doc |> Text.line(Text.numbered(f.doc, number)) |> elem(0)
  def byte(%__MODULE__{}, other), do: raise(ArgumentError, "a line has a whole number, and not #{inspect(other, limit: 5, printable_limit: 80)}")
  # The line that a person sees around the line n of the tree, which can be a piece of it: {its number, its first piece, its first byte}.
  defp whole(f, n) do
    {first, _} = Text.pieces(f.doc, n)
    {Text.number(f.doc, n), first, f.doc |> Text.line(first) |> elem(0)}
  end

  @doc """
  What the last change of the text was: a list of `{from, to, text}`, the oldest first. The bytes `{from, to}` got this text, as in `replace/3`. The places of each one are those after the change before it.

  Call it each time that `{:changed, id}` is in `todo`, and after each `insert/2` and `replace/3`, which give no `todo`. It can be empty then. Then a copy of the text somewhere else, such as in a language server, stays the same without all of the text:

      for {from, to, text} <- Vole.Field.changes(field), do: MyServer.change(from, to, text)
  """
  def changes(%__MODULE__{} = f), do: Enum.reverse(f.changes)

  @doc """
  For a menu: the same as Ctrl+Z on this field, as `{field, todo}` for `run/2`. The field does not need the focus. With nothing to undo, nothing happens.

      def press(field, "Undo"), do: Vole.Field.undo(field)

  `can?/2` says which entries of the menu do something. "Select all" is `select(field, :all)`.
  """
  def undo(%__MODULE__{} = f), do: menu(f, "Z")
  @doc "The same as Ctrl+Y: `{field, todo}`, as with `undo/1`."
  def redo(%__MODULE__{} = f), do: menu(f, "Y")
  @doc "The same as Ctrl+X: `{field, todo}`, as with `undo/1`."
  def cut(%__MODULE__{} = f), do: menu(f, "X")
  @doc "The same as Ctrl+C: `{field, todo}`, as with `undo/1`."
  def copy(%__MODULE__{} = f), do: menu(f, "C")
  @doc "The same as Ctrl+V: `{field, todo}`, as with `undo/1`. The text comes later, as the event `{:clipboard, id, result}` that `run/2` sends."
  def paste(%__MODULE__{} = f), do: menu(f, "V")
  defp menu(f, key) do
    now = System.monotonic_time(:millisecond)
    case key(f, key, true, false, nil, now) do
      :pass -> drain(f)
      # The next event or picture has the box.
      new when f.box == nil -> new |> told(f) |> drain()
      new -> done(new, f, f.box, now)
    end
  end

  @doc """
  Does `:undo`, `:redo`, `:cut`, `:copy` or `:paste` do something now? For the gray entries of a menu. A cut and a copy need a selection, and a password gives none of them.
  With `:paste` it says only that the field takes one, and not that the clipboard has a text.
  """
  def can?(%__MODULE__{} = f, :undo), do: not f.read_only and (f.draft != nil or not :queue.is_empty(f.undo.done))
  def can?(%__MODULE__{} = f, :redo), do: not f.read_only and f.draft == nil and f.undo.again != []
  def can?(%__MODULE__{} = f, :cut), do: not f.read_only and can?(f, :copy)
  def can?(%__MODULE__{} = f, :copy), do: f.kind != :password and f.anchor != elem(f.caret, 0)
  def can?(%__MODULE__{} = f, :paste), do: not f.read_only
  def can?(%__MODULE__{}, other), do: raise(ArgumentError, "a menu has :undo, :redo, :cut, :copy and :paste, and not #{inspect(other, limit: 5, printable_limit: 80)}")

  @doc """
  The keys `:shift`, `:ctrl`, `:alt` and `:windows` that are down now, as a list in no order. A program needs them for keys of its own, such as Ctrl+S:

      if event == {:key, :down, "S"} and Vole.Field.held(field) == [:ctrl], do: save(field)
  """
  def held(%__MODULE__{} = f), do: f.mods

  @doc """
  Puts a text at the caret, in the place of the selection, as if the person had pasted it: `max:`, `read_only:` and the rules for line ends and control characters count. It is one step of undo.
  """
  def insert(%__MODULE__{} = f, text) do
    utf8!(text)
    f = calls(f)
    %{write(f, text, :other, 0) | box: nil, stale: true}
  end

  @doc """
  A change by the program itself: the bytes `{from, to}` get another text. It is one step of undo, the caret stays at its letters, and the field does not scroll to it.
  It also works with `read_only: true`, and `max:` does not count. A place that is not between two characters raises an `ArgumentError`.
  """
  def replace(%__MODULE__{} = f, place, text) do
    {from, to} = if match?({_, _}, place), do: place, else: raise(ArgumentError, "the place is {from, to} in bytes, and not #{inspect(place)}")
    size = Text.size(f.doc)
    for at <- [from, to], not (is_integer(at) and at in 0..size and (at == size or Text.slice(f.doc, at, at + 1) not in for(b <- 0x80..0xBF, do: <<b>>))),
      do: raise(ArgumentError, "no character of the text starts at byte #{inspect(at)}")
    if from > to, do: raise(ArgumentError, "the bytes #{from} to #{to} go backward")
    utf8!(text)
    text = if f.lines, do: text, else: join(text)
    {byte, side} = f.caret
    # Everything behind the change moves with its text, and what was inside goes to the end of the new one.
    move = &if(&1 <= from, do: &1, else: from + byte_size(text) + max(&1 - to, 0))
    f = if Text.lines(f.doc) == 1, do: %{f | eol: eol(text) || f.eol}, else: f
    f = f |> calls() |> edit(from, to, text, :other, 0)
    %{f | stale: true, anchor: snap(f, move.(f.anchor)), caret: {snap(f, move.(byte)), side}, want: nil, box: nil, undo: Undo.close(f.undo)}
  end
  # A call that changes nothing leaves nothing of the change before it, which the program has already.
  defp calls(f), do: if(f.stale, do: %{f | changes: []}, else: f)

  @doc """
  An event of the window, as the program gets it after `:vole`: `{field, todo}`, see above. `box` is `{x, y, width, height}`, the place of the field in the window.

  `now` is a time in milliseconds, for two clicks that belong together and for the steps of undo. A test can give its own, and then the same call always has the same answer.
  """
  def event(%__MODULE__{} = f, event, box, now \\ System.monotonic_time(:millisecond)) do
    box!(box)
    f = if f.box == box, do: f, else: settle(f, box)
    case on(f, event, box, now) do
      :pass -> f |> blink(f, now) |> drain()
      # Only the mouse moved.
      {:light, new} -> new |> point(box) |> blink(f, now) |> drain()
      new -> done(new, f, box, now)
    end
  end
  defp done(f, old, box, now) do
    f |> settle(box) |> blink(old, now) |> told(old) |> drain()
  end
  defp told(f, old), do: if(f.edits == old.edits or {:changed, f.id} in f.todo, do: f, else: todo(f, {:changed, f.id}))

  # After each change the caret shows, and then it blinks for a while.
  defp blink(f, old, now) do
    seen = &{&1.caret, &1.anchor, &1.edits, &1.draft, &1.focus, &1.active}
    f = if f.lit == nil or seen.(f) != seen.(old), do: %{f | lit: now, dark: false}, else: f
    past = now - f.lit
    wait = @blink - Integer.mod(past, @blink)
    # A field that did not show for a while can have missed its message. Then it needs a new one.
    pending = f.blinking != nil and now < f.blinking + @blink
    if f.focus and f.active and not pending and past < @idle, do: todo(%{f | blinking: now + wait}, {:wait, wait, {:field, f.id, :blink}}), else: f
  end

  @doc """
  Gives the field the keyboard, or takes it away: `{field, todo}`. For a program that does not use `form/3`. Take it from the old field first, and do its `todo` before that of the new one.
  A field of one line has all of its text selected then, as after Tab in other programs.
  """
  def focus(%__MODULE__{} = f, on, box, now \\ System.monotonic_time(:millisecond)) when is_boolean(on) do
    box!(box)
    new = cond do
      on == f.focus -> f
      on -> if(f.lines, do: %{f | focus: true, reveal: true}, else: %{select(f, :all) | focus: true})
      true -> f |> finish(0) |> then(&%{&1 | focus: false, press: nil, undo: Undo.close(&1.undo)})
    end
    done(new, f, box, now)
  end

  @doc """
  `event/3` for the fields of a form: `{fields, todo}`. `fields` is a list of `{id, field}` in the order of Tab, and `boxes` has the box of each id. A field without a box does not show now.
  It gets no event but those that say which of Shift, Ctrl, Alt and Windows are down, so it knows them when it shows again.

  In the place of a field, `false` is a thing that the program draws by itself, such as a button. It is `true` while it has the focus, which comes by Tab, by a click and by a screen reader as for a field.
  The program sees to its picture and to its keys: people press a button that has the focus with Space or Enter.

  - The fields hear if Shift is down. In a list with no field at all, Shift+Tab goes on to the next one as Tab does, so put a field without a box into it.
  - While nothing has the focus, Tab does nothing. Start with one that has it: `Vole.Field.new(focus: true)`, or `true` for a button.
  """
  def form(fields, event, boxes, now \\ System.monotonic_time(:millisecond)) when is_list(fields) and is_map(boxes) do
    for one <- Vole.Options.proper!(fields, "the fields of a form are a list of {id, field}"), not match?({_, %__MODULE__{}}, one) and not match?({_, focus} when is_boolean(focus), one),
      do: raise(ArgumentError, "the fields of a form are {id, field}, or {id, true or false} for a button, and this one is something else")
    shown = for {id, _} <- fields, is_map_key(boxes, id), do: id
    for id <- shown, do: box!(boxes[id])
    fields = for {id, f} <- fields, do: {id, if(is_boolean(f), do: f, else: %{f | id: id})}
    # The old field ends its typing before the new one starts with it.
    target = case event do
      {:mouse, :down, :left, x, y} -> Enum.find(shown, &inside?(boxes[&1], x, y))
      {:access, what, id} when what in [:focus, :press] -> Enum.find(shown, &(&1 == id))
      _ -> nil
    end
    {fields, first} = if target != nil, do: only(fields, target, boxes, now), else: {fields, []}
    # The fields hear all keys, so each one knows if Shift is down.
    way = if Enum.any?(fields, fn {_, f} -> is_struct(f) and :shift in f.mods end), do: :prev, else: :next
    tab? = match?({:key, how, :tab} when how != :up, event)
    {fields, todos} = fields |> Enum.map(fn {id, f} ->
      {f, todo} = cond do
        is_boolean(f) -> {f or id == target, if(f and tab?, do: [{:leave, way}], else: [])}
        box = boxes[id] -> event(f, event, box, now)
        true -> {hidden(f, event), if(f.focus and tab?, do: [{:leave, way}], else: [])}
      end
      {{id, f}, todo}
    end) |> Enum.unzip()
    # The mouse can go from one field to another in one move. The arrow of the first one must not win.
    {arrow, todo} = todos |> Enum.concat() |> Enum.split_with(&(&1 == {:cursor, :arrow}))
    {leave, todo} = Enum.split_with(todo, &match?({:leave, _}, &1))
    {fields, last} = case leave do
      [{:leave, way} | _] when shown != [] ->
        at = Enum.find_index(shown, &(elem(List.keyfind!(fields, &1, 0), 1) |> then(fn f -> f == true or match?(%{focus: true}, f) end)))
        # The one with the focus can be without a box now. Then Tab goes to the first one, and Shift+Tab to the last.
        at = at || if(way == :next, do: -1, else: 0)
        next = Enum.at(shown, rem(at + if(way == :next, do: 1, else: length(shown) - 1), length(shown)))
        {fields, off} = only(fields, next, boxes, now)
        {f, on} = with(f when is_struct(f) <- fields |> List.keyfind!(next, 0) |> elem(1), do: focus(f, true, boxes[next], now), else: (_ -> {true, []}))
        {List.keyreplace(fields, next, 0, {next, f}), off ++ on}
      _ -> {fields, []}
    end
    {fields, first ++ arrow ++ todo ++ last}
  end
  # Or a Ctrl that came up in this time would stay down in the field, and it would take no letters.
  # And a paste that comes now is lost, but the next one must not take its place.
  defp hidden(%{id: id} = f, {:clipboard, id, _}), do: %{f | pasting: Enum.drop(f.pasting, 1)}
  defp hidden(f, event) when elem(event, 0) in [:focus, :scale] or (elem(event, 0) == :key and elem(event, 2) in @modifiers) do
    case on(f, event, nil, 0) do
      :pass -> f
      {:light, f} -> f
      f -> f
    end
  end
  defp hidden(f, _), do: f
  # No other field has the focus.
  defp only(fields, id, boxes, now) do
    Enum.map_reduce(fields, [], fn
      {other, %{focus: true} = f}, todo when other != id ->
        {f, more} = focus(f, false, boxes[other] || f.box || {0, 0, 0, 0}, now)
        {{other, f}, todo ++ more}
      {other, true}, todo when other != id -> {{other, false}, todo}
      field, todo -> {field, todo}
    end)
  end

  @doc """
  Does what `todo` says, for a field or a form in this window: the copy, the paste, the input method, the shape of the mouse, and the messages that come later. `{:changed, id}` and `{:leave, way}` stay for the program.

  The text of a paste and the times come to the calling process as events of the window, `{:vole, event}` or `{:vole, window, event}`, and the program gives them to the field like all others.
  When there is no text to paste, nothing happens. With `window: false` in `Vole.open/1` there is no mouse, so its shape does nothing.

  The answer is `:ok`, or `{:error, why}` when the clipboard did not take a copy, as `Vole.copy/1` says it. When another program holds the clipboard, it tries again for a quarter of a second first.
  A cut takes the text out of the field also then, so tell the person: Ctrl+Z brings it back.
  """
  def run(todo, window \\ :main) when is_list(todo) do
    self = self()
    message = if window == :main, do: &{:vole, &1}, else: &{:vole, window, &1}
    done = for one <- if(List.improper?(todo), do: raise(ArgumentError, "run takes the list that event/4 gave"), else: todo) do
      case one do
        {:copy, text} -> clipboard(fn -> Vole.copy(text: text) end)
        # Another program can take its time.
        {:paste, id} -> spawn(fn -> send(self, message.({:clipboard, id, clipboard(fn -> Vole.paste(:text) end)})) end)
        # Without an input method there is nothing to say to the person: the keys still write.
        {:typing, options} -> Vole.typing(window, options); :ok
        {:cursor, shape} -> if(Names.handle(window), do: Vole.set(window, cursor: shape), else: Process.whereis(Vole.Helpers) || Vole.gone!()); :ok
        {:wait, ms, _} when not is_integer(ms) or ms < 0 or ms > 0xFFFFFFFF -> raise ArgumentError, "{:wait, ms, event} has whole milliseconds, and not #{inspect(ms)}"
        {:wait, ms, event} -> Process.send_after(self, message.(event), ms)
        _ -> :ok
      end
    end
    Enum.find(done, :ok, &match?({:error, _}, &1))
  end
  # Most programs hold the clipboard for a few milliseconds only. When its process ends in the middle, that is no reason for the program to end too.
  defp clipboard(ask, tries \\ 5) do
    case ask.() do
      {:error, :busy} when tries > 0 -> Process.sleep(50); clipboard(ask, tries - 1)
      answer -> answer
    end
  rescue
    # The text is good, so `Vole` does not run.
    ArgumentError -> {:error, :no_clipboard}
  catch
    :exit, _ -> {:error, :no_clipboard}
  end

  # ---- The picture

  @doc """
  The picture of the field as items for `Vole.show/2`: its text with the selection, the caret, the draft of the input method, and the bar to scroll. Only what shows is in it.

  - `theme: :light`: the colors, `:light` or `:dark`. It takes `Vole.theme/0` as it is, where `:unknown` is light
  - `hint: ""`: what an empty field shows, such as `"Search"`. It has a new layout each time, so `Vole.show/2` draws again while it shows
  - `colors: []`: other colors, as those of `Vole.Items`: `text:`, `hint:`, `back:`, `edge:` (the border), `focus:` (the border of the field that has the keys), `select:`, `caret:` and `bar:`. One that is nil is not drawn.
    A field with `edge: nil, focus: nil` has no border and no round corners, such as an editor that fills its window

  A field of one line shows its selection only while it has the focus.
  """
  def items(%__MODULE__{} = f, box, opts \\ []) do
    {x, y, w, h} = box!(box)
    o = Vole.Options.check!(opts, theme: :light, hint: "", colors: [])
    colors = Map.merge(@themes[if(o[:theme] == :dark, do: :dark, else: :light)], Map.new(Vole.Options.check!(o[:colors], Map.keys(@themes.light))))
    f = if f.box == box, do: f, else: settle(f, box)
    {left, top, wide, _} = area(f, box)
    bar = bar(f, box)
    {thick, line} = if f.focus, do: {2, colors.focus}, else: {1, colors.edge}
    round = if colors.edge || colors.focus, do: 4, else: 0
    [
      colors.back && {:rect, x, y, w, h, fill: colors.back, radius: round},
      {:group, [clip: {:rect, x + 1, y, max(w - 2 - if(bar, do: wide(f), else: 0), 0), h}], [
        if(f.lines or f.focus, do: selected(f, colors.select), else: []),
        if(o[:hint] != "" and Text.size(f.doc) == 0 and f.draft == nil, do: {:layout, left, top, Rows.layout(o[:hint], font: f.font, size: f.size, line: f.line, width: wide, rows: 1, cut: "…"), colors.hint, []}, else: []),
        colors.text && for({x, y, layout, _} <- f.view, layout.text != "", do: {:layout, x, y, layout, colors.text, []}),
        colors.text && draft(f, colors.text),
        colors.caret && caret(f, {left, top}, colors.caret)
      ] |> List.flatten() |> Enum.filter(&is_tuple/1)},
      with({_, {bx, by, bw, bh}} <- bar, side = div(bw, 4), do: colors.bar && {:rect, bx + side, by + 2, bw - 2 * side, bh - 4, fill: colors.bar, radius: side}),
      line && {:rect, x + thick / 2, y + thick / 2, max(w - thick, 0), max(h - thick, 0), stroke: {thick, line}, radius: round}
    ] |> List.flatten() |> Enum.filter(&is_tuple/1)
  end

  @doc """
  The lines that show in this box, from the top on, for their numbers, marks beside them or a small map of the text:

      for line <- Vole.Field.lines(field, box), do: {:text, 8, line.baseline, 14, "8a8f98", "\#{line.number}", []}

  Each one is a map: `number:` is 1 for the first line of the text, `byte:` is where the line starts, `y:` and `height:` are its place in the window with all of its rows, and `baseline:` is that of its first row,
  for an item `{:text, ...}`. The first and the last one can stand over the edge of the box, so give the numbers a group with `clip:`.
  The places are those of `items/3` with the same field and box, also while it scrolls. When a line of over 4 KB wraps and only a part of it shows, the rows outside of the box are a guess, as they are for the bar.
  """
  def lines(%__MODULE__{} = f, box) do
    box!(box)
    f = if f.box == box, do: f, else: settle(f, box)
    {n, _, _} = Text.find(f.doc, f.view |> hd() |> elem(3), :after)
    f.view |> Enum.with_index(n) |> Enum.chunk_by(fn {_, n} -> Text.number(f.doc, n) end) |> Enum.map(fn [{{_, y, layout, _}, n} | _] ->
      {number, first, byte} = whole(f, n)
      {_, last} = Text.pieces(f.doc, n)
      above = Text.above(f.doc, first)
      y = y - (Text.above(f.doc, n) - above) * f.line
      %{number: number, byte: byte, y: y, height: (Text.above(f.doc, last + 1) - above) * f.line, baseline: y + (layout |> Rows.rows() |> hd() |> elem(4))}
    end)
  end

  # The selection of each line that shows. A line end in it has a small box of its own.
  defp selected(_, nil), do: []
  defp selected(f, color) do
    {from, to} = range(f)
    for {x, y, layout, start} <- f.view, start < to, {_, _, line} = Text.find(f.doc, start, :after), stop = start + bare(line), from <= stop, from != to do
      [a, b] = for at <- [from, to], do: dotted(f, line, at |> max(start) |> min(stop) |> Kernel.-(start))
      rows = if a < b, do: for({bx, by, w, h} <- Rows.boxes(layout, a, b), w > 0, do: {:rect, x + bx, y + by, w, h, fill: color}), else: []
      if to > stop and stop < start + byte_size(line) do
        {cx, cy, h, way} = Rows.caret(layout, byte_size(layout.text), :after)
        [{:rect, x + if(way == :rtl, do: cx - f.size / 3, else: cx), y + cy, f.size / 3, h, fill: color} | rows]
      else
        rows
      end
    end
  end

  # The lines below the parts of the draft. Without parts, there is one below all of it.
  defp draft(%{draft: nil}, _), do: []
  defp draft(f, color) do
    {byte, side} = f.caret
    {_, start, line} = Text.find(f.doc, byte, side)
    at = dotted(f, line, byte - start)
    draft = f.draft.draft
    marks = if f.draft.marks == [], do: [{0, byte_size(draft), :line}], else: f.draft.marks
    for {x, y, layout, ^start} <- f.view, {from, to, how} <- marks, {bx, by, w, h} <- Rows.boxes(layout, at + dotted(f, draft, from), at + dotted(f, draft, to)) do
      thick = if how == :strong, do: 2, else: 1
      # A small gap shows where one part ends.
      {:rect, x + bx + 1, y + by + h - thick - 1, max(w - 2, 1), thick, fill: color}
    end
  end

  defp caret(f, {left, top}, color) do
    if f.focus and f.active and not f.dark and (f.draft == nil or f.draft.caret != nil) do
      {f, {x, y, h}} = spot(f)
      # Its middle is the border of two letters, so it covers none of them.
      {:rect, round(left + x - f.left) - if(f.pad >= 2, do: 1, else: 0), top + y - top(f), 2, h, fill: color}
    end
  end

  @doc """
  The node of the field for the tree of `Vole.access/2`, with this name for the person, such as the word beside the field. The `id:` of the field is that of the node.

  The reader gets what shows: a password as dots, and a draft as a part of the text. A field to read only is a `:text`, all others and each password are a `:text_field`. Of a long text the node has the lines around the caret only.
  """
  def access(%__MODULE__{} = f, box, name) do
    box!(box)
    f = if f.box == box, do: f, else: settle(f, box)
    {byte, side} = f.caret
    {_, line, _} = Text.find(f.doc, byte, side)
    {first, stop} = part(f, byte)
    {draft, inside} = case f.draft do
      nil -> {"", ""}
      %{draft: draft, caret: caret} -> {draft, binary_part(draft, 0, if(caret, do: elem(caret, 1), else: byte_size(draft)))}
    end
    more = byte_size(dots(f, draft))
    text = dots(f, Text.slice(f.doc, first, byte)) <> dots(f, draft) <> dots(f, Text.slice(f.doc, byte, stop))
    place = &(first + byte_size(dots(f, Text.slice(f.doc, first, &1))))
    selection = if f.draft, do: List.duplicate(place.(byte) + byte_size(dots(f, inside)), 2) |> List.to_tuple(), else: {anchor(f, first, stop, place), place.(byte)}
    layouts = for {x, y, layout, start} <- f.view, at = if(start > line, do: start + more, else: start), start >= first, at + byte_size(layout.text) <= first + byte_size(text), do: {x, y, layout, at}
    {if(f.read_only and f.kind != :password, do: :text, else: :text_field), f.id, name,
     [box: box, focus: f.focus, lines: f.lines, password: f.kind == :password, text: text, first: first, selection: selection, layout: layouts]}
  end
  # The other end of the selection can be outside of the part.
  defp anchor(f, first, stop, place), do: place.(f.anchor |> max(first) |> min(stop))
  defp part(f, byte) do
    size = Text.size(f.doc)
    if size <= 3 * @far do
      {0, size}
    else
      n = div(byte, @far)
      {_, first, _} = Text.find(f.doc, max(n - 1, 0) * @far, :after)
      {_, start, line} = Text.find(f.doc, min((n + 2) * @far, size), :after)
      {first, start + byte_size(line)}
    end
  end

  defp todo(f, one), do: %{f | todo: [one | f.todo]}
  # When it tells a change that insert/2 or replace/3 gave to the program already, nothing is left of it.
  defp drain(f), do: {%{f | todo: [], stale: true, changes: if(f.stale and {:changed, f.id} in f.todo, do: [], else: f.changes)}, Enum.reverse(f.todo)}

  # ---- Events: the new field, or :pass for one that is not for it

  defp on(f, {:key, :up, key}, _, _) when key in @modifiers, do: if(key in f.mods, do: {:light, %{f | mods: List.delete(f.mods, key)}}, else: :pass)
  defp on(f, {:key, _, key}, _, _) when key in @modifiers, do: if(key in f.mods, do: :pass, else: {:light, %{f | mods: [key | f.mods]}})
  # With Alt, a key belongs to the program. AltGr is Ctrl and Alt on Windows, and its letter comes as a text.
  defp on(%{focus: true} = f, {:key, what, key}, box, now) when what in [:down, :repeat] do
    if :alt in f.mods or :windows in f.mods, do: :pass, else: key(f, key, :ctrl in f.mods, :shift in f.mods, box, now)
  end
  defp on(%{focus: true, read_only: false} = f, {:char, c}, _, now), do: if(:ctrl in f.mods and :alt not in f.mods, do: :pass, else: write(f, c, :letters, now))
  defp on(%{focus: true, read_only: false} = f, {:typing, change}, _, now), do: typing(f, change, now)

  defp on(f, {:mouse, :move, x, y}, box, _) do
    cond do
      f.press != nil -> drag(%{f | mouse: {x, y}}, box)
      inside?(box, x, y) -> {:light, %{f | mouse: {x, y}}}
      f.mouse != nil -> {:light, %{f | mouse: nil}}
      true -> :pass
    end
  end
  defp on(f, {:mouse, :down, :left, x, y}, box, now) do
    cond do
      inside?(box, x, y) -> down(%{f | mouse: {x, y}}, {x, y}, box, now)
      f.draft != nil -> finish(f, now)
      true -> :pass
    end
  end
  defp on(%{press: press} = f, {:mouse, :up, :left, _, _}, _, _) when press != nil, do: %{f | press: nil}
  defp on(%{press: press} = f, {:mouse, :free}, _, _) when press != nil, do: %{f | press: nil}
  defp on(%{mouse: {_, _}} = f, {:wheel, way, n}, box, _) do
    if :ctrl in f.mods do
      :pass
    else
      {_, _, _, h} = area(f, box)
      new = if way == :up_down and :shift not in f.mods, do: down_to(f, top(f) - 3 * n * f.line, h), else: sideways(f, f.left + if(way == :up_down, do: -3, else: 3) * n * f.line, box)
      if {new.top, new.left} == {f.top, f.left}, do: :pass, else: new
    end
  end

  # Another program takes the keyboard, and then no key says that it is up.
  defp on(%{active: on} = f, {:focus, now}, _, _) when now != on, do: %{f | active: now, mods: [], press: nil}
  defp on(f, {:scale, scale}, _, _) when scale != f.scale, do: %{f | scale: scale, box: nil}
  # The new window has no input method and no shape for the mouse yet.
  defp on(f, :new_card, _, _), do: %{f | told: nil, shape: :arrow}
  defp on(%{id: id} = f, {:access, what, id}, box, now) when what in [:focus, :press] do
    if f.focus, do: :pass, else: f |> focus(true, box, now) |> then(fn {f, todo} -> %{f | todo: Enum.reverse(todo)} end)
  end
  defp on(%{id: id} = f, {:access, :show, id}, _, _), do: %{f | reveal: true}
  # The places are those of `access/3`, which has a dot for each letter of a password and the draft as a part of the text.
  defp on(%{id: id} = f, {:access, :select, id, {from, to}}, _, now) do
    f = finish(f, now)
    place = if f.kind == :password, do: &undotted(f, text(f), max(&1, 0)), else: & &1
    select(f, {place.(from), place.(to)})
  end
  # A reader sets the whole text. Of a long one it knows only a part, and the rest would be gone.
  defp on(%{id: id, read_only: false} = f, {:access, :text, id, text}, _, now), do: if(Text.size(f.doc) > @part, do: :pass, else: f |> select(:all) |> write(text, :other, now))
  defp on(%{id: id} = f, {:clipboard, id, result}, _, now) do
    {asked, later} = List.pop_at(f.pasting, 0)
    new = %{f | pasting: later}
    case result do
      # What the person selected after Ctrl+V is not for the paste.
      {:ok, text} -> if(asked in [nil, {f.edits, selection(f)}], do: new, else: %{new | anchor: elem(f.caret, 0)}) |> write(text, :other, now)
      _ -> if asked, do: {:light, new}, else: :pass
    end
  end
  # The message of a time that is over: a new one is on its way.
  defp on(%{id: id, blinking: next}, {:field, id, :blink}, _, now) when next != nil and now < next, do: :pass
  defp on(%{id: id} = f, {:field, id, :blink}, _, now), do: {:light, %{f | blinking: nil, dark: f.focus and f.active and now - f.lit < @idle and rem(div(now - f.lit, @blink), 2) == 1}}
  defp on(%{id: id, ticking: true} = f, {:field, id, :scroll}, box, _), do: drag(%{f | ticking: false}, box)
  defp on(_, _, _, _), do: :pass

  # ---- Keys

  defp key(f, key, ctrl, shift, box, now) do
    with fun when is_function(fun) <- action(f, key, ctrl, shift, box, now), do: fun.(finish(f, now))
  end

  defp action(_, key, ctrl, shift, _, _) when key in [:left, :right], do: &aside(&1, key, ctrl, shift)
  defp action(%{lines: true}, key, false, shift, box, _) when key in [:up, :down, :page_up, :page_down], do: &upright(&1, key, shift, box)
  defp action(_, :home, true, shift, _, _), do: &move(&1, {0, :before}, shift)
  defp action(_, :end, true, shift, _, _), do: &move(&1, {Text.size(&1.doc), :after}, shift)
  defp action(_, key, false, shift, _, _) when key in [:home, :end], do: &side(&1, key, shift)
  defp action(_, "A", true, false, _, _), do: &select(&1, :all)
  defp action(f, key, true, false, _, _) when key in ["C", :insert], do: copy(f, & &1)
  defp action(%{read_only: true}, :tab, false, shift, _, _), do: &todo(&1, {:leave, if(shift, do: :prev, else: :next)})
  defp action(%{read_only: true}, _, _, _, _, _), do: :pass

  defp action(f, "X", true, false, _, now), do: copy(f, &write(&1, "", :other, now))
  defp action(f, :delete, false, true, _, now), do: copy(f, &write(&1, "", :other, now))
  defp action(_, "V", true, _, _, _), do: &pasted/1
  defp action(_, :insert, false, true, _, _), do: &pasted/1
  defp action(_, "Z", true, false, _, _), do: &undone/1
  defp action(_, "Z", true, true, _, _), do: &redone/1
  defp action(_, "Y", true, false, _, _), do: &redone/1
  defp action(_, :backspace, ctrl, _, _, now), do: &erase(&1, if(ctrl, do: word_before(&1, elem(&1.caret, 0)), else: before(&1, elem(&1.caret, 0))), if(ctrl, do: :other, else: :back), now)
  defp action(_, :delete, ctrl, false, _, now), do: &erase(&1, if(ctrl, do: word_after(&1, elem(&1.caret, 0)), else: later(&1, elem(&1.caret, 0))), if(ctrl, do: :other, else: :delete), now)
  defp action(%{lines: true}, :enter, false, _, _, now), do: &write(&1, &1.eol, :other, now)
  defp action(%{tab: :insert}, :tab, false, false, _, now), do: &write(&1, "\t", :letters, now)
  defp action(_, :tab, false, shift, _, _), do: &todo(&1, {:leave, if(shift, do: :prev, else: :next)})
  defp action(_, _, _, _, _, _), do: :pass

  defp copy(%{kind: :password}, _), do: :pass
  defp copy(f, then) do
    {from, to} = range(f)
    if from == to, do: :pass, else: &(&1 |> todo({:copy, Text.slice(&1.doc, from, to)}) |> then.())
  end

  defp pasted(f), do: todo(%{f | pasting: f.pasting ++ [{f.edits, selection(f)}]}, {:paste, f.id})

  defp range(f), do: f |> selection() |> then(fn {a, b} -> {min(a, b), max(a, b)} end)

  # The caret goes to a place, and with Shift the selection grows to it.
  defp move(f, {byte, _} = place, shift), do: go(f, place, if(shift, do: f.anchor, else: byte))
  defp go(f, place, anchor), do: %{f | caret: place, anchor: anchor, want: nil, reveal: true, dark: false, undo: Undo.close(f.undo)}

  # Left and right as the eye sees them. By words, they follow the direction of the line.
  defp aside(f, key, ctrl, shift) do
    {from, to} = range(f)
    ahead = (key == :right) == (direction(f) == :ltr)
    {start, stop} = letter(f, elem(f.caret, 0))
    cond do
      from != to and not shift and not ctrl -> move(f, if(ahead, do: {to, :before}, else: {from, :after}), false)
      ctrl -> move(f, if(ahead, do: {word_after(f, elem(f.caret, 0)), :after}, else: {word_before(f, elem(f.caret, 0)), :after}), shift)
      # A key wrote inside of this letter.
      start != stop -> move(f, if(ahead, do: {stop, :before}, else: {start, :after}), shift)
      true ->
        {f, place} = step(f, f.caret, key)
        move(f, place, shift)
    end
  end

  defp step(f, place, key) do
    {f, n, start, line, layout} = here(f, place)
    case Rows.step(layout, local(f, n, start, line, place), key) do
      :start when n == 0 -> {f, place}
      :start ->
        {from, line} = Text.line(f.doc, n - 1)
        # Between two pieces there is one place, and not two.
        if Text.line_end(line) == 0, do: step(f, {start, :before}, key), else: {f, {from + bare(line), :after}}
      :end ->
        cond do
          n + 1 == Text.lines(f.doc) -> {f, place}
          Text.line_end(line) == 0 -> step(f, {start + byte_size(line), :after}, key)
          true -> {f, {start + byte_size(line), :before}}
        end
      place -> {f, global(f, n, start, line, place)}
    end
  end

  defp direction(f) do
    {_, _, _, _, layout} = here(f, f.caret)
    layout |> Rows.caret(0, :before) |> elem(3)
  end

  # Up and down keep the x that the person had at the start.
  defp upright(f, key, shift, box) do
    {_, _, _, h} = area(f, box)
    # The rows of the line above are only a guess until it has a layout.
    n = f.doc |> Text.find(elem(f.caret, 0), elem(f.caret, 1)) |> elem(0)
    f = if key == :up and n > 0, do: f |> lay(n - 1) |> elem(0), else: f
    {f, {x, y, high}} = spot(f)
    want = f.want || x
    page = max(trunc(h / f.line) - 1, 1) * f.line
    {f, y} = case key do
      :up -> {f, y - 0.5}
      :down -> {f, y + high + 0.5}
      :page_up -> {down_to(f, top(f) - page, h), max(y + high / 2 - page, 0)}
      :page_down -> {down_to(f, top(f) + page, h), min(y + high / 2 + page, Text.rows(f.doc) * f.line - 0.5)}
    end
    {f, place} = cond do
      y < 0 -> {f, {0, :before}}
      y >= Text.rows(f.doc) * f.line -> {f, {Text.size(f.doc), :after}}
      true -> at(f, {want, y})
    end
    %{move(f, place, shift) | want: want}
  end

  # The start or the end of the row.
  defp side(f, key, shift) do
    {f, n, start, line, layout} = here(f, f.caret)
    {_, y, h, _} = Rows.caret(layout, dotted(f, line, elem(f.caret, 0) - start), f |> local(n, start, line, f.caret) |> elem(1))
    left = (key == :home) == (direction(f) == :ltr)
    place = Rows.at(layout, {if(left, do: -1.0e9, else: 1.0e9), y + h / 2})
    move(f, global(f, n, start, line, place), shift)
  end

  # ---- Limits of letters and words

  # The start and the end of the letter that has the byte inside, or the byte itself two times.
  defp letter(f, byte) do
    {_, start, line} = Text.find(f.doc, byte |> max(0) |> min(Text.size(f.doc)), :after)
    at = min(max(byte, 0) - start, byte_size(line))
    at = Enum.find(at..0//-1, &(&1 == byte_size(line) or :binary.at(line, &1) not in 0x80..0xBF))
    from = Rows.prev(line, at, :grapheme)
    to = Rows.next(line, from, :grapheme)
    if from == at or to <= at, do: {start + at, start + at}, else: {start + from, start + to}
  end
  defp snap(f, byte), do: f |> letter(byte) |> elem(0)

  # Backspace takes one character off a letter of a script where each mark has a key of its own: the blocks of Unicode from Hebrew to Myanmar, and the scripts with syllables.
  # The two joiners (U+200C and U+200D) have a key there too.
  defp before(f, byte) do
    {_, start, line} = Text.find(f.doc, byte, :before)
    cond do
      byte == 0 -> 0
      byte == start -> start - (f.doc |> Text.line(elem(Text.find(f.doc, byte, :after), 0) - 1) |> elem(1) |> Text.line_end())
      true ->
        from = Rows.prev(line, byte - start, :point)
        <<c::utf8, _::binary>> = binary_part(line, from, byte - start - from)
        start + if(c in 0x0590..0x109F or c in 0x200C..0x200D or Shape.signs?(elem(Unicode.of(c), 2)), do: from, else: Rows.prev(line, byte - start, :grapheme))
    end
  end
  defp later(f, byte) do
    {_, start, line} = Text.find(f.doc, byte, :after)
    case letter(f, byte) do
      {same, same} -> start + Rows.next(line, byte - start, :grapheme)
      {_, stop} -> stop
    end
  end

  # The start of the next word, and that of this one or the one before. A line end is a word too. Nobody sees the words of a password.
  defp word_after(%{kind: :password} = f, _), do: Text.size(f.doc)
  defp word_after(f, byte) do
    {_, start, line} = Text.find(f.doc, byte, :after)
    bare = bare(line)
    if byte - start >= bare, do: start + byte_size(line), else: start + over(line, Rows.next(line, byte - start, :word), bare)
  end
  defp over(_, at, bare) when at >= bare, do: bare
  defp over(line, at, bare) do
    next = Rows.next(line, at, :word)
    if blank?(line, at, next), do: over(line, next, bare), else: at
  end
  defp word_before(%{kind: :password}, _), do: 0
  defp word_before(_, 0), do: 0
  defp word_before(f, byte) do
    {_, start, line} = Text.find(f.doc, byte, :before)
    if byte == start, do: before(f, byte), else: start + back(line, Rows.prev(line, byte - start, :word), byte - start)
  end
  defp back(_, 0, _), do: 0
  defp back(line, at, to), do: if(blank?(line, at, to), do: back(line, Rows.prev(line, at, :word), at), else: at)
  defp blank?(line, from, to), do: line |> binary_part(from, to - from) |> String.trim() == ""

  # The bytes of a line without its line end.
  defp bare(line), do: byte_size(line) - Text.line_end(line)

  # ---- Changes

  # What a person writes, in the place of the selection.
  defp write(%{read_only: true} = f, _, _, _), do: f
  defp write(f, text, kind, now) do
    {from, to} = range(f)
    write(f, from, to, text, kind, now)
  end
  defp write(f, from, to, text, kind, now) do
    new = text |> clean(f) |> fit(f, from, to)
    # A text of which nothing fits does not take the selection away.
    if from == to and new == "" or new == "" and text != "" and kind != :draft, do: f, else: f |> edit(from, to, new, kind, now) |> put(from + byte_size(new))
  end
  # After a change the caret stays behind the new text, also when that is a part of the letter after it: in Hindi the next key can belong between the two. Only a line end is never cut.
  defp put(f, byte) do
    byte = with({_, to} when to == byte + 1 <- letter(f, byte), "\r\n" <- Text.slice(f.doc, byte - 1, to), do: to, else: (_ -> byte))
    %{f | caret: {byte, :before}, anchor: byte, want: nil, reveal: true, dark: false}
  end
  defp erase(f, other, kind, now) do
    {from, to} = range(f)
    byte = elem(f.caret, 0)
    if from != to, do: write(f, "", :other, now), else: write(f, min(byte, other), max(byte, other), "", kind, now)
  end

  # Without control characters, and with the line ends of the text.
  defp clean(text, f) do
    text = if f.lines, do: :binary.replace(text, ["\r\n", "\n", "\r"], f.eol, [:global]), else: join(text)
    if control?(text), do: for(<<c::utf8 <- text>>, (c >= 32 and c != 127) or c in [?\t, ?\n, ?\r], into: "", do: <<c::utf8>>), else: text
  end
  defp control?(<<c, _::binary>>) when (c < 32 and c not in [?\t, ?\n, ?\r]) or c == 127, do: true
  defp control?(<<_, rest::binary>>), do: control?(rest)
  defp control?(""), do: false

  # So much of a text as max: has room for, in whole letters.
  defp fit(text, %{max: nil}, _, _), do: text
  defp fit(text, f, from, to) do
    room = max(f.max - Text.size(f.doc) + to - from, 0)
    if byte_size(text) <= room do
      text
    else
      at = Enum.find(room..0//-1, &(:binary.at(text, &1) not in 0x80..0xBF))
      from = Rows.prev(text, at, :grapheme)
      binary_part(text, 0, if(Rows.next(text, from, :grapheme) <= at, do: at, else: from))
    end
  end

  # One step of undo.
  defp edit(f, from, to, new, kind, now) do
    old = Text.slice(f.doc, from, to)
    if old == new, do: f, else: %{swap(f, from, to, new) | undo: Undo.push(f.undo, %{at: from, out: old, in: new, before: selection(f), kind: kind, time: now})}
  end
  # What shows stays where it is when lines come or go above it.
  defp swap(f, from, to, new) do
    doc = Text.replace(f.doc, from, to, new)
    {n, _, _} = Text.find(f.doc, from, :after)
    {top, down} = f.top
    top = if top > n, do: max(top + Text.lines(doc) - Text.lines(f.doc), n), else: top
    %{f | doc: doc, top: {min(top, Text.lines(doc) - 1), down}, edits: f.edits + 1, changes: [{from, to, new} | if(f.stale, do: [], else: f.changes)], stale: false}
  end

  defp undone(f) do
    case Undo.undo(f.undo) do
      nil -> f
      {%{before: {anchor, caret}} = step, undo} -> %{go(swap(f, step.at, step.at + byte_size(step.in), step.out), {caret, :before}, anchor) | undo: undo}
    end
  end
  defp redone(f) do
    case Undo.redo(f.undo) do
      nil -> f
      {step, undo} -> %{f |> swap(step.at, step.at + byte_size(step.out), step.in) |> put(step.at + byte_size(step.in)) | undo: undo}
    end
  end

  # ---- The input method

  # The draft lies over the text at the caret and is no part of it. All that comes from its start to its end is one step of undo.
  defp typing(%{draft: nil}, %{insert: "", draft: "", delete: {0, 0}}, _), do: :pass
  defp typing(f, change, now) do
    f = if f.draft == nil and change.draft != "", do: %{f | undo: Undo.close(f.undo)}, else: f
    {from, to} = range(f)
    {before, later} = change.delete
    f = write(f, character(f, from - before), character(f, to + later), change.insert, if(f.draft == nil and change.draft == "", do: :letters, else: :draft), now)
    cond do
      change.draft != "" -> %{f | draft: Map.take(change, [:draft, :marks, :caret]), reveal: true}
      f.draft != nil -> %{f | draft: nil, undo: Undo.close(f.undo)}
      true -> f
    end
  end

  # The input method can be behind the text by one change, so a place can be wrong.
  defp character(_, byte) when byte <= 0, do: 0
  defp character(f, byte) do
    case Text.slice(f.doc, byte, byte + 1) do
      "" -> Text.size(f.doc)
      <<c>> when c in 0x80..0xBF -> character(f, byte - 1)
      _ -> byte
    end
  end

  # The person goes elsewhere: the draft becomes text, and the input method starts again.
  defp finish(%{draft: nil} = f, _), do: f
  defp finish(f, now) do
    f = write(f, f.draft.draft, :draft, now)
    todo(%{f | draft: nil, told: nil, undo: Undo.close(f.undo)}, {:typing, nil})
  end

  # ---- The mouse

  defp down(f, {x, y} = point, box, now) do
    f = %{finish(f, now) | focus: true}
    case bar(f, box) do
      {{left, _, _, _}, {_, top, _, h}} when x >= left ->
        # A click beside the handle brings its middle there.
        drag(%{f | press: {:bar, if(y >= top and y < top + h, do: y - top, else: h / 2)}}, box)
      _ ->
        {count, time, {a, b}} = f.click
        count = if now - time <= @again and abs(x - a) <= @near * f.scale and abs(y - b) <= @near * f.scale, do: rem(count, 3) + 1, else: 1
        f = %{f | click: {count, now, point}}
        {f, {byte, _} = place} = under(f, point, box)
        cond do
          :shift in f.mods -> %{move(f, place, true) | press: {:point, f.anchor, f.anchor}}
          count == 1 -> %{move(f, place, false) | press: {:point, byte, byte}}
          true ->
            unit = if count == 2, do: :word, else: :line
            {from, to} = around(f, unit, place, point, box)
            %{go(f, {to, :before}, from) | press: {unit, from, to}}
        end
    end
  end

  defp drag(%{press: {:bar, held}, mouse: {_, y}} = f, box) do
    {_, _, _, h} = area(f, box)
    case bar(f, box) do
      nil -> f
      {{_, top, _, high}, {_, _, _, handle}} -> down_to(f, (y - held - top) / (high - handle) * (Text.rows(f.doc) * f.line - h), h)
    end
  end
  defp drag(%{press: {unit, from, to}, mouse: {x, y} = point} = f, box) do
    {f, {byte, _} = place} = under(f, point, box)
    {a, b} = if unit == :point, do: {byte, byte}, else: around(f, unit, place, point, box)
    old = f.caret
    f = cond do
      unit == :point -> go(f, place, from)
      a < from -> go(f, {a, :after}, to)
      true -> go(f, {max(b, to), :before}, from)
    end
    {left, top, w, h} = area(f, box)
    # The selection goes on while the mouse stands still outside.
    if f.caret != old and not f.ticking and (y < top or y > top + h or (not f.wrap and (x < left or x > left + w))), do: todo(%{f | ticking: true}, {:wait, @tick, {:field, f.id, :scroll}}), else: f
  end
  defp drag(f, _), do: f

  # The word or the line under the mouse.
  defp around(%{kind: :password} = f, _, _, _, _), do: {0, Text.size(f.doc)}
  defp around(f, :line, {byte, side}, _, _) do
    {n, start, line} = Text.find(f.doc, byte, side)
    {first(f, n, start), last(f, n, start + byte_size(line), line)}
  end
  defp around(f, :word, {byte, side} = place, {x, _}, box) do
    {f, n, start, line, layout} = here(f, {byte, side})
    {left, _, _, _} = area(f, box)
    {there, _, _, direction} = Rows.caret(layout, byte - start, f |> local(n, start, line, place) |> elem(1))
    bare = bare(line)
    line = binary_part(line, 0, bare)
    at = byte - start
    # The place is the nearest one, and the letter under the mouse can stand before it.
    before = (x - left + f.left - shift(f, layout) < there) == (direction == :ltr)
    at = if at > 0 and (before or at == bare), do: Rows.prev(line, at, :grapheme), else: at
    from = if at == 0, do: 0, else: Rows.prev(line, Rows.next(line, at, :grapheme), :word)
    {start + from, start + Rows.next(line, at, :word)}
  end
  # All pieces of a long line.
  defp first(_, 0, start), do: start
  defp first(f, n, start) do
    {from, line} = Text.line(f.doc, n - 1)
    if Text.line_end(line) == 0, do: first(f, n - 1, from), else: start
  end
  defp last(f, n, stop, line) do
    if Text.line_end(line) > 0 or n + 1 == Text.lines(f.doc) do
      stop
    else
      {from, line} = Text.line(f.doc, n + 1)
      last(f, n + 1, from + byte_size(line), line)
    end
  end

  defp inside?({left, top, w, h}, x, y), do: x >= left and x < left + w and y >= top and y < top + h

  # The mouse has the shape for text over the text.
  defp point(f, box) do
    shape = case {f.press, f.mouse, bar(f, box)} do
      {{:bar, _}, _, _} -> :arrow
      {{_, _, _}, _, _} -> :text
      {nil, nil, _} -> :arrow
      {nil, {x, _}, {{left, _, _, _}, _}} when x >= left -> :arrow
      _ -> :text
    end
    if shape == f.shape, do: f, else: todo(%{f | shape: shape}, {:cursor, shape})
  end

  # ---- What shows

  # The place of the text in the box. One line stands in the middle.
  defp area(f, {x, y, w, h}) do
    if f.lines, do: {x + f.pad, y + f.pad, max(w - 2 * f.pad - wide(f), 1), max(h - 2 * f.pad, f.line)}, else: {x + f.pad, y + (h - f.line) / 2, max(w - 2 * f.pad, 1), f.line}
  end
  defp box!({x, y, w, h} = box) when is_number(x) and is_number(y) and is_number(w) and is_number(h), do: box
  defp box!(other), do: raise(ArgumentError, "the box of a field is {x, y, width, height} in pixels, and not #{inspect(other, limit: 5)}")

  @doc false
  # The bar to scroll and its handle, two boxes in the window, or nil when all of the text shows.
  def bar(%{lines: false}, _), do: nil
  def bar(f, {x, y, w, h} = box) do
    {_, _, _, high} = area(f, box)
    all = Text.rows(f.doc) * f.line
    {bar, least} = {wide(f), round(@handle * f.scale)}
    if all > high and h > least and w > bar do
      handle = max(h * high / all, least)
      {{x + w - bar, y, bar, h}, {x + w - bar, y + (h - handle) * top(f) / (all - high), bar, handle}}
    end
  end
  # The bar in whole pixels, so the text beside it stays sharp.
  defp wide(f), do: round(@bar * f.scale)

  # The pixels of the text above the box.
  defp top(%{top: {n, down}} = f), do: Text.above(f.doc, n) * f.line + down
  # Another place for the top, as far as the text goes.
  defp down_to(f, y, h) do
    # Whole pixels, so the letters stay sharp and the same place always gives the same numbers.
    y = y |> min(ceil(Text.rows(f.doc) * f.line - h)) |> max(0) |> round()
    {n, rows} = Text.at_row(f.doc, div(y, f.line))
    %{f | top: {n, y - rows * f.line}}
  end
  defp sideways(f, x, box) do
    {_, _, w, _} = area(f, box)
    %{f | left: if(f.wrap, do: 0, else: x |> min(widest(f) + 2 - w) |> max(0))}
  end
  defp widest(f), do: f.view |> Enum.map(fn {_, _, layout, _} -> layout |> Rows.size() |> elem(0) end) |> Enum.max(fn -> 0 end)

  @doc false
  # Makes all of the field right for a box after a change: the rows, the top, the lines that show, and what the input method and the mouse need.
  def settle(f, box) do
    {_, _, w, _} = area = area(f, box)
    # shortcut: a new width takes a step for each line, 14 ms for 100,000 lines and about 0.7 s for 5 million. Count only the lines near the box when a person drags the edge of a window with such a text.
    per = if f.wrap, do: max(trunc(w / (f.size * 0.5)), 1)
    f = if f.wrap and w != f.width, do: %{f | doc: Text.wrap(f.doc, per), layouts: {%{}, %{}, 0}}, else: f
    f = %{f | box: box, width: w} |> unmoved() |> scroll(area, 4)
    %{f | reveal: false} |> tell(area) |> point(box)
  end

  # The row that was at the top before set/2.
  defp unmoved(%{hold: nil} = f), do: f
  defp unmoved(%{hold: {byte, part}, top: {n, _}} = f) do
    {f, _, _, layout} = lay(f, n)
    row = layout |> Rows.rows() |> Enum.count(&(elem(&1, 0) <= byte)) |> max(1)
    %{f | hold: nil, top: {n, (row - 1) * f.line + round(part * f.line)}}
  end

  # A line can have other rows than the guess, and then the top and the caret are elsewhere. So it looks again until nothing moves.
  defp scroll(f, {_, _, w, h} = area, tries) do
    new = f |> show(area) |> reveal(w, h)
    new = down_to(new, top(new), h)
    cond do
      {new.top, new.left} == {f.top, f.left} -> new
      tries == 0 -> show(new, area)
      true -> scroll(new, area, tries - 1)
    end
  end

  # The lines from the top to the end of the box, with those in the pad above and below.
  defp show(f, {x, y, _, h}) do
    pad = if f.lines, do: f.pad, else: 0
    {n, down} = f.top
    {f, n, down} = over(f, n, down, pad)
    {f, view} = show(f, n, y - down, x - f.left, y + h + pad, [])
    %{f | view: Enum.reverse(view)}
  end
  defp over(f, n, down, pad) when down >= pad or n == 0, do: {f, n, down}
  defp over(f, n, down, pad) do
    {f, _, _, layout} = lay(f, n - 1)
    over(f, n - 1, down + elem(Rows.size(layout), 1), pad)
  end
  defp show(f, n, y, x, stop, out) do
    {f, start, _, layout} = lay(f, n)
    {_, high} = Rows.size(layout)
    out = [{x + shift(f, layout), y, layout, start} | out]
    if y + high < stop and n + 1 < Text.lines(f.doc), do: show(f, n + 1, y + high, x, stop, out), else: {f, out}
  end
  # A line from right to left that does not wrap stands at the right side.
  defp shift(f, layout) do
    if not f.wrap and match?({_, _, _, :rtl}, Rows.caret(layout, 0, :before)), do: max(f.width - elem(Rows.size(layout), 0), 0), else: 0
  end

  # The box goes to the caret.
  defp reveal(%{reveal: false} = f, _, _), do: f
  defp reveal(f, w, h) do
    {f, {x, y, high}} = spot(f)
    top = top(f)
    f = cond do
      y < top -> down_to(f, y, h)
      y + high > top + h -> up_from(f, y, high, h)
      true -> f
    end
    left = cond do
      f.wrap -> 0
      x < f.left -> x
      x + 2 > f.left + w -> x + 2 - w
      true -> f.left
    end
    # Two pixels for the caret at the end. When the text of one line gets shorter, no empty place stays behind it.
    %{f | left: if(f.lines, do: left, else: min(left, widest(f) + 2 - w)) |> max(0)}
  end
  # The row of the caret is the last one. The lines above it are measured on the way, or a guess would bring the box elsewhere.
  defp up_from(f, y, high, h) do
    {n, rows} = Text.at_row(f.doc, trunc(y / f.line))
    up(f, n, y - rows * f.line + high - h)
  end
  defp up(f, n, down) when down >= 0 or n == 0, do: %{f | top: {n, max(ceil(down), 0)}}
  defp up(f, n, down) do
    {f, _, _, layout} = lay(f, n - 1)
    up(f, n - 1, down + elem(Rows.size(layout), 1))
  end

  # The options of Vole.typing/2, when they are others than before.
  defp tell(f, {left, top, _, _}) do
    {f, now} = if f.focus and not f.read_only do
      {f, {x, y, h}} = spot(f)
      {f, [kind: f.kind, lines: f.lines, caret: {left + x - f.left, top + y - top(f), 1, h}] ++ if(f.kind == :password, do: [], else: near(f))}
    else
      {f, nil}
    end
    if now == f.told, do: f, else: todo(%{f | told: now}, {:typing, now})
  end
  defp near(f) do
    {from, to} = range(f)
    before = Text.slice(f.doc, max(from - @side, 0), from)
    later = Text.slice(f.doc, to, min(to + @side, Text.size(f.doc)))
    [before: whole(before), after: if(String.valid?(later), do: later, else: later |> :unicode.characters_to_binary() |> elem(1)), selected: if(to - from <= @most, do: Text.slice(f.doc, from, to), else: "")]
  end
  defp whole(<<c, rest::binary>>) when c in 0x80..0xBF, do: whole(rest)
  defp whole(text), do: text

  # ---- Lines and their layouts

  # The line n with its layout: {field, start, line, layout}.
  defp lay(f, n) do
    {start, line} = Text.line(f.doc, n)
    {f, layout} = layout(f, n, line, shown(f, n, start, line))
    {_, high} = Rows.size(layout)
    {%{f | doc: Text.measure(f.doc, n, round(high / f.line))}, start, line, layout}
  end
  # The line of a place: {field, n, start, line, layout}
  defp here(f, {byte, side}) do
    {n, _, _} = Text.find(f.doc, byte, side)
    {f, start, line, layout} = lay(f, n)
    {f, n, start, line, layout}
  end

  defp layout(f, _, _, text) when f.spans == nil or f.kind == :password, do: made(f, text, [])
  defp layout(f, n, line, text) when byte_size(line) < @piece do
    number = if is_function(f.spans, 2), do: Text.number(f.doc, n)
    kept(f, {f.asked, number, text}, 0, &made(&1, text, ask(&1, text, number)))
  end
  # It can be a piece, and the program gets the whole line one time.
  defp layout(f, n, _, text) do
    kept(f, {f.asked, :piece, n, f.edits, f.draft && {f.draft.draft, f.caret}}, 0, fn f ->
      {first, last} = Text.pieces(f.doc, n)
      {{from, _}, {to, piece}} = {Text.line(f.doc, first), Text.line(f.doc, last)}
      if to + byte_size(piece) - from > @whole do
        made(f, text, [])
      else
        pieces = for m <- first..last, {start, line} = Text.line(f.doc, m), do: shown(f, m, start, line)
        all = IO.iodata_to_binary(pieces)
        number = if is_function(f.spans, 2), do: Text.number(f.doc, n)
        {f, spans} = kept(f, {f.asked, number, :all, all}, byte_size(all), &{&1, ask(&1, all, number)})
        at = pieces |> Enum.take(n - first) |> IO.iodata_length()
        made(f, text, for({from, to, look} <- spans, from < at + byte_size(text) and to > at, do: {max(from - at, 0), min(to - at, byte_size(text)), look}))
      end
    end)
  end
  # The spans of a line as the program gives them. It hears of a change only after the event, so its places can be those of before. Then they end with the line, and do not cut a character.
  defp ask(f, text, number) do
    spans = if number, do: f.spans.(text, number), else: f.spans.(text)
    size = byte_size(text)
    # A start behind the end is an old one too, also when the end of the span is that of the line.
    good? = fn one -> with({from, to, look} when is_integer(from) and is_integer(to) and from >= 0 and to >= 0 and (from <= to or from > size) <- one, do: Keyword.keyword?(look), else: (_ -> false)) end
    if not is_list(spans) or List.improper?(spans) or not Enum.all?(spans, good?),
      do: raise(ArgumentError, "the function of spans: gives a list of {from, to, options}, with places in the bytes of the line, and not #{inspect(spans, limit: 5, printable_limit: 80)}")
    for {from, to, look} <- spans, from = border(text, from), to = border(text, to), from < to, do: {from, to, look}
  end
  defp border(text, at) when at >= byte_size(text), do: byte_size(text)
  defp border(text, at), do: if(:binary.at(text, at) in 0x80..0xBF, do: border(text, at - 1), else: at)

  # `shown/4` gave a copy of the text, so it does not keep the block that it was in.
  defp made(f, text, spans) do
    kept(f, if(spans == [], do: text, else: {text, spans}), byte_size(text), &{&1, Rows.layout(text, font: &1.font, size: &1.size, line: &1.line, direction: &1.direction, width: if(&1.wrap, do: &1.width), spans: spans)})
  end
  # The value of a key, which stays for as long as it is in use: {field, value}.
  defp kept(%{layouts: {new, old, _}} = f, key, size, make) do
    case new do
      %{^key => value} -> {f, value}
      _ ->
        {f, value} = case old do
          %{^key => value} -> {f, value}
          _ -> make.(f)
        end
        {new, old, bytes} = f.layouts
        # With spans, a line has two of them.
        full = map_size(new) >= if(f.spans, do: 2 * @kept, else: @kept) or bytes + size > @heavy
        {%{f | layouts: if(full, do: {%{key => value}, new, size}, else: {Map.put(new, key, value), old, bytes + size})}, value}
    end
  end

  # What a person sees of a line: dots for a password, and the draft at the caret.
  defp shown(f, n, start, line) do
    line = binary_part(line, 0, bare(line))
    {byte, side} = f.caret
    if f.draft != nil and byte >= start and byte <= start + byte_size(line) and match?({^n, _, _}, Text.find(f.doc, byte, side)) do
      <<before::binary-size(^byte - ^start), later::binary>> = line
      dots(f, before) <> dots(f, f.draft.draft) <> dots(f, later)
    else
      f |> dots(line) |> :binary.copy()
    end
  end
  defp dots(%{kind: :password}, text), do: String.duplicate("•", String.length(text))
  defp dots(_, text), do: text

  # A byte of a line in what a person sees of it, and the way back.
  defp dotted(%{kind: :password}, line, byte), do: 3 * String.length(binary_part(line, 0, byte))
  defp dotted(_, _, byte), do: byte
  defp undotted(%{kind: :password}, line, byte), do: line |> String.graphemes() |> Enum.take(div(byte, 3)) |> Enum.sum_by(&byte_size/1)
  defp undotted(_, _, byte), do: byte

  # A place of the text in its line, and back. Between two pieces of a long line, the side says which one it is, as at the end of a row that goes on.
  defp local(f, n, start, line, {byte, side}), do: {dotted(f, line, byte - start), if(byte == start and piece?(f, n), do: :before, else: side)}
  defp global(f, n, start, line, {byte, side}) do
    cond do
      byte == 0 and piece?(f, n) -> {start, :after}
      byte == byte_size(line) and byte > 0 and n + 1 < Text.lines(f.doc) -> {start + byte, :before}
      true -> {start + undotted(f, line, byte), side}
    end
  end
  defp piece?(f, n), do: n > 0 and f.doc |> Text.line(n - 1) |> elem(1) |> Text.line_end() == 0

  # The caret in the pixels of the whole text: {field, {x, y, height}}. In a draft, it is where the input method has it.
  defp spot(f) do
    {f, n, start, line, layout} = here(f, f.caret)
    {byte, side} = local(f, n, start, line, f.caret)
    {byte, side} = case f.draft do
      nil -> {byte, side}
      %{draft: text, caret: caret} -> {byte + byte_size(dots(f, binary_part(text, 0, if(caret, do: elem(caret, 1), else: byte_size(text))))), :before}
    end
    {x, y, h, _} = Rows.caret(layout, byte, side)
    # Inside of a letter it stands between the two sides, so the person sees that it moved.
    x = with nil <- f.draft, {a, b} when a != b <- letter(f, elem(f.caret, 0)), {end_x, ^y, _, _} <- Rows.caret(layout, dotted(f, line, b - start), :before),
          do: x + (end_x - x) * (elem(f.caret, 0) - a) / (b - a), else: (_ -> x)
    {f, {x + shift(f, layout), Text.above(f.doc, n) * f.line + y, h}}
  end

  # The nearest place to a point in the pixels of the whole text, and to one in the window.
  defp at(f, {x, y}) do
    y = y |> min(Text.rows(f.doc) * f.line - 0.5) |> max(0)
    {n, rows} = Text.at_row(f.doc, trunc(y / f.line))
    {f, start, line, layout} = lay(f, n)
    place = Rows.at(layout, {x - shift(f, layout), y - rows * f.line})
    {f, global(f, n, start, line, place)}
  end
  defp under(f, {x, y}, box) do
    {left, top, _, _} = area(f, box)
    at(f, {x - left + f.left, y - top + top(f)})
  end
end
