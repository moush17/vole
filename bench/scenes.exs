# Five scenes on the card, 1920 x 1080 with no window: elixir -pa <ebin of vole> bench/scenes.exs <folder> <font.ttf> <frames> <scene>...
# Each frame has new places for all that moves. For each scene it prints a line of JSON with a list for each frame, all in milliseconds:
#   make: the program makes the items. draw: Vole.show/2, until the lists for the card are ready and the card has them. card: the time of the card.
# BENCH_BUSY=<ms>: the card works that long before each frame, see scenes.py.
defmodule Scenes.Busy do
  use Vole.Shader
  defgpustruct Push, out: address(f32), loops: u32
  defshader :compute, work(p :: push(Push)), size: 64 do
    i = global_id().x
    x = for k <- 0..(p.loops - 1), reduce: f32(i) * 0.001 do x -> sin(x * 1.7 + f32(k)) + 0.5 end
    store(p.out[rem(i, 1024)], x)
  end

  # Gives the count of loops for the next frame, because the clock of the card moves.
  def now(_, 0, loops), do: loops
  def now(out, ms, loops) do
    {us, :ok} = :timer.tc(fn -> Vole.Card.run([{:compute, work(), groups: {4096, 1, 1}, writes: [out], push: struct!(Push, out: out, loops: loops)}]) end)
    round(min(max(loops * min(max(ms * 1000 / us, 0.5), 2.0), 50), 200_000))
  end
end

defmodule Scenes do
  @letters Enum.concat(?a..?z, ?A..?Z)
  @colors ~w(c0392b 0a5a61 8e6c1f 2b2118 4b6b2f 6a3f7a)
  @words ~w(all human beings are born free and equal in dignity and rights they are endowed with reason and conscience and should act towards one another in a spirit of brotherhood)

  # The same numbers from 0 to 1 as in scenes_skia.py.
  def u(i, k), do: (v = :math.sin(i * 12.9898 + k * 78.233) * 43758.5453; v - Float.floor(v))
  defp place(x, y, turn), do: <<x::float-little-32, y::float-little-32, turn::float-little-32, 1.0::float-little-32>>

  # What a program makes one time. `frame/3` then gives the items of one moment.
  # 10,000 paths: 100 shapes with 16 curves each and about 40 pixels, each at 100 places.
  def start("paths", _) do
    for s <- 0..99 do
      points = for j <- 0..15, r = 13 + 8 * u(s * 16 + j, 1), do: {r * :math.cos(j * :math.pi() / 8), r * :math.sin(j * :math.pi() / 8)}
      next = tl(points) ++ [hd(points)]
      middles = for {{x, y}, {a, b}} <- Enum.zip(points, next), do: {(x + a) / 2, (y + b) / 2}
      path = Vole.Path.new([{:from, List.last(middles)} | for({p, m} <- Enum.zip(points, middles), do: {:curve, {p, m}})] ++ [close: true])
      {{:path, path, fill: Enum.at(@colors, rem(s, 6))}, for(i <- (s * 100)..(s * 100 + 99), do: {40 + 1840 * u(i, 2), 40 + 1000 * u(i, 3), 6.28 * u(i, 4), 4 * u(i, 5) - 2, 15 * u(i, 6)})}
    end
  end
  # The same shapes, each drawn one time into a cell of one image: 128 x 128 pixels for 64 x 64.
  def start("sprites", font) do
    paths = start("paths", font)
    cells = for {{path, _}, k} <- Enum.with_index(paths), do: {:group, [at: {rem(k, 10) * 128 + 64, div(k, 10) * 128 + 64}, scale: 2], [path]}
    sheet = Vole.Card.image({1280, 1280, Vole.picture(cells, {1280, 1280})}, format: :bgra8, mipmaps: true)
    for {{_, all}, k} <- Enum.with_index(paths), do: {{:image, -32, -32, 64, 64, sheet, [part: {rem(k, 10) * 128, div(k, 10) * 128, 128, 128}]}, all}
  end
  # 5,000 letters: 52 different ones, each at about 96 places.
  def start("letters", _) do
    for k <- 0..51, do: {{:text, 0, 0, 18, "2b2118", <<Enum.at(@letters, rem(k * 7, 52))>>, []}, for(i <- k..4999//52, do: {20 + rem(i, 125) * 15, 24 + div(i, 125) * 26.5, i * 0.3})}
  end
  def start("shadows", _), do: for(i <- 0..199, do: {30 + 1700 * u(i, 2), 30 + 900 * u(i, 3), 6.28 * u(i, 4)})
  # 20,000 images: 64 pictures in one image, each at about 312 places.
  def start("images", _) do
    pixels = for y <- 0..511, x <- 0..511, into: <<>> do
      {k, dx, dy} = {div(y, 64) * 8 + div(x, 64), rem(x, 64) - 31.5, rem(y, 64) - 31.5}
      a = (28 - :math.sqrt(dx * dx + dy * dy)) |> max(0.0) |> min(1.0)
      <<round(a * (40 + k * 3)), round(a * (200 - k * 2)), round(a * (60 + rem(x, 64) * 3)), round(255 * a)>>
    end
    image = Vole.Card.image({512, 512, pixels}, mipmaps: true)
    for k <- 0..63 do
      {{:image, -12, -12, 24, 24, image, [part: {rem(k, 8) * 64, div(k, 8) * 64, 64, 64}]}, for(i <- k..19_999//64, do: {1920 * u(i, 2), 1080 * u(i, 3), 6.28 * u(i, 4), 4 * u(i, 5) - 2, 30 * u(i, 6)})}
    end
  end
  def start("page", font) do
    text = for p <- 0..29, do: [for(i <- 0..149, do: [Enum.at(@words, rem(i * 7 + p, length(@words))), if(i < 149, do: " ", else: "\n")])]
    Vole.Text.layout(IO.iodata_to_binary(text), font: Vole.Text.font!(font), size: 16, line: 19, width: 1200)
  end

  def frame("letters", letters, t) do
    for {letter, places} <- letters, do: {:many, letter, for({x, y, a} <- places, into: <<>>, do: place(x + 4 * :math.cos(3 * t + a), y + 6 * :math.sin(3 * t + a), 0)), scale: 1}
  end
  def frame("shadows", cards, t), do: for({x, y, a} <- cards, do: {:rect, x + 20 * :math.cos(t + a), y + 20 * :math.sin(t + a), 160, 100, fill: "ffffff", radius: 12, shadow: [{{0, 6}, 12, "2b211866"}]})
  def frame("page", layout, t), do: [{:group, [at: {360, 20 - 150 * t}], [{:layout, 0, 0, layout, "2b2118", []}]}]
  def frame(_, shapes, t) do
    for {item, places} <- shapes, do: {:many, item, for({x, y, a, speed, far} <- places, into: <<>>, do: place(x + far * :math.cos(t + a), y + far * :math.sin(t + a), a + speed * t)), []}
  end

  def play(name, folder, font, frames) do
    made = start(name, font)
    {ms, out} = {String.to_integer(System.get_env("BENCH_BUSY") || "0"), Vole.Card.buffer(4096)}
    {rows, _} = Enum.map_reduce(1..(frames + 20), 200, fn n, loops ->
      loops = Scenes.Busy.now(out, ms, loops)
      a = :os.perf_counter(:nanosecond)
      items = [{:rect, 0, 0, 1920, 1080, fill: "f1ece0"} | frame(name, made, n / 60)]
      b = :os.perf_counter(:nanosecond)
      :ok = Vole.show(items)
      {given, card} = card()
      if n == 60 do
        {w, _, pixels} = Vole.read()
        Vole.Png.write(Path.join(folder, "vole-#{name}.png"), w, pixels)
      end
      {[ms(b - a), ms(given - b), card], loops}
    end)
    IO.puts(JSON.encode!(%{scene: name, columns: ~w(make draw card), frames: Enum.drop(rows, 20)}))
  end
  # The clock of :os.perf_counter, because System.monotonic_time has steps of 0.1 ms on Windows.
  defp ms(v), do: Float.round(v / 1.0e6, 4)

  # With no window, only Vole.read/0 draws a frame, and it copies all pixels, which no window does. So this gives the last lists of the process Vole to the card, as its frame thread does with a window,
  # and reads the two times that each list writes. No program needs this: it uses parts of Vole that can change.
  defp card do
    me = self()
    :sys.replace_state(Vole, fn st ->
      %{chain: chain, orders: orders, id: id} = st.windows.main
      {[list], _, _} = orders[id]
      s = st.screen
      {:VK_SUCCESS, _} = Vole.Vk.vkQueueSubmit(s.uploads, 1, [%{pCommandBuffers: [list]}], 0)
      given = :os.perf_counter(:nanosecond)
      {:VK_SUCCESS, _} = Vole.Vk.vkQueueWaitIdle(s.uploads)
      {:VK_SUCCESS, [<<from::little-64, to::little-64>>]} = Vole.Vk.vkGetQueryPoolResults(s.device, chain.times, 0, 2, 16, {:out, 16}, 8, :VK_QUERY_RESULT_64_BIT)
      send(me, {:card, {given, Float.round((to - from) * s.ns_per_tick / 1.0e6, 4)}})
      st
    end)
    receive do {:card, times} -> times end
  end
end

[folder, font, frames | names] = System.argv()
File.mkdir_p!(folder)
{:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Bench)
{:ok, _} = Vole.open(supervisor: Bench, window: false, size: {1920, 1080}, fonts: %{reg: font})
for name <- names, do: Scenes.play(name, folder, font, String.to_integer(frames))
System.halt(0)
