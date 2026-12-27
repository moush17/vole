defmodule Vole.Pad do
  @moduledoc """
  Gamepads, with or without a window.

  `start_link/2` starts a process that sends the events of all pads to a listener, on Windows and on Linux.

      Vole.Pad.start_link(self())
      receive do
        {:vole, {:pad, 0, :on, "Xbox Wireless Controller"}} -> :ok
        {:vole, {:pad, 0, :down, :south}} -> :jump
        {:vole, {:pad, 0, :axis, :left_x, v}} -> v
      end

  | Event | What |
  |---|---|
  | `{:vole, {:pad, n, :on, name}}` | the pad `n` is there. `name` is a text, for a person to read. After it come the buttons that are down and the axes that are not at 0 |
  | `{:vole, {:pad, n, :off}}` | it is gone. Before it, each button that was down comes up, and each axis goes to 0 |
  | `{:vole, {:pad, n, :down, button}}`, `{:vole, {:pad, n, :up, button}}` | a button |
  | `{:vole, {:pad, n, :axis, axis, value}}` | a stick or a trigger moved |

  `n` is the lowest free number from 0 on. So one pad that goes away and comes back has the same number, also in another socket.

  The name of a button is its place, not its letter:

  - `:south`, `:east`, `:west`, `:north`: the four buttons at the right. `:south` is A on an Xbox pad, the cross on a PlayStation pad and B on a Nintendo pad.
  - `:up`, `:down`, `:left`, `:right`: the cross at the left.
  - `:left_shoulder`, `:right_shoulder`: the upper buttons at the back. The lower ones are the triggers, which are axes.
  - `:back`, `:start`: the small buttons at the left and at the right of the middle. `:guide` is the one with the sign of the maker.
  - `:left_stick`, `:right_stick`: a press on the stick.
  - `{:button, number}`: a button that the system gives no such place, with its number in the system.

  | Axis | Value |
  |---|---|
  | `:left_x`, `:right_x` | -1.0 is left, 1.0 is right |
  | `:left_y`, `:right_y` | -1.0 is up, 1.0 is down, as y in a window |
  | `:left_trigger`, `:right_trigger` | 0.0 is free, 1.0 is pressed. Only these two values when the pad has a button there |
  | `{:axis, number}` | -1.0 to 1.0, an axis that the system gives no such place |

  A stick that nobody touches is seldom at 0. So a stick that is nearer to its middle than the dead zone is at 0.0 and 0.0. Out of it the values are those of the system, with no change.

  Vole looks for new pads each second. An axis sends at most one event in 4 ms, with its last value. A listener that has more than 1000 messages waiting gets no events.
  When it has fewer, it gets what changed since then: the last value of each axis, and one press of a button that went down and up.
  The pads also work while no window of the program is in front. `Vole.Event` has the events of a window.

  ## Windows

  The pads come from XInput, so only pads of the Xbox kind are there, and four at most. Their name is always `"Xbox controller"`, and Windows keeps `:guide` for itself.
  XInput has no events, so Vole asks for the state about each 5 ms while a pad is there. That takes about 4 % of one core. For this time the waits of the whole BEAM are finer than the 15.6 ms that Windows has at the start.

  ## Linux

  The pads come from `/dev/input/js*`, so the kernel needs its part `joydev`. Most systems let each user read these files. Where that is not so, the log says it one time for each file.
  A container needs the folder `/dev/input` for them.
  The places come from the kernel. An old or cheap pad, a wheel or a flight stick can have none for its buttons, and then they are `{:button, number}`. Vole has no list of such pads.
  """
  use GenServer, restart: :transient

  # Milliseconds between two groups of events, and between two looks for new pads.
  @often 4
  @seldom 1000
  # A listener with more messages than this gets none, and the next look at its mailbox is so many milliseconds later.
  @full 1000
  @later 50
  @dead 0.2
  @axes Map.new([:left_x, :left_y, :right_x, :right_y, :left_trigger, :right_trigger], &{&1, 0.0})

  @doc """
  Starts the process for `listener`, a pid. It ends with the listener, and it has a link to the caller.

  - `dead: #{@dead}`: the dead zone of both sticks, as a part of the way from the middle to the edge. From 0 to 1, and with 0 there is none.
  """
  # The tests also give `system:` with a module of `lib/vole/pad`, and its options.
  def start_link(listener, opts \\ []) when is_pid(listener) do
    opts = Vole.Options.check!(opts, [:system, :dev, :sys, :ask, :fine, dead: @dead])
    dead = opts[:dead]
    is_number(dead) and dead >= 0 and dead <= 1 || raise ArgumentError, "dead: is a number from 0 to 1, not #{inspect(dead)}"
    system = opts[:system] || case :os.type() do
      {:win32, _} -> Vole.Pad.Windows
      {:unix, :linux} -> Vole.Pad.Linux
      _ -> raise "gamepads are for Windows and Linux only"
    end
    GenServer.start_link(__MODULE__, {listener, dead, system, opts})
  end

  @doc """
  All pads as they are now, for a game that reads them in each frame: `%{0 => %{name: "Xbox Wireless Controller", down: [:south], axes: %{left_x: 0.5, left_y: 0.0, ...}}}`.
  `axes` always has the six named ones, and the dead zone counts here too. A press that is shorter than a frame is only in the events.
  """
  def state(pid) do
    GenServer.call(pid, :state)
  catch
    :exit, _ -> raise ArgumentError, "there is no answer from #{inspect(pid)}. It is gone, or it is not the process of Vole.Pad.start_link/2, which starts a new one"
  end

  @impl true
  def init({listener, dead, system, opts}) do
    # For the ports of Linux, and so that the files close in order.
    Process.flag(:trap_exit, true)
    {:ok, %{listener: listener, life: Process.monitor(listener), dead: dead, system: system, own: system.new(opts), pads: %{}, shown: %{}, changed: false, paced: false}, {:continue, :look}}
  end

  @impl true
  def handle_continue(:look, st) do
    Process.send_after(self(), :look, @seldom)
    {:noreply, take(st, st.system.look(st.own))}
  end

  @impl true
  def handle_call(:state, _, st), do: {:reply, Map.new(st.pads, fn {n, p} -> {n, p |> view(st.dead) |> Map.take([:name, :down, :axes]) |> Map.update!(:down, &MapSet.to_list/1)} end), st}

  @impl true
  def handle_info(:look, st), do: handle_continue(:look, st)
  def handle_info(:pace, st), do: {:noreply, pace(%{st | paced: false})}
  def handle_info({:DOWN, life, _, _, _}, %{life: life} = st), do: {:stop, :normal, st}
  def handle_info(message, st), do: {:noreply, take(st, st.system.info(message, st.own))}

  @impl true
  def terminate(_, st), do: st.system.close(st.own)

  defp take(st, {[], own}), do: %{st | own: own}
  defp take(st, {events, own}), do: pace(%{st | own: own, changed: true, pads: Enum.reduce(events, st.pads, &event/2)})

  # The first news goes out at once, and what comes in the next 4 ms goes out together after them.
  defp pace(%{changed: true, paced: false} = st) do
    full = full?(st.listener)
    Process.send_after(self(), :pace, if(full, do: @later, else: @often))
    %{if(full, do: st, else: tell(st)) | paced: true}
  end
  defp pace(st), do: st

  defp full?(pid) when node(pid) == node(), do: match?({_, n} when n > @full, Process.info(pid, :message_queue_len))
  defp full?(_), do: false

  # What the modules of `lib/vole/pad` say. `key` is their name of a pad.
  defp event({:on, key, name}, pads) do
    n = Enum.find(Stream.iterate(0, & &1 + 1), &not is_map_key(pads, &1))
    Map.put(pads, n, %{id: make_ref(), key: key, name: name, down: MapSet.new(), axes: @axes, short: MapSet.new()})
  end
  defp event({:off, key}, pads), do: Map.reject(pads, fn {_, p} -> p.key == key end)
  defp event({:axis, key, axis, v}, pads), do: change(pads, key, &put_in(&1.axes[axis], v))
  defp event({:button, key, button, on}, pads) do
    change(pads, key, fn p ->
      if (button in p.down) == on, do: p, else: %{p | down: if(on, do: MapSet.put(p.down, button), else: MapSet.delete(p.down, button)), short: MapSet.put(p.short, button)}
    end)
  end
  defp change(pads, key, work) do
    {n, pad} = Enum.find(pads, fn {_, p} -> p.key == key end)
    Map.put(pads, n, work.(pad))
  end

  # A pad as the listener sees it.
  defp view(pad, dead), do: %{pad | axes: pad.axes |> middle(:left_x, :left_y, dead) |> middle(:right_x, :right_y, dead)}
  defp middle(axes, x, y, dead), do: if(:math.sqrt(axes[x] ** 2 + axes[y] ** 2) < dead, do: %{axes | x => 0.0, y => 0.0}, else: axes)

  # The listener gets the difference between what it knows and what is there now.
  defp tell(st) do
    new = Map.new(st.pads, fn {n, p} -> {n, view(p, st.dead)} end)
    for n <- Enum.uniq(Map.keys(st.shown) ++ Map.keys(new)), event <- news(st.shown[n], new[n]), do: send(st.listener, {:vole, Tuple.insert_at(Tuple.insert_at(event, 0, n), 0, :pad)})
    %{st | shown: new, changed: false, pads: Map.new(st.pads, fn {n, p} -> {n, %{p | short: MapSet.new()}} end)}
  end

  defp news(%{id: id} = old, %{id: id} = new) do
    buttons = for b <- MapSet.union(MapSet.union(old.down, new.down), new.short), step <- steps(b in old.down, b in new.down, b in new.short), do: {step, b}
    buttons ++ for {axis, v} <- new.axes, v != Map.get(old.axes, axis, 0.0), do: {:axis, axis, v}
  end
  defp news(nil, new), do: [{:on, new.name} | news(free(new), new)]
  defp news(old, nil), do: news(old, free(old)) ++ [{:off}]
  defp news(old, new), do: news(old, nil) ++ news(nil, new)
  defp free(pad), do: %{pad | down: MapSet.new(), short: MapSet.new(), axes: Map.new(pad.axes, fn {axis, _} -> {axis, 0.0} end)}

  defp steps(false, true, _), do: [:down]
  defp steps(true, false, _), do: [:up]
  defp steps(false, false, true), do: [:down, :up]
  defp steps(true, true, true), do: [:up, :down]
  defp steps(_, _, _), do: []
end
