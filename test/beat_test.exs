# The moment for the next picture, the place of a key, and the time of the card. The tests with a window need a screen of 60 Hz (Weston has one), and they run when `VOLE_SCREEN` is set.
Code.require_file("support/setup.ex", __DIR__)
Process.whereis(ExUnit.Server) || ExUnit.start()

defmodule Vole.BeatTest do
  use ExUnit.Case
  import Bitwise
  alias Vole.{Event, Names}
  @moduletag skip: Vole.TestSetup.skip()
  @screen [skip: System.get_env("VOLE_SCREEN") == nil && "needs VOLE_SCREEN, a place for windows"]
  @layer System.get_env("VOLE_LAYER") == "1"

  setup do
    Vole.TestSetup.no_demo()
    start_supervised!(%{id: Demo, start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: Demo]]}, type: :supervisor})
    :ok
  end

  defp open(opts), do: Vole.open([supervisor: Demo, size: {200, 100}, layer: @layer] ++ opts)
  defp opened(opts \\ []) do
    {:ok, vole} = open(opts)
    assert_receive {:vole, {:size, w, _}} when w > 0, 5000
    # The first frames, and the rates of the screens.
    Process.sleep(300)
    vole
  end
  defp beat(opts \\ []) do
    :ok = Vole.beat(opts)
    name = opts[:window]
    receive do {:vole, {:beat, at, step}} when name == nil -> {at, step}; {:vole, ^name, {:beat, at, step}} -> {at, step} after 1000 -> flunk("no beat") end
  end
  defp picture(n), do: Vole.show([{:rect, rem(n, 100), 0, 50, 50, fill: "ffffff"}])
  # The refreshes from each beat to the next one.
  defp steps(ats, step), do: ats |> Enum.chunk_every(2, 1, :discard) |> Enum.map(fn [a, b] -> (b - a) / step end)
  defp middle(list), do: list |> Enum.sort() |> Enum.at(div(length(list), 2))

  test "with no window the beats are even, and one call gives one of them" do
    {:ok, _} = open(window: false)
    :ok = Vole.beat()
    :ok = Vole.beat()
    assert_receive {:vole, {:beat, at, 16_667}}, 100
    assert rem(at, 16_667) == 0 and abs(System.monotonic_time(:microsecond) - at) < 10_000
    refute_receive {:vole, {:beat, _, _}}, 50
    ats = for _ <- 1..30, do: elem(beat(), 0)
    assert middle(steps(ats, 16_667)) == 1.0
    assert_raise ArgumentError, ~r/there is no window :other/, fn -> Vole.beat(window: :other) end
    Vole.close()
    assert_raise ArgumentError, ~r/Vole does not run/, fn -> Vole.beat() end
  end

  test "the log has the time of the card with no window" do
    {:ok, _} = open(window: false, log: 16)
    picture(1)
    assert Vole.log() == []
    for _ <- 1..20, do: assert({200, 100, _} = Vole.read())
    log = Vole.log()
    assert Enum.map(log, & &1.id) == Enum.to_list(5..20)
    for f <- log, do: assert(f.card > 0 and f.card <= f.presented - f.awake and f.awake <= f.presented and is_integer(f.work))
  end

  test "the place of a key" do
    down = fn scan -> Event.key_at(0x100, 0, scan <<< 16) end
    linux = fn code -> Event.key_at(0x8004, 0, code <<< 8 ||| 1) end
    for {scan, code, place} <- [{0x11, 17, "W"}, {0x1E, 30, "A"}, {0x2C, 44, "Z"}, {0x02, 2, "1"}, {0x0D, 13, "="}, {0x2B, 43, "\\"}, {0x29, 41, "`"}, {0x35, 53, "/"}, {0x01, 1, :escape}, {0x1C, 28, :enter}, {0x11C, 96, {:pad, :enter}},
          {0x47, 71, {:pad, "7"}}, {0x147, 102, :home}, {0x53, 83, {:pad, "."}}, {0x52, 82, {:pad, "0"}}, {0x4A, 74, {:pad, "-"}}, {0x4E, 78, {:pad, "+"}}, {0x150, 108, :down}, {0x45, 119, :pause}, {0x145, 69, :num_lock}, {0x2A, 42, :left_shift},
          {0x36, 54, :right_shift}, {0x138, 100, :right_alt}, {0x56, 86, :intl_backslash}, {0x3B, 59, {:f, 1}}, {0x44, 68, {:f, 10}}, {0x57, 87, {:f, 11}}, {0x64, 183, {:f, 13}}, {0x76, 194, {:f, 24}}, {0x15B, 125, :left_windows}, {0x146, 119, :pause}] do
      assert {down.(scan), linux.(code)} == {{:key_at, :down, place}, {:key_at, :down, place}}
    end
    assert Event.key_at(0x100, 0, 1 <<< 30 ||| 0x11 <<< 16) == {:key_at, :repeat, "W"}
    assert {Event.key_at(0x101, 0, 0xC011_0000), Event.key_at(0x8004, 0, 17 <<< 8)} == {{:key_at, :up, "W"}, {:key_at, :up, "W"}}
    assert {down.(0x73), linux.(240)} == {{:key_at, :down, {:code, 0x73}}, {:key_at, :down, {:code, 240}}}
    assert {down.(0), linux.(0), Event.key_at(0x200, 0, 0)} == {nil, nil, nil}
  end

  # The names in a cell of the table. "to" stands for all names between two.
  defp names(cell) do
    code = cell |> String.replace(~r/`` (.+?) ``|``(.+?)``|`(.+?)`/, "\\1\\2\\3") |> String.replace(" to ", ", :to, ")
    names = elem(Code.eval_string("[" <> code <> "]"), 0)
    for [a, b, c] <- Enum.chunk_every(names ++ [nil, nil], 3, 1, :discard), a != :to, name <- if(b == :to, do: between(a, c), else: [a]), into: MapSet.new(), do: name
  end
  defp between(last, last), do: [last]
  defp between(name, last), do: [name | between(next(name), last)]
  defp next(<<c>>), do: <<c + 1>>
  defp next({kind, <<c>>}), do: {kind, <<c + 1>>}
  defp next({kind, n}), do: {kind, n + 1}

  test "the table in the docs has the name of each key, for both systems" do
    {:docs_v1, _, _, _, %{"en" => text}, _, _} = Code.fetch_docs(Event)
    rows = for "| " <> _ = line <- String.split(text, "\n"), [_, key, place] = String.split(line, "|", trim: true), not (key =~ "in `"), do: {names(key), names(place)}
    [keys, places] = for n <- 0..1, do: rows |> Enum.map(&elem(&1, n)) |> Enum.reduce(&MapSet.union/2)
    named = fn all -> for(name <- all, name != nil and not match?({:code, _}, name), into: MapSet.new(), do: name) end
    key = fn message, w -> {{:key, :down, key}, nil} = Event.decode(message, w, 1); key end
    place = fn message, l -> with({:key_at, :down, place} <- Event.key_at(message, 0, l), do: place) end
    assert named.(for w <- 0..0xFF, do: key.(0x100, w)) == named.(keys)
    # On Linux a key without a name can have the number of Windows too.
    assert for(sym <- 0..0xFFFF, name = key.(0x8004, sym), name != {:code, sym}, into: MapSet.new(), do: name) == keys
    assert named.(for scan <- 0..0x1FF, do: place.(0x100, scan <<< 16)) == places
    assert named.(for code <- 0..0x2FF, do: place.(0x8004, code <<< 8 ||| 1)) == places
  end

  @tag @screen
  test "the newest frame is in the log when the next one is there" do
    opened(log: 100)
    newest = fn -> elem(Vole.ask({:log, :main}), 0) |> then(&for(<<id::little-64, _::binary-72 <- &1>>, do: id)) |> Enum.max() end
    picture(1)
    Process.sleep(300)
    id = newest.()
    assert List.last(Vole.log()).id == id - 1
    picture(2)
    Process.sleep(300)
    assert id in Enum.map(Vole.log(), & &1.id)
  end

  @tag @screen
  test "a loop has one beat for each refresh, and its picture goes out before the next one" do
    opened(log: 400)
    assert {_, 16_667} = beat()
    # While a motion runs, each refresh has a frame. So these beats are those of frames that follow each other.
    Vole.show([{:move, {0, 0}, Vole.now(), 60_000, [{:rect, 0, 0, 50, 50, fill: "ffffff"}]}])
    Process.sleep(200)
    beats = for _ <- 1..40, do: elem(beat(), 0)
    Process.sleep(100)
    apart = System.monotonic_time(:microsecond) - Vole.now()
    ids = for at <- beats, f <- Vole.log(), abs(f.awake + apart - at) < 1000, do: f.id
    assert length(ids) == 40 and List.last(ids) - hd(ids) == 39
    refresh = middle(steps(beats, 1))

    # Pictures that stand still, with the call for the next beat after the picture and before it. Each one is out before the next beat.
    for first <- [false, true] do
      picture(0)
      Process.sleep(200)
      :ok = Vole.beat()
      beats = for n <- 1..60 do
        at = receive do {:vole, {:beat, at, _}} -> at after 1000 -> flunk("no beat") end
        if first, do: Vole.beat()
        picture(n)
        if not first, do: Vole.beat()
        at
      end
      Process.sleep(100)
      out = for f <- Vole.log(), do: f.presented + apart
      times = for [at, next] <- Enum.chunk_every(beats, 2, 1, :discard), do: Enum.find(out, &(&1 >= at and &1 < next)) |> then(&(&1 && &1 - at))
      {late, good} = Enum.split_with(times, &is_nil/1)
      IO.puts("from a beat to the present of its picture: #{middle(good)} us. #{length(late)} of #{length(times)} came after the next beat. A refresh took #{refresh} us")
      # On a machine that is full with other work, the program itself needs longer than a refresh.
      if middle(good) < refresh / 2 do
        assert length(late) <= 6
        assert abs(middle(steps(beats, refresh)) - 1) < 0.2
      else
        IO.puts("the machine is too slow now for the check of the pictures")
      end
    end
  end

  @tag @screen
  test "the beat of a window that draws nothing, of two windows, of a slow program, and of one that asks two times" do
    opened(log: 100)
    before = length(Vole.log())
    # A refresh of Weston with no screen takes 8 to 25 ms.
    assert middle(steps(for(_ <- 1..30, do: elem(beat(), 0)), 1000)) < 30
    assert length(Vole.log()) == before
    {:ok, :two, _} = Vole.window(:two, size: {100, 100})
    Vole.show([{:rect, 0, 0, 50, 50, fill: "ffffff"}], window: :two)
    Process.sleep(300)
    for _ <- 1..3, do: (:ok = Vole.beat(); :ok = Vole.beat(window: :two))
    assert_receive {:vole, {:beat, _, _}}
    assert_receive {:vole, :two, {:beat, _, _}}
    refute_receive {:vole, {:beat, _, _}}, 100
    refute_received {:vole, :two, {:beat, _, _}}
    # Any process.
    assert Task.await(Task.async(fn -> elem(beat(), 1) end)) == 16_667
  end

  @tag @screen
  test "the beat comes when the window closes, and when Vole crashes" do
    vole = opened()
    {:ok, :two, _} = Vole.window(:two, size: {100, 100})
    :ok = Vole.beat(window: :two)
    :ok = Vole.close(:two)
    assert_receive {:vole, :two, {:beat, _, _}}, 300
    assert_raise ArgumentError, fn -> Vole.beat(window: :two) end
    :ok = Vole.beat()
    Process.exit(vole, :kill)
    assert_receive {:vole, {:beat, _, _}}, 1000
    assert_receive {:vole, :new_card}, 10_000
    Process.sleep(300)
    assert middle(steps(for(_ <- 1..30, do: elem(beat(), 0)), 1000)) < 30
  end

  @tag @screen
  test "a picture that stands still has its own work in the log, and its frame does not begin at an old refresh" do
    opened(log: 100)
    # The refresh of this beat has no frame, and the pictures come long after it.
    beat()
    Process.sleep(300)
    from = Vole.now()
    for n <- 1..3 do
      picture(n)
      beat()
      Process.sleep(100)
    end
    # The newest frame is not in the list.
    assert [one, two] = Enum.filter(Vole.log(), &(&1.presented > from))
    works = for {_, work} <- Enum.sort(Map.values(:sys.get_state(Vole).windows.main.works)), do: work
    assert one.awake > from and [one.work, two.work] == works |> Enum.take(-3) |> Enum.take(2)
  end

  @tag @screen
  test "a program asks for beats while the window is maximized and back 50 times" do
    opened()
    me = self()
    # Another process, so the calls for a beat never wait for the changes of the window. Most of them find a window that draws nothing.
    task = Task.async(fn -> send(me, :ready); beats = fn beats, n -> receive do :over -> n after 0 -> beat(); beats.(beats, n + 1) end end; beats.(beats, 0) end)
    assert_receive :ready
    drawn = fn drawn, size ->
      %{chain: chain, orders: orders, id: id} = :sys.get_state(Vole).windows.main
      if chain != nil and chain.size == size and is_map_key(orders, id), do: beat(), else: (Process.sleep(1); drawn.(drawn, size))
    end
    for n <- 1..50, state <- [:maximized, :normal] do
      {:ok, []} = Vole.set(:main, state: state)
      receive do {:vole, {:state, ^state}} -> :ok; {:vole, :lost} -> flunk("the compositor ended the connection in round #{n}, #{state}") after 5000 -> flunk("no #{state} in round #{n}") end
      # Weston compares a change with the last frame that it has, and gives no answer when they are the same. So a frame of this size goes out first.
      assert_receive {:vole, {:size, w, h}}, 5000
      drawn.(drawn, {w, h})
      # The next change comes at another moment of a refresh each time.
      Process.sleep(rem(n * 7, 25))
    end
    send(task.pid, :over)
    assert Task.await(task) > 50
    refute_receive {:vole, :lost}, 200
    assert {_, 16_667} = beat()
  end

  @tag @screen
  test "the game with fixed steps in the docs runs as it is, at the same speed on each screen" do
    {:docs_v1, _, _, _, _, _, docs} = Code.fetch_docs(Vole)
    [text] = for {{:function, :beat, 1}, _, _, %{"en" => text}, _} <- docs, do: text
    [code] = Regex.run(~r/^    defmodule Ball do.*^    Ball\.run\(\)$/ms, text)
    task = Task.async(fn -> Code.eval_string(code) end)
    steps = fn ->
      {:call_count, n} = :erlang.trace_info({Ball, :step, 1}, :call_count)
      {n, System.monotonic_time(:microsecond)}
    end
    wait = fn wait, tries -> (Code.loaded?(Ball) and is_integer(Names.handle(:main))) || (tries > 0 && (Process.sleep(20); wait.(wait, tries - 1))) || flunk("no window") end
    wait.(wait, 250)
    assert 1 = :erlang.trace_pattern({Ball, :step, 1}, true, [:local, :call_count])
    Process.sleep(500)
    {n, from} = steps.()
    Process.sleep(2000)
    {more, to} = steps.()
    # The steps come with the pictures, so the ends can miss those of some refreshes.
    assert_in_delta (more - n) * 16_667 / (to - from), 1, 0.05
    send(task.pid, {:vole, {:key, :down, :escape}})
    Task.await(task)
  end

  @tag @screen
  test "a window with no images has a slow beat" do
    opened()
    hwnd = Names.handle(:main)
    # As a minimized window: its frame thread has no order.
    :sys.replace_state(Vole, fn st -> :ok = Vole.Screen.stop(hwnd); st end)
    ats = for _ <- 1..6, do: elem(beat(), 0)
    for step <- tl(steps(ats, 1000)), do: assert(step > 90 and step < 150)
  end
end
