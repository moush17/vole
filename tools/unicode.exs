# Reads the files of the Unicode Character Database and writes registry/unicode.bin, the table that Vole.Text.Unicode is compiled with.
#   elixir tools/unicode.exs [folder]     from the main folder. With no folder it gets the files from unicode.org with `curl`. A folder has them under the same names
# The files have the Unicode License V3, a copy of https://www.unicode.org/license.txt is in registry/UNICODE-LICENSE.txt.
# The same version gives the same bytes. For a new version: change @version, run it, and look at the rules of UAX 9, 14 and 29 for changes.
defmodule Unicode do
  import Bitwise
  @version "18.0.0"
  @last 0x10FFFF
  @block 128
  # The bits of `flags` in Vole.Text.Unicode.of/1.
  @flags [
    {"extracted/DerivedGeneralCategory.txt", %{"Mn" => 1, "Me" => 1, "Mc" => 2, "Pi" => 64, "Pf" => 128, "Cn" => 256}},
    {"extracted/DerivedEastAsianWidth.txt", %{"F" => 4, "W" => 4, "H" => 4, "Wide" => 4}},
    {"emoji/emoji-data.txt", %{"Extended_Pictographic" => 8, "Emoji_Presentation" => 16}},
    {"DerivedCoreProperties.txt", %{"Default_Ignorable_Code_Point" => 32}}]

  def run(folder) do
    text = fn name -> text(folder, name) end
    short = for l <- lines(text.("PropertyValueAliases.txt")), [prop, short, long | _] = l, name <- [short, long], into: %{}, do: {{prop, name}, short}
    # The data has short names, and the lines for characters that are not in it have long ones.
    named = fn name, prop, default ->
      list = for {range, v} <- name |> text.() |> values(), do: {range, Map.get(short, {prop, v}, String.downcase(v))}
      names = Enum.uniq([default | Enum.map(list, &elem(&1, 1))])
      number = names |> Enum.with_index() |> Map.new()
      {Enum.map(names, &String.to_atom/1), paint(for({range, v} <- list, do: {range, number[v]}), false)}
    end
    {names, columns} = Enum.unzip([
      named.("extracted/DerivedBidiClass.txt", "bc", "L"), named.("extracted/DerivedLineBreak.txt", "lb", "XX"), named.("Scripts.txt", "sc", "Zzzz"),
      named.("extracted/DerivedJoiningType.txt", "jt", "U"), named.("auxiliary/WordBreakProperty.txt", nil, "other")])
    combining = paint(for({range, v} <- values(text.("extracted/DerivedCombiningClass.txt")), v != "Not_Reordered", do: {range, String.to_integer(v)}), false)
    flags = paint(for({name, bits} <- @flags, {range, v} <- values(text.(name)), bit = bits[v], do: {range, bit}), true)
    [a, b, c, d, e] = columns
    rows = Stream.map(0..@last, fn n -> <<at(a, n), at(b, n), at(c, n), at(d, n), at(combining, n), at(e, n), at(flags, n)::16>> end)

    {ids, sets} = number(rows)
    {index, blocks} = ids |> Enum.chunk_every(@block) |> Enum.map(&for(id <- &1, into: <<>>, do: <<id::16>>)) |> number()
    pairs = for [a, b] <- lines(text.("BidiMirroring.txt")), into: %{}, do: {hex(a), hex(b)}
    brackets = for [a, b, kind] <- lines(text.("BidiBrackets.txt")), into: %{}, do: {hex(a), {if(kind == "o", do: :open, else: :close), hex(b)}}
    scripts = for [range, list] <- lines(text.("ScriptExtensions.txt")), {a, b} = range(range), do: {a, b, atoms(String.split(list))}
    # What a character is in a syllable of India or South-East Asia, and where it stands.
    place = for {{a, b}, v} <- lined(text.("IndicPositionalCategory.txt")), c <- a..b, into: %{}, do: {c, v}
    indic = for({{a, b}, v} <- lined(text.("IndicSyllabicCategory.txt")), c <- a..b, do: {c, {v, place[c]}}) |> Enum.sort() |> Enum.chunk_while(nil, fn
      {c, v}, {a, b, v} when c == b + 1 -> {:cont, {a, c, v}}
      {c, v}, nil -> {:cont, {c, c, v}}
      {c, v}, last -> {:cont, last, {c, c, v}}
    end, &{:cont, &1, nil}) |> Enum.map(fn {a, b, {kind, place}} -> {a, b, kind, place} end)
    table = %{index: for(n <- index, into: <<>>, do: <<n::16>>), blocks: IO.iodata_to_binary(blocks), names: names, sets: IO.iodata_to_binary(sets), mirrors: pairs, brackets: brackets, scripts: scripts, indic: indic}
    bytes = :erlang.term_to_binary(table, [:deterministic, minor_version: 2])
    File.write!("registry/unicode.bin", bytes)
    IO.puts("registry/unicode.bin: #{byte_size(bytes)} bytes, #{length(blocks)} blocks, #{length(sets)} sets, #{map_size(pairs)} mirrored, #{map_size(brackets)} brackets")
  end

  # The different values in the order in which they come, and the list with a number for each value.
  defp number(list) do
    {numbers, seen} = Enum.map_reduce(list, %{}, fn v, seen ->
      case seen do
        %{^v => n} -> {n, seen}
        _ -> {map_size(seen), Map.put(seen, v, map_size(seen))}
      end
    end)
    {numbers, seen |> Enum.sort_by(&elem(&1, 1)) |> Enum.map(&elem(&1, 0))}
  end

  # All ranges with their values. First the lines with @missing, for characters with no line of their own, because a later range wins.
  defp values(text) do
    missing = for [_, range, v] <- Regex.scan(~r/^# @missing: (\S+); (\S+)\s*$/m, text), do: {range(range), v}
    missing ++ for [range, v | _] <- lines(text), do: {range(range), v}
  end
  defp lined(text), do: for([range, v | _] <- lines(text), do: {range(range), String.to_atom(v)})
  # A number for each character, as an array of numbers outside of the heap. A list of them needs over 1 GB for all.
  defp paint(list, add) do
    a = :atomics.new(@last + 1, signed: false)
    for {{from, to}, v} <- list, c <- from..to, do: :atomics.put(a, c + 1, if(add, do: at(a, c) ||| v, else: v))
    a
  end
  defp at(a, c), do: :atomics.get(a, c + 1)

  defp lines(text) do
    for line <- String.split(text, "\n"), [line | _] = String.split(line, "#"), String.trim(line) != "", do: line |> String.split(";") |> Enum.map(&String.trim/1)
  end
  defp range(text) do
    [a | b] = text |> String.split("..") |> Enum.map(&hex/1)
    {a, List.first(b, a)}
  end
  defp hex(text), do: String.to_integer(text, 16)
  defp atoms(list), do: Enum.map(list, &String.to_atom/1)

  defp text(nil, name) do
    url = "https://www.unicode.org/Public/#{@version}/ucd/#{name}"
    case System.cmd("curl", ["-sSf", "--max-time", "60", url]) do
      {text, 0} -> right(text, name)
      _ -> raise "could not get #{url}"
    end
  end
  defp text(folder, name), do: folder |> Path.join(name) |> File.read!() |> right(name)

  # The file for emoji has the version below its first line.
  defp right(text, name) do
    head = String.slice(text, 0, 600)
    if head =~ "-#{@version}.txt" or head =~ "Version: #{@version}\n", do: text, else: raise("#{name} is not of Unicode #{@version}")
  end
end

Unicode.run(List.first(System.argv()))
