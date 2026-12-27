# A chart with no window and no screen, as a PNG, a PDF and an SVG of the same items: mix run demo/report.exs <folder> [font.ttf]
[folder | file] = System.argv()
{:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Report)
{:ok, _} = Vole.open(supervisor: Report, window: false, fonts: %{})
[font, bold] = for weight <- [400, 700], do: Vole.Text.font!(List.first(file) || :default, weight: weight)

months = ~w(Jan Feb Mar Apr May Jun Jul Aug)
cups = [120, 180, 150, 240, 210, 300, 280, 340]
guests = [90, 110, 125, 160, 170, 215, 230, 260]

# The place of a month and of a value.
{x, y} = {&(85 + &1 * 70), &(300 - &1 * 0.6)}
points = for {v, i} <- Enum.with_index(guests), do: {x.(i), y.(v)}
label = fn text, x, y, align -> {:layout, x, y, Vole.Text.layout(text, font: font, size: 12, width: 60, align: align), "555555", []} end

chart = [
  {:rect, 0, 0, 640, 360, fill: "ffffff"},
  {:text, 50, 32, 18, "202020", "Cups and guests in 2026", font: bold},
  for(v <- 0..400//100, do: [{:line, {50, y.(v)}, {610, y.(v)}, 1, "e0e0e0"}, label.("#{v}", -18, y.(v) - 8, :end)]),
  for({v, i} <- Enum.with_index(cups), do: {:rect, x.(i) - 20, y.(v), 40, 300 - y.(v), fill: {:gradient, {:line, {0, 60}, {0, 300}}, [{0, "e67e22"}, {1, "f8c471"}], []}}),
  {:path, Vole.Path.points(points), stroke: {3, "2f80ed", join: :round, cap: :round}},
  {:many, {:circle, 0, 0, 5, fill: "ffffff", stroke: {2, "2f80ed"}}, points, []},
  {:path, [from: {50, 60}, line: {50, 300}, line: {610, 300}], stroke: {1.5, "202020"}},
  for({month, i} <- Enum.with_index(months), do: label.(month, x.(i) - 30, 306, :center)),
  # The legend.
  {:rect, 440, 20, 12, 12, fill: "e67e22"}, label.("Cups", 458, 18, :left),
  {:line, {524, 26}, {540, 26}, 3, "2f80ed"}, label.("Guests", 548, 18, :left)
]

# Two pixels for one of the items, for a sharp picture on a phone. The other two have no pixels.
Vole.png([{:group, [scale: 2], chart}], {1280, 720}, Path.join(folder, "report.png"))
Vole.pdf([{chart, {640, 360}}], Path.join(folder, "report.pdf"), title: "Cups and guests")
Vole.svg(chart, {640, 360}, Path.join(folder, "report.svg"), title: "Cups and guests")
Supervisor.stop(Report)
