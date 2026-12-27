# A made-up Wayland compositor for the tests of the window of Linux.
defmodule VoleTest.Compositor do
  @moduledoc "One client. Each request goes to the test as `{:request, interface, name, arguments}`, and the test sends the events."
  # The names, numbers and signatures of the door.
  @header File.read!(Path.join(__DIR__, "../../door/src/protocols.h"))
  @tables (for [_, interface, body] <- Regex.scan(~r/namespace (\w+) \{\n(.*?)\n\} \/\/ namespace/s, @header), into: %{} do
    parts = for part <- ["requests", "events"] do
      [_, all] = Regex.run(~r/#{part}\[\d+\]\{(.*)\};/, body)
      for [_, name, signature] <- Regex.scan(~r/\{"(\w+)", "([^"]*)", types</, all), do: {name, String.replace(signature, ~r/[\d?]/, "")}
    end
    {interface, List.to_tuple(parts)}
  end)
  # What a request with a new object makes.
  @makes %{"get_registry" => "wl_registry", "sync" => "wl_callback", "frame" => "wl_callback", "create_surface" => "wl_surface", "get_pointer" => "wl_pointer", "get_keyboard" => "wl_keyboard",
           "get_xdg_surface" => "xdg_surface", "get_toplevel" => "xdg_toplevel", "get_toplevel_decoration" => "zxdg_toplevel_decoration_v1", "get_viewport" => "wp_viewport",
           "get_fractional_scale" => "wp_fractional_scale_v1", "get_relative_pointer" => "zwp_relative_pointer_v1", "lock_pointer" => "zwp_locked_pointer_v1",
           "get_touch" => "wl_touch", "get_activation_token" => "xdg_activation_token_v1", "create_positioner" => "xdg_positioner", "get_popup" => "xdg_popup", "get_data_device" => "wl_data_device", "create_data_source" => "wl_data_source", "get_text_input" => "zwp_text_input_v3",
           "create_pool" => "wl_shm_pool", "create_buffer" => "wl_buffer", "create_icon" => "xdg_toplevel_icon_v1", "get_subsurface" => "wl_subsurface"}

  @doc "Listens at `path` and offers `globals`, a list of `{interface, version}`. With `draws: true` it is enough for a whole `Vole` with its card: it gives each window its size and takes each picture, without a look at it. `scale: 180` says 150 % to each new window before its first size."
  def start(path, globals, opts \\ []) do
    test = self()
    {:ok, socket} = :socket.open(:local, :stream)
    :ok = :socket.bind(socket, %{family: :local, path: path})
    :ok = :socket.listen(socket)
    spawn_link(fn ->
      {:ok, client} = :socket.accept(socket, 10_000)
      me = self()
      spawn_link(fn -> read(client, me) end)
      loop(%{socket: client, test: test, globals: globals, objects: %{1 => "wl_display"}, left: "", files: [], next: 0xFF000000, draws: opts[:draws] == true, scale: opts[:scale]})
    end)
  end

  @doc "Sends an event to the newest object of this interface, or to `{interface, id}`. The file at the path `file` goes with it, or the descriptor `file`, which the server then closes. The argument `:surface` is the newest `wl_surface`, and `{:new, interface}` makes an object."
  def event(server, interface, name, args \\ [], file \\ nil), do: send(server, {:event, interface, name, args, file})
  @doc "Sends events without a file in one message, so the client reads them together."
  def events(server, all), do: send(server, {:events, all})
  @doc "The numbers of the objects of this interface that the client has now."
  def objects(server, interface) do
    send(server, {:objects, interface, self()})
    receive do {:objects, ^interface, ids} -> ids after 5000 -> :no_answer end
  end
  def stop(server), do: send(server, :stop)

  defp read(client, to) do
    case :socket.recvmsg(client) do
      {:ok, %{iov: iov, ctrl: ctrl}} when iov != [] ->
        send(to, {:bytes, IO.iodata_to_binary(iov), for(%{type: :rights, data: data} <- ctrl, <<fd::native-32 <- data>>, do: fd)})
        read(client, to)
      _ -> send(to, :ended)
    end
  end

  defp loop(st) do
    receive do
      {:bytes, bytes, files} -> %{st | left: st.left <> bytes, files: st.files ++ files} |> requests() |> loop()
      {:event, interface, name, args, file} ->
        {interface, id} = if is_tuple(interface), do: interface, else: {interface, newest(st, interface)}
        {args, st} = Enum.map_reduce(args, st, fn
          :surface, st -> {newest(st, "wl_surface"), st}
          {:new, made}, st -> {st.next, %{st | next: st.next + 1, objects: Map.put(st.objects, st.next, made)}}
          v, st -> {v, st}
        end)
        out(st, id, interface, name, args, file)
        loop(st)
      {:events, all} ->
        :ok = :socket.send(st.socket, for({interface, name, args} <- all, do: bytes(newest(st, interface), interface, name, args)))
        loop(st)
      {:objects, interface, to} ->
        send(to, {:objects, interface, for({id, ^interface} <- st.objects, do: id)})
        loop(st)
      :ended -> send(st.test, :client_ended)
      :stop -> :socket.close(st.socket)
    end
  end

  defp newest(st, interface), do: for({id, ^interface} <- st.objects, do: id) |> Enum.max(fn -> raise "the client has no #{interface}" end)

  defp requests(%{left: <<id::native-32, op::native-16, size::native-16, rest::binary>>} = st) when byte_size(rest) >= size - 8 do
    <<body::binary-size(^size - 8), left::binary>> = rest
    interface = Map.fetch!(st.objects, id)
    {name, signature} = Enum.at(elem(@tables[interface], 0), op)
    {args, files} = values(signature, body) |> Enum.map_reduce(st.files, fn v, files -> if v == :file, do: {hd(files), tl(files)}, else: {v, files} end)
    st = %{st | left: left, files: files}
    st = if n = :binary.match(signature, "n") |> then(&(&1 != :nomatch && elem(&1, 0))) do
      new = case {interface, name} do
        {_, "bind"} -> Enum.at(args, 1)
        {"wp_cursor_shape_manager_v1", _} -> "wp_cursor_shape_device_v1"
        _ -> Map.fetch!(@makes, name)
      end
      put_in(st.objects[Enum.at(args, n)], new)
    else
      st
    end
    st = if name in ["destroy", "release"], do: %{st | objects: Map.delete(st.objects, id)}, else: st
    case {interface, name} do
      {"wl_display", "sync"} -> out(st, hd(args), "wl_callback", "done", [0])
      {"wl_display", "get_registry"} -> for {{global, version}, i} <- Enum.with_index(st.globals, 1), do: out(st, hd(args), "wl_registry", "global", [i, global, version])
      _ -> if(st.draws, do: draws(st, id, interface, name, args)); send(st.test, {:request, interface, name, args})
    end
    requests(st)
  end
  defp requests(st), do: st

  # What Mesa waits for: the formats of the pixels, the end of each buffer and the time for the next picture.
  defp draws(st, _, "wl_registry", "bind", [_, "wl_shm", _, shm]), do: for(format <- [0, 1], do: out(st, shm, "wl_shm", "format", [format]))
  defp draws(st, _, "wl_surface", "attach", [buffer | _]) when buffer != 0, do: out(st, buffer, "wl_buffer", "release", [])
  defp draws(st, _, "wl_surface", "frame", [callback]), do: out(st, callback, "wl_callback", "done", [0])
  defp draws(%{scale: scale} = st, _, _, "get_fractional_scale", [fraction | _]) when scale != nil, do: out(st, fraction, "wp_fractional_scale_v1", "preferred_scale", [scale])
  defp draws(st, id, "xdg_surface", "get_toplevel", [toplevel]) do
    out(st, toplevel, "xdg_toplevel", "configure", [0, 0, ""])
    out(st, id, "xdg_surface", "configure", [1])
  end
  defp draws(_, _, "wl_shm", "create_pool", [_, file, _]), do: Vole.Pipe.close(file)
  defp draws(_, _, _, _, _), do: :ok

  defp values("", ""), do: []
  defp values("h" <> more, rest), do: [:file | values(more, rest)]
  defp values("s" <> more, <<0::32, rest::binary>>), do: [nil | values(more, rest)]
  defp values("s" <> more, <<n::native-32, rest::binary>>) do
    room = div(n + 3, 4) * 4
    <<text::binary-size(^room), rest::binary>> = rest
    [binary_part(text, 0, n - 1) | values(more, rest)]
  end
  defp values("i" <> more, <<v::native-signed-32, rest::binary>>), do: [v | values(more, rest)]
  defp values(<<_, more::binary>>, <<v::native-32, rest::binary>>), do: [v | values(more, rest)]

  defp bytes(id, interface, name, args) do
    events = elem(@tables[interface], 1)
    op = Enum.find_index(events, fn {n, _} -> n == name end)
    {_, signature} = Enum.at(events, op)
    body = for {type, v} <- Enum.zip(String.graphemes(signature), args), into: "", do: word(type, v)
    <<id::native-32, op::native-16, byte_size(body) + 8::native-16, body::binary>>
  end
  defp out(st, id, interface, name, args, file \\ nil) do
    bytes = bytes(id, interface, name, args)
    pass = &:socket.sendmsg(st.socket, %{iov: [bytes], ctrl: [%{level: :socket, type: :rights, data: <<&1::native-32>>}]})
    :ok = cond do
      is_integer(file) ->
        sent = pass.(file)
        Vole.Pipe.close(file)
        sent
      file ->
        {:ok, file} = :file.open(file, [:raw, :read, :binary])
        <<fd::native-32>> = :prim_file.get_handle(file)
        pass.(fd)
      true -> :socket.send(st.socket, bytes)
    end
  end
  # A file has no bytes in the message.
  defp word("h", _), do: ""
  defp word("s", nil), do: <<0::32>>
  defp word("s", v), do: word("a", v <> <<0>>)
  defp word("a", v), do: <<byte_size(v)::native-32, v::binary, 0::size(rem(4 - rem(byte_size(v), 4), 4) * 8)>>
  # A number with a part behind the point.
  defp word("f", v), do: <<round(v * 256)::native-32>>
  defp word(_, v), do: <<v::native-32>>

  defmodule Peer do
    @moduledoc "A second BEAM with the code of the test. Its C library reads the name of the socket from the environment."
    def start(client, folder, name) do
      env = for {k, v} <- [{"XDG_RUNTIME_DIR", folder}, {"WAYLAND_DISPLAY", name}, {"LC_ALL", "en_US.UTF-8"}], do: {to_charlist(k), to_charlist(v)}
      {:ok, peer, _} = :peer.start_link(%{connection: :standard_io, env: env, args: Enum.flat_map(:code.get_path(), &[~c"-pa", &1])})
      {module, code} = client
      {:module, _} = :peer.call(peer, :code, :load_binary, [module, ~c"client", code])
      peer
    end
  end
end
