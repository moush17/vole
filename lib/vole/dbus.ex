defmodule Vole.Dbus do
  @moduledoc false
  # A connection to a D-Bus of Linux: calls, signals, and calls of others. Each connection is one process of this module, and `Vole.Dbus.Wire` has the forms of the bytes and of the values.
  #
  # The process with the name `Vole.Dbus` is the connection to the session bus for all of Vole, under `Vole.Helpers`. It opens its socket when the first process watches or asks.
  # Another bus gets a connection of its own with `start_link(address: address, owner: self())`.
  #
  # It never waits for the bus, and a process that uses `watch/2` and `ask/6` does not wait either. These messages come, where `bus` is the name of the connection, or its pid when it has none:
  #
  # - `{:dbus, bus, {:up, name}}`: the connection is there, and `name` is the one that the bus gave it, such as ":1.42". It comes again after each new connection, and then nothing of the old one counts.
  # - `{:dbus, bus, :down}`: no bus is there, or it ended. This process looks for it again, after 4 s at the latest, and says nothing until it is there.
  # - `{:dbus, bus, {:signal, signal}}`: one that a rule of the process lets through, a map with `path`, `interface`, `member`, `from`, `signature` and `args`.
  # - `{:dbus, bus, {:answer, tag, answer}}`: see `ask/6`
  # - `{:dbus, bus, {:call, call}}`: only for the owner. Another program calls an object of this one: the same map as that of a signal, for `reply/4` or `fail/4`.
  # - `{:dbus, bus, :new}`: only for the processes in `tell:`. This process is new, so it knows no rule and no question any more.
  #
  # A process that is behind with its messages gets no more signals, and the calls for it get an error. So a stranger cannot fill its mailbox.
  use GenServer
  alias Vole.Dbus.Wire

  @bus "org.freedesktop.DBus"
  # Milliseconds for the first words with a bus, and for an answer.
  @first 3000
  @wait 5000
  # Milliseconds from one look for a bus to the next one. Each is twice as long as the one before.
  @pause 250
  @longest 4000
  # Messages that a process can have before it, see `room?/2`.
  @behind 1000
  # A line of the first words.
  @line 16_384
  # No answer, please.
  @no_reply 1

  # ---- For the processes that use it

  @doc """
  - `name:`: a name for the process
  - `address:`: that of the bus. Without it, it is the session bus of the person
  - `owner:`: a process that gets the calls of other programs. The connection opens at once, the owner is as one that called `watch/2`, and the connection ends with it
  - `tell:`: the names of processes that get `:new`
  """
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))

  @doc """
  The calling process wants to know if the bus is there, and hears the signals of these rules. They replace its rules of before. Now, or when it is known, `{:up, name}` or `:down` comes.
  A rule is a list with any of `sender:`, `path:`, `interface:`, `member:` and `arg0:` (the first value). Another program of the person can send such a signal to this connection only, with any `from`.
  So a rule with the well-known name of a program in `sender:` does not prove that the signal is from it.
  """
  def watch(bus, rules \\ []), do: GenServer.cast(bus, {:watch, self(), Map.new(rules, &{Map.new(&1), rule(&1)})})

  @doc """
  Calls a method of another program, and does not wait. `to` is `{name, path, interface, member}`. The answer comes as `{:answer, tag, answer}`, with `{:ok, values}` or `{:error, reason}`, where the reason is
  `{name, text}` from the other side, `:timeout` after `ms` milliseconds, or `:lost` when no bus is there or the connection ended.
  With the name of a connection (":1.5") or of the bus, only that one can answer. With a well-known name, each program on the bus can.
  A value that does not fit to the signature raises an `ArgumentError`. A text of D-Bus is UTF-8 and has no zero byte.
  """
  def ask(bus, tag, to, signature \\ "", args \\ [], ms \\ @wait), do: GenServer.cast(bus, {:ask, {self(), tag}, asked(to, signature, args), ms})

  @doc "The same, but it waits for the answer and returns it."
  def call(bus, to, signature \\ "", args \\ [], ms \\ @wait) do
    message = asked(to, signature, args)
    try do GenServer.call(bus, {:ask, message, ms}, :infinity) catch :exit, _ -> {:error, :lost} end
  end
  # The message, and the name that its answer must have. Only the bus knows who has a well-known name, so there it is nil.
  defp asked({name, path, interface, member}, signature, args) do
    {if(name == @bus or String.starts_with?(name, ":"), do: name), Wire.message(%{type: :call, to: name, path: path, interface: interface, member: member, signature: signature, args: args})}
  end

  @doc "Sends a signal to all, or to the program with the name `to`. Without a bus, it is lost."
  def emit(bus, {path, interface, member}, signature \\ "", args \\ [], to \\ nil) do
    GenServer.cast(bus, {:send, Wire.message(%{type: :signal, to: to, path: path, interface: interface, member: member, signature: signature, args: args})})
  end

  @doc "Answers a call. Each one needs an answer, also one with no values."
  def reply(bus, call, signature \\ "", args \\ []), do: answer(bus, call, %{type: :return, signature: signature, args: args})
  @doc ~s(Answers a call with an error: a name such as "org.freedesktop.DBus.Error.UnknownMethod", and a sentence.)
  def fail(bus, call, name, text), do: answer(bus, call, failed(name, text))
  # An answer to a connection of before goes nowhere, because the names of a new bus can be the same.
  defp answer(bus, call, message), do: if(call.reply, do: GenServer.cast(bus, {:send, call.life, answered(call, message)}), else: :ok)
  defp answered(call, message), do: Wire.message(Map.merge(message, %{reply_to: call.serial, to: call.from, flags: @no_reply}))
  defp failed(name, text), do: %{type: :error, error: name, signature: "s", args: [text]}

  @keys [:sender, :path, :interface, :member, :arg0]
  defp rule(rule) do
    Enum.map_join([{:type, "signal"} | Vole.Options.check!(rule, @keys)], ",", fn {key, value} ->
      is_binary(value) and not String.contains?(value, ["'", <<0>>]) || raise ArgumentError, "D-Bus: a rule cannot have #{key}: #{inspect(value)}"
      "#{key}='#{value}'"
    end)
  end

  @doc "The places of the session bus."
  def session do
    case System.get_env("DBUS_SESSION_BUS_ADDRESS", "") do
      "" -> for folder <- [System.get_env("XDG_RUNTIME_DIR", "")], folder != "" and byte_size(folder) < 100, do: Path.join(folder, "bus")
      address -> Wire.addresses(address)
    end
  end

  # ---- The process

  # `phase` is `:off` (nobody wants it), `:auth` and `:hello` (the first words), `:up` or `:down`. `life` is another reference for each try, and `more` has the places that are still to try.
  # `asks` has `{who, timer, from}` for each serial without an answer, and `early` the messages that wait for the connection. `users` has `{monitor, rules}` for each process that watches.
  # `out` waits for the socket to take it, while `writing` is the reference of that. `held` counts the bytes that came to it since then.
  # `gone` is true when the users know that no bus is there, and `said` when the log has its line.
  @impl true
  def init(opts) do
    id = opts[:name] || self()
    st = %{id: id, address: opts[:address], owner: opts[:owner], phase: :off, life: nil, more: [], socket: nil, name: nil, serial: 0, asks: %{}, early: [], users: %{}, buffer: "", out: [], held: 0, writing: nil,
           pause: @pause, gone: false, said: false}
    for name <- opts[:tell] || [], pid = GenServer.whereis(name), do: send(pid, {:dbus, id, :new})
    {:ok, if(st.owner, do: elem(handle_cast({:watch, st.owner, %{}}, st), 1), else: st)}
  end

  @impl true
  def handle_call({:ask, message, ms}, from, st), do: {:noreply, ask_for(st, {:call, from}, message, ms)}

  @impl true
  def handle_cast({:ask, who, message, ms}, st), do: {:noreply, ask_for(st, who, message, ms)}
  def handle_cast({:send, message}, st), do: {:noreply, if(st.phase == :up, do: post(st, message), else: st)}
  def handle_cast({:send, life, message}, st), do: {:noreply, if(st.phase == :up and st.life == life, do: post(st, message), else: st)}
  def handle_cast({:watch, pid, rules}, st) do
    old = rules(st)
    {ref, _} = st.users[pid] || {Process.monitor(pid), nil}
    st = ruled(put_in(st.users[pid], {ref, rules}), old)
    case st.phase do
      :off -> {:noreply, look(st)}
      :up -> tell(st, pid, {:up, st.name}); {:noreply, st}
      _ -> if(st.gone, do: tell(st, pid, :down)); {:noreply, st}
    end
  end

  @impl true
  def handle_info({:read, life}, %{life: life, socket: socket} = st) when socket != nil, do: {:noreply, read(st)}
  def handle_info({:"$socket", socket, :select, ref}, %{socket: socket} = st), do: {:noreply, if(ref == st.writing, do: flush(%{st | writing: nil}), else: read(st))}
  def handle_info({:broken, life, reason}, %{life: life, socket: socket} = st) when socket != nil, do: {:noreply, lost(st, reason)}
  def handle_info({:first, life}, %{life: life, phase: phase} = st) when phase in [:auth, :hello], do: {:noreply, lost(st, :no_answer)}
  def handle_info({:again, life}, %{life: life, phase: :down} = st), do: {:noreply, look(st)}
  def handle_info({:late, serial}, st), do: {:noreply, answer_to(st, serial, {:error, :timeout})}
  def handle_info({:DOWN, _, _, pid, _}, %{owner: pid} = st), do: {:stop, :normal, st}
  def handle_info({:DOWN, _, _, pid, _}, st), do: {:noreply, ruled(%{st | users: Map.delete(st.users, pid)}, rules(st))}
  def handle_info(_, st), do: {:noreply, st}

  # ---- The connection

  defp look(st), do: try_next(%{st | more: if(st.address, do: Wire.addresses(st.address), else: session())})

  defp try_next(%{more: []} = st), do: down(st)
  defp try_next(%{more: [path | more]} = st) do
    st = %{st | more: more, life: make_ref()}
    with {:ok, socket} <- :socket.open(:local, :stream) do
      case :socket.connect(socket, %{family: :local, path: path}, :nowait) do
        :ok ->
          :socket.setopt(socket, {:otp, :rcvbuf}, 65_536)
          Process.send_after(self(), {:first, st.life}, @first)
          %{st | socket: socket, phase: :auth} |> write([0, "AUTH EXTERNAL ", Base.encode16(user(), case: :lower), "\r\n"]) |> read()
        # A socket of this kind is there at once, or its list is full.
        _ -> :socket.close(socket); try_next(st)
      end
    else
      _ -> try_next(st)
    end
  end
  # The number of the user, for whom the BEAM works now.
  defp user, do: (with({:ok, text} <- File.read("/proc/self/status"), [_, user] <- Regex.run(~r/^Uid:\s+\d+\s+(\d+)/m, text), do: user, else: (_ -> "")))

  # The bus is gone, or it broke the rules.
  # shortcut: a message over 16 MB ends the connection too. Pass over its bytes if a program on the bus really sends one.
  defp lost(st, reason) do
    :socket.close(st.socket)
    # A connection with an owner ends each time that its bus goes, such as with the last screen reader.
    if not st.said and st.owner == nil, do: :logger.warning("the connection to D-Bus ended (#{inspect(reason)}). Vole looks for the bus again, and this line comes only once")
    asks = Map.reject(st.asks, &match?({_, {:hello, _, _}}, &1))
    st = %{st | socket: nil, said: true, buffer: "", out: [], held: 0, writing: nil, asks: asks}
    if(st.phase == :up, do: down(st), else: try_next(st))
  end
  defp down(st) do
    st = Enum.reduce(Map.keys(st.asks), st, &answer_to(&2, &1, {:error, :lost}))
    if not st.gone, do: tell(st, :down)
    st = %{st | early: [], name: nil, life: make_ref(), gone: st.users != %{}}
    if st.users == %{} do
      %{st | phase: :off}
    else
      Process.send_after(self(), {:again, st.life}, st.pause)
      %{st | phase: :down, pause: min(2 * st.pause, @longest)}
    end
  end

  defp read(st) do
    case :socket.recv(st.socket, 0, [], :nowait) do
      # The other messages of this process come between two parts.
      {:ok, bytes} -> send(self(), {:read, st.life}); heard(%{st | buffer: st.buffer <> bytes})
      {:select, _} -> st
      {:error, reason} -> lost(st, reason)
    end
  end

  # The answer to `AUTH` is one line.
  defp heard(%{phase: :auth} = st) do
    case :binary.split(st.buffer, "\r\n") do
      ["OK" <> _, rest] ->
        {_, hello} = asked({@bus, "/org/freedesktop/DBus", @bus, "Hello"}, "", [])
        {serial, st} = %{st | phase: :hello, buffer: rest} |> write("BEGIN\r\n") |> sent(hello)
        heard(put_in(st.asks[serial], {:hello, nil, nil}))
      [_, _] -> lost(st, :refused)
      [line] -> if(byte_size(line) > @line, do: lost(st, :refused), else: st)
    end
  end
  defp heard(st) do
    case Wire.next(st.buffer) do
      {:ok, message, rest} -> size = byte_size(st.buffer) - byte_size(rest); %{st | buffer: rest} |> message(message, size) |> heard()
      :more -> st
      {:error, reason} -> lost(st, reason)
    end
  end

  # Each program on the bus can send an answer, but only the bus itself can have its name. It answers for a program that is gone.
  defp message(st, %{type: type} = m, _) when type in [:return, :error] do
    answer = if(type == :return, do: {:ok, m.args}, else: {:error, {m.error, (case m.args do [text | _] when is_binary(text) -> text; _ -> "" end)}})
    case st.asks[m.reply_to] do
      {_, _, from} when from != nil and m.from not in [from, @bus] -> st
      _ -> answer_to(st, m.reply_to, answer)
    end
  end
  defp message(st, %{type: :signal} = m, size) do
    for {pid, {_, rules}} <- st.users, Enum.any?(rules, fn {rule, _} -> fits?(rule, m) end), room?(pid, size), do: tell(st, pid, {:signal, Map.take(m, [:path, :interface, :member, :from, :signature, :args])})
    st
  end
  defp message(st, %{type: :call} = m, size) do
    call = m |> Map.take([:path, :interface, :member, :from, :signature, :args, :serial]) |> Map.merge(%{reply: Bitwise.band(m.flags, @no_reply) == 0, life: st.life})
    case m do
      %{interface: "org.freedesktop.DBus.Peer", member: "Ping"} -> post_answer(st, call, %{type: :return})
      %{interface: "org.freedesktop.DBus.Peer", member: "GetMachineId"} -> post_answer(st, call, %{type: :return, signature: "s", args: [machine()]})
      _ when st.owner == nil -> post_answer(st, call, failed("org.freedesktop.DBus.Error.UnknownObject", "This program has no objects"))
      _ -> if(room?(st.owner, size), do: (tell(st, st.owner, {:call, call}); st), else: post_answer(st, call, failed("org.freedesktop.DBus.Error.LimitsExceeded", "Too many calls at the same time")))
    end
  end
  # One of a kind that is not known yet.
  defp message(st, _, _), do: st
  defp post_answer(st, call, message), do: if(call.reply, do: post(st, answered(call, message)), else: st)
  defp machine, do: Enum.find_value(["/var/lib/dbus/machine-id", "/etc/machine-id"], "", &(with {:ok, text} <- File.read(&1), id = String.trim(text), true <- id =~ ~r/\A[0-9a-f]{32}\z/, do: id, else: (_ -> nil)))

  # The bus knows the owner of a well-known name in `sender:`, and this process does not.
  defp fits?(rule, m) do
    Enum.all?(rule, fn
      {:sender, name} -> m.from == name or not (name == @bus or String.starts_with?(name, ":"))
      {:arg0, text} -> match?([^text | _], m.args) and String.starts_with?(m.signature, "s")
      {key, value} -> Map.fetch!(m, key) == value
    end)
  end
  # A large message needs an almost empty mailbox, so all that wait have a limit together too.
  defp room?(pid, size), do: (case Process.info(pid, :message_queue_len) do {_, n} -> n < @behind and n * size <= Wire.most(); nil -> false end)

  # ---- What goes out

  defp ask_for(st, who, {from, message}, ms) do
    timer = &Process.send_after(self(), {:late, &1}, ms)
    case st.phase do
      :up -> {serial, st} = sent(st, message); put_in(st.asks[serial], {who, timer.(serial), from})
      :down -> give(st, who, {:error, :lost}); st
      phase ->
        serial = next(st.serial)
        st = %{st | serial: serial, asks: Map.put(st.asks, serial, {who, timer.(serial), from}), early: [{serial, message} | st.early]}
        if(phase == :off, do: look(st), else: st)
    end
  end
  defp answer_to(st, serial, answer) do
    case Map.pop(st.asks, serial) do
      {nil, _} -> st
      {{:hello, _, _}, asks} -> hello(%{st | asks: asks}, answer)
      {{who, timer, _}, asks} -> Process.cancel_timer(timer); give(st, who, answer); %{st | asks: asks}
    end
  end
  defp give(_, {:call, from}, answer), do: GenServer.reply(from, answer)
  defp give(st, {pid, tag}, answer), do: tell(st, pid, {:answer, tag, answer})

  # The rules go out before the users hear of the bus, so no signal is lost after what they ask then.
  defp hello(%{phase: :hello} = st, {:ok, [":" <> _ = name]}) do
    st = ruled(%{st | phase: :up, name: name, pause: @pause, gone: false}, MapSet.new())
    tell(st, {:up, name})
    for({serial, message} <- Enum.reverse(st.early), is_map_key(st.asks, serial), do: with_serial(message, serial)) |> Enum.reduce(%{st | early: []}, &write(&2, &1))
  end
  defp hello(%{phase: :hello} = st, _), do: (send(self(), {:broken, st.life, :refused}); st)
  # The connection ended before.
  defp hello(st, _), do: st

  defp rules(st), do: for({_, {_, rules}} <- st.users, {_, text} <- rules, into: MapSet.new(), do: text)
  # Tells the bus which rules are new, and which are over.
  defp ruled(%{phase: :up} = st, old) do
    new = rules(st)
    for({name, texts} <- [{"AddMatch", MapSet.difference(new, old)}, {"RemoveMatch", MapSet.difference(old, new)}], text <- texts, do: Wire.message(%{type: :call, flags: @no_reply, to: @bus, path: "/org/freedesktop/DBus", interface: @bus, member: name, signature: "s", args: [text]}))
    |> Enum.reduce(st, &post(&2, &1))
  end
  defp ruled(st, _), do: st

  defp next(serial), do: if(serial == 0xFFFFFFFF, do: 1, else: serial + 1)
  defp post(st, message), do: elem(sent(st, message), 1)
  defp sent(st, message), do: (serial = next(st.serial); {serial, write(%{st | serial: serial}, with_serial(message, serial))})
  defp with_serial(<<head::binary-8, _::32, rest::binary>>, serial), do: [head, <<serial::little-32>>, rest]

  # A bus that takes nothing ends the connection when too much waits.
  defp write(st, bytes) do
    st = %{st | out: [st.out, bytes], held: st.held + IO.iodata_length(bytes)}
    cond do
      st.writing == nil -> flush(st)
      st.held > 2 * Wire.most() -> send(self(), {:broken, st.life, :full}); %{st | out: []}
      true -> st
    end
  end
  defp flush(%{out: []} = st), do: st
  defp flush(st) do
    st = %{st | held: 0}
    case :socket.send(st.socket, st.out, [], :nowait) do
      :ok -> %{st | out: []}
      {:ok, rest} -> flush(%{st | out: rest})
      {:select, {{:select_info, _, ref}, rest}} -> %{st | out: rest, writing: ref}
      {:select, {:select_info, _, ref}} -> %{st | writing: ref}
      {:error, reason} -> send(self(), {:broken, st.life, reason}); %{st | out: []}
    end
  end

  defp tell(st, what), do: for({pid, _} <- st.users, do: tell(st, pid, what))
  defp tell(st, pid, what), do: send(pid, {:dbus, st.id, what})
end
