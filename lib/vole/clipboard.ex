defmodule Vole.Clipboard do
  @moduledoc """
  What the clipboard holds. `Vole.copy/1`, `Vole.paste/2` and `Vole.accept/2` are the calls for a program, and they have the docs.
  """
  # One process for the clipboard and for what falls onto the windows. It lives on when `Vole` crashes.
  # The other side is the program of a stranger. So this process never waits for it: each read and each write of its bytes, and each decoding, is a process of its own (`works`).
  # `Vole.Clipboard.Windows` and `Vole.Clipboard.Wayland` know the system. Their functions return `{answer, state}` or, for events, `{list of things to do, state}`.
  use GenServer
  alias Vole.Clipboard.{Wayland, Windows}
  alias Vole.Names

  @module if match?({:win32, _}, :os.type()), do: Windows, else: Wayland
  @mb 1_000_000
  @limits %{text: 64 * @mb, image: 256 * @mb, files: @mb}
  @other 16 * @mb
  # Programs that ask for the copied bytes at the same moment. More of them get nothing. With a paste and a drop, that is fewer than the 10 threads of the BEAM for calls that wait
  # (dirty IO), which the card needs too.
  @writers 6
  @names 64

  @doc "The kinds of data in the clipboard: `:text`, `:image`, `:files`, and `{:type, name}` for each other name. Only the first 64 names count, and names of 256 bytes at most."
  def kinds, do: Vole.helper(__MODULE__, :kinds)

  @doc false
  def copy(all) do
    # What is in it can be a secret, so the sentence does not show it.
    is_list(all) and not List.improper?(all) || raise ArgumentError, "copy takes a list such as [text: \"Hello\"]"
    all = Enum.flat_map(all, fn
      {:text, text} -> valid?(text) || raise ArgumentError, "text: is UTF-8 text"; @module.encode(:text, text)
      {:image, {w, h, pixels}} when is_integer(w) and is_integer(h) and w in 1..16384 and h in 1..16384 and byte_size(pixels) == w * h * 4 -> @module.encode(:image, {w, h, pixels})
      {{:type, _} = kind, bytes} when is_binary(bytes) -> kind!(kind); @module.encode(kind, bytes)
      _ -> raise ArgumentError, "copy takes text: text, image: {width, height, pixels} with 4 bytes for each pixel, and {{:type, name}, bytes}"
    end)
    all != [] || raise ArgumentError, "copy needs something to copy"
    Vole.helper(__MODULE__, {:copy, all})
  end

  @doc false
  def paste(kind, opts) do
    limit = Vole.Options.check!(opts, limit: limit(kind!(kind)))[:limit]
    is_integer(limit) and limit > 0 || raise ArgumentError, "limit: is a number of bytes, and not #{inspect(limit)}"
    Vole.helper(__MODULE__, {:paste, kind, limit})
  end

  @doc false
  def accept(name, kind) do
    Process.whereis(__MODULE__) || Vole.gone!()
    # A window that opens again in this moment has no handle, and then nothing is over it.
    # One that closed is no error while the message about it still waits, as with the other calls.
    window = if name == :main, do: :main, else: Names.handle(name) || Vole.closed?({:accept, name}) || raise(ArgumentError, "there is no window #{inspect(name)}")
    GenServer.cast(__MODULE__, {:accept, window, kind && kind!(kind)})
  end

  @doc false
  # `Vole` has a new `:main`, so all windows of before are gone. The requests go through this one, because it is always there.
  def window(hwnd), do: GenServer.cast(__MODULE__, {:window, hwnd})
  @doc false
  # `Vole` opened another window, or closed one.
  def open(hwnd), do: GenServer.cast(__MODULE__, {:open, hwnd})
  @doc false
  def closed(hwnd), do: GenServer.cast(__MODULE__, {:closed, hwnd})

  @doc false
  # See `Vole.Route`. The focus and the scale go on to `Vole` too. A drop of Windows comes here as 0x800E, and what a program sees of a drop comes back as `:drop`.
  def event({:window, hwnd, :drop, event}, st), do: {:done, for({name, %{hwnd: ^hwnd}} <- st.windows, do: {name, event})}
  def event({:window, _, 0x800E, _, _, _} = message, _) do
    GenServer.cast(__MODULE__, message)
    {:done, []}
  end
  def event({:window, _, m, _, _} = message, _) when m in [0x0007, 0x0008, 0x8005] do
    # First into the table: this process can crash before it reads the message.
    Names.hear(message)
    GenServer.cast(__MODULE__, message)
    :pass
  end
  def event(_, _), do: :pass

  defp valid?(text), do: is_binary(text) and String.valid?(text)
  defp kind!(kind) when kind in [:text, :image, :files], do: kind
  defp kind!({:type, name} = kind), do: if(name?(name), do: kind, else: raise(ArgumentError, "not a name of a format: #{inspect(name)}"))
  defp kind!(kind), do: raise(ArgumentError, "a kind is :text, :image, :files or {:type, name}, and not #{inspect(kind)}")

  @doc false
  def limit(kind), do: Map.get(@limits, kind, @other)

  defp name?(name), do: is_binary(name) and byte_size(name) in 1..256 and valid?(name) and :binary.match(name, <<0>>) == :nomatch

  # For the two modules of the systems.
  @doc false
  # One more name of a stranger, the newest first.
  def name(names, name), do: if(length(names) < @names and name?(name), do: [name | names], else: names)
  @doc false
  def kinds(names, table) do
    known = for {kind, all} <- table, Enum.any?(all, &(&1 in names)), do: kind
    others = for name <- names, is_binary(name), not Enum.any?(table, fn {_, all} -> name in all end), do: {:type, name}
    known ++ others
  end
  @doc false
  # The first name of this kind that is there.
  def pick(names, kind, table), do: Enum.find(formats(kind, table), &(&1 in names))
  @doc false
  def formats({:type, name}, _), do: [name]
  def formats(kind, table), do: table[kind]
  @doc false
  # Text of a stranger. Nothing is repaired, and each line ends with \n.
  def text(text), do: if(valid?(text), do: {:ok, String.replace(text, "\r\n", "\n")}, else: {:error, :bad_data})
  @doc false
  # Only the first bytes: the program that reads the picture checks the rest.
  def png(<<137, "PNG\r\n", 26, 10, _::binary>> = png), do: {:ok, png}
  def png(_), do: {:error, :bad_data}

  @doc false
  # `to` gets the drops.
  def start_link(to), do: GenServer.start_link(__MODULE__, to, name: __MODULE__)

  @impl true
  def init(to) do
    st = %{to: to, sys: @module.new(), works: %{}}
    # After a crash of this process. The windows are there, and their first messages are over. A message that also waits in the mailbox counts two times and changes nothing.
    {main, others} = Names.handles()
    {:ok, Enum.reduce(if(main, do: [{:window, main}], else: []) ++ for(hwnd <- others, do: {:open, hwnd}) ++ Names.heard(), st, &elem(handle_cast(&1, &2), 1))}
  end

  @impl true
  def handle_call(:kinds, _, st), do: {:reply, @module.kinds(st.sys), st}
  def handle_call(ask, from, st) do
    # One work at a time: on Windows, a program that hangs also holds the clipboard. The copy of Wayland is no work, so it never waits for a paste.
    busy = Enum.any?(st.works, &match?({_, {:ask, _}}, &1))
    case (case ask do {:copy, all} -> @module.copy(st.sys, all); {:paste, _, _} when busy -> {{:error, :busy}, st.sys}; {:paste, kind, limit} -> @module.paste(st.sys, kind, limit) end) do
      {{:work, _}, _} when busy -> {:reply, {:error, :busy}, st}
      {{:work, work}, sys} ->
        # A paste ends when its caller does, see `Vole.Pipe`.
        {ref, st} = start(%{st | sys: sys}, {:ask, from}, fn -> :erlang.monitor(:process, elem(from, 0), tag: :stop); work.() end)
        Process.send_after(self(), {:late, ref}, @module.patience())
        {:noreply, st}
      {answer, sys} -> {:reply, answer, %{st | sys: sys}}
    end
  end

  @impl true
  def handle_cast({:window, hwnd}, st) when is_integer(hwnd) do
    # A drop that is still read belongs to the old window. The new one can have the same name, so the name does not tell them apart.
    works = Map.new(st.works, fn {ref, what} -> {ref, if(match?({:drop, _, _, _, _}, what), do: :old, else: what)} end)
    {:noreply, %{st | sys: @module.window(hwnd), works: works}}
  end
  def handle_cast({:open, hwnd}, st), do: {:noreply, %{st | sys: @module.open(st.sys, hwnd)}}
  def handle_cast({:closed, hwnd}, st) do
    # What still comes for it is for nobody, as above.
    {works, sys} = Enum.map_reduce(st.works, @module.closed(st.sys, hwnd), fn
      {ref, {:drop, ^hwnd, _, _, token}}, sys -> {{ref, :old}, @module.dropped(sys, token, false)}
      work, sys -> {work, sys}
    end)
    {:noreply, %{st | sys: sys, works: Map.new(works)}}
  end
  def handle_cast({:accept, window, kind}, st) do
    window = if(window == :main, do: st.sys.window, else: window)
    {:noreply, if(match?(%{drag: %{window: ^window}}, st.sys), do: %{st | sys: @module.accept(st.sys, kind)}, else: st)}
  end
  def handle_cast(message, st), do: handle_info(message, st)

  @impl true
  def handle_info({:DOWN, ref, _, _, reason}, st) when is_map_key(st.works, ref) do
    {what, works} = Map.pop(st.works, ref)
    result = with({:done, result} <- reason, do: result, else: (_ -> {:error, :bad_data}))
    st = %{st | works: works}
    st = case what do
      none when none in [:write, :old] -> st
      {:ask, from} -> from && GenServer.reply(from, result); st
      {:drop, hwnd, kind, {x, y}, token} -> say(st, hwnd, with({:ok, data} <- result, do: {:drop, kind, x, y, data}, else: (_ -> {:drop, :leave}))); %{st | sys: @module.dropped(st.sys, token, match?({:ok, _}, result))}
    end
    # Or the bytes stay in memory until the next message.
    {:noreply, st, :hibernate}
  end
  def handle_info({:late, ref}, st) do
    case st.works do
      %{^ref => {:ask, from}} when from != nil -> GenServer.reply(from, {:error, :timeout}); {:noreply, put_in(st.works[ref], {:ask, nil})}
      _ -> {:noreply, st}
    end
  end
  def handle_info(message, st) do
    {todo, sys} = @module.event(st.sys, message)
    {:noreply, Enum.reduce(todo, %{st | sys: sys}, &run/2)}
  end

  defp run({:say, hwnd, event}, st), do: say(st, hwnd, event)
  defp run({:drop, hwnd, kind, at, token, work}, st), do: elem(start(st, {:drop, hwnd, kind, at, token}, work), 1)
  # The function of a write closes its descriptor, so it also runs when there are too many.
  defp run({:write, write}, st), do: if(Enum.count(st.works, &match?({_, :write}, &1)) < @writers, do: elem(start(st, :write, fn -> write.(true) end), 1), else: (write.(false); st))

  # The result comes back as the reason of the end. A wrong picture of a stranger ends only this process.
  defp start(st, what, work) do
    {_, ref} = spawn_monitor(fn -> exit(try do {:done, work.()} rescue _ -> :wrong end) end)
    {ref, put_in(st.works[ref], what)}
  end

  defp say(st, hwnd, event) do
    if pid = GenServer.whereis(st.to), do: send(pid, {:window, hwnd, :drop, event})
    st
  end
end
