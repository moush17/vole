# The fonts of the system: made-up folders, settings and fonts. The variables of the system change, so this runs alone.
Code.require_file("support/fonts.ex", __DIR__)
defmodule Vole.FontsTest do
  use ExUnit.Case
  import ExUnit.CaptureLog
  import Vole.Test.Fonts
  alias Vole.{Font, Text.Fonts}

  @variables ~w(FONTCONFIG_FILE XDG_DATA_HOME XDG_CONFIG_HOME XDG_CACHE_HOME WINDIR LOCALAPPDATA)

  setup do
    old = for name <- @variables, do: {name, System.get_env(name)}
    d = Path.join(System.tmp_dir!(), "vole-fonts-#{System.unique_integer([:positive])}")
    for folder <- ~w(fonts/in conf.d data cache), do: File.mkdir_p!(Path.join(d, folder))
    # On Windows the cache goes by LOCALAPPDATA, which the test for Windows sets.
    System.put_env(%{"FONTCONFIG_FILE" => "#{d}/fonts.conf", "XDG_DATA_HOME" => "#{d}/data", "XDG_CONFIG_HOME" => "#{d}/config", "XDG_CACHE_HOME" => "#{d}/cache"})
    forget()
    on_exit(fn -> System.put_env(old); forget(); File.rm_rf!(d) end)
    File.write!("#{d}/fonts.conf", ~s(<?xml version="1.0"?><!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd"><fontconfig><dir>#{d}/fonts</dir><include>conf.d</include><include>fonts.conf</include></fontconfig>))
    %{d: d}
  end

  defp prefer(d, file, name, families), do: File.write!("#{d}/conf.d/#{file}", "<fontconfig><alias><family>#{name}</family><prefer>#{for f <- families, do: "<family>#{f}</family>"}</prefer></alias></fontconfig>")
  defp family({:ok, font}), do: font.family
  defp family(other), do: other

  @tag skip: match?({:win32, _}, :os.type()) && "it needs links and fonts.conf"
  test "folders and settings that have themselves inside, and files that are no fonts", %{d: d} do
    File.ln_s!("#{d}/fonts", "#{d}/fonts/in/again")
    File.ln_s!("#{d}/fonts/loop", "#{d}/fonts/loop")
    File.write!("#{d}/conf.d/10-again.conf", "<fontconfig><include>conf.d</include><include>../fonts.conf</include></fontconfig>")
    File.write!("#{d}/conf.d/20-wrong.conf", "<fontconfig><dir>/</dir>")
    File.write!("#{d}/conf.d/30-entity.conf", ~s(<!DOCTYPE f [<!ENTITY a SYSTEM "file:///etc/passwd">]><fontconfig><dir>/&a;</dir></fontconfig>))
    good = font("Good", ~c"abc")
    File.write!("#{d}/fonts/in/good.TTF", good)
    File.write!("#{d}/fonts/cut.ttf", binary_part(good, 0, 300))
    File.write!("#{d}/fonts/symbol.ttf", font("Symbol", ~c"abc", symbol: true))
    log = capture_log(fn -> assert Fonts.families() == ["Good"] end)
    for name <- ["cut.ttf", "20-wrong.conf", "30-entity.conf"], do: assert log =~ name
    refute log =~ "symbol"
    assert length(String.split(log, "leaves out")) == 4
    # Again from the cache, with one more font and one that is gone.
    forget()
    File.write!("#{d}/fonts/more.ttf", font("More", ~c"xyz"))
    File.rm!("#{d}/fonts/in/good.TTF")
    capture_log(fn -> assert Fonts.families() == ["More"] end)
  end

  @tag skip: match?({:win32, _}, :os.type()) && "it needs fonts.conf"
  test "the font of a family, and the font for characters", %{d: d} do
    kinds = [font("Two", ~c"ab"), font("Two Bold", ~c"ab", family: "Two", weight: 700), font("Two Slanted", ~c"ab", family: "Two", italic: true)]
    File.write!("#{d}/fonts/two.ttc", collection(kinds))
    File.write!("#{d}/fonts/wide.ttf", font("Wide", ~c"abשÿ", axes: [{"wght", 100, 400, 900}, {"wdth", 75, 100, 125}]))
    for {file, name, chars} <- [{"a", "A Han", ~c"永"}, {"jp", "Noto Sans CJK JP", ~c"永か"}, {"sc", "Noto Sans CJK SC", ~c"永"}], do: File.write!("#{d}/fonts/#{file}.otf", font(name, chars))
    prefer(d, "60-a.conf", "sans-serif", ["Nowhere", "two", "Wide"])
    assert {:ok, %{source: {:file, _, 0}, axes: %{}, family: "Two"}} = Fonts.find(:default)
    assert {:ok, %{source: {:file, _, 1}} = bold} = Fonts.find("TWO", weight: 600)
    assert {:ok, %{source: {:file, _, 2}}} = Fonts.find("Two", italic: true)
    assert {:ok, %{source: {:file, _, 1}}} = Fonts.find("two bold")
    assert {:ok, %{axes: %{"wght" => 900.0, "wdth" => 80}} = wide} = Fonts.find("Wide", weight: 950, width: 80)
    assert {:ok, font} = Fonts.load(bold)
    assert Font.gid(font, ?b) == 2
    assert {:ok, %{at: at}} = Fonts.load(wide)
    assert at != {}
    assert {:error, text} = Fonts.find("Nowhere")
    assert text =~ "#{d}/fonts"
    for {chars, opts, name} <- [{~c"a", [], "Two"}, {~c"ÿ", [], "Wide"}, {[?a, 0x200D], [], "Two"}, {~c"永", [lang: "ja"], "Noto Sans CJK JP"}, {~c"永", [lang: "zh-CN"], "Noto Sans CJK SC"}, {~c"か", [], "Noto Sans CJK JP"},
          {~c"aÿ", [], "Wide"}, {~c"q", [], nil}] do
      # The second answer is the one that was kept.
      for _ <- 1..2, do: assert(family(Fonts.fallback(chars, opts)) == name)
    end
  end

  @tag skip: match?({:win32, _}, :os.type()) && "it needs fonts.conf"
  test "a wrong cache is made new, and a cache that can not be written leaves nothing", %{d: d} do
    File.write!("#{d}/fonts/good.ttf", font("Good", ~c"abc"))
    cache = "#{d}/cache/vole/fonts"
    assert Fonts.families() == ["Good"]
    good = File.read!(cache)
    {:vole_fonts, version, files} = :erlang.binary_to_term(good)
    [{path, {stamp, [face]}}] = Map.to_list(files)
    wrong = for faces <- [[Map.delete(face, :italic)], [%{face | names: []}], [%{face | names: [1]}], [%{face | ranges: nil}], [%{face | axes: [1]}], [%{}], 1], do: :erlang.term_to_binary({:vole_fonts, version, %{path => {stamp, faces}}})
    # A term that is packed can become very large, and so can a file.
    packed = :erlang.term_to_binary({:vole_fonts, version, files}, [:compressed])
    for {bytes, i} <- Enum.with_index(wrong ++ [packed, good <> :binary.copy(<<0>>, 33 * 1024 * 1024)]) do
      File.write!(cache, bytes)
      forget()
      assert {i, Fonts.families()} == {i, ["Good"]}
      assert {i, File.read!(cache) == good} == {i, true}
      assert {:ok, _} = Fonts.fallback(~c"b")
    end
    # A folder with this name can not be replaced.
    File.rm!(cache)
    File.mkdir_p!("#{cache}/in")
    forget()
    assert Fonts.families() == ["Good"]
    assert File.ls!("#{d}/cache/vole") == ["fonts"]
  end

  @tag skip: match?({:win32, _}, :os.type()) && "it needs fonts.conf"
  test "an empty variable counts as one that is not set", %{d: d} do
    File.write!("#{d}/fonts.conf", ~s(<fontconfig><dir prefix="xdg">fonts</dir><include prefix="xdg">more.conf</include></fontconfig>))
    File.mkdir_p!("#{d}/.config")
    File.write!("#{d}/.config/more.conf", "<fontconfig><dir>#{d}/more</dir></fontconfig>")
    File.mkdir_p!("#{d}/more")
    File.write!("#{d}/more/good.ttf", font("Good", ~c"abc"))
    # Erlang reads HOME when it starts, so this needs a program of its own. The real home folder stays as it is.
    code = ~S"""
    System.put_env(%{"XDG_CACHE_HOME" => "", "XDG_DATA_HOME" => "", "XDG_CONFIG_HOME" => ""})
    read = &Vole.Text.Fonts.read(&1).folders
    first = read.(:os.type())
    System.put_env(%{"FONTCONFIG_FILE" => "", "WINDIR" => "", "LOCALAPPDATA" => ""})
    IO.puts(inspect({first, read.(:os.type()) != [], read.({:win32, :nt})}))
    """
    {out, 0} = System.cmd("elixir", ["-pa", Path.dirname(:code.which(Fonts)), "-e", code], cd: d, env: [{"HOME", d}])
    assert String.trim(out) == inspect({["#{d}/.local/share/fonts", "#{d}/more"], true, []})
    assert File.exists?("#{d}/.cache/vole/fonts") and not File.exists?("#{d}/vole")
  end

  @tag skip: match?({:win32, _}, :os.type()) && "it needs fonts.conf"
  test "a character that no font has asks no font by itself", %{d: d} do
    for {name, chars} <- [{"One", ~c"abcxyz"}, {"Two", ~c"bcdx永"}], do: File.write!("#{d}/fonts/#{name}.ttf", font(name, chars))
    index = Fonts.read(:os.type())
    :persistent_term.put({Fonts, :index}, index)
    for c <- ~c"abcdxyz永", do: assert({:ok, _} = Fonts.fallback([c]))
    # With no list, a walk raises.
    :persistent_term.put({Fonts, :index}, %{index | all: nil})
    for c <- [?e, ?w, 0x60, 0x7B, 0x6C37, 0x6C39, 0x10FFFD], do: assert(Fonts.fallback([c]) == nil)
  end

  @tag skip: match?({:win32, _}, :os.type()) && "it needs fonts.conf"
  test "the index begins again when Vole closes in the middle of it", %{d: d} do
    File.write!("#{d}/fonts/good.ttf", font("Good", ~c"abc"))
    {:ok, helpers} = Supervisor.start_link([], strategy: :one_for_one, name: Vole.Helpers)
    Fonts.fallback(~c"a")
    index = Process.whereis(Vole.Text.Index)
    :erlang.suspend_process(index)
    :persistent_term.erase({Fonts, :index})
    task = Task.async(fn -> Fonts.find("Good") end)
    Process.sleep(50)
    Supervisor.stop(helpers)
    assert family(Task.await(task)) == "Good"
  end

  test "the folders and lists of Windows", %{d: d} do
    System.put_env(%{"WINDIR" => "#{d}/w", "LOCALAPPDATA" => "#{d}/u"})
    for {folder, name, chars} <- [{"w/Fonts", "Segoe UI", ~c"ab"}, {"u/Microsoft/Windows/Fonts", "Mine", ~c"ab"}, {"w/Fonts", "Nirmala UI", ~c"क"}, {"w/Fonts", "Another", ~c"क"}] do
      File.mkdir_p!("#{d}/#{folder}")
      File.write!("#{d}/#{folder}/#{name}.ttf", font(name, chars))
    end
    index = Fonts.read({:win32, :nt})
    assert index.lists.default == ["segoe ui"]
    assert is_map_key(index.families, "mine")
    :persistent_term.put({Fonts, :index}, index)
    assert family(Fonts.fallback(~c"क")) == "Nirmala UI"
    assert family(Fonts.fallback(~c"b")) == "Segoe UI"
  end
end
