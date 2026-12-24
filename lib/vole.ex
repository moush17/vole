defmodule Vole do
  @moduledoc """
  One window that all processes of a program share. Each process shows its own picture, a list of items (see `Vole.Items`).

      {:ok, _} = Vole.open(supervisor: MyApp.Supervisor, title: "My program", size: {900, 600})
      Vole.show([{:sheet, 40, 40, 300, 200, "f1ece0", []}, {:text, 60, 80, 18, "2b2118", "Hello", []}], layer: 1)
      wait = fn wait -> receive do {:vole, {:key, :down, :escape}} -> Vole.close(); {:vole, _} -> wait.(wait) end end
      wait.(wait)

  - The last picture of each process counts. It goes when its process ends. An empty list shows nothing.
  - A wrong item raises in the process that sent it.
  - The process that called `open/1` or `subscribe/1` gets `{:vole, event}`. `Vole.Event` has the events. It must receive all of them, also those
    that it does not use, or its mailbox grows.
  - When nothing moves, no frame is drawn.
  - The card can lose the program (a new driver, a hang). Then `Vole` makes everything again and shows the same pictures.
    While a driver installs, it tries for a minute. At the 4th loss in 10 minutes it sends `{:vole, :lost}` and ends, because one of
    the pictures can be the cause.
  - `Vole` can also crash. Its supervisor starts it again, with a new window and the same pictures. A process that waits in a call to
    `Vole` at that moment exits, so give the supervisor of such processes enough restarts.
  - After a lost card or a crash, each listener gets `{:vole, :new_card}`. The pictures are there again, and a scene (`scene/2`) is not. What the program made
    itself on the card belongs to the old device (`card/2`).
  - The first supervisor keeps the pictures, so it must live as long as the program.
  - A driver can end the whole BEAM. A program with important state must give `Vole` a BEAM of its own.

  ## A program that draws by itself

  A game draws its own frames with `scene/2`, and the pictures are on top. `card/2` makes what these frames need, and `mouse/1` gives them the mouse.
  Each of its buffers, images and pipelines belongs to one device, and with another device it can end the BEAM. So the first call of `card/2` also returns `screen.id`, and
  each later call that touches such an object has `on:` with this id. `{:error, :new_card}` means that this device is gone and that nothing ran: make all objects again.
  Here `vertex` and `fragment` are shaders (`Vole.Spirv`) that read the address of the time block. No Elixir runs in a frame.

      # The input block (`Vole.Vk.Door.mouse_lock/3`): the write number and two sums, no limit in x, -900 to 900 in y, and the speed for the shader.
      {keep, input} = Vole.Vk.Door.hold(64)
      Vole.Vk.Door.poke(input, <<0::192, 1::little-64, 0::64, -900::signed-little-64, 900::little-64, 0.002::float-little-64>>)
      # After `{:vole, :new_card}` or `{:error, :new_card}`, go on from here.
      {id, {pipe, layout}} = Vole.card(&{&1.id, Vole.Screen.pipeline(&1, vertex, fragment, 8)})
      Vole.scene(fn %{list: l, size: {w, h}} = frame ->
        area = %{extent: %{width: w, height: h}}
        [
          {:vkCmdBeginRendering, [l, %{renderArea: area, layerCount: 1, pColorAttachments: [%{imageView: frame.view,
            imageLayout: :VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, loadOp: :VK_ATTACHMENT_LOAD_OP_CLEAR, storeOp: :VK_ATTACHMENT_STORE_OP_STORE}]}]},
          {:vkCmdSetViewport, [l, 0, 1, [%{width: w, height: h, maxDepth: 1.0}]]},
          {:vkCmdSetScissor, [l, 0, 1, [area]]},
          {:vkCmdBindPipeline, [l, :VK_PIPELINE_BIND_POINT_GRAPHICS, pipe]},
          {:vkCmdPushConstants, [l, layout, [:VK_SHADER_STAGE_VERTEX_BIT, :VK_SHADER_STAGE_FRAGMENT_BIT], 0, 8, <<frame.time::little-64>>]},
          {:vkCmdDraw, [l, 3, 1, 0, 0]},
          {:vkCmdEndRendering, [l]}
        ]
      end, on: id, input: {keep, input, 64})
      Vole.mouse(keep)
      # At the end, before `Vole.close`:
      Vole.scene(nil)
      Vole.card(fn s -> Vole.Vk.vkDestroyPipeline(s.device, pipe, nil); Vole.Vk.vkDestroyPipelineLayout(s.device, layout, nil) end, on: id)
  """
  # `terminate` can wait for work of a program and 30 s for the frame thread. A kill before its end leaves the window and the device.
  use GenServer, restart: :transient, shutdown: 90_000
  alias Vole.{Event, Items, Paint, Raster, Screen, Vk}
  alias Vole.Vk.Door

  # Longer than the time that `again` tries. After it, the caller exits. A request that waited does not run then, but one that runs goes on to its end.
  @wait 90_000
  # Results of the frame thread that need new images only: out of date, and suboptimal.
  @new_images [-1_000_001_004, 1_000_001_003]
  @losses 3

  @doc """
  Starts the graphics process under `supervisor:` if it does not run yet, and subscribes the caller: `{:ok, pid}`. The first call
  decides the options, and a later one needs none. Do not call it in an `init` that the same supervisor waits for.

  Options: `title:`, `size: {w, h}` and `at: {x, y}` of the whole window in real pixels, `fonts:` a map from a name to a TrueType file,
  in place of `:reg` and `:bold` (Segoe UI), `focus: false` for a window that does not take the focus, `layer: true` for the validation layer
  (its messages go to the log), `features:` more device features for the program, by the struct of Vulkan 1.1 to 1.4 that has them, and `core:` for the first ones:
  `[core: %{shaderInt64: true}, VkPhysicalDeviceVulkan12Features: %{drawIndirectCount: true}]`. A new device after a lost card has them too.
  `log: n` writes down the times of the last `n` frames for `log/0` (16 to 1,000,000, 80 bytes each).

  `open` takes a separate card before one inside the processor. A card needs Vulkan 1.4, `VK_KHR_swapchain` and the features of `features:`. When no card has all of it,
  `open` raises, and the text names each card and what it lacks.

  `without:` is for tests: the card then looks like a smaller one. It is a list with names of extensions that Vole uses, and `:second_queue`.
  """
  def open(opts \\ []) do
    match?({:win32, _}, :os.type()) || raise "Vole opens its window on Windows only for now"
    {supervisor, opts} = Keyword.pop(opts, :supervisor)
    case GenServer.whereis(Vole) || start(supervisor, opts) do
      {:error, {{%{__exception__: true} = e, _}, _}} -> raise "the graphics process did not start: #{Exception.message(e)}"
      {:error, reason} -> raise "the graphics process did not start: #{Exception.format_exit(reason)}"
      pid -> subscribe(); {:ok, pid}
    end
  end
  defp start(nil, _), do: raise(ArgumentError, "the first Vole.open needs supervisor:")
  # The supervisor takes one call after the other, so two callers at the same moment get the same process.
  defp start(supervisor, opts) do
    case Supervisor.start_child(supervisor, {Vole, opts}) do
      {:ok, pid} -> pid
      {:error, {:already_started, pid}} -> pid
      {:error, :already_present} -> Supervisor.delete_child(supervisor, Vole); start(supervisor, opts)
      other -> other
    end
  end

  @doc "Shows the picture of the calling process in place of its last one. A higher `layer:` is on top (0). Equal layers keep the order in which they came. It raises when the letters of all pictures do not fit into one image (see the README)."
  def show(items, opts \\ []) do
    layer = Keyword.validate!(opts, layer: 0)[:layer]
    is_number(layer) || raise ArgumentError, "not a layer: #{inspect(layer)}"
    ask({:show, items, layer})
  end

  @doc """
  Draws frames of the program's own under the pictures. `fun` gets a map for each image of the window and returns calls for `Vole.Vk.Call.play/1`, only ones
  that write into the command list (`vkCmd...`):

  - `screen` (`Vole.Screen`), `list` the command list, `index` the number of the image (0 to 15), `image`, `view`, `size: {w, h}`
  - `time` the address for shaders of the time block of this image: the time in microseconds at 0 (32 bits, `now/0`), the sums of the mouse at 16, the limits
    at 32, and the program's part of the input block at 64

  The image is in `COLOR_ATTACHMENT_OPTIMAL`, and the calls leave it so, outside of a rendering. They must fill all of it. It also takes copies
  (`TRANSFER_DST`) when the window allows that. Two frames can overlap on the card, so calls that write to something that the images share begin with a barrier.
  The image is ready at the stage `COLOR_ATTACHMENT_OUTPUT`. So when the calls start with a copy or a compute shader, the source stage of their first barrier has this stage in it.
  With a scene, a frame comes at each refresh of the screen, also when nothing moves.

  `on: id` is the device of the objects in `fun` (`card/2`). When the device of now is another one, nothing runs, and the answer is `{:error, :new_card}`. Without `on:`, `fun`
  must use no objects of its own. `Vole` never runs `fun` again after its device is gone.

  `input: {keep, address, size}` is an input block: the two terms of `Vole.Vk.Door.hold/1` and its whole size, 56 bytes or more (`Vole.Vk.Door.mouse_lock/3`). Each frame gets its
  newest numbers. `Vole` keeps the memory as long as the scene lives. An address that is not the one of `keep` ends the BEAM.

  - `fun` runs in the graphics process, for each image, each time any process shows a new picture and at each new size of the window. So it must be quick,
    only return calls, and never call `Vole`.
  - At a new size, `fun` runs before the program can make images of that size. Until then it can only clear the window. After it, the program calls `scene/2` again.
  - The first run is inside this call, and an error of it raises here. Then the old scene stays. With a minimized window, the first run comes later.
  - An error in a later run ends the scene. The owner gets `{:vole, {:scene, :failed, fun}}`, the reason is in the log, and the pictures stay.
    It names the function that failed, because it can still wait in the mailbox when the next scene is there.
  - The calling process owns the scene, and the scene ends with it. While it lives, another process gets an `ArgumentError`.
  - The owner replaces its scene with a new call, and `scene(nil)` ends it. After `:ok` or `:failed`, the card no longer uses the old one, so its buffers can go.
  - After `{:vole, :new_card}` the scene is over. Make new objects and call this again. Only a listener (`subscribe/1`) gets it. When the card is lost inside this
    call, the scene is over too, and the answer is `{:error, :new_card}` (`scene(nil)` still answers `:ok`).
  """
  def scene(fun, opts \\ []) do
    input = Keyword.validate!(opts, [:input, :on])[:input]
    fun == nil or is_function(fun, 1) || raise ArgumentError, "not a scene: #{inspect(fun)}"
    # The door checks the size against the memory.
    input == nil or match?({keep, at, size} when is_reference(keep) and is_integer(at) and at > 0 and size in 56..1_048_576, input) || raise ArgumentError, "not an input block: #{inspect(input)}"
    ask({:scene, fun, input}, on(opts))
  end

  @doc """
  Runs `fun.(screen)` in the graphics process and returns its result: the place to make and free the buffers, images and pipelines of a program.
  `screen` is a `Vole.Screen`, and `screen.id` is the id of its device. With `on: id`, `fun` runs only on this device. When the device of now is another one, nothing runs, and
  the answer is `{:error, :new_card}`. Each call that touches an object needs `on:`, also the one that frees it, because an object on another device can end the BEAM.

  - For copies, use its queue `uploads`, only inside `fun`, and wait with a fence (`vkWaitForFences`) or with `vkQueueWaitIdle` for this queue. The other queue (`queue`, number 0)
    belongs to the frame thread, which uses it at the same time. So never use that one, and never call `vkDeviceWaitIdle`, because it touches both. `Vole.scene(nil)` waits for the
    frames of a scene.
  - Many cards have one queue only. There, `uploads` and `queue` are the same one, and each call of `Vole.Vk` that uses it takes turns with the frame thread. The program does nothing for
    this. But a wait for the queue also waits for the frames that the card has, and holds up the next one. A fence waits for the copy only.
  - After a lost card, the old device is gone with all of its objects. After a crash of `Vole`, the old device and its memory stay until the BEAM ends. In both cases there is
    nothing to free.

  An error of `fun` raises here, and `Vole` goes on. While `fun` runs, no process can show a picture, so do long work outside of it.
  When the answer takes over 90 s, the caller exits, but a `fun` that runs goes on to its end. Do not call it again then: it makes its objects twice. `scene/2` is the same.
  `Vole` does not know what `fun` made. Free it before `close/0`, also when a process of the program ends.
  """
  def card(fun, opts \\ []) when is_function(fun, 1), do: ask({:card, fun}, opts |> Keyword.validate!([:on]) |> on())

  # The device that the objects of the caller need, or nil. A nil from the caller is a mistake, because nothing would check it.
  defp on(opts) do
    case Keyword.fetch(opts, :on) do
      {:ok, id} when is_reference(id) -> id
      {:ok, other} -> raise ArgumentError, "not the id of a device: #{inspect(other)}"
      :error -> nil
    end
  end

  @doc """
  Gives the mouse to the window: the pointer hides, and the moves go into the input block `keep`, the first term of `Vole.Vk.Door.hold/1`. `nil` gives it back.
  The answer of Windows comes as `{:vole, {:mouse, :locked}}` or `{:vole, {:mouse, :unlocked}}`. The window must be in front for it.
  When the window loses the focus, the lock ends, and the program asks again after `{:vole, {:focus, true}}`.
  The lock belongs to the calling process until `nil`, and it ends with that process. While it lives, another process gets an `ArgumentError`.
  """
  def mouse(keep) when is_reference(keep) or is_nil(keep), do: ask({:mouse, keep})

  # An error of the graphics process that belongs to the caller raises here.
  defp ask(message, on \\ nil) do
    case call(message, on) do
      :ok -> :ok
      {:ok, result} -> result
      {:error, :new_card} = error -> error
      {:error, kind, e, trace} -> :erlang.raise(kind, e, trace)
    end
  end

  defp call(message, on \\ nil) do
    GenServer.call(Vole, {System.monotonic_time(:millisecond) + @wait, on, message}, @wait)
  catch
    :exit, {:timeout, _} = why ->
      # The only trace of a wait with no end. Each door call that waits is on a dirty scheduler, so this look does not wait for it.
      with pid when is_pid(pid) <- Process.whereis(Vole), {_, stack} <- Process.info(pid, :current_stacktrace) do
        :logger.error("the graphics process gave no answer in #{div(@wait, 1000)} s, it is here:\n#{Exception.format_stacktrace(stack)}")
      end
      :erlang.raise(:exit, why, __STACKTRACE__)
  end

  @doc "Sends the events of the window to a process, first the size of its inside."
  def subscribe(pid \\ self()) when is_pid(pid), do: call({:subscribe, pid})

  @doc "The time for `{:move, from, start, ms, items}`, in microseconds."
  def now do
    {ticks, second} = Door.clock()
    div(ticks * 1_000_000, second)
  end

  @doc """
  What the window shows, read back from the card: `{width, height, pixels}`, 4 bytes (red, green, blue, alpha) for each pixel, or
  nil when the window is minimized. For tests: it makes the images of the window again, so some frames are lost.
  """
  def read, do: call(:read)

  @doc """
  The times of the last frames, the oldest first. `open/1` needs `log: n` for it, and there are up to 9 frames less than `n`. The frames go on while this reads.
  Each frame is a map with its number `id` and these microseconds on the clock of `now/0`: `awake` (the refresh woke the frame thread), `free` (the image was free),
  `submitted` (the card has the work) and `presented` (Windows has the frame). `card` is the microseconds that the card needed for the scene and the pictures, or nil
  when they are not known yet.

  It does not say when a frame came on the screen, or if Windows showed it. New images start a new log: a new size, a scene with an input block of another size,
  `read/0` and a lost card. A minimized window gives `[]`.
  """
  def log do
    {rows, n, ns} = ask(:log)
    {_, second} = Door.clock()
    us = &div(&1 * 1_000_000, second)
    frames = for <<id::little-64, awake::little-64, submitted::little-64, presented::little-64, from::little-64, to::little-64, free::little-64, _::binary-24 <- rows>>, id > 0 do
      %{id: id, awake: us.(awake), free: us.(free), submitted: us.(submitted), presented: us.(presented), card: if(from > 0 and to > 0, do: (to - from) * ns / 1000)}
    end
    last = frames |> Enum.map(& &1.id) |> Enum.max(fn -> 0 end)
    # The frame thread writes while the rows are copied: the newest one can be half done, and the oldest ones can have new numbers in them.
    # shortcut: room for 8 new frames in one copy. More is needed for a log of 1,000,000 frames or for thousands of frames per second.
    frames |> Enum.filter(&(&1.id < last and &1.id > last - n + 8)) |> Enum.sort_by(& &1.id)
  end

  @doc "Closes the window and forgets all pictures."
  def close, do: GenServer.stop(Vole, :normal, @wait)

  @doc false
  def start_link(opts) do
    # This runs in the supervisor. The table is the supervisor's, so the pictures stay when the graphics process crashes.
    # `{pid, came, layer, items}`, `{{:to, pid}}`, `{:window, hwnd}`, `{:losses, [time]}`
    :ets.whereis(Vole) != :undefined || :ets.new(Vole, [:named_table, :public])
    GenServer.start_link(Vole, opts, name: Vole)
  end

  @impl true
  def init(opts) do
    font = &Path.join([System.fetch_env!("WINDIR"), "Fonts", &1])
    opts = Keyword.validate!(opts, [:focus, :layer, :features, :without, log: 0, title: "Elixir", size: {1280, 800}, at: {-0x80000000, -0x80000000},
      fonts: %{reg: font.("segoeui.ttf"), bold: font.("segoeuib.ttf")}])
    cond do
      opts[:log] != 0 and opts[:log] not in 16..1_000_000 -> raise ArgumentError, "not a number of frames for the log: #{inspect(opts[:log])}"
      length(losses()) > @losses -> {:stop, :device_lost_again_and_again}
      true ->
        Process.flag(:trap_exit, true)
        # What a graphics process that crashed left behind.
        :ok = Screen.stop()
        for {_, hwnd} <- :ets.take(Vole, :window), do: Door.window_post(hwnd, 0x8001, 0, 0)
        st = %{opts: opts, items: Items.new(opts[:fonts]), paper: Raster.paper(), letters: [], pics: %{}, to: MapSet.new(), half: nil,
               screen: nil, paint: nil, chain: nil, orders: %{}, id: 0, dirty: false, scene: nil, mouse: nil}
        st = for({{:to, pid}} <- :ets.tab2list(Vole), do: pid) |> Enum.reduce(st, &listen(&2, &1))
        st = for({pid, came, layer, items} <- :ets.tab2list(Vole), do: {pid, came, layer, items}) |> Enum.reduce(st, fn {pid, came, layer, items}, st ->
          Process.monitor(pid)
          put(st, pid, came, layer, items)
        end)
        {{x, y}, {w, h}} = {opts[:at], opts[:size]}
        screen = Screen.open(opts[:title], {x, y, w, h}, Keyword.take(opts, [:focus, :layer, :features, :without]))
        :ets.insert(Vole, {:window, screen.hwnd})
        Process.send_after(self(), :look, 1000)
        # Someone listens already, so this is not the first start.
        {:ok, st |> fill(screen) |> tell(:new_card)}
    end
  end

  @impl true
  # `on` is the device whose objects the request uses.
  def handle_call({limit, on, message}, from, st) when is_integer(limit) do
    cond do
      # The caller gave up.
      System.monotonic_time(:millisecond) >= limit -> {:noreply, st}
      on not in [nil, st.screen.id] -> {:reply, {:error, :new_card}, st}
      true -> handle_call(message, from, st)
    end
  end
  def handle_call({:show, items, layer}, {pid, _}, st) do
    came = case st.pics do
      %{^pid => pic} -> pic.came
      _ -> System.unique_integer([:monotonic])
    end
    try do
      add(st, pid, came, layer, items)
    rescue
      e -> {:reply, {:error, :error, e, __STACKTRACE__}, st}
    else
      {image, new} ->
        if !is_map_key(st.pics, pid), do: Process.monitor(pid)
        :ets.insert(Vole, {pid, came, layer, items})
        {:reply, :ok, if(image == :same, do: new_letters(new, length(new.letters) - length(st.letters)), else: all_letters(new, Map.keys(st.orders)))}
    end
  end
  def handle_call({:subscribe, pid}, _, st) do
    :ets.insert(Vole, {{:to, pid}})
    {w, h} = if st.chain, do: st.chain.size, else: {0, 0}
    send(pid, {:vole, {:size, w, h}})
    {:reply, :ok, listen(st, pid)}
  end
  def handle_call({:scene, fun, input}, {pid, _}, %{scene: old} = st) do
    if taken?(old && old.pid, pid) do
      {:reply, refused("the scene"), st}
    else
      if fun, do: watch(pid)
      new = %{st | scene: fun && %{pid: pid, fun: fun, input: input, error: nil}}
      # The time blocks of a chain have one size.
      new = if room(new.scene) == room(old), do: on_card(new, &draw/1), else: new |> on_card(&no_chain/1) |> fresh()
      case new.scene do
        %{error: {kind, e, trace}} -> {:reply, {:error, kind, e, trace}, new_chain(%{new | scene: old})}
        _ ->
          new = done(new, Map.keys(st.orders))
          # When the card was lost on the way, the scene is gone.
          {:reply, if(fun && new.screen.id != st.screen.id, do: {:error, :new_card}, else: :ok), new}
      end
    end
  end
  def handle_call({:card, fun}, _, st), do: {:reply, tried(fn -> fun.(st.screen) end), st}
  def handle_call({:mouse, keep}, {pid, _}, st) do
    if taken?(st.mouse, pid) do
      {:reply, refused("the mouse"), st}
    else
      case tried(fn -> Door.mouse_lock(st.screen.hwnd, keep || 0, pid) end) do
        {:ok, :ok} = ok -> if keep, do: watch(pid); {:reply, ok, %{st | mouse: keep && pid}}
        other -> {:reply, other, st}
      end
    end
  end
  def handle_call(:log, _, st) do
    {:reply, cond do
      st.opts[:log] == 0 -> {:error, :error, %ArgumentError{message: "Vole.open had no log:"}, []}
      st.chain == nil -> {:ok, {"", 0, 0}}
      true -> {:ok, {Door.peek(elem(st.chain.log, 1), st.chain.log_len * 80), st.chain.log_len, st.screen.ns_per_tick}}
    end, st}
  end
  def handle_call(:read, _, %{chain: nil} = st), do: {:reply, nil, st}
  def handle_call(:read, _, st) do
    # The lists of the pictures of this moment, also when an order for them did not go out yet.
    st = st |> on_card(&draw/1) |> over()
    {:reply, st.chain && picture(st), new_chain(st)}
  end

  @impl true
  # The messages that came before this one are done by now, so many new pictures make one order.
  def handle_info(:draw, st), do: {:noreply, %{st | dirty: false} |> on_card(&draw/1) |> over()}
  # When nothing moves, no other call sees that the card was lost.
  def handle_info(:look, st) do
    Process.send_after(self(), :look, 1000)
    # With one queue, this wait would hold up the frames. While they go on, the frame thread sees a lost card by itself.
    if st.screen.queues == 1 && st.chain && moves?(st), do: {:noreply, st}, else: {:noreply, on_card(st, fn st -> Screen.play!([{:vkQueueWaitIdle, [st.screen.uploads]}]); st end)}
  end
  def handle_info({:frame, :released, id, _}, st) when is_map_key(st.orders, id) do
    {{lists, buffer}, orders} = Map.pop!(st.orders, id)
    Vk.vkFreeCommandBuffers(st.screen.device, st.chain.lists, length(lists), lists)
    Screen.free_buffer(st.screen, buffer)
    {:noreply, %{st | orders: orders}}
  end
  def handle_info({:frame, :stopped, id, result}, st) when is_map_key(st.orders, id) do
    {:noreply, if(result in @new_images, do: new_chain(st), else: again(st, "the frame thread says #{result}"))}
  end
  def handle_info({:frame, :slow, _, _}, st) do
    :logger.warning("Windows refused the priority of a game for the frame thread")
    {:noreply, st}
  end
  def handle_info({:window, hwnd, message, w, l}, %{screen: %{hwnd: hwnd}} = st) do
    {event, half} = Event.decode(message, w, l, st.half)
    st = %{st | half: half}
    if event, do: tell(st, event)
    case event do
      # While someone drags the edge, the sizes of old messages are no longer true. The window knows its size.
      {:size, _, _} -> {:noreply, st |> on_card(fn st -> if Screen.capabilities(st.screen).size == (st.chain || %{size: {0, 0}}).size, do: st, else: no_chain(st) end) |> full()}
      # Nobody listens, so nobody will answer.
      :close when st.to == %MapSet{} -> {:stop, :normal, st}
      _ -> {:noreply, st}
    end
  end
  def handle_info({:over, pid, mark}, st) do
    case st.pics do
      %{^pid => %{mark: ^mark} = pic} -> {:noreply, st |> put(pid, pic.came, pic.layer, pic.items) |> later()}
      _ -> {:noreply, st}
    end
  end
  def handle_info({:DOWN, _, _, pid, _}, st) do
    :ets.delete(Vole, pid)
    :ets.delete(Vole, {:to, pid})
    {pic, pics} = Map.pop(st.pics, pid)
    if st.mouse == pid, do: Door.mouse_lock(st.screen.hwnd, 0, pid)
    st = %{st | pics: pics, to: MapSet.delete(st.to, pid), mouse: if(st.mouse != pid, do: st.mouse)}
    cond do
      st.scene && st.scene.pid == pid -> {:noreply, new_chain(%{st | scene: nil})}
      pic -> {:noreply, later(st)}
      true -> {:noreply, st}
    end
  end
  def handle_info({:vulkan, _, _, id, text}, st) do
    :logger.error("Vulkan's test layer: #{id} #{text}")
    {:noreply, st}
  end
  def handle_info(_, st), do: {:noreply, st}

  @impl true
  # `again` freed everything but the window.
  def terminate({:shutdown, :device_lost_again_and_again}, st), do: Door.window_post(st.screen.hwnd, 0x8001, 0, 0)
  def terminate(reason, st) when reason in [:normal, :shutdown] or elem(reason, 0) == :shutdown do
    Screen.close(empty(st).screen)
    :ets.delete_all_objects(Vole)
    last_words(st)
  end
  # After a crash it is not known what the card still has. The next `init` stops the frame thread and closes the window.
  def terminate(_, _), do: :ok

  # What the validation layer said while everything closed.
  defp last_words(st) do
    receive do {:vulkan, _, _, _, _} = m -> handle_info(m, st); last_words(st) after 0 -> :ok end
  end

  defp listen(st, pid) do
    if pid not in st.to, do: Process.monitor(pid)
    %{st | to: MapSet.put(st.to, pid)}
  end

  defp tell(st, event) do
    for pid <- st.to, do: send(pid, {:vole, event})
    st
  end
  # One process owns the scene, and one the mouse. The message about its end can come after the first call of the next one.
  defp taken?(owner, pid), do: owner not in [nil, pid] and Process.alive?(owner)
  defp refused(what), do: {:error, :error, %ArgumentError{message: "#{what} belongs to another process"}, []}
  defp watch(pid), do: {:process, pid} in elem(Process.info(self(), :monitors), 1) || Process.monitor(pid)
  # Work of a program. Its errors never reach `on_card/2`. When the card was lost in it, `:look` sees that.
  defp tried(work) do
    {:ok, work.()}
  catch
    kind, e -> {:error, kind, e, __STACKTRACE__}
  end

  # Turns the items of a process into records. It raises for a wrong item, before anything changed.
  defp put(st, pid, came, layer, items) do
    now = now()
    {records, letters, kept} = Items.build(items, st.items, now)
    {wave, left} = motion(records, now)
    mark = make_ref()
    # A record keeps its motion, and the clock of the card comes back to the same time after 71 minutes. So the records are made again
    # when the last motion ended, and then the frame thread can sleep.
    if left > 0, do: Process.send_after(self(), {:over, pid, mark}, div(left, 1000) + 2)
    pic = %{came: came, layer: layer, items: items, records: records, moves: wave or left > 0, mark: mark}
    %{st | items: kept, letters: letters ++ st.letters, pics: Map.put(st.pics, pid, pic)}
  end
  # `put` for `show`. When the image of the letters is full, it starts again with the letters of the pictures that show now, so their records are made
  # again too. When these pictures do not fit into an empty image, it raises as `put` does.
  # shortcut: after a crash, `init` puts the same letters into an empty image in another order. Pictures that nearly fill the image can fail to fit then.
  defp add(st, pid, came, layer, items) do
    {:same, put(st, pid, came, layer, items)}
  rescue
    e ->
      Items.full?(e) || reraise e, __STACKTRACE__
      pics = Map.put(st.pics, pid, %{came: came, layer: layer, items: items})
      {:new, Enum.reduce(pics, %{st | items: Items.empty(st.items), letters: []}, fn {pid, p}, st -> put(st, pid, p.came, p.layer, p.items) end)}
  end
  defp new_letters(st, n), do: st |> on_card(fn st -> Paint.add(st.screen, st.paint, Enum.take(st.letters, n)); st end) |> later()
  # The frames of the `old` orders read the old image, so it goes when the card is done with them.
  defp all_letters(st, old) do
    st |> on_card(&%{&1 | paint: Paint.again(&1.screen, &1.paint, &1.letters)}) |> on_card(&draw/1) |> over() |> done(old) |> on_card(&%{&1 | paint: Paint.free_old(&1.screen, &1.paint)})
  end
  # Is there a wave, and how many microseconds do the motions still take? The layout is `@record` in ItemShaders.
  defp motion(records, now) do
    for <<_::binary-56, start::little-32, length::little-32, kind::little-32, _::binary-12 <- records>>, reduce: {false, 0} do
      {wave, left} ->
        <<more::signed-32>> = <<start + length - now::32>>
        {wave or kind == 3, if(length > 0, do: max(left, more), else: left)}
    end
  end

  defp later(%{dirty: true} = st), do: st
  defp later(st) do
    send(self(), :draw)
    %{st | dirty: true}
  end

  defp draw(%{chain: nil} = st), do: st
  defp draw(st) do
    pics = st.pics |> Map.values() |> Enum.sort_by(&{&1.layer, &1.came})
    {lists, buffer} = order = Paint.lists(st.screen, st.chain, st.paint, for(p <- pics, into: <<>>, do: p.records), st.scene && st.scene.fun)
    id = st.id + 1
    # Tick 1 is long over, so the frame thread draws one frame and sleeps.
    try do
      :ok = Screen.show(st.screen, st.chain, lists, id: id, end: if(moves?(st), do: 0, else: 1), input: block(st.scene))
    rescue
      # The door refuses a size above the one of the memory. No other number here comes from a program.
      e in ArgumentError -> Screen.free_buffer(st.screen, buffer); throw({:scene, :error, e, __STACKTRACE__})
    end
    %{st | id: id, orders: Map.put(st.orders, id, order)}
  catch
    # Nothing went out. The caller of `draw` ends this scene, because the chain must be new for that.
    {:scene, kind, e, trace} -> put_in(st.scene.error, {kind, e, trace})
  end

  defp moves?(st), do: st.scene != nil or Enum.any?(st.pics, fn {_, p} -> p.moves end)

  # Everything on the card for a new device.
  defp fill(st, screen) do
    %{st | screen: screen, paint: Paint.new(screen, st.paper, st.letters), chain: Screen.chain(screen, log: st.opts[:log])} |> draw()
  end
  # Each step is work of its own, so `on_card` always gets a state that is true. Do not call these two inside `on_card`.
  defp new_chain(st), do: st |> on_card(&no_chain/1) |> full()
  defp full(st), do: st |> fresh() |> over()
  defp fresh(%{chain: nil} = st), do: st |> on_card(&%{&1 | chain: Screen.chain(&1.screen, input: room(&1.scene), log: &1.opts[:log])}) |> on_card(&draw/1)
  defp fresh(st), do: st
  defp room(nil), do: nil
  defp room(%{input: input}), do: if(input, do: elem(input, 2), else: 0)
  # The state holds the first term, so the memory lives before the first order and after a stop.
  defp block(%{input: {_, at, size}}), do: {at, size}
  defp block(_), do: nil

  # A scene that failed in a later run. The card is done with it before its owner knows.
  defp over(%{scene: %{error: {kind, e, trace}}} = st) do
    :logger.error("the scene ended: #{Exception.format(kind, e, trace)}")
    st |> on_card(&no_chain/1) |> failed() |> full()
  end
  defp over(st), do: st
  # `again` calls it too, so the owner gets this before `:new_card`.
  defp failed(%{scene: %{error: {_, _, _}, pid: pid, fun: fun}} = st) do
    send(pid, {:vole, {:scene, :failed, fun}})
    %{st | scene: nil}
  end
  defp failed(st), do: st

  # Waits until the card is done with these orders. When the frame thread does not answer, a new chain ends them too.
  defp done(st, old) do
    if Enum.any?(old, &is_map_key(st.orders, &1)) do
      receive do
        {:frame, what, id, _} = m when what in [:released, :stopped] and is_map_key(st.orders, id) -> {:noreply, st} = handle_info(m, st); done(st, old)
      after
        5000 -> new_chain(st)
      end
    else
      st
    end
  end

  # What the window shows now, or nil when the window or the card changed in this moment.
  defp picture(st) do
    {lists, _} = st.orders[st.id]
    <<micros::32>> = <<now()::32>>
    Screen.read(st.screen, st.chain, lists, micros, block(st.scene))
  rescue
    e -> :logger.warning("the window was not read: #{Exception.message(e)}"); nil
  end

  # `Screen.free` stops the frame thread first, so the buffers of all orders are free too.
  defp no_chain(%{chain: nil} = st), do: st
  defp no_chain(st) do
    :ok = Screen.free(st.screen, st.chain)
    for {_, {_, buffer}} <- st.orders, do: Screen.free_buffer(st.screen, buffer)
    %{st | chain: nil, orders: %{}}
  end
  defp empty(st) do
    st = no_chain(st)
    Paint.free(st.screen, st.paint)
    %{st | paint: nil}
  end

  # Work with the card. When a call says that the device or the surface is lost, all of it is new after this.
  defp on_card(st, work) do
    work.(st)
  rescue
    e -> if Exception.message(e) =~ "_LOST", do: again(st, Exception.message(e)), else: reraise(e, __STACKTRACE__)
  end
  # What the failed work made itself goes with the lost device.
  defp again(st, why) do
    :logger.warning("the card lost this program, all of it is made again: #{why}")
    :ets.insert(Vole, {:losses, [System.monotonic_time(:second) | losses()]})
    %{screen: s} = st = empty(st)
    :ok = Screen.drop(s)
    st = %{failed(st) | scene: nil}
    if length(losses()) > @losses do
      tell(st, :lost)
      exit({:shutdown, :device_lost_again_and_again})
    end
    st |> reopen({s.hwnd, s.hinstance}, 60) |> tell(:new_card)
  end
  # Once a second, because there is no driver for some time while a new one installs.
  defp reopen(st, window, tries) do
    screen = Screen.open(st.opts[:title], {0, 0, 0, 0}, layer: st.opts[:layer], features: st.opts[:features], without: st.opts[:without], window: window)
    try do
      fill(st, screen)
    rescue
      e -> Screen.drop(screen); reraise e, __STACKTRACE__
    end
  rescue
    e ->
      tries > 0 || reraise e, __STACKTRACE__
      :logger.warning("the card is not back yet: #{e |> Exception.message() |> String.slice(0, 200)}")
      Process.sleep(1000)
      reopen(st, window, tries - 1)
  end
  defp losses do
    now = System.monotonic_time(:second)
    for {_, times} <- :ets.lookup(Vole, :losses), t <- times, now - t < 600, do: t
  end
end
