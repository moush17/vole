defmodule Vole.Access do
  @moduledoc false
  # The programs that read a window to a person who does not see it. `Vole.access/2` and `Vole.say/2` are the calls for a program, and they have the docs.
  # One process has the trees of all windows. It lives on when `Vole` crashes, and neither `Vole` nor the program waits for it.
  # A module for each system talks to the readers: `Vole.Access.Linux` over AT-SPI and `Vole.Access.Windows` over UI Automation. The tests ask both as a reader does, and no person with a real one has tried them yet. Its functions run in this process, one after the other, and must not wait:
  #
  # - `new()`: its state. It can send messages to `self()`, and `event/2` gets them.
  # - `open(state, window)` and `close(state, window)`: a window has this handle now, or it is gone. Both give the new state. After too many crashes, `close/2` also comes with a new state for each window.
  # - `update(state, window, tree, changes)`: a window has this tree now, see `Vole.Access.Tree.next/2`. It comes only between `:on` and `:off`, and for an open window. With `:new`, all of before is gone.
  # - `say(state, window, text)`: a sentence for the person.
  # - `event(state, message)`: each message that this module does not know. It gives `{todo, state}`, and `todo` is a list of `:on` (a reader is there), `:off` (none is there any more) and
  #   `{:ask, number, what}`, where `what` is `:press`, `:focus`, `:show`, `{:value, v}`, `{:select, {from, to}}` or `{:text, text}`.
  #
  # The row `{:access, true}` of the table `Vole` says that a reader is there. So `put/3` costs one look without one, and after a crash of this process each program hears `{:access, :on}` again.
  use GenServer
  alias Vole.Access.{Text, Tree}
  alias Vole.Names

  # After so many crashes in a minute, no reader is there any more. A fault of a reader must not end the program.
  @crashes 2

  defmodule Nobody do
    @moduledoc false
    # A system without readers.
    def new, do: nil
    def open(st, _), do: st
    def close(st, _), do: st
    def update(st, _, _, _), do: st
    def say(st, _, _), do: st
    def event(st, _), do: {[], st}
  end

  @module (case :os.type() do {:unix, :linux} -> Vole.Access.Linux; {:win32, _} -> Vole.Access.Windows; _ -> Nobody end)

  # ---- In the process of the program

  @doc "Is a reader there?"
  def on?, do: :ets.whereis(Vole) != :undefined and :ets.member(Vole, :access)

  @doc false
  def put(name, tree, opts) do
    on = on?()
    if on or (opts != [] and Vole.Options.check!(opts, always: false)[:always]) do
      window = window!(name)
      checked = Tree.check!(tree)
      if on, do: GenServer.cast(__MODULE__, {:put, name, window, pixels(name, tree, checked)})
    end
    :ok
  end

  # The places of a window with `scale:` are in units.
  defp pixels(name, tree, checked), do: with([{_, _, k}] when k != 1 <- :ets.lookup(Vole, {:size, name}), do: Tree.check!(Vole.Units.tree(tree, k)), else: (_ -> checked))

  @doc false
  def say(name, text) do
    if on?() do
      window!(name)
      is_binary(text) and String.valid?(text) || raise ArgumentError, "Vole.say takes UTF-8 text"
      GenServer.cast(__MODULE__, {:say, name, Tree.cut(text)})
    end
    :ok
  end

  # The handle, or nil while the window has none. One that closed is no error while the message about it still waits, as with the other calls.
  defp window!(name) do
    case Names.handle(name) do
      window when is_integer(window) -> window
      nil when name != :main -> Vole.closed?({:access, name}) || raise(ArgumentError, "there is no window #{inspect(name)}"); :gone
      _ -> nil
    end
  end

  # ---- In `Vole`

  @doc false
  # `Vole` has a new `:main`, so the handles of before are gone. Without one, all windows are gone for good.
  def window(window), do: GenServer.cast(__MODULE__, {:window, window})
  @doc false
  # Another window has this handle now, or it has none. After `forget/1`, its name is gone too.
  def open(name, window), do: GenServer.cast(__MODULE__, {:open, name, window})
  @doc false
  def closed(window), do: GenServer.cast(__MODULE__, {:closed, window})
  @doc false
  def forget(name), do: GenServer.cast(__MODULE__, {:forget, name})

  @doc false
  # See `Vole.Route`. The keyboard came to a window or went away: the system looks into `Vole.Names`, where `Vole.Clipboard` put it before this.
  def event({:window, window, m, _, _}, _) when m in [0x0007, 0x0008] do
    with true <- on?(), pid when pid != nil <- Process.whereis(__MODULE__), do: send(pid, {:active, window})
    :pass
  end
  # `event` is `:on`, `:off` or what `asked/3` gives.
  def event({:window, window, :access, event}, st) do
    event = if(is_atom(event), do: {:access, event}, else: Tuple.insert_at(event, 0, :access))
    {:done, for({name, %{hwnd: ^window}} <- st.windows, do: {name, event})}
  end
  def event(_, _), do: :pass

  # ---- The process

  @doc false
  # `to` gets the events. A test gives a module of its own in place of the one of the system.
  def start_link({to, module}), do: GenServer.start_link(__MODULE__, {to, module}, name: __MODULE__)
  def start_link(to), do: start_link({to, @module})

  # `windows` has `%{window: handle or nil, tree: the last tree or nil}` for each name.
  @impl true
  def init({to, module}) do
    module = if(crashes() > @crashes, do: off(module), else: module)
    on = on?()
    st = %{to: to, module: module, sys: module.new(), on: on, windows: %{}}
    # After a crash, the windows are there.
    st = Enum.reduce(Names.windows(), st, fn {name, window}, st -> open(st, name, window) end)
    {:ok, if(on and module == Nobody, do: todo(:off, st), else: st)}
  end
  defp off(module) do
    :logger.error("the part of Vole for screen readers crashed again and again, so it is off now")
    # Outside of this process, the last trees can still be there (in the door for Windows). Nobody changes them from now on, so they go.
    sys = module.new()
    for {_, window} <- Names.windows(), do: module.close(sys, window)
    Nobody
  end
  # The first start comes before the table, so this counts the others.
  defp crashes do
    if :ets.whereis(Vole) == :undefined do
      0
    else
      now = System.monotonic_time(:second)
      times = [now | for({_, times} <- :ets.lookup(Vole, :access_starts), t <- times, now - t < 60, do: t)]
      :ets.insert(Vole, {:access_starts, times})
      length(times)
    end
  end

  @impl true
  def handle_cast({:put, name, window, tree}, %{on: true} = st) do
    {window, tree} = newest(name, window, tree)
    known = st.windows[name] || %{window: nil, tree: nil}
    cond do
      # A tree for a window that closed in the meantime.
      window == :gone or (window != nil and not is_map_key(st.windows, name)) -> {:noreply, st}
      # The window opened again in the meantime, and this can be the last change of the program for a long time. While it is not open again, the tree waits for it.
      window != nil and known.window not in [nil, window] -> {:noreply, tell(st, known.window, :on)}
      true ->
        {tree, changes} = Tree.next(known.tree, tree)
        st = put_in(st.windows[name], %{known | tree: tree})
        {:noreply, if(known.window, do: sys(st, :update, [known.window, tree, changes]), else: st)}
    end
  end
  def handle_cast({:say, name, text}, st) do
    window = with(%{window: window} <- st.windows[name], do: window)
    {:noreply, if(st.on and window != nil, do: sys(st, :say, [window, text]), else: st)}
  end
  def handle_cast({:window, window}, st) do
    st = Enum.reduce(Map.keys(st.windows), st, &close(&2, &1))
    if window == nil do
      {:noreply, %{st | windows: %{}}}
    else
      # The first window is there, so the table is there too.
      if st.on, do: :ets.insert(Vole, {:access, true})
      # A popup does not come back after a crash of `Vole`.
      there = Map.filter(st.windows, fn {name, _} -> name == :main or Names.handle(name) != nil end)
      {:noreply, open(%{st | windows: there}, :main, window)}
    end
  end
  def handle_cast({:open, name, window}, st), do: {:noreply, open(st, name, window)}
  def handle_cast({:closed, window}, st), do: {:noreply, Enum.reduce(for({name, %{window: ^window}} <- st.windows, do: name), st, &close(&2, &1))}
  def handle_cast({:forget, name}, st), do: {:noreply, %{close(st, name) | windows: Map.delete(st.windows, name)}}
  def handle_cast(_, st), do: {:noreply, st}

  @impl true
  def handle_info(message, st) do
    {todo, sys} = st.module.event(st.sys, message)
    {:noreply, Enum.reduce(todo, %{st | sys: sys}, &todo/2)}
  end

  # A program can send trees faster than a reader takes them. Only the last one of a window counts.
  defp newest(name, window, tree) do
    receive do {:"$gen_cast", {:put, ^name, ^window, tree}} -> newest(name, window, tree) after 0 -> {window, tree} end
  end

  defp open(st, name, window) do
    st = st |> close(name) |> sys(:open, [window])
    tree = with(%{tree: tree} <- st.windows[name], do: tree)
    st = put_in(st.windows[name], %{window: window, tree: tree})
    cond do
      not st.on -> st
      # The window is the same for the program, also after a crash of `Vole`.
      tree != nil -> sys(st, :update, [window, tree, :new])
      true -> tell(st, window, :on)
    end
  end
  defp close(st, name) do
    case st.windows do
      %{^name => %{window: window}} when window != nil -> put_in(st.windows[name].window, nil) |> sys(:close, [window])
      _ -> st
    end
  end
  defp sys(st, what, args), do: %{st | sys: apply(st.module, what, [st.sys | args])}

  defp todo(:on, %{on: true} = st), do: st
  defp todo(:on, st) do
    if :ets.whereis(Vole) != :undefined, do: :ets.insert(Vole, {:access, true})
    each(%{st | on: true}, :on)
  end
  defp todo(:off, %{on: false} = st), do: st
  defp todo(:off, st) do
    if :ets.whereis(Vole) != :undefined, do: :ets.delete(Vole, :access)
    st = each(%{st | on: false}, :off)
    # A tree can hold a large text.
    %{st | windows: Map.new(st.windows, fn {name, w} -> {name, %{w | tree: nil}} end)}
  end
  defp todo({:ask, number, what}, st) do
    with {%{window: window, tree: tree}, id} when window != nil <- Enum.find_value(st.windows, fn {_, w} -> w.tree && is_map_key(w.tree.ids, number) && {w, w.tree.ids[number]} end),
         event when event != nil <- asked(what, id, tree.nodes[id]), do: tell(st, window, event)
    st
  end

  # What a reader asks for, as the program gets it, or nil when the node cannot do it. The numbers and the text come from another program.
  defp asked(what, _, %{disabled: true}) when what == :press or elem(what, 0) in [:value, :text], do: nil
  defp asked(what, id, _) when what in [:press, :focus, :show], do: {what, id}
  defp asked({:value, value}, id, %{value: {_, min, max}}) when is_number(value), do: {:value, id, value |> max(min) |> min(max)}
  defp asked({:select, {from, to}}, id, %{text: text} = node) when text != nil and is_integer(from) and is_integer(to) do
    place = &(node.first + Text.border(text, (&1 - node.first) |> max(0) |> min(byte_size(text))))
    {:select, id, {place.(from), place.(to)}}
  end
  defp asked({:text, text}, id, %{role: :text_field}) when is_binary(text), do: if(String.valid?(text), do: {:text, id, text})
  defp asked(_, _, _), do: nil

  defp each(st, event), do: (for({_, %{window: window}} <- st.windows, window != nil, do: tell(st, window, event)); st)
  defp tell(st, window, event) do
    if pid = GenServer.whereis(st.to), do: send(pid, {:window, window, :access, event})
    st
  end
end
