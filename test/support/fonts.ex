defmodule Vole.Test.Fonts do
  # Made-up font files for the index. Each glyph is empty.

  # A font with these names and characters. `family:` is a second name of the family (16), `symbol: true` gives it a table for symbols only, and `axes:` is a list of `{tag, least, default, most}`.
  def font(name, chars, opts \\ []) do
    o = Keyword.validate!(opts, weight: 400, width: 5, italic: false, family: nil, axes: [], symbol: false, outlines: true)
    groups = for {c, g} <- chars |> Enum.sort() |> Enum.with_index(1), into: <<>>, do: <<c::32, c::32, g::32>>
    n = length(chars) + 1
    cmap = <<0::16, 1::16, 3::16, if(o[:symbol], do: 0, else: 10)::16, 12::32, 12::16, 0::16, byte_size(groups) + 16::32, 0::32, div(byte_size(groups), 12)::32, groups::binary>>
    names = for {id, text} <- [{1, name}, {2, "Regular"}, {16, o[:family]}], text, do: {id, :unicode.characters_to_binary(text, :utf8, {:utf16, :big})}
    {records, _} = Enum.map_reduce(names, 0, fn {id, t}, at -> {<<3::16, 1::16, 0x409::16, id::16, byte_size(t)::16, at::16>>, at + byte_size(t)} end)
    os2 = <<4::16, 0::16, o[:weight]::16, o[:width]::16, 0::432, if(o[:italic], do: 1, else: 0)::16, 0::128>>
    axes = for {tag, a, b, c} <- o[:axes], into: <<>>, do: <<tag::binary, a * 65536::32-signed, b * 65536::32-signed, c * 65536::32-signed, 0::32>>
    tables([
      {"OS/2", os2}, {"cmap", cmap}, {"head", <<0::144, 1000::16, 0::272>>}, {"hhea", <<0::272, 1::16>>}, {"hmtx", <<500::16, 0::16, 0::size(n * 16)>>}, {"maxp", <<0::32, n::16>>},
      {"name", <<0::16, length(names)::16, 6 + 12 * length(names)::16>> <> Enum.join(records) <> Enum.map_join(names, &elem(&1, 1))}] ++
      if(o[:outlines], do: [{"loca", <<0::size((n + 1) * 16)>>}, {"glyf", <<0::32>>}], else: []) ++
      if(axes == "", do: [], else: [{"fvar", <<1::16, 0::16, 16::16, 2::16, length(o[:axes])::16, 20::16, 0::32, axes::binary>>}]))
  end

  def tables(tables) do
    {directory, _} = Enum.map_reduce(tables, 12 + 16 * length(tables), fn {tag, t}, at -> {<<tag::binary, 0::32, at::32, byte_size(t)::32>>, at + byte_size(t)} end)
    IO.iodata_to_binary([<<0x10000::32, length(tables)::16, 0::48>>, directory, for({_, t} <- tables, do: t)])
  end

  # The file of a font with other tables. `nil` takes a table out.
  def change(<<_::32, n::16, _::48, list::binary-size(n)-unit(128), _::binary>> = file, new) do
    old = for <<tag::binary-4, _::32, o::32, l::32 <- list>>, into: %{}, do: {tag, binary_part(file, o, l)}
    old |> Map.merge(new) |> Enum.filter(&elem(&1, 1)) |> tables()
  end

  # A table GSUB or GPOS for all scripts. Its feature `tag` has all these lookups, as `{type, flag, parts}`.
  def rules(tag, lookups) do
    n = length(lookups)
    lookups = for {type, flag, parts} <- lookups, do: <<type::16, flag::16>> <> list(parts, 4)
    <<1::16, 0::16, 10::16, 30::16, 42 + 2 * n::16, 1::16, "DFLT", 8::16, 4::16, 0::16, 0::16, 0xFFFF::16, 1::16, 0::16, 1::16, tag::binary, 8::16, 0::16, n::16>> <>
      for(i <- 0..(n - 1), into: <<>>, do: <<i::16>>) <> list(lookups, 0)
  end
  defp list(parts, head) do
    {offsets, _} = Enum.map_reduce(parts, head + 2 + 2 * length(parts), &{<<&2::16>>, &2 + byte_size(&1)})
    IO.iodata_to_binary([<<length(parts)::16>>, offsets, parts])
  end

  # A collection of these fonts.
  def collection(fonts) do
    {places, _} = Enum.map_reduce(fonts, 12 + 4 * length(fonts), &{&2, &2 + byte_size(&1)})
    # The places of the tables count from the start of the file.
    moved = for {<<head::binary-4, n::16, x::48, list::binary-size(n)-unit(128), data::binary>>, at} <- Enum.zip(fonts, places) do
      <<head::binary, n::16, x::48, for(<<tag::binary-4, sum::32, o::32, l::32 <- list>>, into: <<>>, do: <<tag::binary, sum::32, o + at::32, l::32>>)::binary, data::binary>>
    end
    IO.iodata_to_binary(["ttcf", <<0x10000::32, length(fonts)::32>>, for(p <- places, do: <<p::32>>), moved])
  end

  # Only these fonts, `{name, file}`, are on the system in this test, and the index is not ready. The answer is `{folder of the test, folder of the fonts}`.
  def system(fonts) do
    d = Path.join(System.tmp_dir!(), "vole-text-#{System.unique_integer([:positive])}")
    File.mkdir_p!("#{d}/fonts")
    names = ~w(FONTCONFIG_FILE XDG_DATA_HOME XDG_CONFIG_HOME XDG_CACHE_HOME WINDIR LOCALAPPDATA)
    old = for name <- names, do: {name, System.get_env(name)}
    System.put_env(for name <- names, do: {name, if(name == "FONTCONFIG_FILE", do: "#{d}/fonts.conf", else: d)})
    forget()
    ExUnit.Callbacks.on_exit(fn -> System.put_env(old); forget(); File.rm_rf!(d) end)
    File.write!("#{d}/fonts.conf", "<fontconfig><dir>#{d}/fonts</dir></fontconfig>")
    # On Windows the folder of the user has them.
    folder = if match?({:win32, _}, :os.type()), do: "#{d}/Microsoft/Windows/Fonts", else: "#{d}/fonts"
    File.mkdir_p!(folder)
    for {name, file} <- fonts, do: File.write!("#{folder}/#{name}.ttf", file)
    {d, folder}
  end

  # Forgets the index, so the next call makes it again.
  def forget do
    if pid = Process.whereis(Vole.Text.Index), do: GenServer.stop(pid)
    :persistent_term.erase({Vole.Text.Fonts, :index})
  end
end
