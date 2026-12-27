defmodule Demo do
  @moduledoc """
  A program with one window and three processes: one shows the paper, one the text, one the wave.
  Run it with `mix run demo/run.exs`. The tests give it a place on a screen (`VOLE_SCREEN`: x, y, width and height with commas).
  `VOLE_WITHOUT` is the option `without:` of `Vole.open/1`, with commas. `VOLE_WINDOW=0` opens no window (`demo/picture.exs`), and `VOLE_FONT` is a font file in place of Segoe UI.
  """

  @doc "Runs until the window closes."
  def main do
    {:ok, _} = start()
    {:ok, _} = Vole.open(options())
    close = fn close -> receive do {:vole, e} when e in [:close, :lost] -> :ok; {:vole, _} -> close.(close) end end
    close.(close)
    Supervisor.stop(Demo)
  end

  def start do
    parts = for name <- [:paper, :text, :wave], do: Supervisor.child_spec({Task, fn -> part(name) end}, id: name, restart: :permanent)
    # When Vole crashes, all three can wait in a call to it. They and Vole are four restarts.
    Supervisor.start_link(parts, strategy: :one_for_one, max_restarts: 12, name: Demo)
  end

  # Each process asks for the window. The first one starts it.
  defp part(name) do
    Process.register(self(), name)
    {:ok, _} = Vole.open(options())
    part(name, if(name == :paper, do: Vole.Card.image({512, 512, paper()}), else: Vole.now()))
  end
  defp part(name, start) do
    receive do
      # 0 x 0 is a minimized window.
      {:vole, {:size, w, h}} when w > 0 -> Vole.show(picture(name, w, h, start), layer: if(name == :paper, do: 0, else: 1))
      _ -> :ok
    end
    part(name, start)
  end

  defp picture(:paper, w, h, hairs), do: [
    {:rect, 0, 0, w, h, fill: "e8dbc1"},
    {:rect, 40, 40, max(w - 80, 1), max(h - 80, 1), fill: "f1ece0", radius: 4, shadow: [{{0, 3}, 3, "422c0e29"}, {{0, 1}, 0.5, "422c0e4d"}]},
    {:rect, 0, 0, w, h, fill: {:image, hairs, extend: :repeat}}]
  defp picture(:text, _, _, start), do: [{:move, {-60, 0}, start, 300, [
    {:text, 72, 104, 32, "2b2118", "Hello from Vole", [font: :bold]},
    {:text, 72, 144, 18, "2b2118", "Each part comes from a process of its own.", []},
    {:text, 72, 172, 14, "594e40", "Three processes, one window", []}]}]
  defp picture(:wave, w, _, _), do: [{:line, {72, 200}, {max(w - 72, 73), 200}, 1, "cbbfa8"}, {:wave, 72, 230, max(w - 144, 1), "0a5a61", []}]

  def options do
    [supervisor: Demo, title: System.get_env("VOLE_TITLE", "Vole"), size: {900, 420}, layer: System.get_env("VOLE_LAYER") == "1", without: without()] ++
      if(font = System.get_env("VOLE_FONT"), do: [fonts: %{reg: font, bold: font}], else: []) ++ if(System.get_env("VOLE_WINDOW") == "0", do: [window: false], else: []) ++
      case System.get_env("VOLE_SCREEN") do
        nil -> []
        screen ->
          [x, y | _] = screen |> String.split(",") |> Enum.map(&String.to_integer/1)
          [at: {x + 80, y + 80}, focus: false]
      end
  end

  defp without, do: for(name <- String.split(System.get_env("VOLE_WITHOUT", ""), ",", trim: true), do: if(name == "second_queue", do: :second_queue, else: name))

  @doc """
  The hairs of the paper: a tile of 512 x 512 pixels, 4 bytes each (red, green, blue, alpha, premultiplied).
  The random numbers start from a fixed seed, so each run makes the same hairs.
  """
  def paper do
    size = 512
    tones = {{107, 77, 34, 0.13}, {255, 250, 240, 0.34}}
    {pixels, _} = Enum.reduce(0..2899, {%{}, 7}, fn i, {pixels, seed} ->
      {[x, y, a, l1, l2, b], seed} = Enum.map_reduce(1..6, seed, fn _, s -> s = rem(s * 16807, 2147483647); {s / 2147483647, s} end)
      {x, y, a, l, b} = {x * size, y * size, a * 6.283, 1.5 + l1 * l2 * 9, (b - 0.5) * 2.5}
      {c, s} = {:math.cos(a), :math.sin(a)}
      # A curve through a point beside the middle.
      line = for k <- 0..4, t = k / 4, m = 2 * t * (1 - t), do: {x + (m / 2 + t * t) * c * l - m * s * b, y + (m / 2 + t * t) * s * l + m * c * b}
      {left, top, _, rows} = Vole.Raster.stroke(line, 0.8)
      {r, g, bl, alpha} = elem(tones, rem(i, 2))
      new = for {row, dy} <- Enum.with_index(rows), {k, dx} <- Enum.with_index(:binary.bin_to_list(row)), k > 0, reduce: pixels do
        pixels ->
          k = k / 255 * alpha
          # A hair over an edge comes back on the other side, so the tile has no seam.
          at = Integer.mod(top + dy, size) * size + Integer.mod(left + dx, size)
          {r0, g0, b0, a0} = Map.get(pixels, at, {0.0, 0.0, 0.0, 0.0})
          Map.put(pixels, at, {r0 * (1 - k) + r * k, g0 * (1 - k) + g * k, b0 * (1 - k) + bl * k, a0 * (1 - k) + 255 * k})
      end
      {new, seed}
    end)
    for at <- 0..(size * size - 1), into: <<>> do
      {r, g, b, a} = Map.get(pixels, at, {0.0, 0.0, 0.0, 0.0})
      <<round(r), round(g), round(b), round(a)>>
    end
  end
end
