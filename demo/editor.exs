# An editor with a list of files and a window to find a word: mix run demo/editor.exs [folder]
# Ctrl+S saves, Ctrl+F finds, Ctrl+G goes to a line, and Ctrl with + or - changes the size of the letters. The right button of the mouse opens a menu. Without a folder it makes one with two texts, and one of them has 100,000 lines.
defmodule Editor do
  alias Vole.Field

  # The width of the list and the height of each of its rows.
  @side 180
  @row 28
  # The box of the field in the window to find.
  @find {12, 12, 336, 32}
  # What a click with the right button shows. Each one is a function of `Vole.Field`.
  @menu [undo: "Undo", redo: "Redo", cut: "Cut", copy: "Copy", paste: "Paste"]
  # The keys for the size of the letters, by their place on a US keyboard. On many others the + needs Shift.
  @sizes %{"=" => 1, {:pad, "+"} => 1, "-" => -1, {:pad, "-"} => -1}
  # What is around the text, and the words in quotes. The rest of the text has the colors of `Vole.Field`.
  @light %{back: "f3f3f3", text: "1f1f1f", open: "cfe0f5", gray: "808080", quote: "a31515"}
  @dark %{back: "2b2b2b", text: "e8e8e8", open: "264f78", gray: "808080", quote: "ce9178"}

  def main(folder) do
    # Also when the supervisor of the window ends, the loop goes on and keeps what is not saved.
    Process.flag(:trap_exit, true)
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Editor)
    {:ok, _} = Vole.open(supervisor: Editor, title: "Editor", size: {1000, 640}, min: {400, 200}, scale: true)
    # A link is not in the list, because a save would put a file in its place.
    files = for name <- folder |> File.ls!() |> Enum.sort(), match?({:ok, %{type: :regular}}, File.lstat(Path.join(folder, name))), do: name
    # Each file that was open keeps its field, with its caret, its undo and what is not saved. disk has the sum of what the file had when the editor read or wrote it.
    st = %{folder: folder, files: files, open: nil, fields: %{}, disk: %{}, changed: MapSet.new(), find: nil, menu: nil, note: "", size: {1000, 640}, letters: 16, names: %{}}
    if loop(if(files == [], do: st, else: open(st, hd(files)))) == :end, do: Vole.close()
  end

  defp loop(over) when over in [:end, :lost], do: over
  defp loop(st) do
    next = try do
      st = show(st)
      receive do
        {:vole, :find, event} -> find(st, event)
        {:vole, event} -> event(st, event)
        {:EXIT, _, _} -> lost(st)
      end
    catch
      # Vole ended in the middle of a call.
      :exit, _ -> lost(st)
    end
    loop(next)
  end

  # ---- The window with the text

  defp event(st, {:size, w, h} = event) when w > 0, do: write(%{st | size: {w, h}}, event)
  defp event(st, :lost), do: lost(st)
  # The first time it says what is not saved, and the second time it ends.
  defp event(st, :close) do
    st = finish(st)
    if MapSet.size(st.changed) == 0 or st.note =~ "Close again", do: :end, else: %{st | note: "Not saved: #{Enum.join(st.changed, ", ")}. Close again to lose it."}
  end
  defp event(%{open: name} = st, {:mouse, :down, :right, x, y}) when name != nil and x >= @side, do: %{st | menu: {x, y}}
  # An open menu takes the next click, also one beside it.
  defp event(%{menu: {_, _}} = st, {:mouse, :down, _, x, y}) do
    case Enum.find(menu(st), fn {_, _, {left, top, w, h}, _} -> x in left..(left + w - 1) and y in top..(top + h - 1) end) do
      {what, _, _, true} -> pick(st, what)
      {_, _, _, false} -> st
      nil -> %{st | menu: nil}
    end
  end
  defp event(%{menu: {_, _}} = st, {:key, :down, :escape}), do: %{st | menu: nil}
  defp event(%{menu: {_, _}} = st, {:access, :press, {:menu, what}}), do: pick(st, what)
  defp event(st, {:mouse, :down, :left, x, y} = event) when x < @side do
    if name = Enum.at(st.files, div(y, @row)), do: open(st, name), else: write(st, event)
  end
  defp event(st, {:access, :press, {:file, name}}), do: open(st, name)
  defp event(%{open: name} = st, {:key, :down, key} = event) when name != nil do
    case {key, Field.held(st.fields[st.open])} do
      {"S", [:ctrl]} -> save(st)
      {"F", [:ctrl]} -> find(st, st.find || word(""))
      {"G", [:ctrl]} -> find(st, word(":"))
      _ -> write(st, event)
    end
  end
  defp event(%{open: name} = st, {:key_at, :down, key}) when name != nil and is_map_key(@sizes, key) do
    letters = (st.letters + @sizes[key]) |> max(8) |> min(48)
    if Field.held(st.fields[name]) -- [:shift] == [:ctrl], do: set(%{st | letters: letters}, size: letters), else: st
  end
  defp event(st, {:theme, _}), do: set(st, spans: spans())
  defp event(st, event), do: write(st, event)

  # Only the open file has a box. The others hear which keys are down, so a Ctrl that comes up now is not down there.
  defp write(st, event) do
    {fields, todo} = Field.form(Map.to_list(st.fields), event, %{st.open => box(st)})
    run(%{st | fields: Map.new(fields)}, todo)
  end
  defp pick(st, what) do
    {field, todo} = apply(Field, what, [st.fields[st.open]])
    run(%{put_in(st.fields[st.open], field) | menu: nil}, todo)
  end
  defp run(st, todo) do
    said = Field.run(todo)
    changed = for {:changed, name} <- todo, do: name
    copied(%{st | changed: MapSet.union(st.changed, MapSet.new(changed)), note: if(changed == [], do: st.note, else: "")}, said)
  end
  defp copied(st, :ok), do: st
  # A cut took the text away too.
  defp copied(st, {:error, why}), do: %{st | note: "The clipboard did not take the text (#{why}). Ctrl+Z brings a cut back."}
  # Also the files that do not show now.
  defp set(st, options), do: %{st | fields: Map.new(st.fields, fn {name, field} -> {name, Field.set(field, options)} end)}
  # The words in quotes of a line. The function has the color, so another theme needs a new one.
  defp spans do
    color = colors(Vole.theme()).quote
    fn line -> for [{at, size}] <- Regex.scan(~r/"[^"]*"/, line, return: :index), do: {at, at + size, color: color} end
  end
  # A click beside the text: what the input method still has open becomes a part of it.
  defp finish(st), do: write(st, {:mouse, :down, :left, -1, -1})

  # ---- The files

  defp open(st, name) do
    with nil <- st.fields[name], {:ok, text} <- File.read(Path.join(st.folder, name)), true <- String.valid?(text) do
      open(%{st | fields: Map.put(st.fields, name, Field.new(id: name, text: text, lines: true, size: st.letters, spans: spans())), disk: Map.put(st.disk, name, :erlang.md5(text))}, name)
    else
      # As a click on it does. The field of before gives the keyboard away.
      %Field{} -> write(%{st | open: name, note: "", menu: nil}, {:access, :focus, name})
      false -> %{st | note: "#{name} is not a text in UTF-8."}
      {:error, why} -> %{st | note: "#{name}: #{:file.format_error(why)}."}
    end
  end

  # When another program changed the file, it says so, and the second Ctrl+S writes over that change.
  defp save(st) do
    st = finish(st)
    {name, path, text} = {st.open, Path.join(st.folder, st.open), Field.text(st.fields[st.open])}
    again = "Another program changed #{name}. Ctrl+S again writes over it."
    same = with({:ok, now} <- File.read(path), do: :erlang.md5(now) == st.disk[name], else: (_ -> false))
    with true <- same or st.note == again, :ok <- put(path, path, text) do
      %{st | changed: MapSet.delete(st.changed, name), disk: %{st.disk | name => :erlang.md5(text)}, note: "#{name} is saved."}
    else
      false -> %{st | note: again}
      {:error, why} -> %{st | note: "#{name} is not saved: #{:file.format_error(why)}."}
    end
  end

  # The window is gone, and no call of Vole works now. Each text that is not saved goes beside its file.
  defp lost(st) do
    for {name, field} <- st.fields, {field, todo} = Field.focus(field, false, box(st)), name in st.changed or {:changed, name} in todo do
      path = Path.join(st.folder, name)
      with {:error, why} <- put(path, path <> ".unsaved", Field.text(field)), do: IO.puts(:stderr, "The text of #{name} is lost: #{:file.format_error(why)}.")
    end
    :lost
  end

  # The text goes into a second file, which then takes the place of `to`. So a full disk or a crash leaves the old file as it was. It has the rights of the file at `path`.
  defp put(path, to, text) do
    new = "#{to}.#{System.pid()}.new"
    mode = with({:ok, stat} <- File.stat(path), do: rem(stat.mode, 0o1000), else: (_ -> 0o600))
    with :ok <- File.write(new, ""), :ok <- File.chmod(new, mode), :ok <- File.write(new, text, [:sync]), :ok <- File.rename(new, to) do
      :ok
    else
      error -> File.rm(new); error
    end
  end

  # ---- The window to find a word, or a line as :120

  defp word(text), do: Field.new(id: :find, max: 1000, text: text, focus: true) |> Field.select({1, 1})

  defp find(st, %Field{} = field) do
    {:ok, :find, _} = Vole.window(:find, parent: :main, title: "Find", size: {360, 56}, min: {360, 56}, max: {360, 56}, focus: true, scale: true)
    %{st | find: field}
  end
  defp find(%{find: nil} = st, _), do: st
  defp find(st, :closed), do: %{st | find: nil}
  defp find(st, event) when event in [:close, {:key, :down, :escape}] do
    Vole.close(:find)
    %{st | find: nil}
  end
  defp find(st, {:key, :down, :enter}) do
    {text, word, {_, caret}} = {Field.text(st.fields[st.open]), Field.text(st.find), Field.selection(st.fields[st.open])}
    places = with ":" <> digits <- word, {number, ""} <- Integer.parse(digits), byte = Field.byte(st.fields[st.open], number) do
      [{byte, byte}]
    else
      # From the caret to the end, and then from the start.
      _ -> for from <- [caret, 0], word != "", {at, n} <- [:binary.match(text, word, scope: {from, byte_size(text) - from})], do: {at, at + n}
    end
    if places == [], do: %{st | note: "Nothing found."}, else: %{put_in(st.fields[st.open], Field.select(st.fields[st.open], hd(places))) | note: ""}
  end
  defp find(st, event) do
    {field, todo} = Field.event(st.find, event, @find)
    copied(%{st | find: field}, Field.run(todo, :find))
  end

  # ---- The pictures, and what a screen reader hears

  defp colors(theme), do: if(theme == :dark, do: @dark, else: @light)

  # The place of the text. The numbers of the lines are at its left side, and get more room when there are more of them.
  defp box(%{size: {w, h}} = st) do
    digits = if field = st.fields[st.open], do: field |> Field.line(:last) |> elem(0) |> Integer.digits() |> length(), else: 1
    left = @side + 24 + 9 * digits
    {left, 0, max(w - left, 1), max(h - @row, 1)}
  end

  # The rows of the open menu, inside of the window: {function, name, box, does it do something now?}
  defp menu(%{menu: nil}), do: []
  defp menu(%{menu: {x, y}, size: {w, h}} = st) do
    {left, top} = {max(min(x, w - 120), 0), max(min(y, h - @row * length(@menu)), 0)}
    for {{what, name}, n} <- Enum.with_index(@menu), do: {what, name, {left, top + n * @row, 120, @row}, Field.can?(st.fields[st.open], what)}
  end
  defp around([{_, _, {x, y, w, h}, _} | _] = rows), do: {x, y, w, h * length(rows)}

  # The numbers beside the lines that show. A line can stand over the edge, so they have a clip.
  defp numbers(st, {left, y, _, h} = box, color) do
    numbers = for line <- Field.lines(st.fields[st.open], box), do: {:text, left - 12, line.baseline, min(st.letters, 14), color, "#{line.number}", align: :right}
    {:group, [clip: {:rect, @side, y, left - @side, h}], numbers}
  end

  defp place(field) do
    {{_, caret}, {count, _}} = {Field.selection(field), Field.line(field, :last)}
    "Line #{field |> Field.line(caret) |> elem(0)} of #{count}"
  end

  defp show(%{size: {w, h}} = st) do
    theme = Vole.theme()
    colors = colors(theme)
    {field, box, menu} = {st.fields[st.open], box(st), menu(st)}
    place = if field, do: place(field), else: ""
    files = for {name, n} <- Enum.with_index(st.files), do: {name, {0, n * @row, @side, @row}, if(name in st.changed, do: name <> " *", else: name)}
    # The layout of a name stays, so a picture that did not change has the same items, and Vole.show/2 draws nothing.
    names = for {_, {_, y, w, _}, text} <- files, y < h, into: %{}, do: {text, st.names[text] || Vole.Text.layout(text, size: 14, width: w - 24, rows: 1, cut: "…")}
    rows = for {name, {x, y, w, high}, text} <- files, y < h, do: [if(name == st.open, do: {:rect, x, y, w, high, fill: colors.open}, else: []), {:layout, 12, y + 6, names[text], colors.text, []}]
    Vole.show([
      {:rect, 0, 0, w, h, fill: colors.back},
      rows,
      if(field, do: [numbers(st, box, colors.gray), Field.items(field, box, theme: theme, colors: [edge: nil, focus: nil])], else: []),
      {:group, [clip: {:rect, @side, h - @row, max(w - @side - 180, 0), @row}], [{:text, @side + 8, h - 9, 14, colors.text, st.note, []}]},
      {:text, w - 12, h - 9, 14, colors.text, place, align: :right},
      if(menu != [], do: with({x, y, w, h} <- around(menu), do: {:rect, x, y, w, h, fill: colors.back, stroke: {1, colors.gray}}), else: []),
      for({_, name, {x, y, _, _}, on} <- menu, do: {:text, x + 12, y + 19, 14, if(on, do: colors.text, else: colors.gray), name, []})
    ])
    items = for {name, box, text} <- files, do: {:item, {:file, name}, text, [box: box, selected: name == st.open]}
    text = if field, do: [Field.access(field, box, st.open), {:status, :place, place, [box: {w - 180, h - @row, 180, @row}]}], else: []
    note = {:status, :note, st.note, [box: {@side, h - @row, max(w - @side - 180, 0), @row}, live: true]}
    rows = for {what, name, box, on} <- menu, do: {:menu_item, {:menu, what}, name, [box: box, disabled: not on]}
    menu = if menu != [], do: [{:menu, :menu, "Edit", [box: around(menu)], rows}], else: []
    Vole.access(:main, {:window, :root, "Editor", [], [{:list, :files, "Files", [], items}] ++ text ++ [note] ++ menu})
    if st.find do
      Vole.show([{:rect, 0, 0, 360, 56, fill: colors.back} | Field.items(st.find, @find, theme: theme, hint: "A word or :line, then Enter")], window: :find)
      Vole.access(:find, {:window, :root, "Find", [], [Field.access(st.find, @find, "Find")]})
    end
    %{st | names: names}
  end

  # Two texts to try it with.
  def texts do
    folder = Path.join(System.tmp_dir!(), "vole-editor")
    File.mkdir_p!(folder)
    for {name, text} <- ["hello.txt": "Hello! Grüße! مرحبا بالعالم 👋\n", "long.txt": Enum.map(1..100_000, &"This is line #{&1} of a long text.\n")],
        path = Path.join(folder, "#{name}"), not File.exists?(path), do: File.write!(path, text)
    folder
  end
end

Editor.main(List.first(System.argv()) || Editor.texts())
