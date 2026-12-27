# What a program sees when `Vole` does not run, starts with a wrong option, or starts again after a crash. Each test has a start of its own.
Code.require_file("support/setup.ex", __DIR__)

defmodule Vole.StartTest do
  use ExUnit.Case
  import ExUnit.CaptureLog
  alias Vole.{Card, TestSetup}
  @moduletag skip: TestSetup.skip()
  @font Path.join(__DIR__, "fonts/DejaVuSans.ttf")
  @red [{:rect, 0, 0, 64, 64, fill: "ff0000"}]
  @text [{:text, 4, 40, 30, "000000", "a", []}]
  @title [{:text, 4, 40, 30, "000000", "a", font: :title}]

  setup do
    TestSetup.no_demo()
    on_exit(&TestSetup.no_demo/0)
  end

  defp supervisor, do: elem({:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo), 1)
  defp open(opts \\ []), do: Vole.open([supervisor: Demo, window: false, size: {64, 64}, layer: System.get_env("VOLE_LAYER") == "1"] ++ opts)
  # With the usual limit of 3 in 5 seconds, a start that fails each time ends the supervisor.
  defp crash do
    old = Process.whereis(Vole)
    Process.exit(old, :kill)
    assert Enum.find(1..1000, fn _ -> Process.whereis(Vole) not in [nil, old] || Process.sleep(10) != :ok end)
    # It answers when its start is over.
    assert {64, 64, _} = Vole.read()
  end
  defp file(name, bytes) do
    path = TestSetup.out(name)
    File.write!(path, bytes)
    on_exit(fn -> File.rm(path) end)
    path
  end
  defp system_font?, do: match?({:ok, _}, Vole.Text.font(:default))
  defp dark?(items), do: for(<<r, _, _, _ <- Vole.picture([{:rect, 0, 0, 64, 64, fill: "ffffff"} | items], {64, 64})>>, r < 100, do: r) != []

  test "a font file that is gone or broken after a crash" do
    demo = supervisor()
    [reg, title, bad] = for name <- ["start-reg.ttf", "start-title.ttf", "start-bad.ttf"], do: file(name, File.read!(@font))
    {:ok, _} = open(fonts: %{reg: reg, title: title, bad: bad, good: @font})
    :ok = Vole.show(@red ++ @text ++ @title)
    before = Vole.read()
    Enum.each([reg, title], &File.rm!/1)
    File.write!(bad, "no font")
    for _ <- 1..2 do
      log = capture_log(&crash/0)
      assert [_, line] = String.split(log, "Vole draws with the font of the system")
      for {name, why} <- [reg: "can not be read", title: "can not be read", bad: "start-bad.ttf"], do: assert line =~ ~r/:#{name}: .*#{why}/
      refute line =~ ":good"
      # The pictures of before have their letters.
      assert Vole.read() == before
    end
    assert dark?([{:text, 4, 40, 30, "000000", "a", font: :good}])
    if system_font?(), do: for(name <- [:reg, :title, :bad], do: assert dark?([{:text, 4, 40, 30, "000000", "a", font: name}]))
    assert Process.alive?(demo)
    # The next first start raises again.
    :ok = Vole.close()
    assert_raise ArgumentError, ~r/start-reg.ttf can not be read/, fn -> open(fonts: %{reg: reg}) end
    assert_raise ArgumentError, ~r/start-reg.ttf can not be read/, fn -> open(fonts: %{reg: reg}) end
    assert Process.alive?(demo) and Process.whereis(Vole) == nil
  end

  test "an image whose source fails after a crash, and one whose bytes are there" do
    demo = supervisor()
    {:ok, _} = open()
    path = file("start-image.png", "")
    Vole.Png.write(path, 2, String.duplicate(<<0, 255, 0, 255>>, 4))
    kept = Card.image({2, 2, String.duplicate(<<0, 0, 255, 255>>, 4)})
    flag = :atomics.new(1, [])
    ways = [fn -> raise "no source" end, fn -> exit(:gone) end, fn -> throw(:gone) end, fn -> Process.exit(self(), :kill) end, fn -> 3 end]
    lost = [Card.image({:file, path}) | for(way <- ways, do: Card.image(fn -> if(:atomics.get(flag, 1) == 0, do: {2, 2, <<255::128>>}, else: way.()) end))]
    :ok = Vole.show(@red ++ for(image <- [kept | lost], do: {:image, 0, 0, 9, 9, image, []}))
    File.rm!(path)
    :atomics.put(flag, 1, 1)
    log = capture_log(fn ->
      crash()
      assert_receive {:vole, {:reset, reset}}, 5000
      assert Enum.sort(reset) == Enum.sort(lost)
    end)
    assert length(String.split(log, "because its source failed")) == length(lost) + 1
    assert Card.read(kept) == {2, 2, String.duplicate(<<0, 0, 255, 255>>, 4)}
    for image <- lost, do: assert Card.read(image) == {2, 2, <<0::128>>}
    assert Process.alive?(demo)
  end

  test "a picture right after the end of the index of the fonts and of Vole" do
    supervisor()
    {:ok, old} = open(fonts: %{reg: @font})
    if index = Process.whereis(Vole.Text.Index), do: Process.exit(index, :kill)
    # A letter that the font does not have asks the index.
    assert dark?([{:text, 4, 40, 30, "000000", "a\u6C38", []}])
    Process.exit(old, :kill)
    # It works, or it says that Vole does not run.
    try do dark?(@text) rescue e in ArgumentError -> assert e.message =~ "Vole does not run" catch :exit, {why, _} -> assert why == :killed end
    assert Enum.find(1..1000, fn _ -> Process.whereis(Vole) not in [nil, old] || Process.sleep(10) != :ok end)
    assert dark?(@text)
  end

  # Before the first start, and after an end.
  test "each call says that Vole does not run" do
    calls = [
      show: fn -> Vole.show(@red) end, text: fn -> Vole.show(@text) end, title: fn -> Vole.show(@title) end, picture: fn -> Vole.picture(@red, {9, 9}) end, picture_text: fn -> Vole.picture(@text, {9, 9}) end,
      picture_title: fn -> Vole.picture(@title, {9, 9}) end, read: fn -> Vole.read() end, log: fn -> Vole.log() end, card: fn -> Vole.card(& &1.id) end, scene: fn -> Vole.scene(nil) end, mouse: fn -> Vole.mouse(nil) end,
      typing: fn -> Vole.typing(:main, nil) end, copy: fn -> Vole.copy(text: "a") end, paste: fn -> Vole.paste(:text) end, accept: fn -> Vole.accept(:main, :text) end,
      subscribe: fn -> Vole.subscribe() end, beat: fn -> Vole.beat() end, window: fn -> Vole.window(:second, title: "T") end, set: fn -> Vole.set(:main, title: "T") end,
      grab: fn -> Vole.grab(:main, :move) end, screens: fn -> Vole.screens() end, theme: fn -> Vole.theme() end, close: fn -> Vole.close() end, close_second: fn -> Vole.close(:second) end, kinds: fn -> Vole.Clipboard.kinds() end,
      buffer: fn -> Card.buffer(16) end, image: fn -> Card.image({2, 2}) end, sampler: fn -> Card.sampler() end, live: fn -> Card.live([1.0]) end, times: fn -> Card.times() end, stats: fn -> Card.stats() end,
      read_buffer: fn -> Card.read(%Card.Buffer{id: 1}) end, address: fn -> Card.address(%Card.Buffer{id: 1}) end, field: fn -> Vole.Field.run([{:cursor, :text}]) end]
    # Without a reader, `Vole.access/3` and `Vole.say/2` do nothing, and then there is no error.
    all = fn -> for {name, call} <- calls, do: assert {^name, "Vole does not run. Call Vole.open/1 first." <> _} = {name, assert_raise(ArgumentError, call).message} end
    all.()
    supervisor()
    {:ok, _} = open()
    :ok = Vole.close()
    all.()
  end

  test "a font that nobody named, and a Vole that started before the index was ready" do
    only = ~r/there is no font :title, only :reg and :bold of the system/
    assert_raise ArgumentError, only, fn -> Vole.pdf([{@title, {60, 60}}]) end
    assert_raise ArgumentError, only, fn -> Vole.svg(@title, {60, 60}) end
    supervisor()
    {:ok, _} = open()
    :ets.insert(Vole, {:fonts, %{}})
    assert_raise ArgumentError, only, fn -> Vole.show(@title) end
    if system_font?(), do: assert dark?(@text) and dark?([{:text, 4, 40, 30, "000000", "a", font: :bold}])
  end

  # The software driver keeps only the head of the bytes in this file, so the test is about the file, and not about the time that it saves.
  test "the pipelines stay on the disk, and a broken file or one of another card never reaches the driver" do
    # `Path.wildcard/1` reads a backslash of Windows as a sign of its own.
    folder = TestSetup.out("start-cache") |> String.replace("\\", "/")
    File.rm_rf!(folder)
    # The place of the caches of a user on Linux and on Windows.
    for name <- ["XDG_CACHE_HOME", "LOCALAPPDATA"], old = System.get_env(name) || :none do
      System.put_env(name, folder)
      on_exit(fn -> if(old == :none, do: System.delete_env(name), else: System.put_env(name, old)) end)
    end
    supervisor()
    :erlang.trace_pattern({Vole.Vk, :vkCreatePipelineCache, 4}, true, [])
    # What the driver gets at a start. The first call of each start is an empty one, that only asks for the head.
    start = fn ->
      :erlang.trace(:processes, true, [:call])
      {:ok, _} = open()
      assert {64, 64, _} = Vole.read()
      :ok = Vole.close()
      :erlang.trace(:processes, false, [:call])
      assert_received {:trace, _, :call, {_, _, [_, empty, _, _]}} when empty == %{}
      assert_received {:trace, _, :call, {_, _, [_, info, _, _]}}
      info
    end
    assert start.() == %{}
    assert [file] = Path.wildcard("#{folder}/**/pipelines-*")
    <<hash::binary-32, data::binary>> = good = File.read!(file)
    assert hash == :crypto.hash(:sha256, data)
    assert start.() == %{initialDataSize: byte_size(data), pInitialData: data}
    size = byte_size(good)
    change = fn bytes, at -> with(<<a::binary-size(^at), b, c::binary>> <- bytes, do: <<a::binary, Bitwise.bxor(b, 1), c::binary>>) end
    other = change.(data, 20)
    for bad <- ["", binary_part(good, 0, 40), binary_part(good, 0, size - 1), change.(good, 0), change.(good, 40), change.(good, size - 1), :crypto.hash(:sha256, other) <> other] do
      File.write!(file, bad)
      assert start.() == %{}
      # The next start has a good file again.
      assert <<hash::binary-32, data::binary>> = File.read!(file)
      assert hash == :crypto.hash(:sha256, data)
    end
    # The file of another card or driver goes, and a folder where the file must stand stops nothing.
    File.write!(file <> "0", other)
    assert %{initialDataSize: _} = start.()
    assert Path.wildcard("#{folder}/**/pipelines-*") == [file]
    File.rm!(file)
    File.mkdir!(file)
    assert start.() == %{}
  after
    :erlang.trace_pattern({Vole.Vk, :vkCreatePipelineCache, 4}, false, [])
  end

  test "a first start with a wrong option says which one, and the supervisor lives on" do
    demo = supervisor()
    wrong = [title: 3, size: 3, size: {0, 1}, size: {1.5, 2}, at: 3, focus: 3, log: 3, color: :red, window: 3, fonts: 3, fonts: %{reg: "/nowhere/a.ttf"}, fonts: %{reg: __ENV__.file}, fonts: [3], layer: 3,
             features: 3, features: [a: 1], features: [core: 3], without: 3, without: [3], app_id: 3, state: :x, min: 3, supervisor: {Demo, :"no@where"}, supervisor: 3, colour: 1]
    for {name, value} <- wrong do
      opts = Keyword.merge([supervisor: Demo, window: false], [{name, value}])
      result = try do
        with {:ok, _} <- Vole.open(opts), do: (Vole.close(); :opened)
      rescue
        e -> {e.__struct__, Exception.message(e)}
      catch
        kind, why -> {kind, why}
      end
      word = %{size: "size", fonts: "font", window: "window"}[name] || to_string(name)
      assert {^name, ^value, {ArgumentError, text}} = {name, value, result}
      assert text =~ word and not (text =~ "no function clause")
    end
    # A card can have it, so this is no wrong argument.
    assert_raise RuntimeError, ~r/has no nothing/, fn -> open(features: [core: %{nothing: true}]) end
    # The size of a window has another limit than that of a picture.
    assert_raise ArgumentError, ~r/size: is/, fn -> Vole.open(supervisor: Demo, size: 3) end
    assert Process.alive?(demo) and Process.whereis(Vole) == nil
    assert {:ok, _} = open(fonts: %{reg: @font})
  end

  # A blur, colors, a blend, light, many curves and a gradient over them need pipelines that no picture had before, and without a window no pipeline is there at the start.
  test "without a window each first picture waits for its pipelines, and only for these" do
    dot = {:rect, 16, 16, 32, 32, fill: "ff0000"}
    swap = [0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0]
    star = [{:from, {8, 8}} | for(i <- 1..400, do: {:line, {8 + rem(i * 7, 48), 8 + rem(i * 31, 48)}})]
    gradient = {:gradient, {:line, {0, 0}, {64, 0}}, [{0, "ff0000"}, {1, "ff0000"}], []}
    ways = [
      plain: {dot, [:plain], [{32, 32, {0, 0, 255, 255}}, {4, 4, {0, 0, 0, 0}}]},
      blur: {{:group, [filter: [blur: 4]], [dot]}, [:blur, :layer, :plain], [{32, 32, {0, 0, 255, 255}}, {4, 4, {0, 0, 0, 0}}]},
      colors: {{:group, [filter: [colors: swap]], [dot]}, [:colors, :layer, :plain], [{32, 32, {255, 0, 0, 255}}]},
      blend: {[dot, {:group, [blend: :difference], [{:rect, 0, 0, 64, 64, fill: "ffff00"}]}], [:copy, :mix, :plain], [{32, 32, {0, 255, 0, 255}}, {4, 4, {0, 255, 255, 255}}]},
      behind: {[dot, {:group, [behind: {:blur, 4}], [{:rect, 0, 0, 8, 8, fill: "00ff00"}]}], [:blur, :copy, :layer, :plain], [{32, 32, {0, 0, 255, 255}}, {4, 4, {0, 255, 0, 255}}]},
      add: {[dot, {:group, [blend: :add], [{:rect, 0, 0, 64, 64, fill: "00ff00"}]}], [:add, :plain], [{32, 32, {0, 255, 255, 255}}]},
      sum: {{:path, star, fill: "ff0000"}, [:edges, :sum], []},
      dyed: {{:path, star, fill: gradient}, [:dyed, :edges], []},
      line: {{:path, star, stroke: {3, "ff0000", []}}, [:line, :sum], []}
    ]
    for {name, {items, ways, pixels}} <- ways do
      demo = supervisor()
      {:ok, _} = open()
      made = fn -> Vole |> :sys.get_state() |> Map.fetch!(:paint) |> Map.fetch!(:ways) |> Map.keys() |> Enum.sort() end
      assert made.() == []
      first = Vole.picture(List.wrap(items), {64, 64})
      assert {name, made.()} == {name, ways}
      for {x, y, want} <- pixels, do: assert {name, x, y, want} == {name, x, y, first |> binary_part((y * 64 + x) * 4, 4) |> :binary.bin_to_list() |> List.to_tuple()}
      assert first != <<0::size(64 * 64 * 32)>>
      Supervisor.stop(demo)
      # The same with `show/2`, and again after a crash, when no picture asks for it.
      demo = supervisor()
      {:ok, _} = open()
      :ok = Vole.show(List.wrap(items))
      assert {name, {64, 64, Vole.Screen.rgba(first, :bgra8)}} == {name, Vole.read()}
      crash()
      assert {name, made.()} == {name, ways}
      assert {name, {64, 64, Vole.Screen.rgba(first, :bgra8)}} == {name, Vole.read()}
      Supervisor.stop(demo)
    end
  end

  # In a new BEAM, because here all modules are there.
  test "open/1 loads what the first picture needs" do
    code = ~S"""
    [font, layer] = System.argv()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, vole} = Vole.open(supervisor: Demo, window: false, fonts: %{reg: font}, layer: layer == "1")
    :erlang.trace_pattern({:code, :ensure_loaded, 1}, true, [:local])
    :erlang.trace(:processes, true, [:call])
    task = Task.async(fn ->
      image = Vole.Card.image({2, 2, String.duplicate(<<0, 0, 255, 255>>, 4)})
      Vole.picture([{:rect, 5, 5, 90, 90, fill: "ffffff", shadow: [{{0, 3}, 6, "2b2118"}]}, {:text, 10, 30, 20, "000000", "Hello", []}, {:layout, 10, 80, Vole.Text.layout("Two words", size: 10), "000000", []},
        {:path, [from: {10, 50}, line: {60, 50}, line: {30, 80}, close: true], fill: "ff0000", stroke: {2, "0000ff"}}, {:image, 70, 70, 9, 9, image, []}], {100, 100})
    end)
    40_000 = byte_size(Task.await(task))
    :erlang.trace(:processes, false, [:call])
    loads = fn loads, all -> receive do {:trace, pid, :call, {_, _, [m]}} -> loads.(loads, [{pid, m} | all]) after 100 -> all end end
    all = loads.(loads, [])
    # The trace works, because a task needs modules of Elixir.
    IO.puts(inspect({all != [], for({pid, m} <- all, pid in [vole, task.pid], String.starts_with?(to_string(m), "Elixir.Vole"), uniq: true, do: m)}, limit: :infinity))
    """
    # A file, because `elixir.bat` takes no code with quotes and more than one line.
    file = Vole.TestSetup.out("first.exs")
    File.write!(file, code)
    {out, 0} = System.cmd("elixir", ["-pa", Path.dirname(:code.which(Vole)), file, @font, System.get_env("VOLE_LAYER") || "0"])
    assert out |> String.split("\n", trim: true) |> List.last() == "{true, []}"
  end
end
