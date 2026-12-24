defmodule Vole.Vk.Call do
  @moduledoc """
  Makes calls. The functions of `Vole.Vk` come here. Arguments are in Vulkan's order, in the forms of `Vole.Vk.Pack`.

      Vole.Vk.Call.bind()
      {:VK_SUCCESS, [instance]} = Vole.Vk.vkCreateInstance(%{pApplicationInfo: %{apiVersion: :VK_API_VERSION_1_4}}, nil, :out)
      {:VK_SUCCESS, [count, cards]} = Vole.Vk.vkEnumeratePhysicalDevices(instance, :out, {:out, 8})

  `bind/2` finds the address of each call. Call it again with the new instance, and again with the new device.

  The result is `{what the call returned, [each value that Vulkan filled]}`.
  """
  alias Vole.Vk
  alias Vole.Vk.{Commands, Door, Pack}

  @doc """
  Finds the address of each call for all processes of this BEAM: with nothing for the first calls, then with an instance, then
  with a device too. A device call goes straight to the driver. A call of an extension that is not on has no address.
  """
  # shortcut: one device at a time. A program with two devices needs the addresses in a value of its own.
  def bind(instance \\ 0, device \\ 0) do
    loader = Door.library()
    loader != 0 || raise "this PC has no Vulkan"
    find = {:vkGetInstanceProcAddr, loader}
    global = [{:vkGetInstanceProcAddr, loader} | addresses(find, 0, names([:global]))]
    :persistent_term.put(Vk, Map.new(global))
    more = if instance == 0, do: [], else: addresses(find, instance, names(if device == 0, do: [:instance, :device], else: [:instance]))
    :persistent_term.put(Vk, Map.new(global ++ more))
    if device != 0 do
      found = addresses({:vkGetDeviceProcAddr, address(:vkGetDeviceProcAddr)}, device, names([:device]))
      :persistent_term.put(Vk, Map.new(global ++ more ++ found))
    end
    :ok
  end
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

  @doc "Makes a list of `{name, args}` in one step of the door. A call cannot use a result of an earlier one."
  def play(calls, address \\ &known/1) do
    {heads, bytes, places, reads} = pack(calls)
    heads = for {name, pattern, at} <- heads, into: <<>>, do: <<address.(name)::little-64, pattern::little-32, at::little-32>>
    {results, bytes} = Door.play(heads, bytes, places)
    unpack(calls, results, bytes, reads)
  end

  @doc "The bytes of calls without the call: `{[{name, pattern, place of the arguments}], bytes, places, reads}`."
  def pack(calls) do
    {heads, st} = Enum.map_reduce(calls, %Pack{}, fn {name, args}, st ->
      c = Commands.get(name)
      length(args) == length(c.params) || raise ArgumentError, "#{name} takes #{length(c.params)} arguments"
      {at, st} = Pack.alloc(st, 8, Enum.zip(c.params, args), fn {{n, t, _}, v}, at, st ->
        {b, st} = Pack.put(t, first(v, n, c.params, args), at, st)
        {[b, <<0::size(64 - IO.iodata_length(b) * 8)>>], st}
      end)
      {{name, pattern(c.pattern) + if(queue?(name, c), do: 65536, else: 0), at}, st}
    end)
    {bytes, places} = Pack.finish(st)
    {heads, bytes, places, st.reads |> Map.put(:args, Enum.map(heads, &elem(&1, 2)))}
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

  # Every float stands at the end. The generator would show another pattern here.
  for p <- Commands.patterns() do
    ints = length(String.split(p, "i")) - 1
    ^p = String.duplicate("i", ints) <> String.duplicate("f", byte_size(p) - ints)
    defp pattern(unquote(p)), do: unquote(ints + 256 * (byte_size(p) - ints))
  end

  @doc "The results of calls from the bytes that the door gives back."
  def unpack(calls, results, bytes, reads) do
    for {{{name, _}, at}, i} <- Enum.with_index(Enum.zip(calls, reads.args)) do
      c = Commands.get(name)
      outs = for {{n, t, count}, k} <- Enum.with_index(c.params), is_map_key(reads, at + k * 8), do: {n, count, Pack.get(t, bytes, at + k * 8, reads)}
      filled = Map.new(outs, fn {n, _, v} -> {n, v} end)
      {if(c.ret != :void, do: Pack.get(c.ret, results, i * 8, %{})), for({_, count, v} <- outs, do: cut(v, filled[count]))}
    end
  end
  defp cut(v, n) when is_list(v) and is_integer(n), do: Enum.take(v, n)
  defp cut(v, n) when is_binary(v) and is_integer(n), do: binary_part(v, 0, min(n, byte_size(v)))
  defp cut(v, _), do: v

  defp known(name), do: address(name) || raise(ArgumentError, "#{name} has no address: no `bind`, or its version or extension is not on")
end
