defmodule Vole.Filters do
  @moduledoc false
  # The filters of a group: `filter:` in `Vole.Items`.
  #
  # `passes/3` checks them and makes a list of passes. `Vole.Layers` gives each pass its area and its images, and `Vole.Paint` draws it. A pass reads the image of the one before it, and the last one stands for the image of the group.
  #
  # A blur is two passes along two directions. Each one reads up to 3 deviations away, and one read is two pixels. The two directions come from the matrix of the group in this moment, so a blur turns, grows and shears with its group.
  # A shadow is the same two passes, and the second one also moves it, colors it and puts the group over it.
  # For `behind:` of a group, the first pass reads what is below the group, and the second one puts the group over the result. The group is drawn before that, so nothing of what is below has to be copied.
  # A shader of the program is one pass, see `Vole.Filter`. Nobody knows how far it reads, so it gets all of the group that stands in the picture, and it draws all that shows.
  use Vole.Shader
  alias Vole.{ItemShaders, Path, Shader}
  alias Vole.Card.Passes
  alias Vole.ItemShaders.Push

  # One pass. `rect` is the left, top, width and height of what it draws, and `from` and `also` are the left, top, right and bottom of what stands in its images.
  # A point of `rect` plus `shift` is the same point in the images. `a` to `d` are the rows for red, green, blue and alpha, and `e` has what to add. A shadow has its color in `a` and its way in `b`.
  # `how` has 1 for the second direction, 2 for a shadow and 4 for `behind:`. There `b` are the sides from which on nothing is. It is as large as two of `Vole.ItemShaders.Quad`.
  defgpustruct Filter, rect: vec4, from: vec4, also: vec4, a: vec4, b: vec4, c: vec4, d: vec4, e: vec4, shift: vec2, image: texture2d, also_image: texture2d, place: u32, how: u32, spread: f32, spare: f32
  defgpustruct FilterPush, all: Push, filters: address(Filter, align: 16)
  defgpustruct Covered, position: vec4, way: flat(vec2), shift: flat(vec2)

  @corners [{0.0, 0.0}, {0.0, 1.0}, {1.0, 0.0}, {1.0, 0.0}, {0.0, 1.0}, {1.0, 1.0}]
  # This many pixels more than the numbers say, for the mix of two pixels at each end.
  @more 2
  # Nobody knows how many pixels a shader of the program reads for one, so this is a guess.
  @own 32

  # ---- In Elixir

  @doc """
  The passes of these filters for a group with this matrix, in a motion with this turn. A wrong filter raises.
  Each one has the way of `Vole.Paint` that draws it, its numbers for the card, how many pixels it `reads` for one, how far it goes in x and y (`reach`), if it reads the image `also` that the pass before it read, and if it can `fill` a clear pixel.
  A shader of the program has the key of its pipeline as its way. It reads the `whole` group, has its `values`, and `draw` is the pass for `Vole.Card.Desk.pipelines/3`.
  """
  def passes(filters, m, turn) when is_list(filters), do: filters |> Vole.Options.proper!("filter: is a list such as [blur: 4]") |> Enum.flat_map(&one(&1, m, turn))
  def passes(other, _, _), do: raise(ArgumentError, "filter: is a list such as [blur: 4], and not #{inspect(other, limit: 5)}")

  @doc "The two passes for `behind:` of a group with this matrix, or none. `Vole.Layers` gives them the `numbers`."
  def behind(nil, _, _), do: []
  def behind({:blur, _} = blur, m, turn), do: with([a, b] <- one(blur, m, turn), do: [%{a | how: 4}, %{b | how: 5, also: true}])
  def behind(other, _, _), do: raise(ArgumentError, "behind: is a blur such as {:blur, 12}, and not #{inspect(other, limit: 5)}")

  @doc "How far all of these passes go together, in x or in y."
  def reach(passes), do: max(Enum.sum_by(passes, &elem(&1.reach, 0)), Enum.sum_by(passes, &elem(&1.reach, 1)))
  @doc "The whole pixels that a pass needs around its area, when its numbers are `f` times larger."
  def around(%{reach: {x, y}}, f), do: {more(x * f), more(y * f)}
  defp more(v), do: if(v > 0, do: ceil(v) + @more, else: 0)

  defp one({:blur, s}, m, turn), do: if(spread(s) == 0, do: [], else: Tuple.to_list(blur(s, m, turn)))
  defp one({:shadow, {x, y}, s, color}, {a, b, c, d} = m, turn) do
    Enum.each([x, y], &Path.number/1)
    spread(s)
    {first, %{reach: {far, high}} = second} = blur(s, m, turn)
    {dx, dy} = {abs(a * x + c * y), abs(b * x + d * y)}
    {dx, dy} = if(turn == 0, do: {dx, dy}, else: with(r <- :math.sqrt(dx * dx + dy * dy), do: {r, r}))
    [first, %{second | how: 3, also: true, reach: {far + dx, high + dy}, numbers: Tuple.to_list(Vole.Drawing.color(color)) ++ [x, y | List.duplicate(0, 14)]}]
  end
  defp one({:colors, all} = filter, _, _) when is_list(all) do
    not List.improper?(all) and length(all) == 20 || wrong(filter)
    Enum.each(all, &Path.number/1)
    rows = Enum.chunk_every(all, 5)
    [%{way: :colors, how: 0, spread: 0, also: false, reads: 1, reach: {0, 0}, fill: List.last(all) > 0, numbers: Enum.flat_map(rows, &Enum.take(&1, 4)) ++ Enum.map(rows, &List.last/1)}]
  end
  defp one({:shader, shader, values}, _, _) do
    model = Vole.Filter.__shader__({:program, :model}).params
    shader = with %Shader{stage: :fragment, from: {m, name}} <- shader, [] <- m.__shader__({:program, name}).params -- model do
      # What the module says, because items can come from a stranger with other code in the struct.
      m.__shader__({:shader, name})
    else
      _ -> raise ArgumentError, "a shader in filter: is a defshader :fragment, name(at :: Vole.Filter.At, values :: push(Vole.Filter.Values)), and not #{inspect(shader, limit: 5, printable_limit: 50)}"
    end
    is_list(values) and not List.improper?(values) and length(values) <= 64 || raise ArgumentError, "the values of a shader in filter: are a list of at most 64 numbers, and not #{inspect(values, limit: 5)}"
    Enum.each(values, &Path.number/1)
    draw = {:draw, Vole.Filter.cover(), shader, count: 6, push: [<<0::size(Shader.size(Vole.Filter.Values) * 8)>>]}
    [draw] = Passes.check!([{:render, [draw], []}], :scene, & &1)
    [way] = Passes.pipelines([draw])
    [%{way: way, draw: draw, values: values, whole: true, how: 0, spread: 0, also: false, reads: @own, reach: {0, 0}, fill: true}]
  end
  defp one(other, _, _), do: wrong(other)
  defp wrong(other), do: raise(ArgumentError, "a filter is {:blur, 4}, {:shadow, {x, y}, blur, color}, {:colors, numbers} with 20 numbers or {:shader, Mod.name(), values}, and not #{inspect(other, limit: 25)}")
  defp spread(s), do: if(Path.number(s) == s, do: s, else: raise(ArgumentError, "a blur is not under 0, and not #{inspect(s)}"))

  # The deviations of the two directions are those of `cover/1`.
  defp blur(s, {a, b, c, d}, turn) do
    {xx, xy, yy} = {a * a + c * c, a * b + c * d, b * b + d * d}
    x = :math.sqrt(max(xx, 1.0e-12))
    {{far, skew}, high} = {{3 * s * x, 3 * s * abs(xy) / x}, 3 * s * abs(a * d - b * c) / x}
    pass = %{way: :blur, how: 0, spread: s, also: false, reads: far + 1, reach: {far, skew}, fill: false, numbers: List.duplicate(0, 20)}
    # With one scale, a turn changes no direction. With two scales, no direction goes further than this.
    if turn == 0 or (abs(xx - yy) <= 1.0e-6 * xx and abs(xy) <= 1.0e-6 * xx) do
      {%{pass | reads: max(far, skew) + 1}, %{pass | how: 1, reads: high + 1, reach: {0, high}}}
    else
      all = 3 * s * :math.sqrt(xx + yy)
      {%{pass | reads: all + 1, reach: {all, all}}, %{pass | how: 1, reads: all + 1, reach: {0, all}}}
    end
  end

  @doc "How many `Vole.ItemShaders.Quad`s have the size of the bytes of a pass."
  def quads(pass), do: if(pass[:values], do: 4, else: 2)
  @doc "The bytes of a `Filter` for a pass of `Vole.Layers`, or of a `Vole.Filter.Own`, with the numbers of its images in the table."
  def bytes(%{values: values} = pass, place, [image]) do
    [{l, t, w, h}, {u, v}, {x, y}, {a, b}] = [pass.rect, pass.shift, pass.away, pass.back]
    floats = &for(v <- &1, into: <<>>, do: <<v::float-little-32>>)
    <<floats.([l, t, w, h] ++ sides(pass.from) ++ [u, v, x, y, a, b])::binary, image::little-32, place::little-32, floats.(values)::binary, 0::size((64 - length(values)) * 32)>>
  end
  def bytes(pass, place, [image | also]) do
    {{l, t, w, h}, {u, v}} = {pass.rect, pass.shift}
    numbers = for v <- [l, t, w, h] ++ sides(pass.from) ++ sides(pass.before) ++ pass.numbers ++ [u, v], into: <<>>, do: <<v::float-little-32>>
    <<numbers::binary, image::little-32, List.first(also, 0)::little-32, place::little-32, pass.how::little-32, pass.spread::float-little-32, 0::32>>
  end
  defp sides({l, t, w, h}), do: [l, t, l + w, t + h]

  # ---- On the card

  # The blurred image has the squares and the product of two directions as its form: xx, xy and yy. The first direction has all of xx and xy, and the second one what is left of yy.
  defshader :vertex, cover(push :: push(FilterPush)) do
    f = push.filters[0]
    {m, _} = ItemShaders.stands(push.all, push.all.places[f.place])
    x = sqrt(max(m.x * m.x + m.z * m.z, 1.0e-12))
    way = if((f.how &&& 1) == 0, do: vec2(x, (m.x * m.y + m.z * m.w) / x), else: vec2(0, abs(m.x * m.w - m.y * m.z) / x))
    p = f.rect.xy + f.rect.zw * @corners[vertex_index()]
    %Covered{position: vec4(p / push.all.size * 2 - 1, 0, 1), way: way * f.spread, shift: if((f.how &&& 2) == 0, do: vec2(0.0), else: ItemShaders.turned(m, f.b.xy))}
  end

  # The image at a point in its pixels. What stands outside of `from` is of another group, so it counts as clear, and the mix at the border is as with a clear pixel there.
  defgpup read(push :: FilterPush, f :: Filter, p :: vec2) do
    {low, high} = {f.from.xy, f.from.zw}
    # Below a group, the edge of the window repeats.
    {first, last} = if((f.how &&& 4) == 0, do: {low, high}, else: {f.b.xy, f.b.zw})
    near = clamp(p - first + 0.5, 0, 1) * clamp(last + 0.5 - p, 0, 1)
    sample(f.image, push.all.edge, clamp(p, low + 0.5, high - 0.5) / vec2(size(f.image)), level: 0) * (near.x * near.y)
  end
  defgpup pixel(image :: texture2d, from :: vec4, p :: vec2) do
    if p.x > from.x and p.y > from.y and p.x < from.z and p.y < from.w, do: image[ivec2(floor(p))], else: vec4(0.0)
  end

  defshader :fragment, blur(at :: Covered, push :: push(FilterPush)) do
    f = push.filters[0]
    p = frag_coord().xy + f.shift
    q = p - at.shift
    # It goes from pixel to pixel along the longer side of its direction.
    long = max(max(abs(at.way.x), abs(at.way.y)), 0.001)
    step = at.way / long
    # The weight of pixel k is g to the power of k * k, so each one comes from the one before. `a` is the one of pixel 2 i + 1.
    g = exp(-0.5 / (long * long))
    # 768 pairs are 3 deviations of the largest blur in the world of a depth.
    {sum, all, _, _} = for i <- 0..(u32(clamp(ceil(long * 1.5), 1, 768)) - 1), reduce: {read(push, f, q), 1.0, g, g * g * g} do
      {sum, all, a, more} ->
        b = a * more
        to = step * (2 * f32(i) + 1 + b / max(a + b, 1.0e-30))
        {sum + (read(push, f, q + to) + read(push, f, q - to)) * (a + b), all + 2 * (a + b), b * more * g * g, more * g * g * g * g}
    end
    cond do
      (f.how &&& 2) != 0 ->
        group = pixel(f.also_image, f.also, p)
        group + f.a * (sum.w / all * (1 - group.w))
      f.how == 5 ->
        group = pixel(f.also_image, f.also, p)
        group + sum / all * (1 - group.w)
      true -> sum / all
    end
  end

  # The numbers count for a color without its alpha in it.
  defshader :fragment, colors(_at :: Covered, push :: push(FilterPush)) do
    f = push.filters[0]
    c = pixel(f.image, f.from, frag_coord().xy + f.shift)
    c = vec4(c.xyz / if(c.w > 0, do: c.w, else: 1.0), c.w)
    all = clamp(vec4(dot(f.a, c), dot(f.b, c), dot(f.c, c), dot(f.d, c)) + f.e, 0, 1)
    vec4(all.xyz * all.w, all.w)
  end
end
