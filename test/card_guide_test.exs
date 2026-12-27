# The guide in the docs of `Vole.Card`: each of its shaders and programs runs here, word for word.
# `VOLE_SCREEN` and `VOLE_LAYER` work as in card_test.exs.
Code.require_file("support/setup.ex", __DIR__)
Code.require_file("../demo/demo.ex", __DIR__)
Process.whereis(ExUnit.Server) || ExUnit.start()

defmodule Vole.CardGuideTest do
  use ExUnit.Case
  @module ~r/^defmodule .*?^end$/ms
  @window System.get_env("VOLE_SCREEN") != nil

  setup_all do
    {:docs_v1, _, _, _, %{"en" => guide}, _, _} = Code.fetch_docs(Vole.Card)
    # A block of code has 4 spaces or more in each line.
    blocks = for [block, indent] <- Regex.scan(~r/^( {4,}).*\n(?: {4}.*\n|\n(?= {4}))*/m, guide), do: String.replace(block, ~r/^#{indent}/m, "")
    # Other tests have a module `Triangle` too.
    shaders = for b <- blocks, [s] <- Regex.scan(@module, b), do: s
    Code.eval_string("defmodule Vole.GuideShaders do\n#{Enum.join(shaders, "\n")}\nend")
    %{programs: for(b <- blocks, p = b |> String.replace(@module, "") |> String.trim(), p != "", do: p)}
  end

  setup do
    # The supervisor of the last test can be on its way out.
    for name <- [Demo, Example], pid = Process.whereis(name), do: (try do Supervisor.stop(pid) catch :exit, _ -> :ok end)
    test = self()
    :ok = :logger.add_handler(:vole_guide_test, __MODULE__, %{config: %{to: test}})
    on_exit(fn -> :logger.remove_handler(:vole_guide_test) end)
  end
  def log(%{msg: {:string, text}}, %{config: %{to: test}}), do: with(text = IO.chardata_to_string(text), true <- text =~ "Vulkan's test layer", do: send(test, {:layer, text}))
  def log(_, _), do: :ok

  # The window of the tests stands on another screen than the one of the guide.
  defp options, do: Demo.options() ++ if(@window, do: [], else: [window: false])
  defp open do
    Vole.TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, _} = Vole.open(options())
  end
  defp play(program, bindings \\ []), do: Code.eval_string("alias Vole.GuideShaders.{Triangle, Boxes, Snow, Mirror, Squares}\n" <> program, bindings)
  defp close do
    Vole.close()
    refute_received {:layer, _}
  end

  # The color at a part of the width and of the height, or at a pixel.
  defp at({w, h, pixels}, {x, y}) do
    {x, y} = {if(is_float(x), do: round(x * w), else: x), if(is_float(y), do: round(y * h), else: y)}
    pixels |> binary_part((y * w + x) * 4, 4) |> :binary.bin_to_list()
  end
  defp close?(color, other), do: Enum.zip_with(color, other, &(abs(&1 - &2) <= 1)) |> Enum.all?()
  # Red is at the top, green on the right and blue on the left.
  defp triangle!(picture, right \\ 0.72) do
    assert [0, 0, 0, _] = at(picture, {0.02, 0.02})
    assert [r, _, _, 255] = at(picture, {0.5, 0.28})
    assert [_, g, _, 255] = at(picture, {right, 0.73})
    assert [_, _, b, 255] = at(picture, {1 - right, 0.73})
    assert r > 200 and g > 200 and b > 200
  end

  @tag skip: Vole.TestSetup.skip()
  test "the triangle, until its window closes", %{programs: [program | _]} do
    opening = ~s(supervisor: Example, title: "Triangle", size: {800, 600})
    assert program =~ opening
    options = Keyword.merge(options(), supervisor: Example)
    task = Task.async(fn -> program |> String.replace(opening, "options") |> play(options: options) end)
    until(fn -> Process.whereis(Vole) && :sys.get_state(Vole).windows.main.scene end)
    triangle!(Vole.read())
    send(task.pid, {:vole, :close})
    Task.await(task)
    assert Process.whereis(Vole) == nil
    refute_received {:layer, _}
  end
  defp until(check), do: check.() || (Process.sleep(5); until(check))

  @tag skip: Vole.TestSetup.skip()
  test "boxes from a buffer, and another color while they show", %{programs: [_, boxes, change | _]} do
    open()
    {:ok, bindings} = play(boxes)
    picture = Vole.read()
    for {place, color} <- [{{100, 80}, [255, 128, 0, 255]}, {{320, 200}, [0, 128, 255, 255]}, {{5, 5}, [26, 26, 26, 255]}], do: assert(close?(at(picture, place), color))
    {:ok, _} = play(change, bindings)
    picture = Vole.read()
    assert close?(at(picture, {100, 80}), [255, 128, 0, 255])
    assert at(picture, {320, 200}) == [0, 255, 0, 255]
    close()
  end

  @tag skip: Vole.TestSetup.skip()
  test "snow that falls, and the wind", %{programs: [_, _, _, snow | _]} do
    open()
    {_, bindings} = play(snow)
    # In a window, the frames with the old wind end first.
    if @window, do: Process.sleep(100)
    places = fn -> for <<x::float-little-32, y::float-little-32, _::64 <- Vole.Card.read(bindings[:flakes])>>, do: {x, y} end
    before = places.()
    {_, _, pixels} = Vole.read()
    assert length(for <<255, 255, 255, 255 <- pixels>>, do: 1) > 8000
    moved = for {{a, b}, {x, y}} <- Enum.zip(before, places.()), y > b and abs((x - a) - (y - b) * 1.5) < 0.001, do: 1
    assert length(moved) > 700
    close()
  end

  @tag skip: Vole.TestSetup.skip()
  test "an image between two passes", %{programs: [_, _, _, _, mirror | _]} do
    open()
    play(mirror)
    triangle!(Vole.read(), 0.28)
    close()
  end

  @tag skip: Vole.TestSetup.skip()
  test "without a window, and run/1", %{programs: [_, _, _, _, _, picture, squares, small]} do
    folder = Vole.TestSetup.out("guide")
    File.mkdir_p!(folder)
    File.cd!(folder, fn -> play(picture) end)
    triangle!(Vole.Png.read(Path.join(folder, "triangle.png")))
    {_, bindings} = play(squares)
    assert bindings[:squares] == for(i <- 1..1000, do: i * 1.0 * i)
    File.cd!(folder, fn -> play(small) end)
    assert {64, 48, _} = picture = Vole.Png.read(Path.join(folder, "small.png"))
    triangle!(picture)
    Vole.close()
    Supervisor.stop(Example)
  end
end
