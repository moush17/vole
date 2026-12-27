# How long the calls of `Vole.Card` take, with no window and no validation layer: MIX_ENV=test mix run test/card_speed.exs
Code.require_file("support/card_shaders.ex", __DIR__)

alias Vole.Card
{:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
{:ok, _} = Vole.open(supervisor: Demo, window: false, size: {1920, 1080})
# The clock of Windows has steps of 0.1 ms, so a time is the one of a hundredth of all calls.
show = fn name, n, work ->
  each = div(n, 100)
  # The first ones load code and make blocks of memory.
  for _ <- 1..div(n, 10), do: work.()
  times = for(_ <- 1..100, do: elem(:timer.tc(fn -> for(_ <- 1..each, do: work.()) end), 0) / each) |> Enum.sort()
  IO.puts("#{name}: middle #{Float.round(Enum.at(times, 50), 2)} us, fastest #{Float.round(hd(times), 2)} us, slowest #{Float.round(List.last(times), 2)} us, #{n} times")
end

bytes = :binary.copy(<<1>>, 256)
show.("Card.buffer with 256 bytes", 2000, fn -> Card.buffer(bytes) end)
show.("Card.buffer(256)", 2000, fn -> Card.buffer(256) end)
small = Card.buffer(bytes)
show.("Card.write with 256 bytes", 2000, fn -> :ok = Card.write(small, bytes) end)
show.("Card.read with 256 bytes", 2000, fn -> <<_::binary-256>> = Card.read(small) end)

{list, _} = Vole.CardShaders.chain()
{first, :ok} = :timer.tc(fn -> Vole.scene(list) end)
IO.puts("the first Vole.scene of example 4: #{first} us")
show.("Vole.scene of example 4 again", 1000, fn -> :ok = Vole.scene(list) end)
{1920, 1080, _} = Vole.read()
IO.puts("the passes on the card in us: #{inspect(Card.times())}")

:ok = Vole.scene([{:render, []}], live: [0.0, {1.0, 2.0}])
show.("Card.live with 16 bytes", 100_000, fn -> :ok = Card.live([1.0, {1.0, 2.0}]) end)
IO.puts("in use at the end: #{inspect(Card.stats())}")
Vole.close()
