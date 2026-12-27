defmodule Vole.Orbit do
  @moduledoc """
  A camera that a person turns around a model with the mouse, for `camera:` of `Vole.World.show/2`.

      orbit = Vole.Orbit.around(helmet)
      orbit = Vole.Orbit.event(orbit, {:wheel, :up_down, 1.0})
      Vole.World.show([{:model, helmet}, {:sun, {-1, -2, -1}}], camera: orbit)

  It is plain data, so a program can keep it, copy it and change its fields:

  - `to`: the place that it looks at, `{x, y, z}`. `distance`: how far it is from there, in meters
  - `turn`: the way around the up axis in radians, where 0 looks from the front (+z). `tilt`: how far it stands over the ground, from -1.55 to 1.55
  """
  # `size` is the inside of the window, and `drag` the button that is down with the last place of the mouse.
  defstruct to: {0.0, 0.0, 0.0}, distance: 3.0, turn: 0.5, tilt: 0.3, size: {1280, 720}, drag: nil

  @angle 0.8
  # A bit less than a quarter of a turn, so the camera never goes over the pole.
  @pole 1.55

  @doc """
  The camera that sees the whole model, from the front and a bit from the right and from above.

      orbit = Vole.Orbit.around(Vole.Model.load!("helmet.glb"))
  """
  def around(%Vole.Model{box: box}), do: fit(box)

  @doc false
  def fit({{a, b, c}, {d, e, f}}) do
    {x, y, z} = {d - a, e - b, f - c}
    size = :math.sqrt(x * x + y * y + z * z)
    %__MODULE__{to: {(a + d) / 2, (b + e) / 2, (c + f) / 2}, distance: if(size > 1.0e-20, do: 0.525 * size / :math.sin(@angle / 2), else: 3.0)}
  end

  @doc """
  The camera after an event of the window, see `Vole.Event`.

      {:vole, event} -> loop.(loop, Orbit.event(orbit, event))

  A drag with the left button turns it, and one with the right button moves it. The wheel goes nearer, away from the hand. All other events change nothing.
  """
  def event(%__MODULE__{} = o, {:mouse, :down, button, x, y}) when button in [:left, :right], do: if(place?(x, y), do: %{o | drag: {button, x, y}}, else: o)
  def event(%__MODULE__{drag: {button, _, _}} = o, {:mouse, :up, button, _, _}), do: %{o | drag: nil}
  def event(%__MODULE__{} = o, {:mouse, :free}), do: %{o | drag: nil}
  def event(%__MODULE__{drag: {button, from, down}} = o, {:mouse, :move, x, y}) do
    if place?(x, y), do: drag(%{o | drag: {button, x, y}}, button, x - from, y - down), else: o
  end
  def event(%__MODULE__{} = o, {:wheel, :up_down, n}) when is_number(n) and abs(n) <= 1000, do: away(o, o.distance * :math.exp(-0.15 * n))
  def event(%__MODULE__{} = o, {:size, w, h}) when w > 0 and h > 0, do: if(place?(w, h), do: %{o | size: {w, h}}, else: o)
  def event(%__MODULE__{} = o, _), do: o

  defp place?(x, y), do: is_number(x) and is_number(y) and abs(x) <= 1.0e6 and abs(y) <= 1.0e6

  # The shorter side of the window is half a turn. The model follows the mouse, so the camera goes the other way.
  defp drag(%{size: {w, h}} = o, :left, x, y) do
    step = :math.pi() / min(w, h)
    %{o | turn: o.turn - x * step, tilt: min(max(o.tilt + y * step, -@pole), @pole)}
  end
  # The place under the mouse goes with it.
  defp drag(%{size: {w, h}, to: {a, b, c}} = o, :right, x, y) do
    step = 2 * o.distance * :math.tan(@angle / 2) / min(w, h)
    {right, up} = {-x * step, y * step}
    {st, ct, su, cu} = {:math.sin(o.turn), :math.cos(o.turn), :math.sin(o.tilt), :math.cos(o.tilt)}
    {a, b, c} = to = {a + right * ct - up * su * st, b + up * cu, c - right * st - up * su * ct}
    if Enum.all?([a, b, c], &(abs(&1) <= 1.0e29)), do: %{o | to: to}, else: o
  end
  defp away(o, distance), do: if(distance > 1.0e-20 and distance < 1.0e29, do: %{o | distance: distance}, else: o)

  @doc false
  # The map for `camera:`. The near distance goes with the size, because 0.01 would cut into a model of 1 mm.
  def camera(%__MODULE__{to: {a, b, c} = to, distance: far, turn: turn, tilt: tilt}) do
    flat = far * :math.cos(tilt)
    %{from: {a + flat * :math.sin(turn), b + far * :math.sin(tilt), c + flat * :math.cos(turn)}, to: to, angle: @angle, near: far / 1000}
  end
end
