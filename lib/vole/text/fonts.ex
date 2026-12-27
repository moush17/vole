defmodule Vole.Text.Fonts do
  @moduledoc false
  # The fonts of the system: the families, the best font of a family, and the font for characters that another font does not have.
  #
  #     {:ok, font} = Vole.Text.Fonts.find("Noto Sans", weight: 700)
  #     {:ok, bold} = Vole.Text.Fonts.load(font)
  #     {:ok, font} = Vole.Text.Fonts.fallback(~c"永", lang: "ja")
  #
  # The first call reads the folders of the system and makes an index of all fonts. It keeps the index in the cache folder of the user, so the next start reads only the files that are new.
  # A program sees a font that comes later when it starts again.
  #
  # On Windows the fonts come from the folder of Windows, from that of the user, and from the paths in the registry. On Linux they come from the folders in `fonts.conf`, or from
  # `/usr/share/fonts`, `/usr/local/share/fonts` and `~/.local/share/fonts` when there is no such file. Vole reads `<dir>`, `<include>` and the `<prefer>` lists of an `<alias>` there, and leaves out all other
  # rules. `FONTCONFIG_FILE` can name another file. No program and no library has to be there for it.
  #
  # A file that is no font, or a broken one, is left out with a line in the log. A font with no Unicode table, such as Wingdings, is left out too.
  #
  # A font here is a map: `source` for `Vole.Font.load/1`, `axes` for `Vole.Font.vary/2`, and its `family`, `style`, `weight` and `outlines` (`false` for a font of pictures).
  alias Vole.{Font, Text.Index, Text.Unicode}

  @key {__MODULE__, :index}
  # The limits for folders from strangers: a file of settings has at most 1 MB, and there are at most 1,000 of them.
  @conf 1024 * 1024
  @confs 1000
  @folders 4096
  @files 65_536
  @deep 16
  @answers 50_000
  # The most bytes of the file with the index. 300 fonts need 0.5 MB. A larger one is read as if it were not there.
  @cache 32 * 1024 * 1024

  # The first family that is there wins.
  # From Microsoft's list of the fonts of Windows 11, and its page on fonts and scripts. A family that only an optional feature brings stands last. Segoe UI has Latin, Greek, Cyrillic, Arabic, Hebrew, Armenian and Georgian.
  @windows %{default: ["Segoe UI", "Tahoma", "Arial"], mono: ["Consolas", "Cascadia Mono", "Courier New"], serif: ["Times New Roman", "Cambria", "Georgia"], emoji: ["Segoe UI Emoji", "Segoe UI Symbol"]}
  @linux %{
    default: ["Noto Sans", "DejaVu Sans", "Liberation Sans"], mono: ["Noto Sans Mono", "DejaVu Sans Mono", "Liberation Mono"], serif: ["Noto Serif", "DejaVu Serif", "Liberation Serif"],
    emoji: ["Noto Color Emoji", "Noto Emoji"]}
  @aliases %{"sans-serif" => :default, "monospace" => :mono, "serif" => :serif, "emoji" => :emoji}
  @scripts (for {scripts, families} <- [
              {[:Deva, :Beng, :Gujr, :Guru, :Knda, :Mlym, :Orya, :Sinh, :Taml, :Telu, :Olck, :Sora, :Cakm, :Mtei], ["Nirmala UI"]},
              {[:Thai, :Khmr, :Laoo, :Bugi], ["Leelawadee UI"]},
              {[:Mymr], ["Myanmar Text"]},
              {[:Ethi, :Nkoo, :Osma, :Tfng, :Vaii, :Adlm, :Bamu], ["Ebrima"]},
              {[:Cher, :Cans], ["Gadugi"]},
              {[:Java], ["Javanese Text"]},
              {[:Mong], ["Mongolian Baiti"]},
              {[:Phag], ["Microsoft PhagsPa"]},
              {[:Tibt], ["Microsoft Himalaya"]},
              {[:Talu], ["Microsoft New Tai Lue"]},
              {[:Tale], ["Microsoft Tai Le"]},
              {[:Yiii], ["Microsoft Yi Baiti"]},
              {[:Thaa], ["MV Boli"]},
              {[:Syrc], ["Segoe UI Historic", "Estrangelo Edessa"]},
              {[:Zyyy, :Zinh, :Brai, :Dsrt], ["Segoe UI Symbol", "Cambria Math", "Segoe UI Emoji"]}
            ], script <- scripts, into: %{}, do: {script, families})
  # For all other scripts of Windows, most of them old ones.
  @others ["Segoe UI Historic", "Segoe UI Symbol", "Sans Serif Collection"]
  # One character of Chinese, Japanese and Korean has another shape in each language, so these go by the language. The names of Noto are for Linux, where the lists of `fonts.conf` have no language.
  @languages [
    ja: ["Yu Gothic UI", "Meiryo UI", "MS UI Gothic", "Noto Sans CJK JP", "Noto Sans JP", "Source Han Sans"],
    ko: ["Malgun Gothic", "Noto Sans CJK KR", "Noto Sans KR", "Source Han Sans K", "NanumGothic"],
    hans: ["Microsoft YaHei UI", "SimSun", "Noto Sans CJK SC", "Noto Sans SC", "Source Han Sans SC", "WenQuanYi Micro Hei"],
    hant: ["Microsoft JhengHei UI", "PMingLiU-ExtB", "Noto Sans CJK TC", "Noto Sans TC", "Source Han Sans TC"]]
  @east [:Hani, :Hira, :Kana, :Hang, :Bopo]

  @doc "The names of the families, in the order of the letters. The first call waits for the index."
  def families do
    case index() do
      {:ok, index} -> for {_, [face | _]} <- index.families, uniq: true, do: hd(face.names)
      {:error, text} -> raise text
    end |> Enum.sort_by(&String.downcase/1)
  end

  @doc """
  The font of a family that is nearest to `weight: 400`, `width: 100` (percent) and `italic: false`: `{:ok, font}` or `{:error, text}`. The case of the letters in the name does not count.
  `:default`, `:mono`, `:serif` and `:emoji` are the families that the system has for it. The first call waits for the index, for 10 seconds at most.
  """
  def find(name, opts \\ []) when is_binary(name) or name in [:default, :mono, :serif, :emoji] do
    wish = wish(Vole.Options.check!(opts, weight: 400, width: 100, italic: false))
    with {:ok, index} <- index() do
      faces = if is_binary(name), do: Map.get(index.families, String.downcase(name), []), else: first(index, name)
      case best(faces, wish) do
        nil -> {:error, "the system has no font #{inspect(name)}. Vole looked in #{Enum.join(index.folders, ", ")}"}
        face -> {:ok, answer(face, wish)}
      end
    end
  end

  # The default font must have letters.
  defp first(index, name) do
    char = if name == :emoji, do: 0x1F600, else: ?a
    Enum.find_value(index.lists[name], fn family -> with([] <- having(index.families[family], [char]), do: nil) end) ||
      having(Enum.find_value(index.all, [], &(having([&1], [char]) != [] && index.families[String.downcase(hd(&1.names))])), [char])
  end

  @doc """
  The font for a list of characters that belong together, such as a letter with its marks, when the fonts of the program do not have them. It never waits. It gives

  - `{:ok, font}`
  - `nil`: no font of the system has all of the characters
  - `:indexing`: the index is not there yet. This call starts it

  `like: :mono` or `:serif` begins with those families, and `script:` is the script of the text around, when the characters have none of their own. `weight:`, `width:` and `italic:` are as in `find/2`.
  Chinese, Japanese and Korean have other shapes for one character. `lang: "ja"` says which one, then the languages of the system count, and then `guess:`, a language that the text looks like.

  The order: the default font, the list for the language and the script, the lists of the system, and then each font of the index, those of a normal weight first, then by name. An emoji begins with the emoji fonts.
  The answer for the same characters is kept. `without:` is a list of `source`, for fonts that can not be read.
  """
  def fallback(chars, opts \\ []) when is_list(chars) do
    opts = Vole.Options.check!(opts, script: nil, lang: nil, guess: nil, like: :default, weight: 400, width: 100, italic: false, without: [])
    case :persistent_term.get(@key, nil) do
      nil -> Index.start(); :indexing
      index -> Index.kept({chars, opts}, @answers, fn -> choose(index, chars, opts) end)
    end
  end

  defp choose(index, chars, opts) do
    wish = wish(opts)
    script = Enum.find_value(chars, opts[:script] || :Zyyy, fn c -> with(s when s in [:Zyyy, :Zinh] <- elem(Unicode.of(c), 2), do: nil) end)
    {_, _, _, _, _, _, flags} = Unicode.of(hd(chars ++ [?a]))
    emoji = if 0xFE0F in chars or (Bitwise.band(flags, 16) != 0 and 0xFE0E not in chars), do: index.lists.emoji, else: []
    east = script in @east or Enum.any?(chars, fn c -> Enum.any?(Unicode.scripts(c), &(&1 in @east)) end)
    first = if east do
      language = case script do
        s when s in [:Hira, :Kana] -> :ja
        :Hang -> :ko
        :Bopo -> :hant
        _ -> Enum.find_value([opts[:lang]] ++ index.languages ++ [opts[:guess]], :hans, &east/1)
      end
      @languages[language] ++ Enum.flat_map(@languages, &elem(&1, 1))
    else
      Map.get(@scripts, script, []) ++ @others
    end
    lists = index.lists
    families = emoji ++ Enum.take(lists[opts[:like]], 1) ++ Enum.map(first, &String.downcase/1) ++ lists[opts[:like]] ++ lists.default
    # U+FE0E asks for a letter without color. The font of emoji can still come from the index, when no other one has it.
    families = if 0xFE0E in chars, do: Enum.reject(families, &(&1 == List.first(lists.emoji))), else: families
    # A selector or a joiner shows nothing, so a font can be without it.
    chars = Enum.reject(chars, &(Bitwise.band(elem(Unicode.of(&1), 6), 32) != 0))
    # A stranger can send many characters that no font has, and a walk over all fonts for each one is slow.
    if having([%{ranges: index.any}], chars) != [] do
      having = fn faces -> faces |> having(chars) |> Enum.reject(&({:file, &1.path, &1.index} in opts[:without])) end
      faces = Enum.find_value(families, fn family -> with([] <- having.(index.families[family]), do: nil) end) ||
        Enum.find_value(index.all, [], fn face -> having.([face]) != [] && having.(index.families[String.downcase(hd(face.names))]) end)
      if face = best(faces, wish), do: {:ok, answer(face, wish)}
    end
  end

  defp east(nil), do: nil
  defp east(lang) do
    case lang |> String.downcase() |> String.split(["-", "_", ".", "@"]) do
      ["ja" | _] -> :ja
      ["ko" | _] -> :ko
      ["zh" | more] -> if Enum.any?(more, &(&1 in ~w(hant tw hk mo))), do: :hant, else: :hans
      _ -> nil
    end
  end

  @doc "Reads a font of `find/2` or `fallback/2`: `{:ok, font}` or `{:error, text}`, as `Vole.Font.load/1`. Keep the answer, because each call reads the file again."
  def load(%{source: source, axes: axes}) do
    with {:ok, font} when axes != %{} <- Font.load(source), do: Font.vary(font, axes)
  end

  @doc false
  # `:reg` and `:bold` of `Vole.open/1` on Linux, for a program that names no fonts. With no font on the system, or with a broken one, only a text raises, and not the window.
  def default do
    for {name, weight} <- [reg: 400, bold: 700], {:ok, font} <- [find(:default, weight: weight)], {:ok, font} <- [load(font)], font.kind, into: %{}, do: {name, font}
  end

  @doc false
  # Where the index comes from, for a text of an error.
  def folders, do: with(nil <- :persistent_term.get(@key, nil), do: %{folders: []}).folders

  @doc false
  # The error for a `:text` with a font that is not there. `fonts` are those of `Vole.open/1`.
  def missing(name, fonts) when fonts == %{} and name not in [:reg, :bold] do
    "there is no font #{inspect(name)}, only :reg and :bold of the system. fonts: of Vole.open names others, and font: also takes a font of Vole.Text.font/2"
  end
  def missing(name, fonts) when fonts == %{} do
    "there is no font #{inspect(name)}, because this system has none. Install one, such as the package fonts-dejavu-core on Debian and Ubuntu, or name a file: " <>
      ~s(fonts: %{reg: "DejaVuSans.ttf", bold: "DejaVuSans-Bold.ttf"} in Vole.open. Vole looked in the folders #{Enum.join(folders(), ", ")})
  end
  def missing(name, fonts), do: "there is no font #{inspect(name)}, only #{inspect(Map.keys(fonts))}. fonts: of Vole.open names them"

  @doc false
  # Every family that this file names, for the check on a real Windows.
  def named, do: Enum.uniq(Enum.flat_map([@windows, @scripts, @languages], fn table -> Enum.flat_map(table, &elem(&1, 1)) end) ++ @others)

  # ---- The choice

  defp wish(opts) do
    {weight, width} = {opts[:weight], opts[:width]}
    is_number(weight) and is_number(width) and is_boolean(opts[:italic]) || raise ArgumentError, "weight: and width: are numbers and italic: is true or false, not #{inspect(Keyword.take(opts, [:weight, :width, :italic]))}"
    {weight, width, opts[:italic]}
  end

  defp having(nil, _), do: []
  defp having(faces, chars), do: Enum.filter(faces, fn face -> Enum.all?(chars, &has?(face.ranges, &1, 0, div(byte_size(face.ranges), 6))) end)

  defp has?(_, _, a, z) when a >= z, do: false
  defp has?(ranges, c, a, z) do
    middle = div(a + z, 2)
    case binary_part(ranges, middle * 6, 6) do
      <<first::24, _::24>> when c < first -> has?(ranges, c, a, middle)
      <<_::24, last::24>> when c > last -> has?(ranges, c, middle + 1, z)
      _ -> true
    end
  end

  defp best(faces, wish), do: Enum.min_by(faces, &distance(&1, wish), fn -> nil end)
  # The order of CSS: the width, then italic or not, then the weight. A font of pictures comes last.
  defp distance(face, {weight, width, italic}) do
    leans = face.italic or (italic and Enum.any?(face.axes, &(elem(&1, 0) in ["ital", "slnt"])))
    {not face.outlines, abs(width - at(face, "wdth", width, face.width)), leans != italic, far(weight, at(face, "wght", weight, face.weight)), face.path, face.index}
  end
  # The nearest place that the font has on an axis. `fixed` is for a font with no such axis.
  defp at(face, tag, want, fixed) do
    case List.keyfind(face.axes, tag, 0) do
      {_, least, _, most} -> want |> max(least) |> min(most)
      nil -> fixed
    end
  end
  # A text that wants 400 takes 500 before 300, a light one takes a lighter one first, and a bold one a bolder one.
  defp far(want, w) when want in 400..500 and w > 500, do: 2000 + w - want
  defp far(want, w) when want in 400..500 and w >= want, do: w - want
  defp far(want, w) when want > 500 and w >= want, do: w - want
  defp far(want, w) when want < 400 and w <= want, do: want - w
  defp far(want, w), do: 1000 + abs(want - w)

  defp answer(face, {weight, width, italic}) do
    axes = for {tag, least, default, _} <- face.axes,
               value = (case tag do
                 "wght" -> at(face, tag, weight, nil)
                 "wdth" -> at(face, tag, width, nil)
                 "ital" -> if(italic and not face.italic, do: at(face, tag, 1, nil), else: default)
                 "slnt" -> if(italic and not face.italic, do: least, else: default)
                 _ -> default
               end), value != default, into: %{}, do: {tag, value}
    %{source: {:file, face.path, face.index}, axes: axes, family: hd(face.names), style: face.style, weight: face.weight, outlines: face.outlines}
  end

  # ---- The index

  defp index do
    with nil <- :persistent_term.get(@key, nil), :ok <- Index.wait() do
      {:ok, :persistent_term.get(@key)}
    else
      {:error, _} = error -> error
      index -> {:ok, index}
    end
  end

  @doc false
  # `Vole.Text.Index` calls this one time. All processes read the index with no copy.
  def make(os), do: :persistent_term.get(@key, nil) || :persistent_term.put(@key, read(os))

  @doc false
  # `system` is that of `:os.type/0`.
  # shortcut: the named places of a font that varies are no families, so "Segoe UI Variable Text" is not one and "Segoe UI Variable" is. Needed when a program names them.
  def read(system) do
    {folders, lists, languages} = places(system)
    files = folders |> Enum.map(&{&1, 0}) |> walk(%{}, [], 0) |> Enum.concat(registry(system)) |> Enum.uniq() |> Enum.sort()
    old = saved()
    known = files |> Enum.chunk_every(64) |> at_once(fn some ->
      for path <- some, {:ok, info} <- [info(path)], elem(info, 2) == :regular, do: {path, {elem(info, 1), elem(info, 5)}}
    end) |> Enum.concat()
    {kept, new} = Enum.split_with(known, fn {path, stamp} -> match?(%{^path => {^stamp, _}}, old) end)
    read = at_once(new, fn {path, stamp} ->
      case Font.faces(path) do
        {:ok, faces} -> {path, {stamp, faces}}
        {:error, text} -> :logger.warning("Vole leaves out #{text}"); nil
      end
    end)
    now = Map.merge(Map.take(old, Enum.map(kept, &elem(&1, 0))), Map.new(Enum.reject(read, &is_nil/1)))
    now != old && save(now)
    # Of the many families of Noto for one script, the plain one comes before one such as "Noto Rashi Hebrew".
    all = for({path, {_, faces}} <- now, face <- faces, do: Map.put(face, :path, path))
          |> Enum.sort_by(&{not &1.outlines, &1.italic, abs(&1.weight - 400), abs(&1.width - 100), not String.starts_with?(hd(&1.names), "Noto Sans"), String.downcase(hd(&1.names)), &1.path, &1.index})
    families = for(face <- all, name <- face.names, do: {String.downcase(name), face}) |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    # Only the families that are there, so a fallback does not look at the others.
    lists = Map.new(lists, fn {name, list} -> {name, for(family <- list, key = String.downcase(family), is_map_key(families, key), uniq: true, do: key)} end)
    %{families: families, all: all, any: any(all), lists: lists, folders: folders, languages: languages}
  end

  # The characters that one of the fonts has, as the `ranges` of a font.
  defp any(all) do
    for(face <- Enum.uniq_by(all, & &1.ranges), <<a::24, z::24 <- face.ranges>>, do: {a, z}) |> Enum.sort() |> Enum.reduce([], fn
      {a, z}, [{from, to} | out] when a <= to + 1 -> [{from, max(z, to)} | out]
      one, out -> [one | out]
    end) |> Enum.reverse() |> Enum.map(fn {a, z} -> <<a::24, z::24>> end) |> IO.iodata_to_binary()
  end

  defp at_once(list, fun), do: for({:ok, answer} <- Task.async_stream(list, fun, max_concurrency: min(System.schedulers_online(), 8), ordered: false, timeout: :infinity), do: answer)

  # `{:ok, {:file_info, size, type, access, atime, mtime, ...}}`, with no way over the process for files.
  defp info(path), do: :file.read_file_info(path, [:raw, time: :posix])

  # A file with one wrong entry counts as none, so a new one takes its place. 80 is the mark of a packed term, which can become very large, and Vole writes none.
  defp saved do
    with {:ok, info} when elem(info, 2) == :regular and elem(info, 1) <= @cache <- info(file()), {:ok, <<131, kind, _::binary>> = bytes} when kind != 80 <- File.read(file()),
         {:vole_fonts, 1, %{} = files} <- :erlang.binary_to_term(bytes, [:safe]), true <- Enum.all?(files, &entry?/1), do: files, else: (_ -> %{})
  rescue
    _ -> %{}
  end
  defp entry?({path, {{size, time}, faces}}), do: is_binary(path) and is_integer(size) and is_integer(time) and is_list(faces) and Enum.all?(faces, &face?/1)
  defp face?(%{names: [_ | _] = names, style: style, weight: weight, width: width, italic: italic, outlines: outlines, ranges: ranges, axes: axes, index: index}) do
    Enum.all?([style | names], &is_binary/1) and is_number(weight) and is_number(width) and is_boolean(italic) and is_boolean(outlines) and is_binary(ranges) and rem(byte_size(ranges), 6) == 0 and
      is_integer(index) and Enum.all?(axes, fn {tag, a, b, c} -> is_binary(tag) and is_number(a) and is_number(b) and is_number(c) end)
  end
  # A disk with no room is no reason to stop.
  defp save(files) do
    if file = file() do
      new = "#{file}.#{System.pid()}"
      with :ok <- File.mkdir_p(Path.dirname(new)), :ok <- File.write(new, :erlang.term_to_binary({:vole_fonts, 1, files})), :ok <- File.rename(new, file), do: :ok, else: (_ -> File.rm(new))
    end
  end
  # nil when there is no home folder.
  defp file do
    if match?({:win32, _}, :os.type()), do: Path.join(:filename.basedir(:user_cache, "vole"), "fonts"), else: place("xdg", "vole/fonts", "XDG_CACHE_HOME", ".cache", nil)
  end
  # A variable that is empty is not set.
  defp env(name), do: with("" <- System.get_env(name), do: nil)

  # ---- The folders

  # The files with the name of a font in these folders and in those inside of them. `seen` stops a folder that has itself inside of it, by its number on the disk.
  # Windows gives no such number, so there Vole follows no link inside of a folder.
  defp walk([], _, files, _), do: files
  defp walk(folders, seen, files, count) when map_size(seen) >= @folders or count >= @files do
    :logger.warning("Vole leaves out the fonts in #{length(folders)} folders, because there are too many folders or files")
    files
  end
  defp walk([{folder, deep} | rest], seen, files, count) do
    with {:ok, info} when elem(info, 2) == :directory <- info(folder), id = id(folder, info), false <- is_map_key(seen, id), {:ok, names} <- :file.list_dir_all(folder) do
      # A name that is not in UTF-8 comes as bytes, and no text can name it.
      {fonts, others} = for(name <- names, is_list(name), do: Path.join(folder, List.to_string(name))) |> Enum.split_with(&font?/1)
      inside = for path <- others, deep < @deep, folder?(path), do: {path, deep + 1}
      walk(inside ++ rest, Map.put(seen, id, true), fonts ++ files, count + length(fonts))
    else
      _ -> walk(rest, seen, files, count)
    end
  end
  defp font?(path), do: String.downcase(Path.extname(path)) in ~w(.ttf .otf .ttc .otc)
  defp folder?(path) do
    look = if match?({:win32, _}, :os.type()), do: &:file.read_link_info/2, else: &:file.read_file_info/2
    match?({:ok, info} when elem(info, 2) == :directory, look.(path, [:raw]))
  end
  defp id(path, info), do: if(elem(info, 11) == 0, do: path, else: {elem(info, 9), elem(info, 11)})

  # `{folders, lists of families, languages}`
  defp places({:win32, _}) do
    folders = for {name, inside} <- [{"WINDIR", "Fonts"}, {"LOCALAPPDATA", "Microsoft/Windows/Fonts"}], folder = env(name), do: Path.expand(Path.join(folder, inside))
    {folders, @windows, for({"LocaleName", language} <- values("\\hkcu\\Control Panel\\International"), do: language)}
  end
  defp places(_) do
    main = env("FONTCONFIG_FILE") || "/etc/fonts/fonts.conf"
    {_, folders, lists} = conf(main, Path.dirname(main), {MapSet.new(), [], %{}})
    folders = with [] <- folders, do: Enum.reject(["/usr/share/fonts", "/usr/local/share/fonts", place("xdg", "fonts", "XDG_DATA_HOME", ".local/share", "/")], &is_nil/1)
    {folders |> Enum.reverse() |> Enum.uniq(), Map.new(@linux, fn {name, more} -> {name, Map.get(lists, name, []) ++ more} end), for(name <- ~w(LC_ALL LC_CTYPE LANG), language = env(name), do: language)}
  end

  # A font outside of the two folders has its path in the registry. The others have only the name of the file there.
  # Names with letters outside of Latin 1 can come wrong from Erlang. Then there is no such file, and the font is left out.
  defp registry({:win32, _}) do
    for root <- ["hklm", "hkcu"], {_, path} <- values("\\#{root}\\Software\\Microsoft\\Windows NT\\CurrentVersion\\Fonts"), Path.type(path) == :absolute, font?(path), do: Path.expand(path)
  end
  defp registry(_), do: []

  # The texts below a key. In a process of its own, because Erlang waits for the answer with no end.
  defp values(key) do
    task = Task.async(fn ->
      try do
        {:ok, reg} = :win32reg.open([:read])
        :ok = :win32reg.change_key(reg, String.to_charlist(key))
        {:ok, values} = :win32reg.values(reg)
        :win32reg.close(reg)
        for {name, value} when is_list(name) and is_list(value) <- values, do: {List.to_string(name), List.to_string(value)}
      catch
        # A user can have no such key.
        _, _ -> []
      end
    end)
    case Task.yield(task, 2000) || Task.shutdown(task, :brutal_kill) do
      {:ok, values} -> values
      _ -> []
    end
  end

  # ---- fonts.conf

  # `acc` is `{the files that were read, folders with the last one first, lists}`. A folder gives its files that begin with a number, in the order of their names.
  defp conf(path, root, {seen, folders, lists} = acc) do
    with {:ok, info} <- info(path), id = id(path, info), false <- id in seen or MapSet.size(seen) >= @confs do
      acc = {MapSet.put(seen, id), folders, lists}
      case elem(info, 2) do
        :directory ->
          {:ok, names} = with({:error, _} <- :file.list_dir_all(path), do: {:ok, []})
          for(name <- names, is_list(name), name = List.to_string(name), name =~ ~r/^[0-9].*\.conf$/, do: name) |> Enum.sort() |> Enum.reduce(acc, &conf(Path.join(path, &1), root, &2))
        :regular ->
          with true <- elem(info, 1) <= @conf, {:ok, bytes} <- File.read(path), {:ok, items} <- xml(bytes) do
            Enum.reduce(items, acc, &item(&1, Path.dirname(path), root, &2))
          else
            _ -> :logger.warning("Vole leaves out the settings in #{path}, because they can not be read"); acc
          end
        _ -> acc
      end
    else
      _ -> acc
    end
  end

  defp item({:dir, prefix, text}, here, root, {seen, folders, lists} = acc) do
    if place = place(prefix, text, "XDG_DATA_HOME", ".local/share", if(prefix == "relative", do: here, else: root)), do: {seen, [place | folders], lists}, else: acc
  end
  defp item({:include, prefix, text}, _, root, acc) do
    if place = place(prefix, text, "XDG_CONFIG_HOME", ".config", root), do: conf(place, root, acc), else: acc
  end
  defp item({:alias, name, families}, _, _, {seen, folders, lists}), do: {seen, folders, if(key = @aliases[name], do: Map.update(lists, key, families, &(&1 ++ families)), else: lists)}
  defp item(:reset, _, _, {seen, _, lists}), do: {seen, [], lists}

  # nil when there is no home folder to begin with.
  defp place(_, "", _, _, _), do: nil
  defp place("xdg", text, variable, default, _) do
    folder = env(variable) || (System.user_home() && Path.join(System.user_home(), default))
    folder && Path.expand(text, folder)
  end
  defp place(_, "~" <> _ = text, _, _, _), do: System.user_home() && Path.expand(text)
  defp place(_, text, _, _, from), do: Path.expand(text, from)

  # The parts of a file that Vole knows, in their order. The parser of Erlang makes no atoms from the text. It reads no other file here, and a file with entities of its own is wrong.
  defp xml(bytes) do
    start = %{path: [], text: [], name: nil, prefer: [], items: []}
    case :xmerl_sax_parser.stream(bytes, [:skip_external_dtd, :disallow_entities, external_entities: :none, event_state: start, event_fun: fn event, _, st -> event(event, st) end]) do
      {:ok, st, _} -> {:ok, Enum.reverse(st.items)}
      _ -> :error
    end
  rescue
    _ -> :error
  catch
    _, _ -> :error
  end

  defp event({:startElement, _, name, _, attributes}, st), do: %{st | text: [], path: [{List.to_string(name), for({_, _, ~c"prefix", v} <- attributes, into: "", do: List.to_string(v))} | st.path]}
  defp event({:characters, text}, st), do: %{st | text: [st.text, text]}
  defp event({:endElement, _, _, _}, %{path: [_ | up] = path} = st) do
    text = st.text |> List.to_string() |> String.trim()
    st = %{st | path: up, text: []}
    case path do
      [{"dir", prefix} | _] -> %{st | items: [{:dir, prefix, text} | st.items]}
      [{"include", prefix} | _] -> %{st | items: [{:include, prefix, text} | st.items]}
      [{"reset-dirs", _} | _] -> %{st | items: [:reset | st.items]}
      [{"family", _}, {"alias", _} | _] -> %{st | name: text}
      [{"family", _}, {"prefer", _}, {"alias", _} | _] -> %{st | prefer: [text | st.prefer]}
      [{"alias", _} | _] -> %{st | items: [{:alias, st.name, Enum.reverse(st.prefer)} | st.items], name: nil, prefer: []}
      _ -> st
    end
  end
  defp event(_, st), do: st
end

defmodule Vole.Text.Index do
  @moduledoc false
  # The process that makes the index of `Vole.Text.Fonts`, one time, and keeps the answers of its fallback. The index itself lives on without it.
  # It runs below the helpers of Vole, or by itself when Vole is not open. The next call that needs it starts it again.
  use GenServer, restart: :temporary, shutdown: :brutal_kill

  @wait 10_000

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  def start do
    cond do
      Process.whereis(__MODULE__) -> :ok
      helpers = Process.whereis(Vole.Helpers) -> Supervisor.start_child(helpers, __MODULE__)
      true -> GenServer.start(__MODULE__, nil, name: __MODULE__)
    end
  catch
    # Vole closes at this moment, so the index runs by itself.
    :exit, _ -> GenServer.start(__MODULE__, nil, name: __MODULE__)
  end

  def wait(till \\ System.monotonic_time(:millisecond) + @wait, again \\ true) do
    start()
    GenServer.call(__MODULE__, :wait, max(till - System.monotonic_time(:millisecond), 0))
  catch
    # Vole closed in the middle of it.
    :exit, {why, _} when why != :timeout and again -> wait(till, false)
    :exit, _ -> {:error, "the index of the fonts of the system is not ready"}
  end

  # The answer for `key`, or that of `fun`. With no process there is no table, and then nothing is kept.
  def kept(key, most, fun) do
    case :ets.whereis(__MODULE__) != :undefined && :ets.lookup(__MODULE__, key) do
      [{_, answer}] -> answer
      found ->
        answer = fun.()
        if found do
          :ets.info(__MODULE__, :size) >= most && :ets.delete_all_objects(__MODULE__)
          :ets.insert(__MODULE__, {key, answer})
        else
          start()
        end
        answer
    end
  rescue
    # The process ended after `whereis`.
    ArgumentError -> fun.()
  end

  @impl true
  def init(_) do
    # A task that ends in a bad way must not end this.
    Process.flag(:trap_exit, true)
    :ets.new(__MODULE__, [:named_table, :public, read_concurrency: true])
    {:ok, nil, {:continue, :make}}
  end

  @impl true
  def handle_continue(:make, st), do: (Vole.Text.Fonts.make(:os.type()); {:noreply, st})
  @impl true
  def handle_call(:wait, _, st), do: {:reply, :ok, st}
  @impl true
  def handle_info(_, st), do: {:noreply, st}
end
