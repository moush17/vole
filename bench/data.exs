# The numbers, texts and small images that the three reports share: mix run --no-start bench/data.exs <folder>
[folder] = System.argv()
File.mkdir_p!(Path.join(folder, "images"))
:rand.seed(:exsss, {1, 2, 3})
between = fn a, b -> a + :rand.uniform(b - a + 1) - 1 end

months = ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)
walk = fn n -> Enum.map_reduce(1..n, 500, fn _, v -> v = v |> Kernel.+(between.(-90, 90)) |> max(60) |> min(960); {v, v} end) |> elem(0) end
chart = fn
  i, "bars" -> %{kind: "bars", title: "Orders of shop #{i}", labels: months, values: for(_ <- 1..12, do: between.(150, 980))}
  i, "line" -> %{kind: "line", title: "Guests of shop #{i}", labels: ~w(0 10 20 30 40 50), values: walk.(60)}
  i, "ring" -> %{kind: "ring", title: "Parts of shop #{i}", labels: ~w(Coffee Tea Cake Bread Milk Other), values: for(_ <- 1..6, do: between.(100, 500))}
  i, "dots" -> %{kind: "dots", title: "Size and price #{i}", labels: ~w(0 20 40 60 80 100), values: for(_ <- 1..300, do: [between.(0, 999), (between.(0, 999) + between.(0, 999)) |> div(2)])}
end
charts = ~w(bars line ring dots bars line bars line ring dots bars line) |> Enum.with_index(1) |> Enum.map(fn {kind, i} -> chart.(i, kind) end)

names = ~w(Anna Bruno Clara David Elena Felix Greta Hugo Irma Jonas Karla Leon Maria Nils Olga Paul Rosa Simon Tilda Viktor)
cities = ~w(Amsterdam Bergen Cordoba Dublin Edinburgh Florence Geneva Hamburg Innsbruck Krakow)
rows = for i <- 1..200, do: [i, Enum.random(names), Enum.random(cities), between.(100, 999_999), between.(0, 199)]

# Article 1 of the Universal Declaration of Human Rights.
texts = [
  %{rtl: false, text: "All human beings are born free and equal in dignity and rights. They are endowed with reason and conscience and should act towards one another in a spirit of brotherhood."},
  %{rtl: false, text: "Все люди рождаются свободными и равными в своем достоинстве и правах. Они наделены разумом и совестью и должны поступать в отношении друг друга в духе братства."},
  %{rtl: true, text: "يولد جميع الناس أحرارا متساوين في الكرامة والحقوق. وقد وهبوا عقلا وضميرا وعليهم أن يعامل بعضهم بعضا بروح الإخاء."}
]

images = for i <- 1..40 do
  {a, b, c} = {between.(20, 60) / 10, between.(20, 60) / 10, between.(0, 62) / 10}
  pixels = for y <- 0..159, x <- 0..159, into: <<>> do
    {u, v} = {x / 160, y / 160}
    wave = :math.sin(a * u * 3 + c) + :math.cos(b * v * 3 - c) + :math.sin((u * a + v * b) * 9 + c) / 4
    light = if((u - 0.5) * (u - 0.5) + (v - 0.45) * (v - 0.45) < 0.07, do: 60, else: 0)
    <<round(110 + 35 * wave) + light, round(120 + 30 * :math.sin(wave + c)) + light, round(130 - 40 * wave) + div(light, 2), 255>>
  end
  name = "images/#{i}.png"
  Vole.Png.write(Path.join(folder, name), 160, pixels)
  name
end
File.write!(Path.join(folder, "report.json"), JSON.encode!(%{charts: charts, rows: rows, texts: texts, images: images}))
