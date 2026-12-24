defmodule Vole.Raster do
  @moduledoc "Turns outlines into coverage, one byte for each pixel. It makes the letters and the paper once, and the card draws them."

  # Closed polygons ([{x, y}, ...]) to {x, y, w, [row]}: one coverage byte per pixel, nonzero winding, 16 lines per pixel.
  @sub 16
  def fill(polys) do
    edges = for p <- polys, {{x0, y0}, {x1, y1}} <- Enum.zip(p, tl(p) ++ [hd(p)]), y0 != y1 do
      if y0 < y1, do: {y0, y1, x0, (x1 - x0) / (y1 - y0), 1}, else: {y1, y0, x1, (x0 - x1) / (y0 - y1), -1}
    end
    {l, r, t, b} = box(polys)
    lines = Enum.reduce(edges, %{}, fn {y0, y1, x, k, d}, m ->
      a = ceil((y0 - t) * @sub - 0.5); z = ceil((y1 - t) * @sub - 0.5) - 1
      if z < a, do: m, else: Enum.reduce(a..z, m, fn n, m ->
        e = {x + (t + (n + 0.5) / @sub - y0) * k - l, d}
        Map.update(m, n, [e], &[e | &1])
      end)
    end)
    w = max(r - l, 1)
    rows = for y <- 0..max(b - t - 1, 0) do
      acc = Enum.reduce(0..(@sub - 1), %{}, fn s, acc -> spans(Enum.sort(Map.get(lines, y * @sub + s, [])), 0, nil, acc) end)
      row(acc, w)
    end
    {l, t, w, rows}
  end
  @doc "The whole pixels that polygons touch: `{left, right, top, bottom}`."
  def box(polys) do
    {xs, ys} = polys |> Enum.concat() |> Enum.unzip()
    {floor(Enum.min(xs)), ceil(Enum.max(xs)), floor(Enum.min(ys)), ceil(Enum.max(ys))}
  end
  defp spans([], _, _, acc), do: acc
  defp spans([{x, d} | r], 0, _, acc), do: spans(r, d, x, acc)
  defp spans([{x, d} | r], n, from, acc) when n + d == 0, do: spans(r, 0, nil, span(from, x, acc))
  defp spans([{_, d} | r], n, from, acc), do: spans(r, n + d, from, acc)
  # Coverage as differences (the running sum over x is the coverage), so a wide span costs the same as a narrow one.
  defp span(a, b, acc), do: acc |> edge(a, 1.0) |> edge(b, -1.0)
  defp edge(acc, x, s) do
    i = trunc(x); f = x - i
    acc |> Map.update(i, s * (1 - f), &(&1 + s * (1 - f))) |> Map.update(i + 1, s * f, &(&1 + s * f))
  end
  defp row(acc, w) when acc == %{}, do: :binary.copy(<<0>>, w)
  defp row(acc, w), do: row(Enum.sort(acc), 0, 0.0, w, [])
  defp row([], at, _, w, out), do: IO.iodata_to_binary([out, :binary.copy(<<0>>, max(w - at, 0))])
  defp row([{x, _} | _], at, sum, w, out) when x >= w, do: row([], w, sum, w, [out, :binary.copy(<<cov(sum)>>, w - at)])
  defp row([{x, d} | r], at, sum, w, out), do: row(r, x, sum + d, w, [out, :binary.copy(<<cov(sum)>>, x - at)])
  defp cov(s), do: min(255, max(0, round(s * 255 / @sub)))

  def stroke(pts, sw) do
    h = sw / 2
    dots = for {x, y} <- pts, do: for(i <- 0..7, do: {x + h * :math.cos(i * :math.pi() / 4), y + h * :math.sin(i * :math.pi() / 4)})
    segs = for {{x0, y0}, {x1, y1}} <- Enum.zip(pts, tl(pts)) do
      n = :math.sqrt((x1 - x0) ** 2 + (y1 - y0) ** 2); {nx, ny} = {(y1 - y0) / n * h, (x0 - x1) / n * h}
      [{x0 + nx, y0 + ny}, {x1 + nx, y1 + ny}, {x1 - nx, y1 - ny}, {x0 - nx, y0 - ny}]
    end
    fill(dots ++ segs)
  end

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
      {left, top, _, rows} = stroke(line, 0.8)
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
