# A report with 12 charts, 200 rows, three scripts, 40 images and shadows, as a PNG or a PDF: elixir -pa <ebin of vole> bench/report.exs <data> <out.png|out.pdf> <font.ttf> <times>
defmodule Report do
  @colors ~w(2f80ed e67e22 27ae60 c0392b 8e44ad 16a085)
  @ink "2b2118"

  # The picture number `n` has other numbers in each chart and each row.
  def items(data, font, images, shadow, n) do
    [
      {:rect, 0, 0, 1600, 2400, fill: "f1ece0"},
      {:text, 24, 48, 30, @ink, "Report #{n}", font: font},
      for({chart, i} <- Enum.with_index(data["charts"]), {x, y} = {24 + rem(i, 4) * 392, 72 + div(i, 4) * 262}, do: [
        card(x, y, 376, 246, shadow),
        {:group, [at: {x, y}], [{:text, 16, 26, 14, @ink, chart["title"], font: font} | chart(chart["kind"], turn(chart["values"], n), chart["labels"], font)]}
      ]),
      card(24, 858, 1552, 164, shadow),
      for({image, i} <- Enum.with_index(images), do: {:image, 34 + rem(i, 20) * 77, 868 + div(i, 20) * 74, 70, 70, image, []}),
      for {%{"text" => text, "rtl" => rtl}, i} <- Enum.with_index(data["texts"]) do
        x = 24 + i * 523
        [card(x, 1038, 506, 212, shadow), {:layout, x + 16, 1052, Vole.Text.layout("#{n} #{text} #{text} #{text}", font: font, size: 14, width: 474, direction: if(rtl, do: :rtl, else: :ltr)), @ink, []}]
      end,
      for({rows, i} <- data["rows"] |> Enum.chunk_every(50) |> Enum.with_index(), do: table(24 + i * 392, 1266, rows, font, shadow, n))
    ]
  end

  defp card(x, y, w, h, :formula), do: {:rect, x, y, w, h, fill: "ffffff", radius: 8, shadow: [{{0, 3}, 6, "2b211850"}]}
  # A PDF has no blur, so there each shadow is an image.
  defp card(x, y, w, h, shadows), do: [{:image, x - 20, y - 20, w + 40, h + 40, Map.fetch!(shadows, {w, h}), []}, {:rect, x, y, w, h, fill: "ffffff", radius: 8}]
  def shadows do
    for {w, h} = size <- [{376, 246}, {1552, 164}, {506, 212}, {376, 1112}], into: %{} do
      {size, Vole.Card.image({w + 40, h + 40, Vole.picture([card(20, 20, w, h, :formula)], {w + 40, h + 40})}, format: :bgra8)}
    end
  end

  defp turn(values, n), do: (n = rem(n, length(values)); Enum.drop(values, n) ++ Enum.take(values, n))
  defp label(font, text, x, y, align), do: {:layout, x - 40, y, Vole.Text.layout(text, font: font, size: 10, width: 80, align: align), "6b6157", []}
  defp grid(font), do: for(i <- 0..4, y = 210 - i * 41, do: [{:line, {48, y}, {360, y}, 1, "e4dccb"}, label(font, "#{i * 250}", 2, y - 5.3, :right)])

  defp chart("bars", values, labels, font) do
    [grid(font), for({{v, text}, i} <- values |> Enum.zip(labels) |> Enum.with_index(), x = 54 + i * 26, h = v * 0.164,
      do: [{:rect, x, 210 - h, 18, h, fill: {:gradient, {:line, {0, 46}, {0, 210}}, [{0, "2f80ed"}, {1, "9ec5f8"}], []}}, label(font, text, x + 9, 216.7, :center)])]
  end
  defp chart("line", values, labels, font) do
    points = for {v, i} <- Enum.with_index(values), do: {50 + i * 5.2, 210 - v * 0.164}
    lines = for(p <- tl(points), do: {:line, p})
    [grid(font), {:path, [{:from, {50, 210}}, {:line, hd(points)} | lines] ++ [line: {50 + 59 * 5.2, 210}, close: true], fill: {:gradient, {:line, {0, 46}, {0, 210}}, [{0, "27ae6090"}, {1, "27ae6008"}], []}},
     {:path, [{:from, hd(points)} | lines], stroke: {2.5, "27ae60", join: :round}}, for({text, i} <- Enum.with_index(labels), do: label(font, text, 50 + i * 52, 216.7, :center))]
  end
  defp chart("ring", values, labels, font) do
    sum = Enum.sum(values)
    {parts, _} = values |> Enum.zip(Enum.zip(labels, @colors)) |> Enum.with_index() |> Enum.map_reduce(-:math.pi() / 2, fn {{v, {text, color}}, i}, from ->
      to = from + v / sum * 2 * :math.pi()
      {[{:path, [from: {130 + 84 * :math.cos(from), 136 + 84 * :math.sin(from)}, arc: {{130, 136}, 84, from, to}, arc: {{130, 136}, 48, to, from}, close: true], fill: color, stroke: {2, "ffffff"}},
        {:rect, 246, 70 + i * 24, 12, 12, fill: color}, {:text, 266, 81 + i * 24, 12, @ink, "#{text} #{round(v * 100 / sum)}%", font: font}], to}
    end)
    parts
  end
  defp chart("dots", values, labels, font), do: [grid(font), {:many, {:circle, 0, 0, 3.5, fill: "8e44ad80"}, for([x, y] <- values, do: {52 + x * 0.3, 208 - y * 0.16}), []}, for({text, i} <- Enum.with_index(labels), do: label(font, text, 50 + i * 60, 216.7, :center))]

  defp table(x, y, rows, font, shadow, n) do
    rows = for [id, name, city, cents, change] <- rows, do: {"#{id}", name, city, money(rem(cents * 7 + n * 9973, 1_000_000)), rem(change + n * 13, 200) - 100}
    column = fn texts, x, w, align, spans -> {:layout, x, y + 40, Vole.Text.layout(Enum.join(texts, "\n"), font: font, size: 12, width: w, align: align, line: 21, spans: spans), @ink, []} end
    changes = for {_, _, _, _, c} <- rows, do: "#{if(c < 0, do: "-", else: "+")}#{div(abs(c), 10)}.#{rem(abs(c), 10)}%"
    {spans, _} = rows |> Enum.zip(changes) |> Enum.map_reduce(0, fn {{_, _, _, _, c}, text}, at -> {{at, at + byte_size(text), color: if(c < 0, do: "c0392b", else: "1e8449")}, at + byte_size(text) + 1} end)
    [
      card(x, y, 376, 1112, shadow),
      for({text, at} <- [{"No.", 14}, {"Name", 54}, {"City", 130}, {"Amount", 248}, {"Change", 316}], do: {:text, x + at, y + 26, 12, "6b6157", text, font: font}),
      for(i <- 0..49//2, do: {:rect, x + 8, y + 37 + i * 21, 360, 21, fill: "f6f2ea"}),
      column.(for(r <- rows, do: elem(r, 0)), x + 14, 32, :left, []), column.(for(r <- rows, do: elem(r, 1)), x + 54, 72, :left, []), column.(for(r <- rows, do: elem(r, 2)), x + 130, 90, :left, []),
      column.(for(r <- rows, do: elem(r, 3)), x + 214, 78, :right, []), column.(changes, x + 300, 62, :right, spans)
    ]
  end
  defp money(cents), do: "#{div(cents, 100)}.#{cents |> rem(100) |> Integer.to_string() |> String.pad_leading(2, "0")}"
end

[folder, out, font, times] = System.argv()
{:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Bench)
{:ok, _} = Vole.open(supervisor: Bench, window: false, fonts: %{})
data = folder |> Path.join("report.json") |> File.read!() |> JSON.decode!()
font = Vole.Text.font!(font)
images = for file <- data["images"], do: Vole.Card.image({:file, Path.join(folder, file)}, mipmaps: true)
pdf = Path.extname(out) == ".pdf"
shadow = if pdf, do: Report.shadows(), else: :formula

times = for n <- 1..String.to_integer(times) do
  start = System.monotonic_time(:microsecond)
  items = Report.items(data, font, images, shadow, n)
  made = System.monotonic_time(:microsecond)
  {drawn, bytes} = if pdf do
    {made, Vole.pdf([{items, {1600, 2400}}])}
  else
    picture = Vole.picture(items, {1600, 2400})
    drawn = System.monotonic_time(:microsecond)
    {drawn, Vole.Png.pack(1600, for(<<b, g, r, a <- picture>>, into: <<>>, do: <<r, g, b, a>>))}
  end
  done = System.monotonic_time(:microsecond)
  File.write!(if(n == 1, do: out, else: out <> ".last"), bytes)
  [made - start, drawn - made, done - drawn, done - start, byte_size(bytes)]
end
IO.puts(JSON.encode!(times))
# No wait for the end of all processes: a program with one picture is done here.
System.halt(0)
