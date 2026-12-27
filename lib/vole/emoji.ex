defmodule Vole.Emoji do
  @moduledoc false
  # The color pictures of glyphs as images on the card. The process that shows a text makes them and owns them, so they go with it, and two processes have two images of one emoji.
  #
  # `made` has an answer for each `{face, glyph, pixels}`: `{image, {left, top, width, height}, weight}`, `:none` for a glyph without a picture, or `:color` for one that needs the color of the text.
  # Then the answer stands under `{face, glyph, pixels, color}`. The box counts from the start of the glyph on its line.
  # `used` has the last picture for each name of `keep:`, as `{images, the glyphs that have none}`. What none of them has goes when all together weigh more than `most`, or when a picture without any comes and they weigh more than `@many`.
  alias Vole.{Card, Font}
  alias Vole.Card.Desk
  alias Vole.Text.Runs
  require Logger

  # An image weighs its bytes, but at least this much, so the weight limits the number too. One without a picture weighs less.
  @least 65_536
  @none 1024
  # The weight at which images that no picture has go: 256 small ones.
  @many 256 * @least
  # The most for one picture: 4,096 small ones, or 256 MB.
  @room 4096 * @least
  @side 2048
  @largest 1024
  # The most ms for all new ones of a picture, and for reading one of them. The slowest flags take 1 s.
  @time 10_000
  @slow 5000
  # A box can be so many times as large as the text, and as far away.
  @far 32
  # The size for a font with PNG pictures. It gives the largest ones.
  @png 1000

  defstruct made: %{}, used: %{}, weight: 0, most: @many

  @doc "All that the calling process has. After `Vole.close/0` its images are gone."
  def all do
    with %{made: made} <- Process.get(__MODULE__, %{}) do
      if any?(made, &here?/1) or not any?(made, fn _ -> true end), do: made, else: (Process.delete(__MODULE__); %{})
    end
  end
  defp any?(made, check), do: Enum.any?(made, fn {_, one} -> match?({_, _, _}, one) and check.(elem(one, 0)) end)

  @doc "The size of the image for a text of this size. Up to 64 it is a whole pixel, and then a step of 1.5 to 3 percent, so a text that grows needs few images. A PNG has one image for all sizes."
  def pixels(face, size) do
    if is_map_key(Runs.face!(face).tables, "COLR") do
      n = size |> min(@largest) |> round() |> max(1)
      step = 2 ** max(length(Integer.digits(n, 2)) - 6, 0)
      round(n / step) * step
    else
      @png
    end
  end

  @doc "The answer for a glyph, or nil when it is new."
  def find(made, key, color), do: made[Tuple.insert_at(key, 3, color)] || with(:color <- made[key], do: nil)

  @doc "Makes the images that a picture misses, side by side, and gives all of them. `want` has the colors for each `{face, glyph, pixels}`, and `images` are those that the picture has already."
  def make(want, images) do
    st = Process.get(__MODULE__, %__MODULE__{})
    # `room` has the weight of the picture, and then 1 when an emoji was left out.
    o = %{owner: self(), room: :atomics.new(2, []), till: now() + @time}
    :atomics.put(o.room, 1, Enum.sum(for {_, {%{id: id}, _, weight}} <- st.made, is_map_key(images, id), do: weight))
    {new, exits} = want |> Task.async_stream(fn {key, colors} -> try do pictures(key, colors, o) catch :exit, why -> {:exit, why} end end, timeout: :infinity, ordered: false)
      |> Enum.map(&elem(&1, 1)) |> Enum.split_with(&is_list/1)
    new = Enum.concat(new)
    full = :atomics.get(o.room, 2) == 1
    if full, do: Logger.warning("the emoji of this picture need too much memory or time, so some of them have no color")
    st = %{st | made: Map.merge(st.made, Map.new(new)), weight: st.weight + Enum.sum_by(new, &weight/1), most: if(full, do: 0, else: st.most)}
    Process.put(__MODULE__, st)
    # The graphics process ended. The images that are ready are noted, so they go when nobody needs them.
    for {:exit, why} <- exits, do: exit(why)
    st.made
  end

  @doc "The picture with this name shows these images now, and none of its last ones. The glyphs of `plain` have no picture there, and the next picture does not try them again. A name with nothing is gone."
  def keep(name, images, plain \\ []) do
    with %{} = st <- Process.get(__MODULE__) do
      none = images == [] and plain == []
      st = %{st | used: if(none, do: Map.delete(st.used, name), else: Map.put(st.used, name, {images, plain}))}
      Process.put(__MODULE__, if(st.weight > if(none, do: @many, else: st.most), do: tidy(st), else: st))
    end
    :ok
  end
  @doc "Are all of these images pictures of emoji that this process made? Nobody writes into them."
  def own?([]), do: true
  def own?(images) do
    made = with(%{made: made} <- Process.get(__MODULE__), do: for({_, {image, _, _}} <- made, into: MapSet.new(), do: image.id), else: (_ -> MapSet.new()))
    Enum.all?(images, &(&1.id in made))
  end
  defp tidy(st) do
    used = for {_, {images, plain}} <- st.used, one <- Enum.map(images, & &1.id) ++ plain, into: MapSet.new(), do: one
    {made, gone} = Map.split_with(st.made, fn {key, one} -> if(is_tuple(one), do: elem(one, 0).id, else: {elem(key, 0), elem(key, 1), elem(key, 2)}) in used end)
    for {_, {image, _, _}} <- gone, here?(image), do: Card.free(image)
    weight = Enum.sum_by(made, &weight/1)
    %{st | made: made, weight: weight, most: weight + @many}
  end
  defp here?(image), do: :ets.whereis(Vole) != :undefined and Desk.here?(image)
  defp weight({_, {_, _, weight}}), do: weight
  defp weight(_), do: @none

  defp pictures({face, g, size} = key, colors, o) do
    font = Runs.face!(face)
    read = fn color ->
      left = o.till - now()
      if left > 0 and :atomics.get(o.room, 1) <= @room, do: Font.Color.read(font, g, size, color, min(left, @slow)), else: left_out(o)
    end
    case read.(nil) do
      :color -> [{key, :color} | for(color <- colors, do: {Tuple.insert_at(key, 3, color), image(read.(color), font, key, o)})]
      found -> [{key, image(found, font, key, o)}]
    end
  end
  defp left_out(o), do: (:atomics.put(o.room, 2, 1); nil)
  defp now, do: System.monotonic_time(:millisecond)

  # The font can come from a stranger, so its picture can ask too much of the card.
  defp image(nil, _, _, _), do: :none
  defp image(found, font, {_, g, size}, o) do
    {box, {w, h}, source, opts} = case found do
      {:image, {l, t, r, b}, {w, h, _} = source} -> {{l, t, r - l, b - t}, {w, h}, fn -> source end, [mipmaps: true]}
      {:items, {l, t, r, b}, items} ->
        {l, t} = {floor(l), floor(t)}
        {w, h} = {ceil(r) - l, ceil(b) - t}
        w in 1..@side and h in 1..@side || raise ArgumentError, "it has #{w} x #{h} pixels"
        {{l, t, w, h}, {w, h}, fn -> {w, h, again(fn -> Vole.picture([{:group, [at: {-l, -t}], items}], {w, h}) end)} end, [format: :bgra8]}
    end
    Enum.all?(Tuple.to_list(box), &(abs(&1) <= @far * size)) || raise ArgumentError, "it is over #{@far} times as large as the text, or as far away"
    weight = max(w * h * 4, @least)
    if :atomics.add_get(o.room, 1, weight) <= @room do
      %Card.Image{} = image = again(fn -> Card.image(source.(), [owner: o.owner] ++ opts) end)
      {image, box, weight}
    else
      left_out(o)
      :none
    end
  rescue
    e ->
      Logger.warning("the color picture of the glyph #{g} of #{font.name} can not be drawn, so it is left out: #{Exception.message(e)}")
      :none
  end
  @doc "Does this again when the card was lost in the middle of it."
  def again(work, n \\ 3), do: with({:error, :new_card} when n > 0 <- work.(), do: again(work, n - 1))
end
