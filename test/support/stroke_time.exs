# How long the outline of a line of 20 points takes, clean and ready for the card: MIX_ENV=test mix run test/support/stroke_time.exs
# Ends with 0 when the middle is under 3 ms for each join.
alias Vole.Path
:rand.seed(:exsss, {1, 2, 3})
lines = for _ <- 1..1000, do: Path.points(for i <- 0..19, do: {i * 25, :rand.uniform() * 200})
time = fn name, opts ->
  times = for(line <- lines, do: elem(:timer.tc(fn -> Path.stroke(line, {3, opts}) end), 0) / 1000) |> Enum.drop(100) |> Enum.sort()
  IO.puts("#{name}: middle #{Float.round(Enum.at(times, 450), 2)} ms, 99 of 100 under #{Float.round(Enum.at(times, 890), 2)} ms, #{Path.stroke(hd(lines), {3, opts}).count} curves")
  Enum.at(times, 450)
end
slowest = for(join <- [:miter, :round, :bevel], do: time.(join, join: join, cap: :round)) |> Enum.max()
time.("dash: [12, 6]", dash: [12, 6])
if slowest >= 3, do: System.halt(1)
