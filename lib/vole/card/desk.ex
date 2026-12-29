defmodule Vole.Card.Desk do
  @moduledoc false
  # The part of `Vole.Card` that runs in the graphics process. `st` is the state of `Vole`, and `st.card` is this struct.
  #
  # - What each handle means is a row `{{:card, id}, object}` in the table `Vole`, so the calling process can look at it, and a crash of `Vole` does not lose it.
  #   Its `source` is only true or nil, and `{{:source, id}, source}` has it. A process that looks up a row with many bytes in it cleans its memory each time.
  # - A job is one command list on the queue `uploads`: an upload, a reading or a list of `run/1`. A small process waits for its fence and tells `Vole`. Jobs start in the
  #   order in which they came, at most two at one time. Each begins and ends with a barrier against all others.
  # - `own` has the targets that Vole makes for passes, and `inner` the images of `Vole.Paint`. Both have no rows.
  # - `uses` counts the orders, jobs and scenes that have an object. A freed object goes when its count is 0.
  alias Vole.Card.{Memory, Passes}
  alias Vole.{Leftover, Screen, Vk}
  alias Vole.Vk.Door
  import Screen, only: [ok: 1]

  @general :VK_IMAGE_LAYOUT_GENERAL
  # One part of an upload. With 8 MB and two at one time, an upload of 100 MB beside frames costs no frame on a card with two queues, and at most about one with one queue.
  @part 8 * 1024 * 1024
  @running 2
  # The table for all shaders: set 0, sampled images at binding 0, samplers at 1, images to write at 2.
  @images 65_536
  @samplers 1024
  # The name of the buffers that `Vole.World` makes for itself. It fills them again, and no program has to hear of it.
  @quiet "what moves in a world"
  @bindings [VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE: @images, VK_DESCRIPTOR_TYPE_SAMPLER: @samplers, VK_DESCRIPTOR_TYPE_STORAGE_IMAGE: @images]
  @formats %{rgba8: {:VK_FORMAT_R8G8B8A8_UNORM, 4}, srgba8: {:VK_FORMAT_R8G8B8A8_SRGB, 4}, bgra8: {:VK_FORMAT_B8G8R8A8_UNORM, 4}, r8: {:VK_FORMAT_R8_UNORM, 1}, rg8: {:VK_FORMAT_R8G8_UNORM, 2},
             r16f: {:VK_FORMAT_R16_SFLOAT, 2}, rg16f: {:VK_FORMAT_R16G16_SFLOAT, 4}, rgba16f: {:VK_FORMAT_R16G16B16A16_SFLOAT, 8}, r32f: {:VK_FORMAT_R32_SFLOAT, 4},
             rgba32f: {:VK_FORMAT_R32G32B32A32_SFLOAT, 16}, depth: {:VK_FORMAT_D32_SFLOAT, 4}}
  # The formats that only a KTX2 file gives, with the bytes of a block of 4 x 4 pixels. The card only reads them.
  @blocks %{bc1_rgb: {:VK_FORMAT_BC1_RGB_UNORM_BLOCK, 8}, bc1_rgb_srgb: {:VK_FORMAT_BC1_RGB_SRGB_BLOCK, 8}, bc1_rgba: {:VK_FORMAT_BC1_RGBA_UNORM_BLOCK, 8}, bc1_rgba_srgb: {:VK_FORMAT_BC1_RGBA_SRGB_BLOCK, 8},
            bc2: {:VK_FORMAT_BC2_UNORM_BLOCK, 16}, bc2_srgb: {:VK_FORMAT_BC2_SRGB_BLOCK, 16}, bc3: {:VK_FORMAT_BC3_UNORM_BLOCK, 16}, bc3_srgb: {:VK_FORMAT_BC3_SRGB_BLOCK, 16},
            bc4: {:VK_FORMAT_BC4_UNORM_BLOCK, 8}, bc4_signed: {:VK_FORMAT_BC4_SNORM_BLOCK, 8}, bc5: {:VK_FORMAT_BC5_UNORM_BLOCK, 16}, bc5_signed: {:VK_FORMAT_BC5_SNORM_BLOCK, 16},
            bc6h: {:VK_FORMAT_BC6H_UFLOAT_BLOCK, 16}, bc6h_signed: {:VK_FORMAT_BC6H_SFLOAT_BLOCK, 16}, bc7: {:VK_FORMAT_BC7_UNORM_BLOCK, 16}, bc7_srgb: {:VK_FORMAT_BC7_SRGB_BLOCK, 16}}
  # Those that a KTX2 file can have.
  @stored @formats |> Map.delete(:depth) |> Map.merge(@blocks)

  defstruct memory: %Memory{}, set: nil, layout: nil, set_layout: nil, set_pool: nil, lists: nil, cache: nil, cached: 0, pipes: %{}, slots: [], slot: 0, samplers: %{}, own: %{}, inner: %{}, uses: %{}, gone: MapSet.new(),
            orders: %{}, owners: %{}, jobs: %{}, waiting: :queue.new(), running: 0, making: 0, closing: false, after: [], failed: %{}, most: 0, colors: 0, room: 0, samples: 1

  def formats, do: @formats
  def stored, do: @stored
  def blocks?(f), do: is_map_key(@blocks, f)
  @doc "Does the card read the BC formats? Before Vole is open, the answer is yes."
  def blocks?, do: :ets.whereis(Vole) == :undefined or :ets.lookup_element(Vole, :blocks, 2, true)
  @doc "The bytes of so many pixels. At an edge, a block counts as a whole one."
  def bytes(f, w, h) when is_map_key(@blocks, f), do: div(w + 3, 4) * div(h + 3, 4) * elem(@blocks[f], 1)
  def bytes(f, w, h), do: w * h * elem(@formats[f], 1)
  # With `color:`, the passes to the screen draw into an image of half floats, see `Vole.Shown`. Only its last pass draws into :rgb10a2.
  def format(:screen), do: Screen.format(if(Vole.wide?(), do: :rgba16f, else: :bgra8))
  def format(:rgb10a2), do: Screen.format(:rgb10a2)
  # A picture of Vole with half floats, see `Vole.Paint.onto/2`.
  def format(:wide), do: Screen.format(:rgba16f)
  def format(f), do: elem(@formats[f] || @blocks[f], 0)

  @doc "What Vole knows about a handle. It raises when the object is gone."
  def object(%{id: id} = handle) do
    case (try do :ets.lookup(Vole, {:card, id}) rescue ArgumentError -> Vole.gone!() end) do
      [{_, %{gone: false} = o}] -> o
      # Its number was guessed, because the caller of `image/2` or `buffer/2` still waits for it.
      [{_, %{gone: :new}}] -> Passes.bad("#{Passes.name(handle)} is not ready yet")
      _ -> Process.whereis(Vole) || Vole.gone!(); Passes.bad("#{Passes.name(handle)} is free already, or its owner ended. Make it again before you use it")
    end
  end
  @doc "Is the object of this handle still here?"
  def here?(%{id: id}), do: match?([{_, %{gone: false}}], :ets.lookup(Vole, {:card, id}))
  # A scene still has what its program freed.
  defp row(%{id: id}), do: row(id)
  defp row(id), do: :ets.lookup_element(Vole, {:card, id}, 2)
  defp put(o), do: (:ets.insert(Vole, {{:card, o.id}, o}); o)
  defp forget(id), do: for(what <- [:source, :card], do: :ets.delete(Vole, {what, id}))
  defp rows, do: Vole |> :ets.match({{:card, :_}, :"$1"}) |> List.flatten() |> Enum.sort_by(& &1.id)

  # --- a new device and the end of one ---

  @doc "Everything for a new device, and all objects again."
  def open(st) do
    s = st.screen
    d = s.device
    :ets.insert(Vole, {:blocks, s.blocks})
    {nil, [%{properties: %{limits: l}, pNext: [{_, more}]}]} = Vk.vkGetPhysicalDeviceProperties2(s.card, {:one, %{pNext: [VkPhysicalDeviceVulkan13Properties: %{}]}})
    bound = [:VK_DESCRIPTOR_BINDING_UPDATE_AFTER_BIND_BIT, :VK_DESCRIPTOR_BINDING_PARTIALLY_BOUND_BIT, :VK_DESCRIPTOR_BINDING_UPDATE_UNUSED_WHILE_PENDING_BIT]
    set_layout = ok(Vk.vkCreateDescriptorSetLayout(d, %{flags: :VK_DESCRIPTOR_SET_LAYOUT_CREATE_UPDATE_AFTER_BIND_POOL_BIT,
      pNext: [VkDescriptorSetLayoutBindingFlagsCreateInfo: %{pBindingFlags: for(_ <- @bindings, do: bound)}],
      pBindings: for({{type, n}, i} <- Enum.with_index(@bindings), do: %{binding: i, descriptorType: type, descriptorCount: n, stageFlags: :VK_SHADER_STAGE_ALL})}, nil, :out))
    pool = ok(Vk.vkCreateDescriptorPool(d, %{flags: :VK_DESCRIPTOR_POOL_CREATE_UPDATE_AFTER_BIND_BIT, maxSets: 1, pPoolSizes: for({t, n} <- @bindings, do: %{type: t, descriptorCount: n})}, nil, :out))
    layout = ok(Vk.vkCreatePipelineLayout(d, %{pSetLayouts: [set_layout], pPushConstantRanges: [%{stageFlags: :VK_SHADER_STAGE_ALL, size: 256}]}, nil, :out))
    # The first bytes are what Vulkan says about the maker, the card and the driver, so another driver has another file.
    empty = ok(Vk.vkCreatePipelineCache(d, %{}, nil, :out))
    head = d |> cache_bytes(empty) |> binary_part(0, 32)
    Vk.vkDestroyPipelineCache(d, empty, nil)
    old = saved(head)
    # What waited for the last device goes on with this one.
    card = %__MODULE__{after: (st.card && st.card.after) || [], set_layout: set_layout, set_pool: pool, layout: layout, most: Enum.min([l.maxImageDimension2D, l.maxFramebufferWidth, l.maxFramebufferHeight]), colors: l.maxColorAttachments, room: more.maxBufferSize, samples: Bitwise.band(l.framebufferColorSampleCounts, l.framebufferDepthSampleCounts), cached: byte_size(old),
      cache: ok(Vk.vkCreatePipelineCache(d, if(old == "", do: %{}, else: %{initialDataSize: byte_size(old), pInitialData: old}), nil, :out)),
      set: hd(ok(Vk.vkAllocateDescriptorSets(d, %{descriptorPool: pool, descriptorSetCount: 1, pSetLayouts: [set_layout]}, {:out, 1}))),
      lists: ok(Vk.vkCreateCommandPool(d, %{queueFamilyIndex: 0}, nil, :out))}
    st = %{st | card: card}
    # Samplers and slots are the same as on the last device, because data can have their numbers in it.
    samplers = :ets.match_object(Vole, {{:sampler, :_}, :_})
    st = Enum.reduce(samplers, st, fn {{_, opts}, slot}, st -> sampler(st, opts, slot) end)
    # A scene comes back with all that it had, also with what its program freed.
    kept = for {_, w} <- st.windows, {id, _} <- uses(w), do: id
    held = MapSet.new(kept)
    {rows, gone} = Enum.split_with(rows(), &(&1.gone != true or &1.id in held))
    for o <- gone, do: forget(o.id)
    taken = MapSet.new(for %{slot: n} <- rows, do: n)
    top = Enum.max(taken, fn -> -1 end) + 1
    st = put_in(st.card, %{st.card | slot: top, slots: Enum.reject(0..(top - 1)//1, &(&1 in taken)), gone: MapSet.new(for %{gone: true} = o <- rows, do: o.id), making: 1})
    rows |> Enum.reduce(hold(st, kept), fn o, st -> if(o.gone == true, do: st, else: own(st, o)) |> make(o) end) |> ready(for o <- rows, do: o.id)
  end

  # The last step of a new device, because its processes use the device.
  # Runs the sources one after the other beside `Vole`, because a file or a function can take long. Then the owners hear what came back without its changes.
  def refill(st) do
    # An owner can end in this time, so all objects are held until its end.
    st = hold(st, for(o <- rows(), do: o.id))
    refill_next(st, for(o <- rows(), o.source != nil, do: o), for(o <- rows(), o.changed, do: o))
  end
  defp refill_next(%{card: %{closing: how}} = st, _, _) when how != false, do: st
  defp refill_next(st, [], changed) do
    for {pid, list} <- Enum.group_by(changed, & &1.owner), do: send(pid, {:vole, {:reset, for(o <- list, do: o.handle)}})
    for o <- changed, do: put(%{row(o) | changed: false})
    # The passes of the scenes change their objects again.
    lists = for {name, %{scene: %{fun: list}}} when is_list(list) <- st.windows, do: {name, list}
    for {_, list} <- lists, do: changes(list)
    # The pictures have no name here, because no scene has their errors.
    shaders = for {_, w} <- st.windows, {_, p} <- w.pics, s <- p.drawing.shaders, uniq: true, do: s
    refill_scenes(st, if(shaders == [], do: lists, else: lists ++ [{nil, shaders}]), for(o <- rows(), do: o.id))
  end
  defp refill_next(st, [o | rest], changed) do
    # A file can have changed since then, and the handle keeps its size.
    work = fn ->
      case Vole.Card.load(:ets.lookup_element(Vole, {:source, o.id}, 2), o.format, o[:multiply], o[:profile], blocks?(o.format)) do
        {w, h, bytes} when o.ask == {w, h} and not is_map_key(o, :stored) -> bytes
        %Vole.Ktx2{size: size, format: format, levels: levels, bytes: bytes} when o.ask == size and o.format == format and o.stored == levels -> bytes
        bytes when o.kind == :buffer and byte_size(bytes) == o.size -> bytes
        _ -> raise "it has another size now, or another format or number of levels, and it must keep those that it had at first"
      end
    end
    filled = fn
      st, {:error, why} when why != :new_card ->
        :logger.error("#{Passes.name(o.handle)} is empty after a new card, because its source failed: #{inspect(why)}")
        next = fn st, _ -> refill_next(st, rest, Enum.uniq([o | changed])) end
        # A part of the bytes can be there. Vulkan has no call that clears blocks, so they get zeros as bytes, which are black.
        if o.kind == :image and blocks?(o.format) do
          {w, h} = o.size
          upload(st, o, for(n <- 0..(o.levels - 1), do: :binary.copy(<<0>>, bytes(o.format, side(w, n), side(h, n)))), nil, next)
        else
          start(st, %{uses: [o.id], how: [], bytes: 0, memory: nil, then: next, calls: fn l, _ -> first(l, o.id, true) end})
        end
      st, _ -> refill_next(st, rest, changed)
    end
    beside(st, work, fn
      st, {:ok, bytes} -> upload(st, o, bytes, whole(row(o)), filled)
      st, error -> filled.(st, error)
    end)
  end

  # The pipelines of the scene of each window and of the pictures, and then the end of the refill. `all` are the objects that `refill/1` holds.
  defp refill_scenes(st, [], all) do
    for f <- Enum.reverse(st.card.after), do: f.()
    for name <- Map.keys(st.windows), do: send(self(), {:draw, name})
    release(put_in(st.card, %{st.card | making: 0, after: []}), all)
  end
  defp refill_scenes(st, [{name, list} | rest], all) do
    pipelines(st, list, fn
      st, {:error, :new_card} -> st
      st, {:error, e} when name == nil ->
        :logger.error("the pictures with a shader in filter: come without these groups after a new card: #{Exception.message(e)}")
        refill_scenes(st, rest, all)
      st, {:error, e} -> if(st.windows[name][:scene], do: put_in(st.windows[name].scene.error, {:error, e, []}), else: st) |> refill_scenes(rest, all)
      st, _ -> refill_scenes(st, rest, all)
    end)
  end

  @doc "Runs `fun` when all objects are there again."
  def later(st, fun), do: update_in(st.card.after, &[fun | &1])

  # Waits for the work of now. `which` gets the objects of a job, each with `:read` or `:write`, or nil for other work beside `Vole`. A lost card ends each wait.
  defp quiet(st, which) do
    case for {pid, {uses, _, _}} <- st.card.jobs, which.(uses), into: %{}, do: {pid, true} do
      none when none == %{} -> st
      pids -> receive do
        {:card, pid, result} when is_map_key(pids, pid) -> st |> done(pid, result) |> quiet(which)
        {:DOWN, _, _, pid, why} when is_map_key(pids, pid) -> st |> done(pid, died(why)) |> quiet(which)
      end
    end
  end
  # Waits for these jobs, and no other job starts before the end of `work`, which gives `{answer, st}`.
  defp settled_for(st, which, work) do
    device = st.screen.id
    {answer, st} = st.card.running |> update_in(&(&1 + 1000)) |> quiet(&(&1 != nil and which.(&1))) |> work.()
    # A new device counts from 0.
    {answer, if(st.screen.id == device, do: st.card.running |> update_in(&(&1 - 1000)) |> next(), else: st)}
  end
  @doc "Waits for the jobs with these objects, because the scene that `work` makes will use them. When both only read an object, there is nothing to wait for. What waits starts after it, so it sees the new scene."
  def settled(st, uses, work), do: settled_for(st, fn job -> Enum.any?(job, fn {id, how} -> is_map_key(uses, id) and (how == :write or uses[id] == :write) end) end, work)

  @doc "Destroys all that this device has. The rows stay for the next one, and with `:end` there is none. No window has an order by now."
  def close(%{card: nil} = st, _), do: st
  def close(st, how) do
    # What did not start yet hears that its device is gone.
    waiting = :queue.to_list(st.card.waiting)
    st = put_in(st.card, %{st.card | waiting: :queue.new(), closing: how, running: 1000})
    st = Enum.reduce(waiting, st, fn job, st -> job.then.(st, {:error, :new_card}) end)
    # A job that ends here with success still tells its caller so.
    st = st |> quiet(fn _ -> true end) |> save()
    c = st.card
    d = st.screen.device
    for o <- rows() ++ Map.values(c.own) ++ Map.values(c.inner), o.kind == :image, do: Vk.Call.play(image_gone(d, o))
    for {_, b} <- c.memory.blocks, do: block_gone(d, b)
    for {_, p} <- c.pipes, do: Vk.vkDestroyPipeline(d, p, nil)
    for {_, {_, x}} <- c.samplers, do: Vk.vkDestroySampler(d, x, nil)
    Vk.vkDestroyPipelineCache(d, c.cache, nil)
    Vk.vkDestroyCommandPool(d, c.lists, nil)
    Vk.vkDestroyPipelineLayout(d, c.layout, nil)
    Vk.vkDestroyDescriptorPool(d, c.set_pool, nil)
    Vk.vkDestroyDescriptorSetLayout(d, c.set_layout, nil)
    # Those that waited for a refill wait for the next one.
    %{st | card: %__MODULE__{after: c.after}}
  end

  # --- objects ---

  def handle({:make, ask, bytes}, {pid, _} = from, st) do
    id = System.unique_integer([:positive, :monotonic])
    {slot, st} = if ask.kind == :image, do: slot(st), else: {nil, st}
    handle = if ask.kind == :buffer, do: %Vole.Card.Buffer{id: id, name: ask.name}, else: %Vole.Card.Image{id: id, slot: slot, format: ask.format, name: ask.name}
    o = Map.merge(ask, %{source: ask.source && true, id: id, handle: handle, owner: ask.owner || pid, gone: :new, changed: false})
    o = if slot, do: Map.put(o, :slot, slot), else: o
    st = st |> own(o) |> make(o)
    # After `make/2`, which can raise. Then no object is there whose end would delete this row.
    if ask.source, do: :ets.insert(Vole, {{:source, id}, ask.source})
    # Its owner can have ended by now.
    ready = fn ->
      with [{_, %{gone: :new} = o}] <- :ets.lookup(Vole, {:card, id}), do: put(%{o | gone: false})
      GenServer.reply(from, {:ok, handle})
    end
    # When the card is lost now, the next one has the object too, with its bytes.
    finish = fn
      st, {:error, :new_card} -> later(st, fn -> ready.() end)
      st, {:error, _} = error -> answer(from, free(st, row(id)), error)
      st, _ -> ready.(); st
    end
    {:noreply, if(bytes, do: upload(st, o, bytes, whole(row(o)), finish, &first(&1, id, false)),
      else: start(st, %{uses: [id], how: [], bytes: 0, memory: nil, then: finish, calls: fn l, _ -> first(l, id, true) end}))}
  end
  def handle({:write, handle, bytes, place}, from, st) do
    o = object(handle)
    # A buffer of `Vole.World` comes back with its last bytes.
    if handle.name == @quiet and place == 0 do
      rest = 8 * (o.size - byte_size(bytes))
      :ets.insert(Vole, {{:source, o.id}, fn -> bytes <> <<0::size(rest)>> end})
    else
      put(%{o | changed: true})
    end
    {:noreply, upload(st, o, bytes, place, &answer(from, &1, &2), fn _ -> [] end, [{o.id, :write}])}
  end
  def handle({:read, handle}, from, st) do
    o = object(handle)
    # The size of a `:screen` image counts when the job starts.
    size = fn -> case row(o.id) do %{kind: :buffer, size: n} -> n; %{size: {w, h}, format: f} -> bytes(f, w, h) end end
    calls = fn l, b ->
      case row(o.id) do
        %{kind: :buffer} = o -> [{:vkCmdCopyBuffer, [l, o.vk, b.vk, 1, [%{srcOffset: o.at, dstOffset: b.at, size: o.size}]]}]
        o -> [{:vkCmdCopyImageToBuffer, [l, o.vk, @general, b.vk, 1, [region(o, b.at, whole(o))]]}]
      end
    end
    # A new size waits for this job, so the size is still the one of the bytes.
    then = fn
      st, {:ok, bytes} -> GenServer.reply(from, {:ok, if(o.kind == :image, do: with({w, h} <- row(o.id).size, do: {w, h, bytes}), else: bytes)}); st
      st, error -> answer(from, st, error)
    end
    {:noreply, start(st, %{uses: [o.id], how: [{o.id, :read}], bytes: size, memory: :back, calls: calls, then: then})}
  end
  def handle({:run, passes}, from, st) do
    # The caller checked the list, but an object can be gone since then.
    list = Passes.here!(passes, &object/1)
    fits!(st, :main, list)
    ids = Passes.ids(list)
    # The shaders can take long, so the objects are held until then.
    {:noreply, st |> hold(ids) |> pipelines(list, fn st, result ->
      st = if result == :ok, do: run(st, list, ids, from), else: answer(from, st, result)
      release(st, ids)
    end)}
  end
  def handle({:sampler, opts}, _, st) do
    {n, st} = sampler(st, opts)
    {:reply, {:ok, n}, st}
  end
  def handle({:free, handle}, _, st), do: {:reply, :ok, free(st, object(handle))}
  # What Vole has for its pictures is not in these numbers: the images of the letters and the sums, and the pipelines of `Vole.Paint`.
  def handle(:stats, _, st) do
    {used, all, blocks} = used(st)
    kinds = Enum.frequencies_by(rows(), & &1.kind)
    {:reply, {:ok, %{used: used, reserved: all, blocks: blocks, buffers: kinds[:buffer] || 0, images: kinds[:image] || 0, pipelines: Enum.count(st.card.pipes, fn {key, _} -> key not in st.paint.own end), waiting: :queue.len(st.card.waiting) + st.card.running}}, st}
  end
  def handle({:times, name}, _, st) when is_map_key(st.windows, name), do: {:reply, {:ok, times(st, name)}, st}
  def handle({:times, name}, _, st), do: {:reply, {:error, :error, %ArgumentError{message: "there is no window #{inspect(name)}"}, []}, st}

  defp run(st, list, ids, from) do
    how = for {id, _, _, write} <- list |> Passes.uses(fn _ -> {1, 1} end) |> List.flatten(), is_integer(id), do: {id, if(write, do: :write, else: :read)}
    for {id, :write} <- how, do: put(%{row(id) | changed: true})
    # A `:screen` image can have a new size since the call, so the targets come when the job starts.
    targets = fn st, job ->
      fits!(st, :main, list)
      {keys, st} = own_targets(st, :main, list)
      # A list with no targets leaves those of the one before it.
      st = st |> hold(keys) |> let_go(if(keys == [], do: [], else: others(st, :run, :main, keys)))
      {%{job | uses: job.uses ++ keys, calls: fn l, _ -> Passes.calls(list, frame(st, %{list: l, size: size(st, :main)})) end}, st}
    end
    start(st, %{uses: ids, how: how, bytes: 0, memory: nil, then: &answer(from, &1, &2), targets: targets, calls: nil})
  end

  @doc "A new device is an error of its own for the caller, and any other one raises there. When `Vole` closes there is no new device, and the caller exits with `Vole`."
  def answer(_, %{card: %{closing: :end}} = st, {:error, :new_card}), do: st
  def answer(from, st, result) do
    GenServer.reply(from, case result do {:error, %{__exception__: true} = e} -> {:error, :error, e, []}; {:ok, _} -> :ok; r -> r end)
    st
  end

  defp own(st, o) do
    watch(o.owner)
    update_in(st.card.owners[o.owner], &MapSet.put(&1 || MapSet.new(), o.id))
  end
  defp watch(pid), do: {:process, pid} in elem(Process.info(self(), :monitors), 1) || Process.monitor(pid)

  @doc "Runs `work`, which reads these images on another queue than the frames, while no job and no window writes one of them."
  def still(st, images, work) do
    settled(st, Map.new(images, &{&1.id, :read}), fn st ->
      stop = clashes(st, for(i <- images, do: {i.id, :read}))
      for name <- stop, do: Screen.stop(st.windows[name].hwnd)
      answer = work.(st)
      {answer, replay(st, stop)}
    end)
  end

  @doc "The objects of a process that ended."
  def ended(st, pid), do: Enum.reduce((st.card && st.card.owners[pid]) || [], st, &free(&2, row(&1)))

  defp free(st, %{gone: true}), do: st
  defp free(st, o) do
    put(%{o | gone: true})
    st = update_in(st.card.owners, fn all ->
      left = MapSet.delete(all[o.owner], o.id)
      if MapSet.size(left) == 0, do: Map.delete(all, o.owner), else: Map.put(all, o.owner, left)
    end)
    st |> hold([o.id]) |> update_in([Access.key(:card), Access.key(:gone)], &MapSet.put(&1, o.id)) |> release([o.id])
  end

  @doc "Counts one more use of each of these, or one less."
  def hold(st, ids), do: update_in(st.card.uses, fn uses -> Enum.reduce(ids, uses, fn id, uses -> Map.update(uses, id, 1, &(&1 + 1)) end) end)
  def release(st, ids) do
    Enum.reduce(ids, st, fn id, st ->
      case st.card.uses[id] do
        # The device of this use is gone.
        nil -> st
        1 -> destroy(update_in(st.card.uses, &Map.delete(&1, id)), id, id in st.card.gone)
        n -> put_in(st.card.uses[id], n - 1)
      end
    end)
  end
  defp destroy(st, _, false), do: st
  defp destroy(st, id, true) do
    o = st.card.own[id] || st.card.inner[id] || row(id)
    if o.kind == :image, do: Vk.Call.play(image_gone(st.screen.device, o))
    forget(id)
    st = give(st, o.place)
    c = st.card
    %{st | card: %{c | gone: MapSet.delete(c.gone, id), own: Map.delete(c.own, id), inner: Map.delete(c.inner, id), slots: if(o[:slot], do: [o.slot | c.slots], else: c.slots)}}
  end
  defp image_gone(d, o), do: for(v <- Enum.uniq([o.view, o.level]), do: {:vkDestroyImageView, [d, v, nil]}) ++ [{:vkDestroyImage, [d, o.vk, nil]}]

  defp slot(%{card: %{slots: [n | rest]}} = st), do: {n, put_in(st.card.slots, rest)}
  defp slot(%{card: %{slot: n}} = st) when n < @images, do: {n, put_in(st.card.slot, n + 1)}
  # shortcut: Vole has 2 of them for its own images, and needs one more for a moment when the letters get full or the sums need another size. Keep some free when a program comes near this number.
  defp slot(_), do: Passes.bad("there is room for #{@images} images at one time")

  @doc "The number of the sampler with these options, and the state with it."
  def sampler(st, opts) do
    st = if is_map_key(st.card.samplers, opts), do: st, else: sampler(st, opts, map_size(st.card.samplers))
    {elem(st.card.samplers[opts], 0), st}
  end
  defp sampler(st, opts, slot) do
    slot < @samplers || Passes.bad("there is room for #{@samplers} different samplers")
    {filter, mip} = if opts[:filter] == :nearest, do: {:VK_FILTER_NEAREST, :VK_SAMPLER_MIPMAP_MODE_NEAREST}, else: {:VK_FILTER_LINEAR, :VK_SAMPLER_MIPMAP_MODE_LINEAR}
    wrap = fn :repeat -> :VK_SAMPLER_ADDRESS_MODE_REPEAT; :mirror -> :VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT; _ -> :VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE end
    {x, y} = with(one when is_atom(one) <- opts[:wrap], do: {one, one})
    # Each card that has it goes to 16.
    soft = opts[:anisotropy] != nil and st.screen.anisotropy
    x = ok(Vk.vkCreateSampler(st.screen.device, %{magFilter: filter, minFilter: filter, mipmapMode: mip, addressModeU: wrap.(x), addressModeV: wrap.(y), addressModeW: wrap.(x), maxLod: 1000.0,
      anisotropyEnable: soft, maxAnisotropy: if(soft, do: opts[:anisotropy] * 1.0, else: 1.0),
      compareEnable: opts[:compare] != nil, compareOp: if(opts[:compare] == :less_equal, do: :VK_COMPARE_OP_LESS_OR_EQUAL, else: :VK_COMPARE_OP_LESS)}, nil, :out))
    into_table(st, 1, slot, %{sampler: x})
    :ets.insert(Vole, {{:sampler, opts}, slot})
    put_in(st.card.samplers[opts], {slot, x})
  end
  defp into_table(st, binding, slot, info) do
    {type, _} = Enum.at(@bindings, binding)
    Vk.vkUpdateDescriptorSets(st.screen.device, 1, [%{dstSet: st.card.set, dstBinding: binding, dstArrayElement: slot, descriptorCount: 1, descriptorType: type, pImageInfo: [info]}], 0, nil)
  end

  # While `:main` is minimized, nobody knows the size of the screen, so after a lost card an image keeps the one that it had.
  defp make(%{windows: %{main: %{chain: nil}}} = st, %{ask: {:screen, _}, size: size} = o), do: make(st, o, size)
  defp make(st, o), do: make(st, o, o[:ask] && pixels(o.ask, st))
  defp make(st, %{kind: :buffer} = o, _) do
    # 256 is enough for each use of a buffer. The card fills whole words only.
    {place, st} = take(st, :buffer, div(o.size + 3, 4) * 4, 256)
    b = block(st, place)
    put(Map.merge(o, %{place: place, vk: b.vk, at: elem(place, 2), address: b.address + elem(place, 2)}))
    st
  end
  defp make(st, %{kind: :image} = o, {w, h} = size) do
    max(w, h) <= st.card.most || Passes.bad("this card takes images of at most #{st.card.most} pixels in each direction, and not #{inspect(size)}")
    st.screen.blocks or not blocks?(o.format) || Passes.bad("this card cannot read the BC formats, and the KTX2 file of this image has #{inspect(o.format)}. Take a PNG, JPEG or WebP file for it")
    # A file with one level can have the others made here. One with more has as many as its image.
    levels = cond do o[:stored] not in [nil, 1] -> o.stored; o.mipmaps -> length(Integer.digits(max(w, h), 2)); true -> 1 end
    target = cond do o.format == :depth -> [:VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT]; blocks?(o.format) -> []; true -> [:VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT] end
    usage = [:VK_IMAGE_USAGE_SAMPLED_BIT, :VK_IMAGE_USAGE_TRANSFER_SRC_BIT, :VK_IMAGE_USAGE_TRANSFER_DST_BIT] ++ target ++ if(o.written, do: [:VK_IMAGE_USAGE_STORAGE_BIT], else: [])
    {o, st} = image(st, Map.merge(o, %{size: size, levels: levels}), usage, 1)
    put(o)
    into_table(st, 0, o.slot, %{imageView: o.view, imageLayout: @general})
    if o.written, do: into_table(st, 2, o.slot, %{imageView: o.level, imageLayout: @general})
    st
  end
  defp image(st, o, usage, samples) do
    d = st.screen.device
    {w, h} = o.size
    vk = ok(Vk.vkCreateImage(d, %{imageType: :VK_IMAGE_TYPE_2D, format: format(o.format), extent: %{width: w, height: h, depth: 1}, mipLevels: o.levels, arrayLayers: 1, samples: samples, usage: usage}, nil, :out))
    {place, st} = try do
      {nil, [need]} = Vk.vkGetImageMemoryRequirements(d, vk, :out)
      take(st, if(o[:alone], do: {:alone, {:image, need.memoryTypeBits}}, else: {:image, need.memoryTypeBits}), need.size, need.alignment)
    rescue
      e -> Vk.vkDestroyImage(d, vk, nil); reraise e, __STACKTRACE__
    end
    {:VK_SUCCESS, []} = Vk.vkBindImageMemory(d, vk, block(st, place).memory, elem(place, 2))
    # shortcut: when a view fails (no memory of the processor), the image stays until the device goes.
    view = fn n -> ok(Vk.vkCreateImageView(d, %{image: vk, viewType: :VK_IMAGE_VIEW_TYPE_2D, format: format(o.format), subresourceRange: %{range(o) | levelCount: n}}, nil, :out)) end
    all = view.(o.levels)
    if o[:name], do: named(d, :VK_OBJECT_TYPE_IMAGE, vk, o.name)
    {Map.merge(o, %{place: place, vk: vk, view: all, level: if(o.levels == 1, do: all, else: view.(1))}), st}
  end

  # The name for the validation layer and a graphics debugger. Vulkan has the call only with `layer: true`. A buffer is a part of a larger one, so there is no handle that can have its name.
  defp named(d, type, handle, name), do: Vk.Call.address(:vkSetDebugUtilsObjectNameEXT) && Vk.vkSetDebugUtilsObjectNameEXT(d, %{objectType: type, objectHandle: handle, pObjectName: to_string(name)})

  @doc """
  An image of Vole itself, with `{x, y, w, h, bytes}` in it and zeros around them: its handle, and the state. Passes can draw into one with the format `:r16f`, `:rgba16f`, `:bgra8` or `:screen`. It stands in `st.card.inner`.
  `let_go/2` ends it. An error raises, and the one of a lost card has `_LOST` in its text.
  """
  def internal(st, size, format, parts) do
    {slot, st} = slot(st)
    id = System.unique_integer([:positive, :monotonic])
    {o, st} = image(st, %{id: id, kind: :image, size: size, format: format, levels: 1, slot: slot, alone: true}, [:VK_IMAGE_USAGE_SAMPLED_BIT, :VK_IMAGE_USAGE_TRANSFER_DST_BIT] ++ if(format != :r8, do: [:VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT], else: []), 1)
    into_table(st, 0, slot, %{imageView: o.view, imageLayout: @general})
    {%Vole.Card.Image{id: id, slot: slot, format: format}, put_in(st.card.inner[id], o) |> copy(o, parts, &[first(&1, o, true), everything(&1)])}
  end
  @doc "The same for a buffer of this many bytes. Nothing is in it, not even zeros."
  def internal(st, size) do
    {place, st} = take(st, {:alone, :buffer}, size, 16)
    b = block(st, place)
    id = System.unique_integer([:positive, :monotonic])
    {%Vole.Card.Buffer{id: id}, put_in(st.card.inner[id], %{id: id, kind: :buffer, size: size, vk: b.vk, address: b.address, place: place})}
  end
  @doc "Copies more parts into such an image, or parts `{at, bytes}` into such a buffer. Frames can go on, because they do not read these places yet."
  def add(st, _, []), do: st
  def add(st, %Vole.Card.Buffer{} = handle, parts) do
    vk = st.card.inner[handle.id].vk
    {places, _} = Enum.map_reduce(parts, 0, fn {to, bytes}, at -> {%{srcOffset: at, dstOffset: to, size: byte_size(bytes)}, at + byte_size(bytes)} end)
    submit(st, %{uses: [], how: [], bytes: IO.iodata_to_binary(for({_, bytes} <- parts, do: bytes)), memory: {:alone, :up}, then: &good!/2,
      calls: fn l, b -> [{:vkCmdCopyBuffer, [l, b.vk, vk, length(places), for(p <- places, do: %{p | srcOffset: b.at + p.srcOffset})]}] end}, :now)
  end
  def add(st, handle, parts), do: copy(st, st.card.inner[handle.id], parts, fn _ -> [] end)
  # Waits for the card, because the next lists read the image.
  defp copy(st, o, parts, before) do
    {places, {_, bytes}} = Enum.map_reduce(parts, {0, []}, fn {x, y, w, h, b}, {at, bytes} -> {{at, {x, y, w, h}}, {at + byte_size(b), [bytes, b]}} end)
    calls = fn l, b -> [before.(l), if(b, do: {:vkCmdCopyBufferToImage, [l, b.vk, o.vk, @general, length(places), for({at, place} <- places, do: region(o, b.at + at, place))]}, else: [])] end
    submit(st, %{uses: [], how: [], bytes: if(parts == [], do: 0, else: IO.iodata_to_binary(bytes)), memory: if(parts != [], do: {:alone, :up}), then: &good!/2, calls: calls}, :now)
  end
  defp good!(_, {:error, :new_card}), do: raise("Vulkan says VK_ERROR_DEVICE_LOST")
  defp good!(_, {:error, e}), do: raise(e)
  defp good!(st, _), do: st

  # The calls that give a new image its only layout, and zeros in place of what was in the memory before.
  defp first(l, id, zeros) do
    o = if is_integer(id), do: row(id), else: id
    if o.kind == :buffer, do: if(zeros, do: [{:vkCmdFillBuffer, [l, o.vk, o.at, elem(o.place, 3), 0]}], else: []), else: first_image(l, o, zeros)
  end
  # Blocks cannot be cleared. No frame and no scene reads them before their file comes, see `refill_next/3`.
  defp first_image(l, o, zeros) do
    range = %{range(o) | levelCount: o.levels}
    clear = if o.format == :depth, do: {:vkCmdClearDepthStencilImage, [l, o.vk, @general, %{depth: 0.0}, 1, [range]]}, else: {:vkCmdClearColorImage, [l, o.vk, @general, %{float32: [0.0, 0.0, 0.0, 0.0]}, 1, [range]]}
      [{:vkCmdPipelineBarrier2, [l, %{pImageMemoryBarriers: [%{image: o.vk, subresourceRange: range, oldLayout: :VK_IMAGE_LAYOUT_UNDEFINED, newLayout: @general,
        srcQueueFamilyIndex: :VK_QUEUE_FAMILY_IGNORED, dstQueueFamilyIndex: :VK_QUEUE_FAMILY_IGNORED, srcStageMask: :VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
        dstStageMask: :VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, dstAccessMask: [:VK_ACCESS_2_MEMORY_READ_BIT, :VK_ACCESS_2_MEMORY_WRITE_BIT]}]}]} | if(zeros and not blocks?(o.format), do: [clear], else: [])]
  end
  # The same for many images, and the card is done with it after this call.
  defp ready(st, []), do: st
  defp ready(st, ids), do: submit(st, %{uses: [], how: [], bytes: 0, memory: nil, then: fn st, _ -> st end, calls: fn l, _ -> Enum.flat_map(ids, &first(l, &1, true)) end}, :now)
  defp range(o), do: %{aspectMask: aspect(o), levelCount: 1, layerCount: 1}
  defp aspect(%{format: :depth}), do: :VK_IMAGE_ASPECT_DEPTH_BIT
  defp aspect(_), do: :VK_IMAGE_ASPECT_COLOR_BIT
  defp region(o, at, {x, y, w, h}, level \\ 0), do: %{bufferOffset: at, imageSubresource: %{aspectMask: aspect(o), mipLevel: level, layerCount: 1}, imageOffset: %{x: x, y: y}, imageExtent: %{width: w, height: h, depth: 1}}
  defp side(n, level), do: max(Bitwise.bsr(n, level), 1)
  defp whole(%{kind: :buffer}), do: 0
  defp whole(%{size: {w, h}}), do: {0, 0, w, h}

  # An object belongs to no window, so `:screen` is the size of `:main` here and in `run/1`.
  defp pixels({:screen, part}, st), do: with({w, h} <- size(st, :main).(:screen) || {1, 1}, do: {max(round(w * part), 1), max(round(h * part), 1)})
  defp pixels(size, _), do: size

  @doc "The images of the size of the screen again, after a new size of `:main`. No frame of this window runs now. While `:main` is minimized, they stay, because another window can show them."
  def resize(%{card: %{set: set}} = st, _) when set == nil, do: st
  def resize(%{card: nil} = st, _), do: st
  def resize(st, name) do
    main = name == :main and st.windows.main.chain != nil
    # The targets first, because their memory can be what the images need.
    st = let_go(st, others(st, :scene, name, []) ++ if(main, do: others(st, :run, name, []), else: []))
    rows = for %{kind: :image, ask: {:screen, _} = ask} = o <- if(main, do: rows(), else: []), pixels(ask, st) != o.size, do: o
    if rows == [] do
      st
    else
      # What waits starts after it, with the new images.
      settled_for(st, fn _ -> true end, fn st ->
        ids = for o <- rows, do: o.id
        # The frames of another window can read them too. Its lists have the old images in them.
        st = for({other, w} <- st.windows, {order, _} <- w.orders, Enum.any?(st.card.orders[order].uses, &(&1 in ids)), uniq: true, do: other) |> Enum.reduce(st, &Vole.no_orders(&2, &1))
        # One that was free already can be gone since then, with its last job or its last list.
        rows = for o <- rows, [{_, now}] <- [:ets.lookup(Vole, {:card, o.id})], do: now
        st = Enum.reduce(rows, st, fn o, st ->
          Vk.Call.play(image_gone(st.screen.device, o))
          st |> give(o.place) |> make_one(o, Enum.uniq([pixels(o.ask, st), o.size, {1, 1}]))
        end)
        {:ok, ready(st, for(o <- rows, do: o.id))}
      end) |> elem(1)
    end
  end
  # An image with no room for its new size keeps the old one, because no program made a call that can raise.
  defp make_one(st, o, [size]), do: make(st, o, size)
  defp make_one(st, o, [size | sizes]) do
    make(st, o, size)
  rescue
    e ->
      if lost(e) == :new_card, do: reraise(e, __STACKTRACE__)
      :logger.error("#{Passes.name(o.handle)} is no longer of the size of the screen: #{Exception.message(e)}")
      make_one(st, o, sizes)
  end

  # --- memory ---

  # `{:alone, kind}` gives a block of just this size, that goes at once with its thing.
  defp take(st, {:alone, _} = kind, size, align) do
    {place, memory} = Memory.take(%{st.card.memory | block: 0}, kind, size, align, &new_block(st, &1, &2))
    {place, put_in(st.card.memory, %{memory | block: st.card.memory.block})}
  end
  defp take(st, kind, size, align) do
    {place, memory} = Memory.take(st.card.memory, kind, size, align, &new_block(st, &1, &2))
    {place, put_in(st.card.memory, memory)}
  end
  defp give(st, place), do: update_in(st.card.memory, &Memory.give(&1, place, fn b -> block_gone(st.screen.device, b) end))
  defp block(st, {kind, n, _, _}), do: st.card.memory.blocks[{kind, n}]
  # Without what Vole has for itself.
  defp used(st), do: Memory.used(%{st.card.memory | blocks: Map.reject(st.card.memory.blocks, &match?({{{:alone, _}, _}, _}, &1))})
  # A block of images is memory, and a block of buffers is one buffer. `:up` has bytes on the way to the card, and `:back` those that come from it.
  defp new_block(st, {:alone, kind}, size), do: new_block(st, kind, size)
  defp new_block(st, {:image, bits}, size), do: %{memory: allocate(st, bits, size, [[:VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT], []], nil), vk: nil}
  defp new_block(st, kind, size) do
    size <= st.card.room || no_room(st, size, "at most #{div(st.card.room, 1_048_576)} MB in one buffer")
    d = st.screen.device
    usage = [:VK_BUFFER_USAGE_TRANSFER_SRC_BIT, :VK_BUFFER_USAGE_TRANSFER_DST_BIT] ++
      if(kind == :buffer, do: [:VK_BUFFER_USAGE_STORAGE_BUFFER_BIT, :VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT, :VK_BUFFER_USAGE_INDEX_BUFFER_BIT, :VK_BUFFER_USAGE_INDIRECT_BUFFER_BIT], else: [])
    vk = ok(Vk.vkCreateBuffer(d, %{size: size, usage: usage}, nil, :out))
    host = [:VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT, :VK_MEMORY_PROPERTY_HOST_COHERENT_BIT]
    memory = try do
      {nil, [need]} = Vk.vkGetBufferMemoryRequirements(d, vk, :out)
      wanted = case kind do :buffer -> [[:VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT], []]; :up -> [host]; :back -> [[:VK_MEMORY_PROPERTY_HOST_CACHED_BIT | host], host] end
      allocate(st, need.memoryTypeBits, need.size, wanted, if(kind == :buffer, do: [VkMemoryAllocateFlagsInfo: %{flags: [:VK_MEMORY_ALLOCATE_DEVICE_ADDRESS_BIT]}]))
    rescue
      e -> Vk.vkDestroyBuffer(d, vk, nil); reraise e, __STACKTRACE__
    end
    {:VK_SUCCESS, []} = Vk.vkBindBufferMemory(d, vk, memory, 0)
    %{vk: vk, memory: memory, address: if(kind == :buffer, do: d |> Vk.vkGetBufferDeviceAddress(%{buffer: vk}) |> elem(0)), host: if(kind != :buffer, do: ok(Vk.vkMapMemory(d, memory, 0, :VK_WHOLE_SIZE, 0, :out)))}
  end
  defp allocate(st, bits, size, wishes, next) do
    kind = Enum.find_value(wishes, fn flags ->
      wanted = Enum.sum_by(flags, &Vk.Const.get/1)
      st.screen.memory |> Enum.with_index() |> Enum.find_value(fn {m, i} -> Bitwise.band(Bitwise.bsr(bits, i), 1) == 1 and Bitwise.band(m.propertyFlags, wanted) == wanted && i end)
    end)
    # Vulkan does not allow the question for more than all of it.
    room = Enum.at(st.screen.memory, kind).room
    size <= room || no_room(st, size, "all of it is #{div(room, 1_048_576)} MB")
    case Vk.vkAllocateMemory(st.screen.device, %{allocationSize: size, memoryTypeIndex: kind, pNext: next}, nil, :out) do
      {:VK_SUCCESS, [m]} -> m
      {r, _} when r in [:VK_ERROR_OUT_OF_DEVICE_MEMORY, :VK_ERROR_OUT_OF_HOST_MEMORY, :VK_ERROR_TOO_MANY_OBJECTS] ->
        no_room(st, size, r)
      other -> ok(other)
    end
  end
  defp no_room(st, size, why), do: raise("the card has no room for #{div(size, 1_048_576) + 1} MB more. Vole uses #{div(elem(used(st), 1), 1_048_576)} MB of it now (#{why}). Take a smaller size, or give back what no frame needs with Vole.Card.free/1")
  defp block_gone(d, b) do
    if b.vk, do: Vk.vkDestroyBuffer(d, b.vk, nil)
    Vk.vkFreeMemory(d, b.memory, nil)
  end

  # --- jobs ---

  # Bytes for an object, in parts. `then.(st, result)` runs after the last one.
  # `before` gives the calls before the first part, and `how` is what `clashes/2` takes.
  # A list of bytes has all levels of an image, and `place` does not count.
  defp upload(st, o, bytes, place, then, before \\ fn _ -> [] end, how \\ []) do
    parts = parts(o, bytes, place)
    smaller = o[:mipmaps] == true and is_binary(bytes)
    last = length(parts) - 1
    # The caller hears of a part that failed, also when the last one is good.
    id = make_ref()
    part = fn st, {:error, _} = error -> update_in(st.card.failed, &Map.put_new(&1, id, error)); st, _ -> st end
    all = fn st, result ->
      {error, failed} = Map.pop(st.card.failed, id)
      then.(put_in(st.card.failed, failed), if(match?({:ok, _}, result), do: error || result, else: result))
    end
    for {{bytes, at}, i} <- Enum.with_index(parts), reduce: st do
      st -> start(st, %{uses: [o.id], how: how, bytes: bytes, memory: :up, then: if(i == last, do: all, else: part), calls: fn l, b ->
        [if(i == 0, do: before.(l), else: []),
         if(o.kind == :buffer, do: {:vkCmdCopyBuffer, [l, b.vk, row(o).vk, 1, [%{srcOffset: b.at, dstOffset: row(o).at + at, size: byte_size(bytes)}]]},
          # A `:screen` image can be smaller by now.
          else: case for({from, level, place} <- at, level > 0 or inside?(place, row(o).size), do: region(o, b.at + from, place, level)) do
            [] -> []
            all -> {:vkCmdCopyBufferToImage, [l, b.vk, row(o).vk, @general, length(all), all]}
          end),
         if(i == last and smaller, do: [everything(l) | Passes.mipmaps(l, row(o))], else: [])]
      end})
    end
  end
  defp inside?({x, y, w, h}, {width, height}), do: x + w <= width and y + h <= height
  defp parts(%{kind: :buffer}, bytes, at), do: for(i <- 0..max(div(byte_size(bytes) - 1, @part), 0), do: {binary_part(bytes, i * @part, min(@part, byte_size(bytes) - i * @part)), at + i * @part})
  # Whole rows of an image, or of its blocks: `{bytes, [{from, level, place}]}`. Small levels share a part. Each piece has whole pixels or blocks, so the next one begins where Vulkan wants it.
  defp parts(o, bytes, place) do
    levels = if is_list(bytes), do: (with {w, h} <- row(o).size, do: for({b, n} <- Enum.with_index(bytes), do: {b, n, {0, 0, side(w, n), side(h, n)}})), else: [{bytes, 0, place}]
    high = if blocks?(o.format), do: 4, else: 1
    pieces = for {bytes, level, {x, y, w, h}} <- levels, row = bytes(o.format, w, high), rows = max(div(@part, row), 1), i <- 0..div(h - 1, rows * high) do
      n = min(rows * high, h - i * rows * high)
      {binary_part(bytes, i * rows * row, bytes(o.format, w, n)), level, {x, y + i * rows * high, w, n}}
    end
    pieces |> Enum.chunk_while({[], 0}, fn {b, _, _} = piece, {all, size} ->
      if all == [] or size + byte_size(b) <= @part, do: {:cont, {[piece | all], size + byte_size(b)}}, else: {:cont, Enum.reverse(all), {[piece], byte_size(b)}}
    end, fn {all, _} -> {:cont, Enum.reverse(all), nil} end) |> Enum.map(fn
      [{bytes, level, place}] -> {bytes, [{0, level, place}]}
      all -> {places, _} = Enum.map_reduce(all, 0, fn {b, level, place}, from -> {{from, level, place}, from + byte_size(b)} end); {IO.iodata_to_binary(for({b, _, _} <- all, do: b)), places}
    end)
  end

  @doc false
  # The windows whose running scene, a picture or an order uses one of these objects, when one of both writes it. With no window the frames are on the queue of the jobs. While objects are made again, no scene runs.
  # A picture of now can have no order yet, and an order can still have the picture before it.
  def clashes(%{card: %{making: 0}} = st, how) when how != [] do
    for {name, %{hwnd: hwnd} = w} when hwnd != nil <- st.windows,
        now = Map.merge(for({_, p} <- w.pics, id <- for({_, _, %{data: %{id: id}}} <- p.pieces, do: id) ++ Enum.map(p.images, & &1.id), into: %{}, do: {id, :read}), uses(w)),
        all = [now | for({_, %{window: ^name, how: how}} <- st.card.orders, do: Map.new(how, fn {id, write} -> {id, if(write, do: :write, else: :read)} end))],
        Enum.any?(how, fn {id, how} -> Enum.any?(all, &(is_map_key(&1, id) and (how == :write or &1[id] == :write))) end), do: name
  end
  def clashes(_, _), do: []
  defp uses(w), do: (w.scene && w.scene[:uses]) || %{}

  defp start(%{card: %{closing: how}} = st, job) when how != false, do: job.then.(st, {:error, :new_card})
  defp start(st, job), do: st |> hold(job.uses) |> update_in([Access.key(:card), Access.key(:waiting)], &:queue.in(job, &1)) |> next()
  defp next(%{card: %{running: n}} = st) when n >= @running, do: st
  defp next(st) do
    case :queue.out(st.card.waiting) do
      {:empty, _} -> st
      {{:value, job}, rest} -> st |> put_in([Access.key(:card), Access.key(:waiting)], rest) |> submit(job) |> next()
    end
  end
  # Gives a job to the card. With `:now` this waits for it, for a short job that the next call needs. An error goes to `then` of the job.
  defp submit(st, job, wait \\ :beside) do
    d = st.screen.device
    stop = clashes(st, job.how)
    for name <- stop, do: Screen.stop(st.windows[name].hwnd)
    st = update_in(st.card.running, &(&1 + 1))
    case sent(st, job) do
      {:ok, st, job, fence, over} ->
        open = fn -> elem(Vk.vkWaitForFences(d, 1, [fence], true, 0xFFFFFFFFFFFFFFFF), 0) end
        cond do
          stop != [] -> result = open.(); st |> replay(stop) |> over.({:ok, result})
          wait == :now -> over.(st, {:ok, open.()})
          # An object that `how` does not name gets its first bytes, and `:write` comes after `:read`, so it stays.
          true -> beside(st, open, over, job.uses |> Map.new(&{&1, :write}) |> Map.merge(Map.new(Enum.sort(job.how))))
        end
      {:error, st, job, why} -> st |> replay(stop) |> job.then.({:error, why}) |> finished(job)
    end
  end
  defp sent(st, job) do
    {d, pool} = {st.screen.device, st.card.lists}
    {job, st} = targets(st, job)
    bytes = if is_function(job.bytes), do: job.bytes.(), else: job.bytes
    size = if is_binary(bytes), do: byte_size(bytes), else: bytes
    # 256 is a multiple of each pixel, and the card copies best from such a place.
    {place, st} = if job.memory, do: take(st, job.memory, max(size, 1), 256), else: {nil, st}
    back = fn st -> if place, do: give(st, place), else: st end
    try do
      b = place && Map.put(block(st, place), :at, elem(place, 2))
      if is_binary(bytes), do: Door.poke(b.host + b.at, bytes)
      [l] = ok(Vk.vkAllocateCommandBuffers(d, %{commandPool: pool, commandBufferCount: 1}, {:out, 1}))
      fence = ok(Vk.vkCreateFence(d, %{}, nil, :out))
      Screen.play!(List.flatten([{:vkBeginCommandBuffer, [l, %{flags: :VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT}]}, everything(l), job.calls.(l, b), everything(l), {:vkEndCommandBuffer, [l]},
        {:vkQueueSubmit, [st.screen.uploads, 1, [%{pCommandBuffers: [l]}], fence]}]))
      {:ok, st, job, fence, fn st, result ->
        # A fence that nobody opened belongs to a lost device.
        answer = case result do
          {:ok, :VK_SUCCESS} -> {:ok, if(job.memory == :back, do: Door.peek(b.host + b.at, size))}
          _ -> send(self(), :look); {:error, :new_card}
        end
        Vk.vkDestroyFence(d, fence, nil)
        Vk.vkFreeCommandBuffers(d, pool, 1, [l])
        # The job still has its objects in `then`, so their rows are there.
        st |> back.() |> job.then.(answer) |> finished(job)
      end}
    rescue
      e -> {:error, back.(st), job, lost(e)}
    end
  rescue
    e -> {:error, st, job, lost(e)}
  end
  # Making the targets is a short job of its own, and the next ones wait until this one is on the queue.
  defp targets(st, %{targets: make} = job) do
    {job, st} = st.card.running |> update_in(&(&1 + 1000)) |> make.(job)
    {job, update_in(st.card.running, &(&1 - 1000))}
  end
  defp targets(st, job), do: {job, st}
  defp lost(e), do: if(Exception.message(e) =~ "_LOST", do: (send(self(), :look); :new_card), else: e)
  defp finished(st, job), do: st |> release(job.uses) |> update_in([Access.key(:card), Access.key(:running)], &(&1 - 1)) |> next()
  # The frames of these windows go on with the lists that they had.
  defp replay(st, names), do: Enum.reduce(names, st, &if(&2.windows[&1].chain, do: Vole.again_order(&2, &1), else: &2))

  # `everything` waits for all before it, and shows it to all after it and to the processor.
  defp everything(l) do
    all = [:VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, :VK_PIPELINE_STAGE_2_HOST_BIT]
    Passes.memory(l, {[:VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT], [:VK_ACCESS_2_MEMORY_WRITE_BIT], all, [:VK_ACCESS_2_MEMORY_READ_BIT, :VK_ACCESS_2_MEMORY_WRITE_BIT, :VK_ACCESS_2_HOST_READ_BIT]})
  end

  # Work in a process beside `Vole`. `then.(st, {:ok, value} | {:error, why})` runs in `Vole` after it.
  defp beside(st, work, then, uses \\ nil) do
    me = self()
    {pid, monitor} = spawn_monitor(fn -> send(me, {:card, self(), try do Leftover.use(me); {:ok, work.()} catch :error, e -> {:error, Exception.normalize(:error, e, __STACKTRACE__)}; _, e -> {:error, e} end}) end)
    put_in(st.card.jobs[pid], {uses, then, monitor})
  end
  @doc "The end of a piece of work, `{:card, pid, result}`. When a process that belongs to the work crashed, there is only the `:DOWN` of the work."
  def done(st, pid, result) do
    {{_, then, monitor}, jobs} = Map.pop!(st.card.jobs, pid)
    Process.demonitor(monitor, [:flush])
    then.(put_in(st.card.jobs, jobs), result)
  end
  def died(why), do: {:error, %RuntimeError{message: Exception.format_exit(why)}}

  # --- pipelines ---

  @doc "Makes the pipelines that a list still needs, beside `Vole`. `then.(st, :ok | {:error, why})` runs after it, at once when all are there."
  def pipelines(st, list, then, uses \\ nil)
  def pipelines(%{card: %{closing: how}} = st, _, then, _) when how != false, do: then.(st, {:error, :new_card})
  def pipelines(st, list, then, uses) do
    {d, c} = {st.screen.device, st.card}
    case Passes.pipelines(list) -- Map.keys(c.pipes) do
      [] -> then.(st, :ok)
      keys ->
        me = self()
        work = fn ->
          keys |> Task.async_stream(fn key ->
            Leftover.use(me)
            {r, out} = case Passes.pipeline_info(key, c.layout, &format/1) do
              {:compute, info} -> Vk.vkCreateComputePipelines(d, c.cache, 1, [info], nil, {:out, 1})
              {:draw, info} -> Vk.vkCreateGraphicsPipelines(d, c.cache, 1, [info], nil, {:out, 1})
            end
            {key, r, out}
          end, timeout: :infinity, ordered: false) |> Enum.map(fn {:ok, made} -> made end)
        end
        beside(st, work, fn
          st, {:ok, made} ->
            # Another list can have asked for the same one at the same time.
            {twice, new} = Enum.split_with(for({k, :VK_SUCCESS, [[p]]} <- made, do: {k, p}), fn {k, _} -> is_map_key(st.card.pipes, k) end)
            for {_, p} <- twice, do: Vk.vkDestroyPipeline(d, p, nil)
            names = Passes.pipeline_names(list)
            for {k, p} <- new, do: named(d, :VK_OBJECT_TYPE_PIPELINE, p, names[k])
            # shortcut: a pipeline stays until the device goes. A program that makes thousands of shaders needs an end for old ones.
            st = save(update_in(st.card.pipes, &Map.merge(&1, Map.new(new))))
            case for({_, r, _} <- made, r != :VK_SUCCESS, do: r) do
              [] -> then.(st, if(st.card.closing != false, do: {:error, :new_card}, else: :ok))
              [:VK_ERROR_DEVICE_LOST | _] -> send(self(), :look); then.(st, {:error, :new_card})
              [r | _] -> then.(st, {:error, %RuntimeError{message: "Vulkan did not take a shader: #{r}. The validation layer (layer: true) says why"}})
            end
          st, error -> then.(st, error)
        end, uses)
    end
  end

  @doc "The same for passes of Vole itself, and it waits for them, and for no other work. An error raises."
  def pipelines!(st, list), do: st |> pipelines(list, &good!/2, :now) |> quiet(&(&1 == :now))

  # The file of the pipelines: a hash, then the bytes of Vulkan. A broken file must never reach a driver.
  defp saved(head) do
    file = cache_file(head)
    for f <- Path.wildcard(Path.join(Path.dirname(file), "pipelines-*")), f != file, do: File.rm(f)
    case File.read(file) do
      {:ok, <<hash::binary-32, data::binary>>} when binary_part(data, 0, 32) == head -> if :crypto.hash(:sha256, data) == hash, do: data, else: ""
      _ -> ""
    end
  end
  defp cache_file(head), do: Path.join(:filename.basedir(:user_cache, "vole"), "pipelines-" <> Base.encode16(:crypto.hash(:md5, head)))
  defp cache_bytes(d, cache) do
    {:VK_SUCCESS, [size, _]} = Vk.vkGetPipelineCacheData(d, cache, :out, nil) |> then(fn {r, [n | more]} -> {r, [n, more]} end)
    {:VK_SUCCESS, [_, data]} = Vk.vkGetPipelineCacheData(d, cache, {:one, size}, {:out, size})
    data
  end
  defp save(st) do
    data = cache_bytes(st.screen.device, st.card.cache)
    if byte_size(data) != st.card.cached do
      file = cache_file(binary_part(data, 0, 32))
      new = "#{file}.#{System.pid()}"
      # A disk with no room is no reason to stop.
      with :ok <- File.mkdir_p(Path.dirname(file)), :ok <- File.write(new, [:crypto.hash(:sha256, data), data]), do: File.rename(new, file)
    end
    put_in(st.card.cached, byte_size(data))
  rescue
    # The device can be lost.
    MatchError -> st
  end

  # --- the scene ---

  @doc "The passes of a new scene of this window, which the caller checked, and what they use."
  def scene(st, name, passes) do
    list = Passes.here!(passes, &object/1)
    fits!(st, name, list)
    all = list |> Passes.uses(size(st, name)) |> List.flatten()
    uses = for {id, writes} <- Enum.group_by(all, &elem(&1, 0), &elem(&1, 3)), is_integer(id), into: %{}, do: {id, if(true in writes, do: :write, else: :read)}
    changes(list)
    {list, uses}
  end
  # What a compute pass changes is gone after a lost card. A target is drawn again.
  def quiet, do: @quiet
  defp changes(list), do: for(%{kind: :compute} = p <- list, h <- p.writes, h.name != @quiet, do: put(%{row(h) | changed: true}))
  # What only the card and the sizes of now can say about a list.
  defp fits!(st, name, list) do
    # A minimized window has no size, and a scene that shows later finds its mistake then.
    Passes.sizes!(if(st.windows[name].chain, do: list, else: Enum.reject(list, &(&1[:to] && :screen in &1.to))), size(st, name))
    # Each new size of `:main` changes such an image, and the size of this window stays.
    for %{to: to, depth: depth} <- list, name != :main, :screen in to, %{id: _} = h <- [depth | to], match?(%{ask: {:screen, _}}, row(h)),
      do: Passes.bad("#{Passes.name(h)} has the size of the window :main, so a pass of another window does not draw into it together with :screen. Give it a pass of its own")
    for %{to: to} <- list, length(to) > st.card.colors, do: Passes.bad("this card draws into at most #{st.card.colors} images at one time, and not #{length(to)}")
    has = st.card.samples
    for %{samples: n} <- list, Bitwise.band(has, n) == 0, do: Passes.bad("this card has no samples: #{n}. It has #{for(i <- [1, 2, 4, 8], Bitwise.band(has, i) != 0, do: i) |> Enum.join(", ")}")
  end

  @doc """
  The function that `Screen.lists/4` calls one time for all images of this window, as `{:same, function}`, and the state. It holds what the order `id` has until `over/2`.
  `list` is the scene, or `[]`, and `pictures` are the passes of Vole behind it. Only those of the scene have times.
  """
  def order(st, name, list, pictures, id) do
    {own, st} = own_targets(st, name, list)
    n = length(list) * 2
    images = length(st.windows[name].chain.images)
    pool = if list != [], do: ok(Vk.vkCreateQueryPool(st.screen.device, %{queryType: :VK_QUERY_TYPE_TIMESTAMP, queryCount: n * images}, nil, :out))
    # What was never written has no time, and Vulkan needs a reset before the first look.
    if pool, do: Vk.vkResetQueryPool(st.screen.device, pool, 0, n * images)
    all = list ++ pictures
    how = Passes.how(all)
    ids = Map.keys(how) ++ own
    # The barriers of a list know its own calls only. All lists are on one queue, so for each two of them it is enough that the later one waits for the other, and the other for it.
    wait = if shared?(st, name, how), do: &[everything(&1)], else: fn _ -> [] end
    # Those of an older list go when no frame has them.
    st = st |> hold(ids) |> let_go(others(st, :scene, name, own)) |> put_in([Access.key(:card), Access.key(:orders), id], %{uses: ids, window: name, how: how, pool: pool, count: n, images: images, names: for(p <- list, do: p.name || p.kind)})
    {{:same, &(wait.(&1.list) ++ calls(st, all, Map.merge(&1, %{pool: pool, timed: length(list), first: Vk.Pack.each(&1.index, fn i -> i * n end)})) ++ wait.(&1.list))}, st}
  end
  # Does a list of another window use one of these objects, when one of both writes it? The targets of `own` need no look: each list that has them writes them at the same stages.
  defp shared?(st, name, how) do
    Enum.any?(st.card.orders, fn {_, o} -> o.window != name and Enum.any?(how, fn {id, write} -> is_map_key(o.how, id) and (write or o.how[id]) end) end)
  end
  @doc "The calls of passes for one image. `f` is the map of `Screen.lists/4`, also for a target that belongs to no window."
  def calls(st, passes, f), do: Passes.calls(passes, frame(st, %{f | size: &if(&1 == :screen, do: f.size, else: object(st, &1).size)}))
  @doc "The card is done with an order."
  def over(st, id) do
    case pop_in(st.card.orders[id]) do
      {nil, st} -> st
      {o, st} -> if(o.pool, do: Vk.vkDestroyQueryPool(st.screen.device, o.pool, nil)); release(st, o.uses)
    end
  end

  defp frame(st, more), do: Map.merge(%{layout: st.card.layout, set: st.card.set, pipes: st.card.pipes, own: Map.new(st.card.own, fn {k, o} -> {k, o.view} end), objects: &object(st, &1)}, more)
  defp object(st, h), do: st.card.inner[h.id] || row(h)
  # The size of what a pass draws into, with the images of this window as `:screen`.
  defp size(st, name) do
    chain = st.windows[name].chain
    fn :screen -> chain && chain.size; h -> object(st, h).size end
  end

  # Targets that nobody sees: their content ends with the pass. All lists of one size share them.
  defp own_targets(st, name, list) do
    keys = Passes.own(list, size(st, name))
    # One that was to go with its last job stays.
    st = update_in(st.card.gone, &MapSet.difference(&1, MapSet.new(keys)))
    {keys, Enum.reduce(keys -- Map.keys(st.card.own), st, fn {:own, _, size, format, samples, _} = key, now ->
      usage = if format == :depth, do: :VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT, else: :VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT
      {o, now} = try do
        image(now, %{id: key, kind: :image, size: size, format: format, levels: 1}, [usage], samples)
      rescue
        e -> own_undo(st.card, now); reraise e, __STACKTRACE__
      end
      put_in(now.card.own[key], o) |> own_ready(o)
    end)}
  end
  # Vole goes on with the state from before these targets, so nothing but this knows those that were made.
  defp own_undo(before, %{card: now, screen: %{device: d}}) do
    for {key, o} <- now.own, not is_map_key(before.own, key), do: Vk.Call.play(image_gone(d, o))
    for {id, b} <- now.memory.blocks, not is_map_key(before.memory.blocks, id), do: block_gone(d, b)
  end

  # The targets of `run/1` or of scenes that this list does not have, and not the newest order of another window. A program can draw pictures of many sizes.
  defp others(st, place, name, keys) do
    used = for {other, %{id: id}} when other != name <- st.windows, %{uses: uses} <- [st.card.orders[id]], do: uses
    for {:own, ^place, _, _, _, _} = k <- Map.keys(st.card.own), k not in keys and not Enum.any?(used, &(k in &1)), do: k
  end
  # These targets go when no job and no frame has them.
  def let_go(st, keys), do: st.card.gone |> update_in(&MapSet.union(&1, MapSet.new(keys))) |> hold(keys) |> release(keys)

  # Frames start after it, and no other job of the queue is awaited but those that stand before it.
  defp own_ready(st, o), do: submit(st, %{uses: [], how: [], bytes: 0, memory: nil, then: fn st, _ -> st end, calls: fn l, _ -> first(l, o, false) end}, :now)

  # The newest set of times of this window that is complete.
  defp times(st, name) do
    with %{pool: pool} = o when pool != nil <- st.card.orders[st.windows[name].id],
         [_ | _] = sets <- (for i <- 0..(o.images - 1), {:VK_SUCCESS, [bytes]} <- [Vk.vkGetQueryPoolResults(st.screen.device, o.pool, i * o.count, o.count, o.count * 8, {:out, o.count * 8}, 8, :VK_QUERY_RESULT_64_BIT)], do: bytes) do
      newest = Enum.max_by(sets, fn <<t::little-64, _::binary>> -> t end)
      Enum.zip(o.names, for(<<a::little-64, b::little-64 <- newest>>, do: Float.round((b - a) * st.screen.ns_per_tick / 1000, 1)))
    else
      _ -> []
    end
  end
end
