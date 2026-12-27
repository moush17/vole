# This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)

defmodule SpeedTest do
  # What a picture costs the program, in reductions and collections of its memory and not in time.
  use ExUnit.Case
  alias Vole.Drawing

  @skip Vole.TestSetup.skip()

  defp reductions(fun) do
    {_, from} = Process.info(self(), :reductions)
    fun.()
    {_, to} = Process.info(self(), :reductions)
    to - from
  end

  @tag skip: @skip
  test "an image with many bytes makes the program clean its memory no more often than a small one" do
    Vole.TestSetup.no_demo()
    start_supervised!({Vole, window: false})
    me = self()
    cleaned = fn side ->
      image = Vole.Card.image({side, side, :binary.copy(<<0, 0, 0, 255>>, side * side)}, mipmaps: true)
      items = for x <- 1..200, do: {:image, x, 0, 16, 16, image, [part: {0, 0, 8, 8}]}
      Task.await(Task.async(fn ->
        :erlang.trace(self(), true, [:garbage_collection, tracer: me])
        Drawing.make(items)
        :erlang.trace(self(), false, [:garbage_collection])
        :erlang.trace_delivered(self())
        receive do {:trace_delivered, _, _} -> :ok end
      end))
      Vole.Card.free(image)
      count(0)
    end
    assert cleaned.(1024) <= cleaned.(16) + 5
  end
  defp count(n), do: (receive do {:trace, _, :gc_minor_start, _} -> count(n + 1); {:trace, _, _, _} -> count(n) after 0 -> n end)

  @tag skip: @skip
  test "a page with ten times the letters in the same rows costs nearly the same to move" do
    start_supervised!({Vole, window: false})
    font = Vole.Text.font!(Path.join(__DIR__, "fonts/DejaVuSans.ttf"))
    cost = fn letters ->
      layout = Vole.Text.layout(String.duplicate(String.duplicate("a", letters) <> "\n", 40), font: font, size: 12, line: 15)
      show = fn y -> :ok = Vole.show([{:layout, 0, y, layout, "000000", []}]) end
      # The draw is a message of Vole to itself, so it is over when the next message has its answer.
      all = fn -> :sys.suspend(Vole); {_, n} = Process.info(Process.whereis(Vole), :reductions); :sys.resume(Vole); n end
      for y <- 1..5, do: show.(y)
      vole = all.()
      own = reductions(fn -> for(y <- 6..25, do: show.(y)) end)
      {div(own, 20), div(all.() - vole, 20)}
    end
    {{few, vole_few}, {many, vole_many}} = {cost.(15), cost.(150)}
    IO.puts("speed: a page of 600 letters costs #{few} reductions and #{vole_few} in Vole to move, and one of 6,000 costs #{many} and #{vole_many}")
    assert many <= 1.5 * few and vole_many <= 1.5 * vole_few
  end

  test "four places with the same scale cost less than two alone, and the largest scale is right" do
    places = fn list -> for(s <- list, into: <<>>, do: <<1.0::float-little-32, 2.0::float-little-32, 0.0::float-little-32, s::float-little-32>>) end
    limit = &Drawing.many(&1, [scale: nil, own: false], nil).limit
    for list <- [[], [2.0], [1.0, 1.0, 1.0, 1.0, 3.0], [1.0, 1.0, 1.0, 1.0, -4.0, 1.0, 1.0, 1.0], [0.5, 2.0e7, 0.25, 1.5, 1.0, 1.0]] do
      assert limit.(places.(list)) == list |> Enum.map(&abs/1) |> Enum.filter(&(&1 < 1.0e7)) |> Enum.max(fn -> 0.0 end)
    end
    same = places.(List.duplicate(1.0, 40_000))
    assert reductions(fn -> limit.(same) end) < 20_000
  end
end
