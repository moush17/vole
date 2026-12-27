defmodule Vole.World do
  @moduledoc """
  Models in 3D with real light. A world is a list, as a picture of `Vole.show/2` is, and the program gives the whole list again when something changed.

      alias Vole.{Model, Orbit, World}
      helmet = Model.load!("helmet.glb")
      World.show([{:model, helmet}, {:sun, {-1, -2, -1}}], camera: Orbit.around(helmet))

  `Vole.show/2` lies on top of the world. A length is in meters, y is up, and an angle is in radians.

  ## Things

  - `{:model, model}` or `{:model, model, options}`: a model of `Vole.Model`. A part that is far away is behind the near ones, in each order of the list
    - `at: {x, y, z}`, `scale: 2`
    - `turn: 0.3` turns it around the up axis, and `turn: {{x, y, z}, 0.3}` around another one
    - `matrix:` 16 numbers in a tuple, column after column as in glTF, so the place is in the numbers 13 to 15. The other options come after it
  - `{:sun, direction}` or `{:sun, direction, options}`: the light goes along `direction`, so `{0, -1, 0}` comes from above. A world has one sun, or none
    - `light: 1.0`: with it, a white sheet that faces the sun is white. `color: "ffffff"`

  A soft light from the sky is always there, so no side is black. A surface has its color, metal, roughness and glow from the file, as numbers and as textures. A normal texture bends the light on it.

  Glass and other clear parts are drawn after all others, from far to near by the middle of their box. So two that go through each other can be in the wrong order.
  A clear part with two sides shows its back sides first, and a part that needs no light (`KHR_materials_unlit`) has the color of the file with each `tone:`.

  ## The camera

  `camera:` is a `Vole.Orbit`, or a map such as `%{from: {0, 1, 5}, to: {0, 1, 0}, angle: 0.8}`. Without it, the whole world is in view.

  - `angle:` is what the shorter side of the window sees (0.8). What is nearer than `near:` (0.01) is cut off, and nothing is too far away
  - `flat: 10` in place of `angle:` has no perspective. The shorter side of the window is 10 meters then
  """
  alias Vole.{Card, Drawing, Model, Options, Orbit, Paints, Shader}
  alias Vole.World.Shaders

  @opts [:camera, samples: 4, back: "000000", tone: :neutral]
  # The light of the sky from above and from below.
  @high {0.20, 0.22, 0.25}
  @low {0.10, 0.09, 0.08}
  @none 0xFFFFFFFF
  # `live:` has room for 1 MB (`Vole.Card.Passes.live/3`), and a part takes 48 bytes of it.
  @most div(1_048_520 - 128, 48)

  @doc """
  Shows a world in a window, behind the picture of `Vole.show/2`.

      World.show([{:model, helmet, at: {0, 1, 0}, turn: 0.5}, {:sun, {-1, -2, -1}}], camera: orbit, back: "202428")

  The answer is `:ok`, or `{:error, :new_card}` when the card was lost in this call: then call it again. The world stays until this process shows another one or ends, and `Vole.scene(nil)` takes it away. A new size of the window needs no call.
  A new camera, place or sun costs almost nothing. Other models make a new scene, and so does a new order of clear parts.

  - `camera:` see above. `window: :main`. `back: "000000"` is the color behind all. `samples: 4` makes smooth edges, and 1 does not
  - `tone: :neutral` keeps bright light from being cut, so a white sheet in the sun is about 240 of 255. `:none` leaves the colors as they are
  """
  def show(things, opts \\ []) do
    o = Options.check!(opts, [{:window, :main} | @opts])
    name = o[:window]
    old = Process.get({__MODULE__, name})
    world = if(old && old.things == things, do: old.world, else: world!(things))
    {order, live} = live!(world, o)
    key = {world.models, order, o[:samples], o[:back]}
    if old && old.input && old.key == key && Card.input(name) == old.input do
      Process.put({__MODULE__, name}, %{old | things: things, world: world})
      Card.put_live(old.input, live)
    else
      answer = Vole.scene(passes!(world, order, o), live: live, window: name)
      # After `{:error, :new_card}` the scene from before is there again, with memory of another size. So the next call makes a new one.
      if answer == :ok, do: Process.put({__MODULE__, name}, %{things: things, world: world, key: key, input: Card.input(name)}), else: Process.delete({__MODULE__, name})
      answer
    end
  end

  @doc """
  The world as `{passes, live}`, for a program that adds passes of its own.

      {passes, live} = World.passes([{:model, helmet}, {:sun, {-1, -2, -1}}], camera: orbit)
      :ok = Vole.scene(passes ++ mine, live: live)

  It takes the options of `show/2` without `window:`. The pass draws to `:screen`. With the same models, the `live` of a later call goes to `Vole.Card.live/2`.
  The order of clear parts is in the passes, so with more than one of them a camera on another side needs its own passes.
  """
  def passes(things, opts \\ []) do
    o = Options.check!(opts, @opts)
    world = world!(things)
    {order, live} = live!(world, o)
    {passes!(world, order, o), live}
  end

  # ---- The things

  # `models` is what the passes come from: each model, and if its thing turns left into right. `rows` are the bytes of all parts, `places` the matrix of each thing for `box/1`, and `clear` the number and the middle of each clear part.
  defp world!(things) do
    things = things |> Options.proper!("a world is a list of things such as {:model, model}") |> Enum.map(&thing!/1)
    suns = for {:sun, toward, light} <- things, do: {toward, light}
    match?([_, _ | _], suns) && bad("a world has one sun, and here are #{length(suns)}")
    models = for {:model, model, m} <- things, do: {model, m}
    count = models |> Enum.map(fn {model, _} -> length(model.parts) end) |> Enum.sum()
    count <= @most || bad("a world has room for #{@most} parts of models, and here are #{count}")
    # As in `Vole.Card.Passes`: more would take seconds, and then the system takes the card away from all programs.
    corners = for({model, _} <- models, part <- model.parts, do: part.count) |> Enum.sum()
    corners <= Vole.Gltf.corners() || bad("a world has at most #{Vole.Gltf.corners()} corners of triangles, and here are #{corners}")
    %{models: for({model, m} <- models, do: {model, mirrored?(m)}), places: models, clear: clear(models), sun: List.first(suns, {{0.0, 1.0, 0.0}, {0.0, 0.0, 0.0}}),
      rows: for({model, m} <- models, part <- model.parts, into: <<>>, do: m |> times(part.matrix) |> row())}
  end

  # Two glass balls, one in the other, have the same middle up to the last digit. Their order must not change with each camera, so the places have steps.
  defp clear(models) do
    all = for {model, m} <- models, part <- model.parts, do: {part, m}
    all = for {{%{material: %{alpha: :blend}, box: {least, most}}, m}, i} <- Enum.with_index(all), do: {i, times(m, times(0.5, plus(least, most)))}
    step = 1.0e-5 * Enum.reduce(all, 1.0e-20, fn {_, {x, y, z}}, k -> Enum.max([k, abs(x), abs(y), abs(z)]) end)
    for {i, {x, y, z}} <- all, do: {i, {round(x / step) * step, round(y / step) * step, round(z / step) * step}}
  end

  defp thing!({:model, model}), do: thing!({:model, model, []})
  defp thing!({:model, %Model{} = model, opts}) do
    o = Options.check!(opts, at: {0, 0, 0}, turn: 0, scale: 1, matrix: nil)
    {x, y, z} = point!(o[:at], "at:")
    s = number!(o[:scale], "scale:")
    {a, b, c, d, e, f, g, h, i} = turn!(o[:turn])
    m = {a * s, b * s, c * s, x, d * s, e * s, f * s, y, g * s, h * s, i * s, z}
    {:model, model, if(o[:matrix] == nil, do: m, else: times(m, matrix!(o[:matrix])))}
  end
  defp thing!({:model, other, _}), do: bad("a model is one of Vole.Model.load/2, and not #{inspect(other, limit: 5, printable_limit: 40)}")
  defp thing!({:sun, direction}), do: thing!({:sun, direction, []})
  defp thing!({:sun, direction, opts}) do
    o = Options.check!(opts, light: 1.0, color: "ffffff")
    {x, y, z} = one!(point!(direction, "the direction of a sun"), "the direction of a sun has a length, and {0, 0, 0} has none")
    light = o[:light]
    is_number(light) and light >= 0 and light <= 1.0e6 || bad("light: of a sun is a number from 0 to 1,000,000, and not #{inspect(light, limit: 5)}")
    {r, g, b, _} = Drawing.color(o[:color])
    # A white sheet sends back light / pi.
    {:sun, {-x, -y, -z}, times(light * :math.pi(), {Paints.light(r), Paints.light(g), Paints.light(b)})}
  end
  defp thing!(other), do: bad("a world has {:model, model}, {:model, model, options}, {:sun, direction} and {:sun, direction, options} now, and not #{inspect(other, limit: 5, printable_limit: 40)}")

  defp turn!({axis, angle}) do
    {x, y, z} = one!(point!(axis, "the axis of turn:"), "the axis of turn: has a length, and {0, 0, 0} has none")
    angle = number!(angle, "the angle of turn:")
    {s, c} = {:math.sin(angle), :math.cos(angle)}
    k = 1 - c
    {x * x * k + c, x * y * k - z * s, x * z * k + y * s, x * y * k + z * s, y * y * k + c, y * z * k - x * s, x * z * k - y * s, y * z * k + x * s, z * z * k + c}
  end
  defp turn!(angle), do: turn!({{0, 1, 0}, angle})

  defp matrix!({a, d, g, k, b, e, h, l, c, f, i, m, x, y, z, w} = all) do
    Enum.each(Tuple.to_list(all), &number!(&1, "each number of matrix:"))
    {k, l, m, w} == {0, 0, 0, 1} ||
      bad("matrix: goes column after column, so the numbers 4, 8, 12 and 16 are 0, 0, 0 and 1, and not #{inspect({k, l, m, w})}. In a matrix with row after row they are 13 to 16")
    {a, b, c, x, d, e, f, y, g, h, i, z}
  end
  defp matrix!(other), do: bad("matrix: is a tuple with 16 numbers, and not #{inspect(other, limit: 5, printable_limit: 40)}")

  # ---- The passes and the bytes

  # `order` has the numbers of the clear parts, from far to near.
  defp passes!(%{models: models}, order, o) do
    parts = for {model, mirrored} <- models, part <- model.parts, do: {model.buffer, part, part.mirrored != mirrored}
    {clear, others} = parts |> Enum.with_index() |> Enum.split_with(fn {{_, part, _}, _} -> part.material.alpha == :blend end)
    clear = Map.new(clear, fn {one, i} -> {i, one} end)
    draws = Enum.flat_map(others, fn {one, i} -> draws(one, i) end) ++ Enum.flat_map(order, &draws(clear[&1], &1))
    [{:render, draws, depth: true, clear_depth: 0.0, samples: o[:samples], clear: Drawing.color(o[:back]), name: "world"}]
  end

  defp draws({buffer, part, mirrored}, i) do
    material = part.material
    push = %Shaders.Push{floats: buffer, words: buffer, head: :live, rows: :live, size: :size, part: i, places: part.places, normals: part.normals || @none, colors: part.colors || @none,
      uv0: part.uv0 || @none, uv1: part.uv1 || @none, tangents: part.tangents || @none, moves: part.moves || @none, bend: material.normal_scale, shade: material.occlusion_strength,
      color_map: texture(material, :color), metal_map: texture(material, :metallic_roughness), normal_map: texture(material, :normal), shade_map: texture(material, :occlusion), glow_map: texture(material, :emissive),
      mirrored: bit(mirrored), sides: bit(material.double_sided), color: material.color, metallic: material.metallic, emissive: material.emissive, roughness: material.roughness,
      unlit: bit(material.unlit), cutoff: if(material.alpha == :mask, do: material.cutoff, else: 0.0)}
    draw = fn fragment, push, more -> {:draw, Shaders.corner(), fragment, [indices: buffer, first: part.first, count: part.count, push: push] ++ more} end
    # `cull: :back` leaves out what goes clockwise, and that is the front of a mirrored part. A shader with `discard()` is slower, so only the parts that need it have it.
    cull = if(mirrored or material.double_sided, do: :none, else: :back)
    case material do
      %{alpha: :blend, double_sided: true} -> for sides <- [2, 0], do: draw.(Shaders.paint_clear(), %{push | sides: sides}, blend: :alpha, depth: {:greater, :read}, cull: if(sides == 0 and not mirrored, do: :back, else: :none))
      %{alpha: :blend} -> [draw.(Shaders.paint_clear(), push, blend: :alpha, depth: {:greater, :read}, cull: cull)]
      %{alpha: alpha} -> [draw.(if(cull == :back and alpha == :opaque, do: Shaders.paint(), else: Shaders.paint_sides()), push, depth: :greater, cull: cull)]
    end
  end
  # With `set: @none` the shader reads no image.
  defp texture(material, kind) do
    case material.textures do
      %{^kind => t} -> %Shaders.Texture{image: t.image, sampler: t.sampler, set: t.set}
      _ -> %Shaders.Texture{image: 0, sampler: 0, set: @none}
    end
  end
  defp bit(yes), do: if(yes, do: 1, else: 0)

  # `{order, live}`. The middle that is the least far along `back` is the farthest one, and those with the same distance stay as in the list.
  defp live!(world, o) do
    o[:tone] in [:neutral, :none] || bad("tone: is :neutral or :none, and not #{inspect(o[:tone], limit: 5)}")
    {toward, sun} = world.sun
    camera = camera!(o[:camera], world)
    order = world.clear |> Enum.sort_by(fn {_, middle} -> dot(camera.back, middle) end) |> Enum.map(&elem(&1, 0))
    head = Map.merge(camera, %{neutral: bit(o[:tone] == :neutral), toward: toward, sun: sun, high: @high, low: @low, spare: {0.0, 0.0}})
    {order, Shader.pack(struct!(Shaders.Head, head)) <> world.rows}
  end

  defp camera!(nil, world), do: world |> box() |> Orbit.fit() |> camera!(world)
  defp camera!(%Orbit{} = orbit, world), do: orbit |> Orbit.camera() |> camera!(world)
  defp camera!(%{from: from, to: to} = camera, world) when not is_struct(camera) do
    keys = Map.keys(camera) -- [:from, :to, :angle, :flat, :near]
    keys == [] || bad("camera: has no #{inspect(hd(keys), limit: 5)}. It has from:, to:, angle:, near: and flat:")
    {eye, to} = {point!(from, "from: of camera:"), point!(to, "to: of camera:")}
    back = one!(minus(eye, to), "from: and to: of camera: are two places, and these are one")
    # A camera that looks along the up axis has -z at the top.
    right = case cross({0.0, 1.0, 0.0}, back) do {x, _, z} when x * x + z * z < 1.0e-12 -> {1.0, 0.0, 0.0}; side -> one!(side, "") end
    Map.merge(%{right: right, up: cross(back, right), back: back, eye: eye}, lens!(camera, eye, back, world))
  end
  defp camera!(other, _), do: bad("camera: is a Vole.Orbit or a map such as %{from: {0, 1, 5}, to: {0, 1, 0}, angle: 0.8}, and not #{inspect(other, limit: 5, printable_limit: 40)}")

  # The nearest depth is 1.0. With perspective it is `near` through the distance, so it is 0.0 endlessly far away. Without, it goes over the box of the world.
  # A move of the eye along the view changes nothing there, so it goes to the middle of the box, and the numbers stay small.
  defp lens!(%{flat: flat} = camera, eye, back, world) do
    is_map_key(camera, :angle) and bad("camera: has angle: or flat:, and not both")
    is_map_key(camera, :near) and bad("camera: with flat: sees the whole world and has no near:")
    {{a, b, c}, {d, e, f}} = box(world)
    {middle, {x, y, z}} = {{(a + d) / 2, (b + e) / 2, (c + f) / 2}, back}
    half = 0.51 * (abs(x) * (d - a) + abs(y) * (e - b) + abs(z) * (f - c)) + 1.0e-5 * Enum.max([abs(a), abs(b), abs(c), abs(d), abs(e), abs(f), 1.0e-20])
    %{eye: plus(eye, times(dot(back, minus(middle, eye)), back)), scale: 2 / over!(flat, "flat:"), lens: {0.5 / half, 0.5, 0.0, 1.0}}
  end
  defp lens!(camera, _, _, _) do
    angle = Map.get(camera, :angle, 0.8)
    is_number(angle) and angle >= 0.001 and angle <= 3.1 || bad("angle: of camera: is a number from 0.001 to 3.1, and not #{inspect(angle, limit: 5)}")
    %{scale: 1 / :math.tan(angle / 2), lens: {0.0, over!(Map.get(camera, :near, 0.01), "near:"), -1.0, 0.0}}
  end
  defp over!(n, what), do: if(is_number(n) and n >= 1.0e-25 and n <= 1.0e25, do: n * 1.0, else: bad("#{what} of camera: is a number over 0, and not #{inspect(n, limit: 5)}"))

  # The box around the turned box of each model.
  defp box(%{places: []}), do: {{-1.0, -1.0, -1.0}, {1.0, 1.0, 1.0}}
  defp box(%{places: places}) do
    boxes = for {%{box: {{x0, y0, z0}, {x1, y1, z1}}}, {a, b, c, x, d, e, f, y, g, h, i, z}} <- places do
      {{mx, my, mz}, {hx, hy, hz}} = {{(x0 + x1) / 2, (y0 + y1) / 2, (z0 + z1) / 2}, {(x1 - x0) / 2, (y1 - y0) / 2, (z1 - z0) / 2}}
      middle = {a * mx + b * my + c * mz + x, d * mx + e * my + f * mz + y, g * mx + h * my + i * mz + z}
      half = {abs(a) * hx + abs(b) * hy + abs(c) * hz, abs(d) * hx + abs(e) * hy + abs(f) * hz, abs(g) * hx + abs(h) * hy + abs(i) * hz}
      {minus(middle, half), plus(middle, half)}
    end
    {least, most} = Enum.reduce(boxes, fn {l, m}, {least, most} -> {each(l, least, &min/2), each(m, most, &max/2)} end)
    Enum.all?(Tuple.to_list(least) ++ Tuple.to_list(most), &(abs(&1) <= 1.0e30)) || bad("a model of this world is more than 1.0e30 meters away")
    {least, most}
  end

  # ---- Numbers

  # A matrix has 3 rows of 4, as in a part of a model.
  defp times({a, b, c, x, d, e, f, y, g, h, i, z}, {j, k, l, u, m, n, o, v, p, q, r, w}), do: {
    a * j + b * m + c * p, a * k + b * n + c * q, a * l + b * o + c * r, a * u + b * v + c * w + x,
    d * j + e * m + f * p, d * k + e * n + f * q, d * l + e * o + f * r, d * u + e * v + f * w + y,
    g * j + h * m + i * p, g * k + h * n + i * q, g * l + h * o + i * r, g * u + h * v + i * w + z}
  defp times({a, b, c, x, d, e, f, y, g, h, i, z}, {u, v, w}), do: {a * u + b * v + c * w + x, d * u + e * v + f * w + y, g * u + h * v + i * w + z}
  defp times(k, {x, y, z}), do: {k * x, k * y, k * z}
  defp mirrored?({a, b, c, _, d, e, f, _, g, h, i, _}), do: a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g) < 0

  # A number of 32 bits ends at 3.4e38, and a larger one becomes endless.
  defp row({a, b, c, x, d, e, f, y, g, h, i, z}) do
    Enum.max([abs(a), abs(b), abs(c), abs(d), abs(e), abs(f), abs(g), abs(h), abs(i), abs(x), abs(y), abs(z)]) <= 1.0e37 || bad("a model of this world is too large or too far away")
    <<a::float-little-32, b::float-little-32, c::float-little-32, x::float-little-32, d::float-little-32, e::float-little-32, f::float-little-32, y::float-little-32,
      g::float-little-32, h::float-little-32, i::float-little-32, z::float-little-32>>
  end

  defp number!(n, what), do: if(is_number(n) and abs(n) <= 1.0e30, do: n * 1.0, else: bad("#{what} is a number, at most 1.0e30, and not #{inspect(n, limit: 5, printable_limit: 40)}"))
  defp point!({x, y, z}, what), do: {number!(x, "x in #{what}"), number!(y, "y in #{what}"), number!(z, "z in #{what}")}
  defp point!(other, what), do: bad("#{what} is {x, y, z}, and not #{inspect(other, limit: 5, printable_limit: 40)}")
  # The same direction with the length 1.
  defp one!({x, y, z}, why) do
    k = Enum.max([abs(x), abs(y), abs(z)])
    k > 1.0e-30 || bad(why)
    {x, y, z} = {x / k, y / k, z / k}
    times(1 / :math.sqrt(x * x + y * y + z * z), {x, y, z})
  end
  defp each({a, b, c}, {d, e, f}, fun), do: {fun.(a, d), fun.(b, e), fun.(c, f)}
  defp plus(a, b), do: each(a, b, &+/2)
  defp minus(a, b), do: each(a, b, &-/2)
  defp dot({a, b, c}, {d, e, f}), do: a * d + b * e + c * f
  defp cross({a, b, c}, {d, e, f}), do: {b * f - c * e, c * d - a * f, a * e - b * d}
  defp bad(text), do: raise(ArgumentError, text)
end
