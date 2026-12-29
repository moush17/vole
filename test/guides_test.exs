# Each block of code in `guides/` runs here, in the order of its guide and as a person copies it. The first line of a block says what it is:
#
# - `{:vole, ...}` has no name. It is the line for `deps`: the repository, or a version of Hex that takes this tree.
# - `# lib/...` is a file of the project. It compiles, and the programs after it use it.
# - `# test/..._test.exs` is a file of tests. Each of its tests runs here.
# - `# name.exs` is a program. It runs in a new folder, beside a `Hello.Supervisor` as `mix new hello --sup` makes it.
#
# `test/game_test.exs` runs the program of `game.md`.
#
# The guide about the ready controls copies `demo/controls.ex` into the project, so that file is loaded first.
#
# Only two things are not as in the guide. `Vole.open(` also gets `window: false`, so no window opens, and the test sends the events of the person. And `Vole.open(`, `Vole.svg(` and `Vole.pdf(`
# get the font of the tests, because a computer for tests can have none. The program of the guide about tests takes `window: false` and the font from its test. Each picture goes into `VOLE_OUT`.
Code.require_file("support/setup.ex", __DIR__)
unless Code.ensure_loaded?(Vole.Test.Gltf), do: Code.require_file("support/gltf.ex", __DIR__)
Process.whereis(ExUnit.Server) || ExUnit.start()

defmodule Vole.GuidesTest do
  use ExUnit.Case
  # The guides make them.
  @compile {:no_warn_undefined, [Hello.Application, Hello.Chart, Hello.Window]}
  @guides Path.expand("../guides", __DIR__)
  @font Path.expand("fonts/DejaVuSans.ttf", __DIR__)

  setup_all do
    Code.require_file("../demo/controls.ex", __DIR__)
    %{guides: Map.new(File.ls!(@guides) -- ["game.md"], &{&1, blocks(&1)})}
  end

  setup do
    Vole.TestSetup.no_demo()
    {:ok, _} = start_supervised(%{id: Hello, start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: Hello.Supervisor]]}, type: :supervisor})
    :ok
  end

  # The blocks of a guide: `{name, code}`. The modules of `lib` are there after this.
  defp blocks(guide) do
    for [code] <- Regex.scan(~r/^```elixir\n(.*?)^```$/ms, File.read!(Path.join(@guides, guide)), capture: :all_but_first) do
      case Regex.run(~r/^# (\S+)$/m, hd(String.split(code, "\n"))) do
        [_, "lib/" <> _ = file] -> Code.compile_string(changed(code), file); {file, code}
        [_, "test/" <> _ = file] -> {file, code}
        [_, file] -> true = String.ends_with?(file, ".exs"); {file, code}
        nil ->
          {{:vole, wanted}, _} = Code.eval_string(code)
          assert wanted == [github: "moush17/vole"] or (is_binary(wanted) and Version.match?(Mix.Project.config()[:version], wanted))
          {:deps, code}
      end
    end
  end

  defp changed(code) do
    fonts = "fonts: %{reg: #{inspect(@font)}, bold: #{inspect(@font)}}"
    window = if code =~ "window: false", do: "", else: "window: false, "
    code |> String.replace(~r/Vole\.open\((?!\[)/, "Vole.open(#{window}#{fonts}, ") |> String.replace("Counter, window: false", "Counter, window: false, #{fonts}") |> String.replace(~r/(Vole\.(svg|pdf)\(.*)\)$/m, "\\1, #{fonts})")
  end

  defp folder do
    folder = Vole.TestSetup.out("guides")
    File.mkdir_p!(folder)
    folder
  end

  defp play({file, code}), do: File.cd!(folder(), fn -> Code.eval_string(changed(code), [], file: file) end)

  # A program with a window: `fun` is the person, and Escape ends it.
  defp person({file, code}, fun) do
    task = Task.async(fn -> Code.eval_string(changed(code), [], file: file) end)
    fun.(task.pid)
    send(task.pid, {:vole, {:key, :down, :escape}})
    assert Task.await(task)
    assert Process.whereis(Vole) == nil
  end
  defp send_all(pid, events), do: for(event <- events, do: send(pid, {:vole, event}))

  # Waits until the window has this color at this place and `right?` takes its picture, which it writes as `name`. A picture can also come between two events.
  defp shows(name, {x, y}, color, right? \\ fn _ -> true end, tries \\ 1000) do
    picture = Process.whereis(Vole) && (:ets.match(Vole, {{:pic, :main, :"$1"}, :_, :_, :_}) != [] or :ets.member(Vole, {:scene, :main})) && Vole.read()
    have = if picture, do: at(picture, x, y)
    cond do
      have && near?(have, color) && right?.(picture) -> save(name, picture)
      tries == 0 -> flunk("#{name} has the color #{inspect(have)} at #{x}, #{y}, and not #{color}")
      true -> Process.sleep(10); shows(name, {x, y}, color, right?, tries - 1)
    end
  end
  defp near?(have, color), do: Enum.zip_with(have, :binary.bin_to_list(Base.decode16!(color, case: :lower)), &(abs(&1 - &2) <= 2)) |> Enum.all?()
  defp save(name, {w, _, pixels} = picture), do: (Vole.Png.write(Path.join(folder(), name), w, pixels); picture)
  defp said({w, h, pixels}), do: binary_part(pixels, w * (h - 40) * 4, w * 40 * 4)
  defp at({w, _, pixels}, x, y), do: pixels |> binary_part((y * w + x) * 4, 3) |> :binary.bin_to_list()

  @tag skip: Vole.TestSetup.skip()
  test "a first window", %{guides: %{"first-window.md" => blocks}} do
    assert [{:deps, _}, {"window.exs", _} = window, {"clicks.exs", _} = clicks, {"lib/hello/window.ex", _}] = blocks
    person(window, fn _ -> shows("window.png", {540, 100}, "e67e22") end)
    person(clicks, fn pid ->
      shows("clicks-0.png", {70, 210}, "0a5a61")
      send_all(pid, [{:mouse, :move, 70, 210}, {:mouse, :down, :left, 70, 210}, {:mouse, :down, :left, 10, 10}, {:mouse, :down, :left, 80, 220}])
      shows("clicks-2.png", {70, 210}, "0e7a83")
      send_all(pid, [{:mouse, :move, 10, 10}])
      Process.sleep(250)
      shows("clicks-2.png", {70, 210}, "0a5a61")
    end)
    {:ok, _} = Supervisor.start_child(Hello.Supervisor, Hello.Window)
    shows("application.png", {600, 300}, "f1ece0")
  end

  test "charts as SVG and PDF, with no card", %{guides: %{"pictures-on-a-server.md" => blocks}} do
    assert [{"lib/hello/chart.ex", _}, {"files.exs", _} = files | _] = blocks
    play(files)
    assert File.read!(Path.join(folder(), "chart.svg")) =~ "Cups of coffee"
    assert <<"%PDF-1.7", _::binary>> = File.read!(Path.join(folder(), "chart.pdf"))
  end

  @tag skip: Vole.TestSetup.skip()
  test "charts as PNG, and in a server", %{guides: %{"pictures-on-a-server.md" => blocks}} do
    assert [_, _, {"png.exs", _} = png, {"lib/hello/application.ex", _}] = blocks
    play(png)
    assert {1280, 720, _} = picture = Vole.Png.read(Path.join(folder(), "chart.png"))
    assert at(picture, 4, 4) == [255, 255, 255]
    # The highest bar, from strong blue to light blue.
    assert [r, _, b] = at(picture, 1090, 200)
    assert b > 200 and r < 120
    stop_supervised!(Hello)
    {:ok, pid} = Hello.Application.start(:normal, [])
    assert <<137, "PNG", _::binary>> = Hello.Chart.png("One", [{"a", 1}])
    Supervisor.stop(pid)
  end

  @tag skip: Vole.TestSetup.skip()
  test "a form, with the mouse, the keyboard and a reader", %{guides: %{"form-and-screen-reader.md" => blocks}} do
    assert [{"form.exs", _} = form] = blocks
    person(form, fn pid ->
      # The ring stands at the left of the control with the focus.
      before = shows("form-0.png", {26, 100}, "e67e22")
      send_all(pid, [{:mouse, :down, :left, 200, 90}, {:key, :down, :tab}, {:key, :down, :space}])
      shows("form-1.png", {26, 180}, "e67e22")
      send_all(pid, [{:access, :press, :more}, {:access, :focus, :order}, {:key, :down, :enter}])
      ordered = shows("form-2.png", {26, 334}, "e67e22", &(said(&1) != said(before)))
      send_all(pid, [{:key, :down, :tab}, {:key, :down, :shift}, {:key, :down, :tab}, {:key, :down, :tab}, {:key, :up, :shift}])
      # The field has the keyboard, and its border is blue. Space writes there and orders nothing.
      write = fn text -> for(<<c::utf8 <- text>>, event <- [if(c == ?\s, do: {:key, :down, :space}, else: {:key, :down, <<c::utf8>>}), {:char, <<c::utf8>>}], do: event) end
      send_all(pid, write.("Åsa B"))
      # The B, which comes after the space.
      written = shows("form-3.png", {160, 247}, "1a66c9", fn picture -> Enum.any?(77..84, &(hd(at(picture, &1, 264)) < 100)) end)
      # The last syllable is still open in the input method at the click.
      send_all(pid, [{:typing, %{delete: {0, 0}, insert: "", draft: "ö", marks: [], caret: {2, 2}}}, {:mouse, :down, :left, 60, 330}])
      assert said(written) == said(ordered)
      # The line that says what was ordered has the name now.
      shows("form-4.png", {26, 334}, "e67e22", &(said(&1) != said(ordered)))
    end)
  end

  @tag skip: Vole.TestSetup.skip()
  test "ready controls to copy", %{guides: %{"controls.md" => blocks}} do
    assert [{"fruit.exs", _} = fruit] = blocks
    # No menu opens here, because a popup needs a real window.
    person(fruit, fn pid ->
      row = fn n -> {24, 50 + n * 28 + 14} end
      send_all(pid, [{:theme, :light}])
      shows("fruit-0.png", row.(0), "0a7d4f")
      # The last one of five goes away, first with the keys and then with the mouse and a reader. The ring stands at the button.
      send_all(pid, for(key <- [:end, :tab, :space], do: {:key, :down, key}))
      shows("fruit-1.png", row.(3), "0a7d4f", &(at(&1, 24, 176) == [255, 255, 255] and near?(at(&1, 296, 67), "0a7d4f")))
      send_all(pid, [{:mouse, :down, :left, 60, 60}, {:mouse, :down, :left, 320, 60}, {:mouse, :up, :left, 320, 60}, {:access, :press, {:fruit, 2}}, {:access, :press, :remove}])
      shows("fruit-2.png", row.(1), "0a7d4f", &(at(&1, 24, 120) == [255, 255, 255]))
      # The menu bar has the keys, and Escape gives them back and does not end the program.
      send_all(pid, [{:key, :down, {:f, 10}}])
      shows("fruit-3.png", {4, 15}, "0a7d4f")
      send_all(pid, [{:key, :down, :escape}, {:theme, :dark}])
      shows("fruit-4.png", row.(1), "5fd39a", &near?(at(&1, 4, 15), "2b2b2b"))
    end)
  end

  @tag skip: Vole.TestSetup.skip()
  test "a shader, and a filter", %{guides: %{"shader.md" => blocks}} do
    assert [{"lib/hello/glow.ex", _}, {"glow.exs", _} = glow, {"light.exs", _} = light, {"lib/hello/water.ex", _}, {"water.exs", _} = water] = blocks
    play(light)
    person(glow, fn _ ->
      # A corner is dark blue, and the middle has the light. The text is white on it.
      picture = shows("glow.png", {320, 180}, "ffb34d")
      assert [r, _, b] = at(picture, 2, 2)
      assert r < b
    end)
    play(water)
    assert {640, 200, pixels} = Vole.Png.read(Path.join(folder(), "water.png"))
    assert length(for <<255, 255, 255, _ <- pixels>>, do: 1) > 2000
  end

  # The model of the person is a box from -1 to 1 with a plain color.
  @tag skip: Vole.TestSetup.skip()
  test "a model, six that move, and a hill from numbers", %{guides: %{"world.md" => blocks}} do
    assert [{"viewer.exs", _} = viewer, {"circle.exs", _} = circle, {"hill.exs", _} = hill] = blocks
    alias Vole.Test.Gltf
    box = Gltf.box(%{extensionsUsed: ["KHR_materials_unlit"], materials: [%{pbrMetallicRoughness: %{baseColorFactor: [0, 1, 0, 1]}, extensions: %{KHR_materials_unlit: %{}}}], meshes: [%{primitives: [%{attributes: %{POSITION: 0}, indices: 2, material: 0}]}]})
    File.write!(Path.join(folder(), "model.glb"), Gltf.glb(box))
    # The programs read it from the folder that they run in.
    here = File.cwd!()
    on_exit(fn -> File.cd!(here) end)
    File.cd!(folder())
    person(viewer, fn pid ->
      # The box is in the middle, and beside it is the color behind. The wheel brings the box there.
      shows("viewer-0.png", {480, 270}, "00ff00", &near?(at(&1, 260, 270), "202428"))
      send_all(pid, [{:wheel, :up_down, 6.0}])
      shows("viewer-1.png", {260, 270}, "00ff00")
    end)
    # The line for many stands in the text. The nearest one is in the middle, and others are where one alone shows the color behind.
    [_, many] = Regex.run(~r/`(\{:many, model, for.*?\})`/, File.read!(Path.join(@guides, "world.md")))
    person({"many.exs", String.replace(elem(viewer, 1), "{:model, model}", many)}, fn _ ->
      shows("many-0.png", {480, 270}, "00ff00", &(near?(at(&1, 100, 150), "00ff00") and near?(at(&1, 480, 20), "202428")))
    end)
    person(circle, fn _ ->
      # Nothing is in the middle of the circle, and the text is on top.
      green = fn {_, _, pixels} -> for(<<0, 255, 0, _ <- pixels>>, do: 1) |> length() end
      white = fn {w, _, pixels} -> for(<<255, 255, 255, _ <- binary_part(pixels, 0, w * 70 * 4)>>, do: 1) |> length() end
      first = shows("circle-0.png", {480, 270}, "000000", &(green.(&1) > 10_000 and white.(&1) > 300))
      shows("circle-1.png", {480, 270}, "000000", &(green.(&1) > 10_000 and elem(&1, 2) != elem(first, 2)))
    end)
    # The hill is green in the middle, and the sky is over it.
    person(hill, fn _ -> shows("hill.png", {480, 20}, "9fcbe8", fn picture -> with([r, g, b] <- at(picture, 480, 270), do: g > r and g > b + 20) end) end)
  end

  @tag skip: Vole.TestSetup.skip()
  test "tests of a program", %{guides: %{"test-your-program.md" => blocks}} do
    assert [{"lib/hello/counter.ex", _}, {"test/hello/counter_test.exs" = file, code}] = blocks
    # ExUnit runs already and takes no new file. So a run of its own has these tests, one after the other.
    [{tests, _}] = code |> changed() |> String.replace("use ExUnit.Case", "use ExUnit.Case, register: false") |> Code.compile_string(file)
    %{tests: all} = tests.__ex_unit__()
    assert length(all) == 4
    for %{name: name, tags: tags} <- all do
      context = tests.__ex_unit__(:setup, tags)
      apply(tests, name, [context])
      # What ExUnit does at the end of a test.
      stop_supervised(Hello.Counter)
      Process.whereis(Vole) && Vole.close()
    end
  end
end
