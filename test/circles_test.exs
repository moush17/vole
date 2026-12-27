# The gradient between two circles. This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)

defmodule CirclesTest do
  use ExUnit.Case
  alias Vole.Paints

  @skip Vole.TestSetup.skip()
  @side 80
  @stops [{0, "ff0000"}, {1, "0000ff"}]

  setup_all do
    if !@skip do
      Vole.TestSetup.no_demo()
      {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: CirclesTest.S)
      {:ok, _} = Vole.open(supervisor: CirclesTest.S, window: false, size: {16, 16}, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{})
      # Before the next file opens it.
      on_exit(fn -> try do Supervisor.stop(CirclesTest.S) catch :exit, _ -> :ok end end)
    end
    :ok
  end

  # The place of a point as the text of the HTML canvas has it, with no code of Vole: the largest t whose circle goes through the point and has a radius over 0.
  defp place({x, y}, {{x0, y0}, r0, {x1, y1}, r1}) do
    {p, q, e} = {x1 - x0, y1 - y0, r1 - r0}
    {a, b, c} = {p * p + q * q - e * e, (x - x0) * p + (y - y0) * q + r0 * e, (x - x0) ** 2 + (y - y0) ** 2 - r0 * r0}
    all = cond do
      abs(a) < 1.0e-9 -> if(b == 0, do: [], else: [c / (2 * b)])
      b * b < a * c -> []
      true -> [(b + :math.sqrt(b * b - a * c)) / a, (b - :math.sqrt(b * b - a * c)) / a]
    end
    all |> Enum.filter(&(r0 + e * &1 > 0)) |> Enum.max(fn -> nil end)
  end
  defp at(t, :pad), do: min(max(t, 0), 1)
  defp at(t, :repeat), do: t - floor(t)
  defp at(t, :mirror), do: 1 - abs(t - 2 * floor(t / 2) - 1)

  @shapes [inside: {{30, 30}, 5, {40, 42}, 34}, smaller: {{40, 40}, 35, {48, 44}, 6}, ring: {{40, 40}, 12, {40, 40}, 30}, focus: {{20, 28}, 0, {40, 40}, 30}, touch: {{12, 40}, 0, {42, 40}, 30},
    touch_smaller: {{40, 40}, 30, {25, 40}, 15}, tube: {{20, 30}, 12, {60, 46}, 12}, cone: {{20, 24}, 4, {58, 54}, 16}, cone_smaller: {{20, 24}, 16, {58, 54}, 4}, point: {{16, 40}, 0, {60, 40}, 15}, last_point: {{30, 40}, 20, {42, 40}, 0}]

  if @skip, do: @moduletag(skip: @skip)
  test "each pixel has the color of the largest place, and none where no circle comes" do
    for {name, {p, r, q, r2} = shape} <- @shapes, extend <- [:pad, :repeat, :mirror] do
      bytes = Vole.picture([{:rect, 0, 0, @side, @side, fill: {:gradient, {:circles, p, r, q, r2}, @stops, extend: extend}}], {@side, @side})
      wrong = for {<<b, _, r, a>>, i} <- Enum.with_index(for(<<px::binary-4 <- bytes>>, do: px)), {x, y} = {rem(i, @side) + 0.5, div(i, @side) + 0.5}, near = for(d <- [{0, 0}, {1, 0}, {-1, 0}, {0, 1}, {0, -1}], do: place({x + elem(d, 0), y + elem(d, 1)}, shape)),
          t = hd(near), Enum.all?(near, &is_nil/1) or not Enum.any?(near, &is_nil/1) do
        # Beside a border the color can be that of both sides, so only a pixel whose neighbors are like it counts.
        all = for n <- near, n != nil, do: at(n, extend)
        cond do
          t == nil -> if(a == 0, do: 0, else: 255)
          Enum.max(all) - Enum.min(all) > 0.4 -> 0
          true -> Enum.max([abs(b - 255 * at(t, extend)), abs(r - 255 * (1 - at(t, extend))), 255 - a])
        end
      end
      assert length(wrong) > 1000
      assert Enum.max(wrong) < 2, "#{name} #{extend}: #{Enum.max(wrong)}, #{Enum.count(wrong, &(&1 >= 2))} pixels"
    end
  end

  # {red, blue, alpha} of a pixel, with a gradient over all of the picture.
  defp pixel(shape, extend, {x, y}) do
    <<b, _, r, a>> = binary_part(Vole.picture(item(shape, extend: extend), {@side, @side}), (y * @side + x) * 4, 4)
    {r, b, a}
  end

  test "a pixel on the border of circles that touch has half of the color" do
    # The border is in the middle of column 60. The second pair nearly touches, so its two borders are nearly one line there.
    for d <- [10, 10.0005, 10.005], y <- [30, 38, 40, 42, 50] do
      shape = {{40.5, 40}, 20, {40.5 + d, 40}, 10}
      {_, blue, alpha} = pixel(shape, :pad, {60, y})
      # The border goes away from the tip with this slope.
      edge = 40.5 + 2 * d - abs(y + 0.5 - 40) * :math.sqrt(1 - 100 / d ** 2)
      assert_in_delta alpha, 255 * (edge - 60), 6, "#{d} #{y}"
      # The place at the tip is 2, so it has the last color.
      if y == 40, do: assert(blue > alpha - 3, "#{d}: #{blue} of #{alpha}")
      assert {_, _, 255} = pixel(shape, :pad, {58, y})
      assert {0, 0, 0} = pixel(shape, :pad, {62, y})
    end
  end

  test "a pixel on the border has the color of its covered part, also at the start of a repeat" do
    # The border goes through row 70 below its middle. The place grows from 0 there, a bit before the first middle.
    for x <- [38, 39, 40, 41] do
      {red, blue, alpha} = pixel({{40, 40.3}, 30, {100, 40.3}, 30}, :repeat, {x, 70})
      assert alpha in 60..90 and red > alpha * 0.8 and blue < alpha * 0.2, "#{x}: #{inspect({red, blue, alpha})}"
    end
  end

  test "one stop colors only the cone, equal circles and points color nothing, and wrong circles raise" do
    count = fn shape, stops -> for(<<_::24, a <- Vole.picture([{:rect, 0, 0, 80, 80, fill: {:gradient, shape, stops, []}}], {80, 80})>>, a > 127, do: a) |> length() end
    assert count.({:circles, {-100, 40}, 20, {200, 40}, 20}, [{0, "ff0000"}]) == 80 * 40
    assert count.({:circles, {40, 40}, 20, {40, 40}, 20}, @stops) == 0
    assert count.({:circles, {10, 40}, 0, {70, 40}, 0}, @stops) == 0
    assert count.({:circles, {40, 40}, 1.0e-9, {40, 40}, 0}, @stops) == 0
    # A number that is a bit off from touching gives no other picture.
    assert abs(count.({:circles, {20, 20}, 0, {40, 40}, 28.28427}, @stops) - count.({:circles, {20, 20}, 0, {40, 40}, 28.2843}, @stops)) < 3
    assert_raise ArgumentError, ~r/radius of a gradient is not under 0/, fn -> Paints.new({:gradient, {:circles, {0, 0}, 1, {5, 5}, -1}, @stops, []}) end
    assert_raise ArgumentError, ~r/:circles/, fn -> Paints.new({:gradient, {:circles, {0, 0}, 1, {5, 5}}, @stops, []}) end
  end

  defp item({p, r, q, r2}, opts \\ []), do: [{:rect, 0, 0, 80, 80, fill: {:gradient, {:circles, p, r, q, r2}, @stops, opts}}]
  test "a PDF has all of them, also with repeats" do
    for {name, shape} <- @shapes, extend <- [:pad, :repeat, :mirror], not (extend != :pad and name in [:touch, :touch_smaller]) do
      bytes = Vole.pdf([{item(shape, extend: extend), {80, 80}}])
      [_, all] = Regex.run(~r"/ShadingType 3 /ColorSpace /DeviceRGB /Coords \[([^\]]*)\]", bytes)
      [_, _, r, _, _, r2] = for(n <- String.split(all), do: n |> Float.parse() |> elem(0))
      assert r >= 0 and r2 >= 0
    end
    for name <- [:touch, :touch_smaller], extend <- [:repeat, :mirror],
      do: assert_raise(ArgumentError, ~r/its two circles touch, so its repeats have no end there/, fn -> Vole.pdf([{item(@shapes[name], extend: extend), {80, 80}}]) end)
  end

  test "an SVG has those with one circle inside of the other, and says why it has no others" do
    assert Vole.svg(item(@shapes[:inside], extend: :repeat), {80, 80}) =~ ~r/<radialGradient[^>]* fx="0" fy="0" fr="\d/
    # The first circle has 5 of the radius 34, so the first color goes up to there.
    svg = Vole.svg(item(@shapes[:inside]), {80, 80})
    assert svg =~ ~s(<stop offset="0.147059" stop-color="#ff0000"/><stop offset="1" stop-color="#0000ff") and not (svg =~ " fr=")
    # The larger one is the end in the file, so the colors stand the other way around.
    assert Vole.svg(item(@shapes[:smaller], extend: :repeat), {80, 80}) =~ ~r/<stop offset="0" stop-color="#0000ff"\/><stop offset="1" stop-color="#ff0000"/
    for name <- [:cone, :touch, :touch_smaller], do: assert_raise(ArgumentError, ~r/one is inside of the other and does not touch it/, fn -> Vole.svg(item(@shapes[name]), {80, 80}) end)
  end
end
