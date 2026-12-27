# This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()

# A camera is plain data, so these tests need no card. The numbers are worked out by hand.
defmodule OrbitTest do
  use ExUnit.Case, async: true
  alias Vole.{Model, Orbit}

  # A box of 2 x 2 x 2 around {1, 0, 0}: its half diagonal is sqrt(3), and the camera sees 0.8 radians.
  @orbit Orbit.around(%Model{box: {{0.0, -1.0, -1.0}, {2.0, 1.0, 1.0}}})

  defp events(orbit, events), do: Enum.reduce(events, orbit, &Orbit.event(&2, &1))
  defp near({a, b, c}, {d, e, f}), do: for({x, y} <- [{a, d}, {b, e}, {c, f}], do: assert_in_delta(x, y, 1.0e-6))

  test "the whole model is in view, also a flat one and one that is a point" do
    assert @orbit.to == {1.0, 0.0, 0.0}
    assert_in_delta @orbit.distance, 1.05 * :math.sqrt(3) / :math.sin(0.4), 1.0e-9
    %{from: {x, y, z}, to: to, near: near} = Orbit.camera(@orbit)
    assert to == {1.0, 0.0, 0.0} and x > 1 and y > 0 and z > 0
    assert_in_delta :math.sqrt((x - 1) ** 2 + y ** 2 + z ** 2), @orbit.distance, 1.0e-9
    assert near < @orbit.distance / 100
    assert Orbit.around(%Model{box: {{1.0, 1.0, 1.0}, {1.0, 1.0, 1.0}}}).distance == 3.0
  end

  test "the left button turns, never over the pole" do
    orbit = %{@orbit | turn: 0.0, tilt: 0.0}
    # 640 pixels are the shorter side, and half a turn. The model follows the mouse to the right, so the camera goes to the left.
    drag = [{:size, 1000, 640}, {:mouse, :move, 5, 5}, {:mouse, :down, :left, 100, 100}, {:mouse, :move, 200, 100}, {:mouse, :move, 420, 100}]
    turned = events(orbit, drag)
    assert_in_delta turned.turn, -:math.pi() / 2, 1.0e-9
    assert turned.tilt == 0.0
    near(Orbit.camera(turned).from, {1.0 - orbit.distance, 0.0, 0.0})
    # Down: the camera goes up, and it stops short of the pole.
    assert_in_delta events(orbit, [{:size, 1000, 640}, {:mouse, :down, :left, 0, 0}, {:mouse, :move, 0, 64}]).tilt, :math.pi() / 10, 1.0e-9
    assert events(turned, [{:mouse, :move, 420, 9000}]).tilt == 1.55
    assert events(turned, [{:mouse, :move, 420, -9000}]).tilt == -1.55
    # After the button is up, or when the system takes the mouse, a move does nothing.
    for last <- [{:mouse, :up, :left, 420, 100}, {:mouse, :free}] do
      ended = Orbit.event(turned, last)
      assert Orbit.event(ended, {:mouse, :move, 0, 0}) == ended
    end
    assert Orbit.event(turned, {:mouse, :up, :right, 420, 100}) == turned
  end

  test "the wheel goes nearer, and the right button moves" do
    assert Orbit.event(@orbit, {:wheel, :up_down, 1.0}).distance < @orbit.distance
    assert_in_delta events(@orbit, [{:wheel, :up_down, 1.5}, {:wheel, :up_down, -1.5}]).distance, @orbit.distance, 1.0e-9
    # The place under the mouse goes with it: half of the window is half of what the camera sees at the model.
    moved = events(%{@orbit | turn: 0.0, tilt: 0.0}, [{:size, 800, 600}, {:mouse, :down, :right, 0, 0}, {:mouse, :move, 300, 300}])
    half = @orbit.distance * :math.tan(0.4)
    near(moved.to, {1.0 - half, half, 0.0})
    # From the right side, the right of the window is -z.
    near(events(%{@orbit | turn: :math.pi() / 2, tilt: 0.0}, [{:size, 800, 600}, {:mouse, :down, :right, 0, 0}, {:mouse, :move, 300, 0}]).to, {1.0, 0.0, half})
  end

  test "each other event, and one with wrong numbers, changes nothing" do
    held = Orbit.event(@orbit, {:mouse, :down, :left, 1, 1})
    for o <- [@orbit, held], e <- [{:mouse, :down, :middle, 1, 1}, {:mouse, :move, nil, 1}, {:mouse, :move, 1, 1.0e300}, {:mouse, :down, :left, "a", 1}, {:wheel, :left_right, 1.0}, {:wheel, :up_down, nil}, {:wheel, :up_down, 1.0e300},
                                  {:size, 0, 0}, {:size, 5, nil}, {:size, -1, 5}, {:key, :down, "A"}, {:focus, false}, :close, nil, []] do
      assert Orbit.event(o, e) == o
    end
    # Thousands of steps of the wheel end somewhere, with a number that the card can take.
    assert events(@orbit, List.duplicate({:wheel, :up_down, 900}, 50)).distance > 1.0e-21
    assert events(@orbit, List.duplicate({:wheel, :up_down, -900}, 50)).distance < 1.0e30
  end
end
