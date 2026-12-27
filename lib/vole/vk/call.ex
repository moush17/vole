defmodule Vole.Vk.Call do
  @moduledoc """
  Makes calls. The functions of `Vole.Vk` come here. Arguments are in Vulkan's order, in the forms of `Vole.Vk.Pack`.

      Vole.Vk.Call.bind()
      {:VK_SUCCESS, [instance]} = Vole.Vk.vkCreateInstance(%{pApplicationInfo: %{apiVersion: :VK_API_VERSION_1_4}}, nil, :out)
      {:VK_SUCCESS, [count, cards]} = Vole.Vk.vkEnumeratePhysicalDevices(instance, :out, {:out, 8})

  `bind/2` finds the address of each call. Call it again with the new instance, and again with the new device.

  The result is `{what the call returned, [each value that Vulkan filled]}`.
  """
  import Bitwise, only: [<<<: 2, |||: 2]
  alias Vole.Vk
  alias Vole.Vk.{Commands, Const, Door, Pack}

  @doc """
  Finds the address of each call for all processes of this BEAM: with nothing for the first calls, then with an instance, then
  with a device too. A device call goes straight to the driver. A call of an extension that is not on has no address.
  """
  # shortcut: one device at a time. A program with two devices needs the addresses in a value of its own.
  def bind(instance \\ 0, device \\ 0) do
    loader = Door.library()
    loader != 0 || raise "this PC has no Vulkan: #{if match?({:win32, _}, :os.type()), do: "there is no vulkan-1.dll, which comes with the driver", else: "libvulkan.so.1 is not there (the package libvulkan1 on Debian and Ubuntu, vulkan-loader on Fedora, vulkan-icd-loader on Arch)"}.\n" <> Vole.Screen.driver()
    find = {:vkGetInstanceProcAddr, loader}
    global = [{:vkGetInstanceProcAddr, loader} | addresses(find, 0, names([:global]))]
    :persistent_term.put(Vk, Map.new(global))
    more = if instance == 0, do: [], else: addresses(find, instance, names(if device == 0, do: [:instance, :device], else: [:instance]))
    known = Map.new(global ++ more)
    :persistent_term.put(Vk, known)
    if instance != 0 and device == 0, do: tell_ends(instance, known)
    if device != 0 do
      known = Map.merge(known, Map.new(addresses({:vkGetDeviceProcAddr, known[:vkGetDeviceProcAddr]}, device, names([:device]))))
      :persistent_term.put(Vk, known)
      tell_ends(device, known)
    end
    :ok
  end
  # With the addresses of this `bind`. Those for all processes can be of another one in this moment.
  defp tell_ends(card, known), do: Door.card_functions(card, for(n <- ends(), into: <<>>, do: <<known[n] || 0::little-64>>))
  defp names(levels) do
    calls = for {n, c} <- Commands.calls(), c.level in levels, n != :vkGetInstanceProcAddr, do: n
    again = for {n, a} <- Commands.aliases(), Commands.get(a).level in levels, do: n
    calls ++ again
  end
  defp addresses({name, at}, owner, names) do
    results = play(for(n <- names, do: {name, [owner, to_string(n)]}), fn _ -> at end)
    for {n, {a, []}} <- Enum.zip(names, results), a != 0, do: {n, a}
  end

  @doc "The address of a call, or nil."
  def address(name), do: Map.get(:persistent_term.get(Vk, %{}), name)

  def run(name, args), do: hd(play([{name, args}]))

  @doc """
  Makes a list of `{name, args}` in one step of the door. A call cannot use a result of an earlier one.

  `{:draws, [list, layout, head, draws]}` stands for three calls for each `{pipeline, instances, tail}` of `draws`: it takes the pipeline, pushes the bytes `head <> tail`, and draws 6 corners.
  Its result is one `{nil, []}`. It is for the many draws of a picture, and costs about a tenth of the three calls.
  """
  def play(calls, address \\ &known/1) do
    {heads, bytes, places, reads} = pack(calls)
    {results, bytes} = Door.play(addressed(heads, address), bytes, places)
    unpack(calls, results, bytes, reads)
  end

  @doc """
  Records the same calls into some lists. What differs is `{:each, _}` in the calls, see `Vole.Vk.Pack`, so the bytes are made one time and get their other values for each list.
  Vulkan can fill nothing in these calls. Returns what the last call returned for each list, and what the next `play_each/3` can take as `kept`: the bytes of these calls. They come from
  the arguments only, so a call that is there again has the same ones, and what is gone on the card is in no list again by them.
  """
  def play_each(calls, lists, kept \\ []) do
    {heads, all, places, kept} = pack_each(calls, lists, kept)
    known = :persistent_term.get(Vk, %{})
    heads = addressed(heads, &(known[&1] || known(&1)))
    ret = Commands.get(elem(List.last(calls), 0)).ret
    results = for bytes <- all do
      {results, _} = Door.play(heads, bytes, places)
      Pack.get(ret, results, byte_size(results) - 8, %{})
    end
    {results, kept}
  end
  # How many of the last calls a new one is compared with. With all of them, the time grows with the square of the picture.
  # shortcut: after more changed or missing calls than this in a row, the others of this picture are made new. The next picture finds all of them again.
  @ahead 64
  @doc "The bytes of `play_each/3` without the calls: `{[{name, pattern, place of the arguments}], [bytes of a list], places, kept}`."
  def pack_each(calls, lists, kept \\ []) do
    # Most calls stand in the order of the last time, so the look goes on after the last hit.
    {now, _} = Enum.map_reduce(calls, kept, fn call, rest -> with(nil <- again(rest, call, @ahead), do: {{call, alone(call)}, rest}) end)
    {heads, places, _} = for {_, {heads, places, _, size}} <- now, reduce: {[], [], 0} do
      {all, to, at} -> {for({name, pattern, a} <- heads, reduce: all, do: (all -> [{name, pattern, at + a} | all])), [to | for(<<a::little-32, b::little-32 <- places>>, do: <<at + a::little-32, at + b::little-32>>)], at + size}
    end
    all = for {l, i} <- Enum.with_index(lists) do
      l = <<l::little-64>>
      IO.iodata_to_binary(for {_, {_, _, pieces, _}} <- now, do: Enum.map(pieces, fn :list -> l; b when is_binary(b) -> b; each -> elem(each, i) end))
    end
    {Enum.reverse(heads), all, IO.iodata_to_binary(places), now}
  end
  defp again([{last, _} = part | rest], call, _) when last === call, do: {part, rest}
  defp again([_ | rest], call, n) when n > 1, do: again(rest, call, n - 1)
  defp again(_, _, _), do: nil
  # One call with its places from 0 on. Its bytes are in pieces, and a tuple or `:list` stands where they differ.
  defp alone(call) do
    {heads, st} = packed([call])
    st.reads == %{} || raise ArgumentError, "Vulkan fills nothing for lists of the same calls"
    {bytes, places} = Pack.finish(st)
    {pieces, from} = st.each |> Enum.sort() |> Enum.flat_map_reduce(0, fn {at, all}, from -> {[binary_part(bytes, from, at - from), all], at + if(all == :list, do: 8, else: byte_size(elem(all, 0)))} end)
    {List.flatten(heads), places, pieces ++ [binary_part(bytes, from, byte_size(bytes) - from)], byte_size(bytes)}
  end
  defp addressed(heads, address), do: for({name, pattern, at} <- heads, into: <<>>, do: <<address.(name)::little-64, pattern::little-32, at::little-32>>)

  @doc "The bytes of calls without the call: `{[{name, pattern, place of the arguments}], bytes, places, reads}`."
  def pack(calls) do
    {heads, st} = packed(calls)
    {bytes, places} = Pack.finish(st)
    # For `:draws` the number of its calls.
    {List.flatten(heads), bytes, places, st.reads |> Map.put(:args, for(h <- heads, do: if(is_list(h), do: length(h), else: elem(h, 2))))}
  end
  defp packed(calls) do
    Enum.map_reduce(calls, %Pack{}, fn
      {:draws, args}, st -> draws(args, st)
      call, st when is_map_key(st.heads, call) -> {st.heads[call], st}
      {name, args} = call, st ->
        c = Commands.get(name)
        length(args) == length(c.params) || raise ArgumentError, "#{name} takes #{length(c.params)} arguments"
        reads = st.reads
        {at, st} = Pack.alloc(st, 8, Enum.zip(c.params, args), fn {{n, t, _}, v}, at, st ->
          {b, st} = Pack.put(t, first(v, n, c.params, args), at, st)
          {[b, <<0::size(64 - IO.iodata_length(b) * 8)>>], st}
        end)
        head = {name, pattern(c.pattern) + if(queue?(name, c), do: 65536, else: 0) + card(name), at}
        # Passes begin with the same structs again and again. An equal call reads the same bytes, if Vulkan fills nothing in them.
        {head, if(reads == st.reads and struct?(List.last(args)), do: put_in(st.heads[call], head), else: st)}
    end)
  end
  defp struct?(v), do: is_map(v) or match?([%{} | _], v)
  # The arguments of the three calls stand one after the other, 8 bytes for each, and then the bytes that `vkCmdPushConstants` points to.
  defp draws([list, layout, head, draws], st) do
    [bind, push, draw] = for n <- [:vkCmdBindPipeline, :vkCmdPushConstants, :vkCmdDraw], do: pattern(Commands.get(n).pattern) + card(n)
    {point, stages} = {Const.get(:VK_PIPELINE_BIND_POINT_GRAPHICS), Const.get(:VK_SHADER_STAGE_ALL)}
    # Zeros where the lists differ.
    {list, lists} = with({:each, all} <- list, do: {0, all}, else: (_ -> {list, nil}))
    {head, tops} = with({:each, all} <- head, do: {<<0::size(byte_size(elem(all, 0)) * 8)>>, all}, else: (_ -> {head, nil}))
    {next, heads, parts, places, each} = for {pipe, count, tail} <- draws, reduce: {st.next, [], [], st.places, st.each} do
      {at, heads, parts, places, each} ->
        size = byte_size(head) + byte_size(tail)
        each = if lists, do: [{at + 72, lists}, {at + 24, lists}, {at, lists} | each], else: each
        each = if tops, do: [{at + 112, tops} | each], else: each
        0 = rem(size, 8)
        part = <<list::little-64, point::little-64, pipe::little-64,
          list::little-64, layout::little-64, stages::little-64, 0::64, size::little-64, 0::64,
          list::little-64, 6::little-64, count::little-64, 0::128, head::binary, tail::binary>>
        {at + 112 + size, [{:vkCmdDraw, draw, at + 72}, {:vkCmdPushConstants, push, at + 24}, {:vkCmdBindPipeline, bind, at} | heads], [part | parts], [<<at + 64::little-32, at + 112::little-32>> | places], each}
    end
    {Enum.reverse(heads), %{st | each: each, next: next, chunks: [{st.next, Enum.reverse(parts)} | st.chunks], places: places}}
  end
  # A length that Vulkan reads and fills starts as the size of its list.
  defp first(:out, name, params, args) do
    Enum.find_value(Enum.zip(params, args), :out, fn {{_, _, c}, v} -> c == name and match?({:out, _}, v) and {:one, elem(v, 1)} end)
  end
  # A length that is nil is the length of the list that it counts. A 0 there made calls that Vulkan does nothing for.
  defp first(nil, name, params, args) do
    Enum.find_value(Enum.zip(params, args), fn {{_, _, c}, v} -> c == name and is_list(v) and length(v) end) || nil
  end
  defp first(v, _, _, _), do: v

  # All queues of the device, or the one in the first argument.
  defp queue?(:vkDeviceWaitIdle, _), do: true
  defp queue?(_, c), do: match?([{:queue, _, _} | _], c.params)

  # What the door must know of a call, for `Vole.Vk.Door.card_end/1`. The numbers are those of `door/src/cards.h`: 1 <<< 17 it makes something, 1 <<< 18 it ends something, 1 <<< 19 it is one of Vulkan,
  # the place of the argument with the number of objects from bit 20 on, 1 <<< 23 its first argument is a device, a queue or an instance, and the place in `ends/0` from bit 24 on.
  makes = for {name, c} <- Commands.calls(), s = to_string(name), s =~ ~r/^vk(Create|Register)/ or name == :vkAllocateMemory, {_, {:out, :u64}, count} <- [List.last(c.params)], into: %{} do
    ending = cond do
      name == :vkAllocateMemory -> "vkFreeMemory"
      s =~ ~r/^vkRegister/ -> "vkDestroyFence"
      s =~ ~r/^vkCreate.*Pipelines/ -> "vkDestroyPipeline"
      s =~ ~r/^vkCreate.*Surface/ -> "vkDestroySurfaceKHR"
      s == "vkCreateSharedSwapchainsKHR" -> "vkDestroySwapchainKHR"
      s == "vkCreateShadersEXT" -> "vkDestroyShaderEXT"
      true -> s |> String.replace("vkCreate", "vkDestroy") |> String.replace(~r/2(?=KHR$|$)/, "")
    end
    {name, {String.to_atom(ending), (count && Enum.find_index(c.params, &(elem(&1, 0) == count))) || 0}}
  end
  @makes makes
  # The first ones have their places in the door. The mode of a display is the only thing with no end.
  @first [:vkDestroyInstance, :vkDestroyDevice, :vkDeviceWaitIdle, :vkFreeMemory]
  @ends @first ++ Enum.sort(for({_, {ending, _}} <- @makes, ending != :vkDestroyDisplayModeKHR, uniq: true, do: ending) -- @first)
  true = length(@ends) < 256 and Enum.all?(@ends, &is_map_key(Commands.calls(), &1))
  @doc "The calls that end what other calls make. The place of a call here is the number of its kind in the door."
  def ends, do: @ends

  for {name, c} <- Commands.calls() do
    kind = &(Enum.find_index(@ends, fn n -> n == &1 end) <<< 24)
    owned = if elem(hd(c.params), 0) in [:device, :queue, :instance], do: 1 <<< 23, else: 0
    what = cond do
      name in [:vkGetDeviceQueue, :vkGetDeviceQueue2] -> 1 <<< 17 ||| kind.(:vkDeviceWaitIdle)
      @makes[name] != nil and elem(@makes[name], 0) in @ends -> 1 <<< 17 ||| elem(@makes[name], 1) <<< 20 ||| kind.(elem(@makes[name], 0))
      name in @ends and name != :vkDeviceWaitIdle -> 1 <<< 18 ||| kind.(name)
      true -> 0
    end
    if what + owned != 0, do: defp(card(unquote(name)), do: unquote(1 <<< 19 ||| owned ||| what))
  end
  defp card(name), do: if(real = Commands.aliases()[name], do: card(real), else: 1 <<< 19)

  # Every float stands at the end. The generator would show another pattern here.
  for p <- Commands.patterns() do
    ints = length(String.split(p, "i")) - 1
    ^p = String.duplicate("i", ints) <> String.duplicate("f", byte_size(p) - ints)
    defp pattern(unquote(p)), do: unquote(ints + 256 * (byte_size(p) - ints))
  end

  @doc "The results of calls from the bytes that the door gives back."
  def unpack(calls, results, bytes, reads) do
    {results, _} = calls |> Enum.zip(reads.args) |> Enum.map_reduce(0, fn
      {{:draws, _}, n}, i -> {{nil, []}, i + n}
      {{name, _}, at}, i ->
        c = Commands.get(name)
        # Most lists only record commands, and Vulkan fills nothing for them.
        outs = for {{n, t, count}, k} <- if(map_size(reads) > 1, do: Enum.with_index(c.params), else: []), is_map_key(reads, at + k * 8), do: {n, count, Pack.get(t, bytes, at + k * 8, reads)}
        filled = Map.new(outs, fn {n, _, v} -> {n, v} end)
        {{if(c.ret != :void, do: Pack.get(c.ret, results, i * 8, %{})), for({_, count, v} <- outs, do: cut(v, filled[count]))}, i + 1}
    end)
    results
  end
  defp cut(v, n) when is_list(v) and is_integer(n), do: Enum.take(v, n)
  defp cut(v, n) when is_binary(v) and is_integer(n), do: binary_part(v, 0, min(n, byte_size(v)))
  defp cut(v, _), do: v

  defp known(name), do: address(name) || raise(ArgumentError, "#{name} has no address: no `bind`, or its version or extension is not on")
end
