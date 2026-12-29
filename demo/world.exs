# An island in 3D: mix run demo/world.exs
#
# Hills, water, a forest of thousands of trees, a lighthouse and four boats. The program makes all of it at its start with `Vole.Model.new/1`, from formulas, so there is no file and each start gives the same island.
#   left button, wheel   turn the camera, and go nearer
#   left and right       move the sun through the day and into the night
#   Escape               ends

defmodule Island do
  alias Vole.{Model, Orbit, World}
  # The land is a square with this many meters on each side, with a corner at each meter. The sea is at the height 0.
  @side 240
  @lighthouse {62, 50}
  defstruct [:things, :boat, hour: 9.5, camera: %Orbit{to: {0, 3, 0}, distance: 188, turn: 0.45, tilt: 0.24}]

  def main(opts \\ []) do
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Island.Supervisor)
    {:ok, _} = Vole.open([supervisor: Island.Supervisor, title: "Island", size: {1280, 720}] ++ opts)
    island = new()
    Vole.show(keys())
    Vole.beat()
    loop(island)
  end

  defp loop(island) do
    receive do
      {:vole, {:beat, now, _}} ->
        show(island, now / 1_000_000)
        Vole.beat()
        loop(island)
      {:vole, :lost} -> :ok
      {:vole, event} -> if island = event(island, event), do: loop(island), else: Vole.close()
    end
  end

  def keys, do: [{:text, 28, 44, 17, "ffffff", "Left and right move the sun. Drag to turn, wheel to go nearer, Escape to end.", []}]

  @doc "The island after an event of the window, or nil at the end."
  def event(_, :close), do: nil
  def event(_, {:key, :down, :escape}), do: nil
  def event(island, {:key, how, :left}) when how != :up, do: %{island | hour: max(island.hour - 0.25, 5)}
  def event(island, {:key, how, :right}) when how != :up, do: %{island | hour: min(island.hour + 0.25, 21)}
  # The camera stays over the water.
  def event(island, event), do: with(camera <- Orbit.event(island.camera, event), do: %{island | camera: %{camera | tilt: max(camera.tilt, 0.04)}})

  @doc "All that stands still. The lists of places stay the same in each picture, so they go to the card once."
  def new do
    {pines, others} = Enum.split_with(forest(), fn {x, y, z, _, _} -> y + 9 * noise(x / 14, z / 14) > 10 end)
    {x, z} = @lighthouse
    things = [{:model, land()}, {:many, pine(), pines}, {:many, leafy(), others}, {:model, lighthouse(), at: {x, height(x, z) - 0.5, z}}, {:model, water()}]
    %__MODULE__{things: things, boat: boat()}
  end

  @doc "Shows the island at `time` in seconds, which moves the boats."
  def show(island, time) do
    boats = for {far, speed, start} <- [{116, 0.05, 0.3}, {128, -0.035, 2.05}, {141, 0.03, 4.7}, {155, -0.04, 3.0}] do
      angle = start + speed * time
      # The bow looks along the circle, and the waves lift the boat a bit.
      {:model, island.boat, at: {far * :math.sin(angle), 0.15 * :math.sin(time + far), far * :math.cos(angle)}, turn: angle + if(speed > 0, do: 1.57, else: -1.57), scale: 2.2}
    end
    {lights, back} = light(island.hour)
    World.show(lights ++ island.things ++ boats, camera: island.camera, back: back)
  end

  # The sun goes from east to west. When it is low, its light is orange and the sky is pink. Without it the sky is a dark blue, and the lamp in the lighthouse shines on the land.
  defp light(hour) do
    angle = (hour - 6) / 12 * :math.pi()
    high = :math.sin(angle)
    day = smooth(high / 0.7)
    color = mix({1.0, 0.62, 0.36}, {1.0, 0.95, 0.86}, day)
    {sun, up, {x, z}} = {smooth(4 * high), smooth(0.5 + 2 * high), @lighthouse}
    {:srgb, r, g, b, 1} = mix({0.93, 0.70, 0.62}, {0.62, 0.80, 0.92}, day)
    {[{:sun, {-:math.cos(angle), -high - 0.2, -0.55}, light: sun * (0.95 + 0.15 * day), color: color, shadow: [to: 600]},
      {:sky, {mix({0.13, 0.17, 0.30}, {0.48, 0.51, 0.54}, up), mix({0.06, 0.07, 0.12}, {0.35, 0.33, 0.31}, up)}},
      {:lamp, {x, height(x, z) + 12.4, z}, light: 300 * (1 - up), color: "ffd08a", reach: 90}], mix({0.04, 0.06, 0.14}, {r, g, b}, up)}
  end

  # ---- The land

  @doc "How high the land is at a place, in meters."
  def height(x, z) do
    rough = noise(x / 48, z / 48) * 0.55 + noise(x / 21, z / 21) * 0.27 + noise(x / 9, z / 9) * 0.12 + noise(x / 4, z / 4) * 0.06
    # Over 0 there is land. The rough part makes bays and capes.
    coast = 1.15 - (x * x + z * z) / 7000 + 2.4 * (rough - 0.5)
    ridge = 1 - abs(2 * noise(x / 30 + 7, z / 30) - 1)
    peak = :math.exp(-((x + 22) ** 2 + (z + 26) ** 2) / 1500) * (25 + 16 * ridge + 30 * (rough - 0.5))
    {a, b} = @lighthouse
    high = max(7 * coast + peak * smooth(coast), (4 + 6 * rough) * :math.exp(-((x - a) ** 2 + (z - b) ** 2) / 190) - 1.5)
    # Under water it goes down faster.
    if high < 0, do: max(2.5 * high, -9.0), else: high
  end

  # A soft random number from 0 to 1 for each place: between whole numbers it goes from one to the next.
  defp noise(x, z) do
    {i, k} = {floor(x), floor(z)}
    {a, b} = {smooth(x - i), smooth(z - k)}
    dice = fn i, k -> :erlang.phash2({i, k}, 4096) / 4095 end
    (dice.(i, k) * (1 - a) + dice.(i + 1, k) * a) * (1 - b) + (dice.(i, k + 1) * (1 - a) + dice.(i + 1, k + 1) * a) * b
  end

  defp land do
    n = @side + 1
    places = for z <- 0..@side, x <- 0..@side, do: {x - @side / 2, height(x - @side / 2, z - @side / 2), z - @side / 2}
    faces = for z <- 0..(@side - 1), x <- 0..(@side - 1), a = z * n + x, face <- [{a, a + n, a + 1}, {a + 1, a + n, a + n + 1}], do: face
    Model.new([%{places: places, faces: faces, colors: Enum.map(places, &ground/1)}])
  end

  # The color of the ground: from the deep sea over sand, grass and rock to snow, each one softly into the next.
  @ground [{-8, {0.16, 0.48, 0.60}}, {-2, {0.36, 0.74, 0.72}}, {-0.2, {0.86, 0.86, 0.72}}, {1.2, {0.89, 0.80, 0.60}}, {2.4, {0.63, 0.74, 0.40}}, {9, {0.47, 0.66, 0.34}}, {17, {0.50, 0.60, 0.38}}, {21, {0.52, 0.49, 0.46}}, {27, {0.62, 0.60, 0.59}}, {30, {0.96, 0.97, 1.0}}]
  defp ground({x, y, z}), do: between(@ground, y + if(y > 1, do: 4 * (noise(x / 5, z / 5) - 0.5), else: 0))
  defp between([{low, a}, {high, b} | _], y) when y < high, do: mix(a, b, smooth((y - low) / (high - low)))
  defp between([_, next | more], y), do: between([next | more], y)
  defp between([{_, last}], _), do: mix(last, last, 0)

  # One tree in each square of 1.3 meters, not in its middle. It stands only on grass, and in the clear parts of the noise there are none.
  defp forest do
    for i <- -80..80, k <- -80..80, {a, b, c} = {roll(i, k, 1), roll(i, k, 2), roll(i, k, 3)}, {x, z} = {1.3 * (i + a), 1.3 * (k + b)}, y = height(x, z),
      y > 2.8 and y < 17 and noise(x / 17, z / 17 + 40) > 0.35 and far(x, z) > 9, do: {x, y - 0.15, z, 6.3 * c, 0.7 + 0.6 * a}
  end
  defp roll(i, k, n), do: :erlang.phash2({i, k, n}, 1000) / 1000
  defp far(x, z), do: with({a, b} <- @lighthouse, do: :math.sqrt((x - a) ** 2 + (z - b) ** 2))

  # ---- The things. Each one is made of outlines, `{far from the middle, height, color}` from the bottom to the top, that go around the up axis.

  defp pine, do: Model.new([turned([[{0.16, 0, "6b4f3a"}, {0.12, 1, "6b4f3a"}], [{1.15, 0.7, "1f4a35"}, {0, 2.2, "3f7a4c"}], [{0.9, 1.5, "235239"}, {0, 2.9, "4a8755"}], [{0.62, 2.3, "2a5c3e"}, {0, 3.6, "5c9a62"}]], 8)])
  defp leafy, do: Model.new([turned([[{0.17, 0, "7a5c43"}, {0.13, 1.2, "7a5c43"}], [{0, 0.7, "3c6330"}, {0.8, 0.95, "456f35"}, {1.15, 1.6, "5f8f3f"}, {0.85, 2.3, "7fae4e"}, {0, 2.7, "93bf5a"}]], 8)])

  defp lighthouse do
    {red, white, stone} = {"c8453b", "f6f1e7", "9b948a"}
    wall = fn n -> 1.9 - 0.13 * n end
    stripes = for n <- 0..5, color = elem({white, red}, rem(n, 2)), do: [{wall.(n), 1 + 1.8 * n, color}, {wall.(n + 1), 2.8 + 1.8 * n, color}]
    Model.new([turned([[{2.8, -2, stone}, {2.6, 1, stone}], [{2.6, 1, stone}, {0, 1, stone}], [{1.6, 11.8, stone}, {1.6, 12.1, stone}], [{1.6, 12.1, stone}, {0, 12.1, stone}], [{1.2, 13.7, red}, {0, 15, red}] | stripes], 24),
      Map.merge(turned([[{0.8, 12.1, "ffe9a8"}, {0.8, 13.7, "ffe9a8"}]], 16), %{glow: "ffd36b"})])
  end

  defp boat do
    hull = turned([[{0.2, -0.4, "8c3b2e"}, {0.8, 0, "8c3b2e"}, {1, 0.45, "f3ece0"}], [{1, 0.45, "b98d5c"}, {0, 0.45, "b98d5c"}]], 24)
    # The circle gets long, with a point at each end.
    hull = %{hull | places: for({x, y, z} <- hull.places, do: {0.75 * x * abs(x), y, 2 * z})}
    sails = %{places: [{0, 0.9, 0.35}, {0, 0.9, -1.7}, {0.15, 4.4, 0.3}, {0, 0.8, 1.9}, {0.1, 0.9, 0.5}, {0, 3.8, 0.45}], faces: [{0, 1, 2}, {3, 4, 5}], color: "fffaf0", both_sides: true}
    Model.new([hull, turned([[{0.06, 0.4, "7a5c43"}, {0.04, 4.6, "7a5c43"}]], 6), sails])
  end

  # One flat sheet. Over the deep sea it is not clear, and far away it goes over into the sky.
  defp water, do: Model.new([Map.merge(turned([[{2600, 0, "8cc4d800"}, {900, 0, "74b6cc80"}, {300, 0, "4fa0bbff"}, {118, 0, "429bb4ff"}, {90, 0, "58b3bd70"}, {0, 0, "58b3bd70"}]], 64), %{roughness: 0.55})])

  # Turns outlines around the up axis with `sides` steps. Each outline has corners of its own, so the light has an edge between two of them and is soft within one.
  defp turned(outlines, sides) do
    {places, colors, faces, _} = Enum.reduce(outlines, {[], [], [], 0}, fn outline, {places, colors, faces, first} ->
      corners = for {far, y, color} <- outline, i <- 0..(sides - 1), angle = 2 * :math.pi() * i / sides, do: {{far * :math.sin(angle), y, far * :math.cos(angle)}, color}
      rings = for ring <- 0..(length(outline) - 2), i <- 0..(sides - 1), a = first + ring * sides + i, b = first + ring * sides + rem(i + 1, sides), face <- [{a, b, b + sides}, {a, b + sides, a + sides}], do: face
      {places ++ Enum.map(corners, &elem(&1, 0)), colors ++ Enum.map(corners, &elem(&1, 1)), faces ++ rings, first + length(corners)}
    end)
    %{places: places, colors: colors, faces: faces}
  end

  defp smooth(v), do: with(v <- min(max(v, 0), 1), do: v * v * (3 - 2 * v))
  defp mix({a, b, c}, {d, e, f}, part), do: {:srgb, a + (d - a) * part, b + (e - b) * part, c + (f - c) * part, 1}
end

# With the word "load" the file only gives its module, for a test.
if "load" not in System.argv(), do: Island.main()
