# This file also runs without mix. One picture of demo/world.exs, and its keys.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)
argv = System.argv()
System.argv(["load"])
Code.require_file("../demo/world.exs", __DIR__)
System.argv(argv)

defmodule WorldDemoTest do
  use ExUnit.Case

  @tag skip: Vole.TestSetup.skip()
  test "the island has sky, water, land and trees on grass, and the keys move the sun into the night" do
    Vole.TestSetup.no_demo()
    {:ok, _} = start_supervised(%{id: S, start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: WorldDemoTest.S]]}, type: :supervisor})
    font = Path.join(__DIR__, "fonts/DejaVuSans.ttf")
    {:ok, _} = Vole.open(supervisor: WorldDemoTest.S, window: false, size: {320, 180}, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{reg: font, bold: font})
    log = ExUnit.CaptureLog.capture_log(fn ->
      island = Island.new()
      trees = for {:many, _, places} <- island.things, place <- places, do: place
      assert length(trees) >= 5000
      # Grass is from 2.4 to 17 meters, and each tree stands in the ground a bit.
      assert Enum.all?(trees, fn {x, y, z, _, _} -> y > 2.4 and y < 17 and abs(Island.height(x, z) - y) < 0.2 end)

      look = fn island -> :ok = Island.show(island, 0); {320, 180, pixels} = Vole.read(); pixels end
      day = look.(island)
      count = fn pixels, {top, bottom}, right? -> length(for(<<r, g, b, _ <- binary_part(pixels, 1280 * top, 1280 * (bottom - top))>>, right?.(r, g, b), do: r)) end
      # The sky is one color, water is more blue than red, sand is bright and yellow, and the trees are a dark green.
      assert count.(day, {0, 30}, fn r, g, b -> r < g and g < b end) == 320 * 30
      assert count.(day, {150, 180}, fn r, g, b -> b > r + 40 and g > r + 40 end) > 320 * 30 * 0.7
      assert count.(day, {80, 145}, fn r, _, b -> r > 180 and r > b + 40 end) > 1000
      assert count.(day, {60, 120}, fn r, g, b -> g < 110 and g > r + 15 and g > b + 10 end) > 1000

      later = fn island, n -> Enum.reduce(1..n, island, fn _, island -> Island.event(island, {:key, :repeat, :right}) end) end
      evening = later.(island, 30)
      assert evening.hour == 17
      assert Island.event(evening, {:key, :down, :left}).hour == 16.75
      # The sky is more red than blue then.
      assert count.(look.(evening), {0, 30}, fn r, _, b -> r > b end) == 320 * 30
      night = later.(island, 99)
      assert night.hour == 21
      # Now it is a dark blue, most of the land is dark, and around the lighthouse the lamp makes the ground bright and yellow.
      dark = look.(night)
      assert count.(dark, {0, 30}, fn r, g, b -> r < g and g < b and b < 50 end) == 320 * 30
      assert count.(dark, {30, 180}, fn r, g, b -> max(r, max(g, b)) < 80 end) > 320 * 150 * 0.8
      assert count.(dark, {80, 145}, fn r, _, b -> r > 120 and r > b + 40 end) > 200
      assert Island.event(island, {:key, :down, :escape}) == nil and Island.event(island, :close) == nil
      # A drag down to the ground leaves the camera over the water.
      low = island |> Island.event({:mouse, :down, :left, 100, 600}) |> Island.event({:mouse, :move, 100, 0})
      assert low.camera.tilt == 0.04
    end)
    refute log =~ "Vulkan's test layer"
    refute log =~ "[error]"
    Vole.close()
  end
end
