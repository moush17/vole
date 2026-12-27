# This file also runs without mix. The rules and one picture of demo/game.exs.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)
argv = System.argv()
System.argv(["load"])
Code.require_file("../demo/game.exs", __DIR__)
System.argv(argv)

defmodule GameTest do
  use ExUnit.Case

  @skip Vole.TestSetup.skip()
  @moment 8333
  # A sea of sand with rocks at its edge, and nothing in it.
  defp sea(more \\ %{}) do
    map = for y <- 0..199, x <- 0..199, into: <<>>, do: if(x in [0, 199] or y in [0, 199], do: <<4>>, else: <<0>>)
    struct!(Game, Map.merge(%{map: map}, more))
  end
  defp shark(at), do: %{at: at, old: at, turn: 0.0, fear: 0}
  # A key comes as its letter and as its place, as from the window.
  defp press(game, key), do: with(%{} = game <- Game.event(game, {:key, :down, key}), do: Game.event(game, {:key_at, :down, key}))

  test "a step has one length, however often the program asks" do
    game = press(sea(), :right)
    often = Enum.reduce(1..100, game, &Game.advance(&2, &1 * 1000))
    seldom = Enum.reduce(1..5, game, &Game.advance(&2, &1 * 20_000))
    assert often.step == 12 and often.at == 12 * @moment
    assert {often.step, often.ship, often.at} == {seldom.step, seldom.ship, seldom.at}
    assert elem(often.ship, 0) > 3200 and elem(often.ship, 1) == 3200
    # After a long stop it does one step.
    assert %{step: 1, at: 9_000_000} = Game.advance(sea(), 9_000_000)
    # It stops at the rocks.
    wall = Enum.reduce(1..100, %{game | ship: {6300.0, 3200.0}}, &Game.advance(&2, &1 * 10 * @moment))
    assert elem(wall.ship, 0) > 6330 and elem(wall.ship, 0) <= 6368 - 20
  end

  test "a shark comes, and a wave drives it away" do
    game = sea(%{sharks: [shark({3500.0, 3200.0})]})
    far = fn game -> elem(hd(game.sharks).at, 0) - 3200 end
    run = fn game, from -> Enum.reduce(from..(from + 9), game, &Game.advance(&2, &1 * 12 * @moment)) end
    near = run.(%{game | sharks: [%{shark({3500.0, 3200.0}) | turn: :math.pi()}]}, 1)
    assert far.(near) < 150
    assert far.(near |> press(:space) |> run.(11) |> run.(21)) > 300
  end

  test "three bites end the game, P starts again, and Q ends the program only in the pause" do
    bite = fn game -> Game.advance(%{game | sharks: [shark(game.ship)], safe: 0}, game.at + @moment) end
    assert %{lives: 2, state: :play, safe: 240} = game = bite.(sea())
    # For two seconds nothing bites.
    assert %{lives: 2} = Game.advance(%{game | sharks: [shark(game.ship)]}, game.at + @moment)
    assert %{lives: 0, state: :over} = over = game |> bite.() |> bite.()
    assert %{step: step} = Game.advance(over, over.at + 10 * @moment)
    assert step == over.step
    assert %{lives: 3, state: :play, score: 0, sharks: [_ | _], pearls: [_ | _]} = again = press(over, "P")
    assert %{state: :pause} = pause = again |> press("Q") |> press("P")
    assert press(pause, "Q") == nil and press(pause, "P").state == :play
    # The window without the focus gets no end of a key.
    assert %{state: :pause, keys: keys} = again |> press("D") |> Game.event({:focus, false})
    assert MapSet.size(keys) == 0
    pearl = Game.advance(sea(%{pearls: [{3200.0, 3200.0}, {900.0, 900.0}]}), @moment)
    assert %{score: 1, pearls: [_, {900.0, 900.0}]} = pearl
    # Its bubbles also come in the step of the tail.
    assert length(Game.advance(sea(%{step: 5, pearls: [{3200.0, 3200.0}]}), @moment).bubbles) == 13
    # A new shark starts where it is, and nothing of the last game stays.
    new = press(sea(%{state: :over, wave: {1.0, 1.0, 50.0}, safe: 99}), "P")
    assert Enum.all?(new.sharks, &(&1.old == &1.at)) and new.wave == {0.0, 0.0, 0.0} and new.safe == 0
  end

  @tag skip: @skip
  test "a picture with tiles, fish that the card moves, and the pause" do
    Vole.TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: GameTest.S)
    font = Path.join(__DIR__, "fonts/DejaVuSans.ttf")
    {:ok, _} = Vole.open(supervisor: GameTest.S, window: false, size: {320, 200}, layer: System.get_env("VOLE_LAYER") == "1", fonts: %{reg: font, bold: font})
    log = ExUnit.CaptureLog.capture_log(fn ->
      game = Game.new() |> Game.event({:size, 320, 200})
      look = fn game ->
        Vole.Card.live(Game.live(game))
        :ok = Vole.show(Game.picture(game, 0))
        {320, 200, pixels} = Vole.read()
        pixels
      end
      game = %{game | sharks: [], pearls: [], at: game.at - 1_000_000}
      first = look.(game)
      # Most of it is sand in the light of the lamp.
      assert length(for(<<r, g, b, _ <- first>>, r > g and g > b, do: r)) > 40_000
      # The fish of the card swim when the game does its steps, and not without one.
      next = look.(%{game | step: game.step + 8})
      assert next != first and look.(%{game | step: game.step + 8}) == next
      assert look.(%{game | step: game.step + 8, state: :pause}) != next
      # They do all of the 12 steps that the game can do for one picture.
      fish = fn step ->
        look.(%{game | step: step})
        bytes = Vole.Card.read(game.art.fish)
        for <<x::float-little-32, y::float-little-32, _::binary-40 <- binary_part(bytes, 0, 4800)>>, do: {x, y}
      end
      far = for {{x, y}, {u, v}, i} <- Enum.zip([fish.(24), fish.(36), 0..99]), do: :math.sqrt((u - x) ** 2 + (v - y) ** 2) / (0.5 + 0.9 * :math.fmod(i * 0.618034, 1))
      assert_in_delta far |> Enum.sort() |> Enum.at(50), 12, 0.5
    end)
    refute log =~ "Vulkan's test layer"
    refute log =~ "[error]"
    Vole.close()
  end

  @tag skip: @skip
  test "the game of the guide" do
    Vole.TestSetup.no_demo()
    [_, code] = Regex.run(~r/# A game.*?```elixir\n(.*?)```/s, File.read!(Path.join(__DIR__, "../guides/game.md")))
    [{walk, _}] = Code.compile_string(code)
    main = fn -> Task.async(fn -> walk.main(window: false, fonts: %{}) end) end
    game = main.()
    look = fn -> Process.sleep(300); {_, _, pixels} = Vole.read(); pixels end
    wait = fn wait, n -> if Process.whereis(Vole) && look.() |> :binary.at(3) == 255, do: :ok, else: (n > 0 || flunk("no picture"); Process.sleep(100); wait.(wait, n - 1)) end
    wait.(wait, 30)
    first = look.()
    # Tiles in two colors and the figure, with nothing between them.
    assert Enum.all?(for(<<_, _, _, a <- first>>, do: a), &(&1 == 255))
    send(game.pid, {:vole, {:key, :down, :right}})
    assert look.() != first
    send(game.pid, {:vole, :close})
    Task.await(game)
    refute Process.whereis(Vole)
    # The supervisor ends with the game, a moment later.
    Enum.find(1..500, fn _ -> Process.whereis(Walk.Supervisor) == nil || Process.sleep(10) != :ok end)
    # Without a card there is no Vole any more, so the loop ends.
    game = main.()
    wait.(wait, 30)
    gone = Process.monitor(Vole)
    send(game.pid, {:vole, :lost})
    assert Task.await(game) == :ok
    assert_receive {:DOWN, ^gone, _, _, _}, 10_000
  end
end
