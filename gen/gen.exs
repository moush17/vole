# Reads Vulkan's registry and writes the tables that Vole.Vk uses: lib/vole/vk.ex, lib/vole/vk/{layout,const,commands}.ex, gen/coverage.txt.
# Run in the project folder: elixir gen/gen.exs
# Only layouts of a 64-bit system come out (8-byte pointers), which is Windows and Linux on each PC of today.

defmodule Gen do
  require Record
  Record.defrecordp(:el, :xmlElement, Record.extract(:xmlElement, from_lib: "xmerl/include/xmerl.hrl"))
  Record.defrecordp(:at, :xmlAttribute, Record.extract(:xmlAttribute, from_lib: "xmerl/include/xmerl.hrl"))
  Record.defrecordp(:tx, :xmlText, Record.extract(:xmlText, from_lib: "xmerl/include/xmerl.hrl"))

  # C types with a fixed size, and the types of other systems that a struct holds by value (Windows and 64-bit Linux).
  @base %{"void" => :void, "char" => :char, "float" => :f32, "double" => :f64, "int8_t" => :i8, "uint8_t" => :u8,
          "int16_t" => :i16, "uint16_t" => :u16, "uint32_t" => :u32, "uint64_t" => :u64, "int32_t" => :i32,
          "int64_t" => :i64, "size_t" => :u64, "int" => :i32, "VkBool32" => :bool, "VkSampleMask" => :u32,
          "VkFlags" => :flags, "VkFlags64" => :flags64, "VkDeviceSize" => :u64, "VkDeviceAddress" => :u64,
          "VkRemoteAddressNV" => :u64, "VkInternalHandleNV" => :u64,
          "HINSTANCE" => :u64, "HWND" => :u64, "HMONITOR" => :u64, "HANDLE" => :u64, "LPCWSTR" => :u64, "DWORD" => :u32,
          "Window" => :u64, "VisualID" => :u64, "RROutput" => :u64, "xcb_window_t" => :u32, "xcb_visualid_t" => :u32,
          "zx_handle_t" => :u32, "GgpStreamDescriptor" => :u32, "GgpFrameToken" => :u64, "IOSurfaceRef" => :u64,
          "MTLDevice_id" => :u64, "MTLCommandQueue_id" => :u64, "MTLBuffer_id" => :u64, "MTLTexture_id" => :u64,
          "MTLSharedEvent_id" => :u64, "NvSciSyncAttrList" => :u64, "NvSciSyncObj" => :u64, "NvSciBufAttrList" => :u64,
          "NvSciBufObj" => :u64}

  def main do
    [vk, video] = for f <- ~w(vk video), do: load("registry/registry/#{f}.xml")
    types = kids(one(vk, :types), :type) ++ kids(one(video, :types), :type)
    enums = kids(vk, :enums) ++ kids(video, :enums)
    exts = (kids(one(vk, :extensions), :extension) ++ kids(one(video, :extensions), :extension)) |> Enum.filter(&vulkan?(&1, "supported"))
    commands = kids(one(vk, :commands), :command)

    consts = consts(enums, kids(vk, :feature) ++ exts, types)
    env = %{kinds: kinds(types, enums), consts: consts.values, defs: Map.new(types, &{name(&1), &1})}
    structs = for t <- types, t.a["category"] in ~w(struct union), !t.a["alias"], into: %{}, do: {atom(name(t)), layout(t, env)}
    aliases = for t <- types, a = t.a["alias"], env.kinds[a] == :struct, into: %{}, do: {atom(name(t)), atom(a)}
    {calls, call_aliases} = calls(commands, env, provided(kids(vk, :feature) ++ exts))
    patterns = calls |> Map.values() |> Enum.map(& &1.pattern) |> Enum.uniq() |> Enum.sort()

    write("lib/vole/vk/layout.ex", "Vole.Vk.Layout", """
      @moduledoc false
      # Struct name to {size, align, :struct | :union, sType, members, counts}. A member is {name, offset, type}.
      @structs #{lit(structs)}
      @aliases #{lit(aliases)}
      def structs, do: @structs
      def aliases, do: @aliases
      def get(name), do: @structs[name] || @structs[@aliases[name]] || raise(ArgumentError, "no Vulkan struct " <> inspect(name))
    """)
    write("lib/vole/vk/const.ex", "Vole.Vk.Const", """
      @moduledoc false
      # Each constant of Vulkan by name, and the names of each enum by value.
      @values #{lit(consts.values)}
      @names #{lit(consts.names)}
      def values, do: @values
      def get(name), do: Map.get(@values, name) || raise(ArgumentError, "no Vulkan constant " <> inspect(name))
      def name(enum, value), do: @names[enum][value] || value
    """)
    write("lib/vole/vk/commands.ex", "Vole.Vk.Commands", """
      @moduledoc false
      # Each call: its argument pattern, result type, parameters, level and the versions and extensions that have it.
      @calls #{lit(calls)}
      @aliases #{lit(call_aliases)}
      @patterns #{lit(patterns)}
      def calls, do: @calls
      def aliases, do: @aliases
      def patterns, do: @patterns
      def get(name), do: @calls[name] || @calls[@aliases[name]] || raise(ArgumentError, "no Vulkan call " <> inspect(name))
    """)
    names = Map.keys(calls) ++ Map.keys(call_aliases)
    write("lib/vole/vk.ex", "Vole.Vk", ["  @moduledoc \"Each call of Vulkan as a function. `Vole.Vk.Call` says how to give arguments and what comes back.\"\n" |
      for n <- Enum.sort(names) do
        args = for {p, _, _} <- (calls[n] || calls[call_aliases[n]]).params, do: Macro.underscore(to_string(p))
        "  def #{n}(#{Enum.join(args, ", ")}), do: Vole.Vk.Call.run(:#{n}, [#{Enum.join(args, ", ")}])\n"
      end])
    coverage(types, commands, structs, calls, call_aliases, patterns, consts, exts)
  end

  # --- XML: %{tag, a: attributes, c: children}, text as a string, and items of Vulkan SC only are left out.

  defp load(file) do
    {doc, _} = :xmerl_scan.file(to_charlist(file), quiet: true)
    simple(doc)
  end
  defp simple(el(name: n, attributes: as, content: c)) do
    a = Map.new(as, fn at(name: k, value: v) -> {to_string(k), to_string(v)} end)
    %{tag: n, a: a, c: c |> Enum.map(&simple/1) |> Enum.filter(&(is_binary(&1) or (is_map(&1) and vulkan?(&1, "api"))))}
  end
  defp simple(tx(type: :text, value: v)), do: to_string(v)
  defp simple(_), do: nil
  defp vulkan?(e, key), do: "vulkan" in String.split(e.a[key] || "vulkan", ",")
  defp kids(e, tag), do: for(%{tag: ^tag} = k <- e.c, do: k)
  defp one(e, tag), do: hd(kids(e, tag))
  defp text(s) when is_binary(s), do: s
  defp text(%{tag: :comment}), do: ""
  defp text(e), do: Enum.map_join(e.c, &text/1)
  defp name(e), do: e.a["name"] || (List.first(kids(e, :name)) || List.first(for p <- kids(e, :proto), n <- kids(p, :name), do: n) || %{c: []}) |> text()
  defp atom(s), do: String.to_atom(s)

  # --- Types

  defp kinds(types, enums) do
    wide = for e <- enums, e.a["bitwidth"] == "64", into: MapSet.new(), do: e.a["name"]
    masks = for e <- enums, e.a["type"] == "bitmask", into: MapSet.new(), do: e.a["name"]
    for t <- types, n = name(t), n != "", into: %{} do
      kind = case t.a["category"] do
        _ when is_map_key(@base, n) -> @base[n]
        _ when is_map_key(t.a, "alias") -> {:alias, t.a["alias"]}
        "struct" -> :struct
        "union" -> :struct
        "handle" -> :u64
        "funcpointer" -> :u64
        "bitmask" -> if text(t) =~ "VkFlags64", do: :flags64, else: :flags
        "enum" -> cond do
          n in wide -> :flags64
          n in masks or n =~ ~r/FlagBits\d*[A-Z]*$/ -> :flags
          true -> :enum
        end
        _ -> :opaque
      end
      {n, kind}
    end
    |> then(fn k -> Map.new(k, fn {n, v} -> {n, unalias(v, k)} end) end)
  end
  defp unalias({:alias, a}, k), do: unalias(k[a], k)
  defp unalias(v, _), do: v

  # A member or parameter as {name, type}. Types: a base type, {:enum, T}, {:struct, T}, {:ptr, t} (Vulkan reads it),
  # {:out, t} (Vulkan can write it), {:array, n, t}, {:bits, shift, width}.
  defp declared(e, env) do
    [t] = kids(e, :type)
    t = text(t)
    s = text(e) |> String.replace(~r/\s+/, " ") |> String.trim()
    n = name(e)
    [_, before, rest] = Regex.run(~r/^(.*)\b#{n}\b(.*)$/, s)
    base = case env.kinds[t] do
      :struct -> {:struct, atom(real(t, env))}
      :enum -> {:enum, atom(real(t, env))}
      nil -> raise "type #{t} is unknown"
      k -> k
    end
    # Each star, from the inside to the outside, is constant when "const" stands before it.
    [first | more] = String.split(before, "*")
    {stars, _} = Enum.map_reduce(more, first =~ "const", fn after_star, const -> {const, after_star =~ "const"} end)
    type = Enum.reduce(stars, base, fn
      _, :opaque -> :u64
      true, t -> {:ptr, t}
      false, t -> {:out, t}
    end)
    dims = for [d] <- Regex.scan(~r/(?<=\[)\w+(?=\])/, rest), do: number(d, env)
    type = Enum.reduce(Enum.reverse(dims), type, &{:array, &1, &2})
    bits = with [_, b] <- Regex.run(~r/^ ?: ?(\d+)$/, rest), do: String.to_integer(b)
    {atom(n), type, bits}
  end
  defp real(t, env), do: (case env.defs[t].a["alias"] do nil -> t; a -> real(a, env) end)
  defp number(d, env), do: (case Integer.parse(d) do {i, ""} -> i; _ -> env.consts[atom(d)] end)

  @sizes %{char: 1, i8: 1, u8: 1, i16: 2, u16: 2, i32: 4, u32: 4, f32: 4, bool: 4, flags: 4, u64: 8, i64: 8, f64: 8, flags64: 8}
  defp size({:struct, s}, env), do: env.defs[to_string(s)] |> layout(env) |> then(&{elem(&1, 0), elem(&1, 1)})
  defp size({:array, n, t}, env), do: size(t, env) |> then(fn {s, a} -> {s * n, a} end)
  defp size({:enum, _}, _), do: {4, 4}
  defp size({k, _}, _) when k in [:ptr, :out], do: {8, 8}
  defp size(t, _), do: {Map.fetch!(@sizes, t), Map.fetch!(@sizes, t)}

  # The rules of C. Bit fields fill a unit of their type from the low bit, and one that does not fit starts a new unit.
  defp layout(t, env) do
    union = t.a["category"] == "union"
    ms = kids(t, :member)
    {members, {pos, align, _}} = Enum.map_reduce(ms, {0, 1, nil}, fn m, {pos, align, unit} ->
      {n, type, bits} = declared(m, env)
      {s, a} = size(type, env)
      case {bits, unit} do
        {nil, _} ->
          at = if union, do: 0, else: up(pos, a)
          {{n, at, type}, {max(pos, at + s), max(align, a), nil}}
        {b, {at, used, ^s}} when used + b <= s * 8 ->
          {{n, at, {:bits, used, b, s}}, {pos, align, {at, used + b, s}}}
        {b, _} ->
          at = up(pos, a)
          {{n, at, {:bits, 0, b, s}}, {at + s, max(align, a), {at, b, s}}}
      end
    end)
    names = Enum.map(members, &elem(&1, 0))
    counts = for m <- ms, {c, k} <- [count(m)], c in names, do: {c, atom(name(m)), k}
    stype = Enum.find_value(ms, &(name(&1) == "sType" && &1.a["values"]))
    {up(pos, align), align, if(union, do: :union, else: :struct), stype && atom(stype), members, counts}
  end
  defp up(n, a), do: div(n + a - 1, a) * a

  # The member or parameter that holds the length, and how many of its units one element is ("codeSize / 4").
  defp count(m) do
    case Regex.run(~r/^(\w+)(?: \/ (\d+))?$/, hd(String.split(m.a["altlen"] || m.a["len"] || "", ","))) do
      [_, c] -> {atom(c), 1}
      [_, c, k] -> {atom(c), String.to_integer(k)}
      nil -> {nil, 1}
    end
  end

  # --- Constants

  defp consts(enums, blocks, types) do
    own = for g <- enums, e <- kids(g, :enum), do: {g.a["name"], nil, e}
    added = for b <- blocks, r <- kids(b, :require), e <- kids(r, :enum), do: {e.a["extends"], b.a["number"], e}
    defines = for t <- types, t.a["category"] == "define",
                  [_, n, args] <- [Regex.run(~r/^#define (\w+)\s+VK_MAKE_(?:API|VIDEO_STD)_VERSION\(([^)]*)\)/m, text(t))], v = version(args), do: {atom(n), v}
    all = own ++ added
    plain = for {g, ext, e} <- all, !e.a["alias"], v = value(e, ext), do: {atom(e.a["name"]), v, g}
    values = Enum.reduce(plain, Map.new(defines), fn {n, v, _}, m ->
      if Map.get(m, n, v) != v, do: raise("#{n} has two values")
      Map.put(m, n, v)
    end)
    again = for {_, _, e} <- all, a = e.a["alias"], into: %{}, do: {atom(e.a["name"]), atom(a)}
    values = for {n, a} <- again, v = follow(a, again, values), v != nil, into: values, do: {n, v}
    plain_enums = for g <- enums, g.a["type"] == "enum", into: MapSet.new(), do: g.a["name"]
    names = for {n, v, g} <- Enum.reverse(plain), g in plain_enums, reduce: %{} do
      m -> Map.update(m, atom(g), %{v => n}, &Map.put(&1, v, n))
    end
    %{values: values, names: names}
  end
  defp follow(a, again, values), do: values[a] || (again[a] && follow(again[a], again, values))
  # A version that names another constant (Vulkan SC, and the version of the file itself) is left out.
  defp version(args) do
    case for a <- String.split(args, ","), {i, ""} <- [Integer.parse(String.trim(a))], do: i do
      [v, a, b, c] -> Bitwise.bsl(v, 29) + Bitwise.bsl(a, 22) + Bitwise.bsl(b, 12) + c
      [a, b, c] -> if args =~ "V", do: nil, else: Bitwise.bsl(a, 22) + Bitwise.bsl(b, 12) + c
      _ -> nil
    end
  end
  defp value(e, ext) do
    case e.a do
      %{"bitpos" => b} -> Bitwise.bsl(1, String.to_integer(b))
      %{"offset" => o} = a ->
        v = 1_000_000_000 + (String.to_integer(a["extnumber"] || ext) - 1) * 1000 + String.to_integer(o)
        if a["dir"] == "-", do: -v, else: v
      %{"value" => "\"" <> s} -> String.trim_trailing(s, "\"")
      %{"value" => "(~" <> s} = a ->
        {n, _} = Integer.parse(s)
        Bitwise.bsl(1, if(a["type"] == "uint64_t", do: 64, else: 32)) - 1 - n
      %{"value" => "0x" <> s} -> String.to_integer(s, 16)
      %{"value" => v} ->
        case Integer.parse(v) do
          {i, ""} -> i
          _ -> case Float.parse(v) do {f, r} when r in ["f", "F"] -> f; _ -> nil end
        end
      # An extension can name a constant again with no value.
      _ -> nil
    end
  end

  # --- Calls

  defp provided(blocks) do
    for b <- blocks, r <- kids(b, :require), c <- kids(r, :command), reduce: %{} do
      m -> Map.update(m, c.a["name"], [b.a["name"]], &Enum.uniq([b.a["name"] | &1]))
    end
  end
  defp calls(commands, env, provided) do
    {again, own} = Enum.split_with(commands, & &1.a["alias"])
    calls = for c <- own, into: %{} do
      [proto] = kids(c, :proto)
      {_, ret, nil} = declared(proto, env)
      params = for p <- kids(c, :param) do
        {n, t, nil} = declared(p, env)
        # C passes an array as its address.
        t = with {:array, _, e} <- t, do: {:ptr, e}
        {n, t, elem(count(p), 0)}
      end
      pattern = Enum.map_join(params, fn {_, t, _} -> if t == :f32, do: "f", else: "i" end)
      own_name = name(c)
      first = kids(c, :param) |> hd() |> kids(:type) |> hd() |> text()
      level = case first do
        # It finds the calls of a device, but only an instance knows it.
        _ when own_name == "vkGetDeviceProcAddr" -> :instance
        t when t in ~w(VkDevice VkQueue VkCommandBuffer VkExternalComputeQueueNV) -> :device
        t when t in ~w(VkInstance VkPhysicalDevice) -> :instance
        _ -> :global
      end
      from = for f <- Enum.reverse(provided[own_name] || []), do: atom(f)
      {atom(own_name), %{pattern: pattern, ret: ret, params: params, level: level, from: from}}
    end
    {calls, Map.new(again, &{atom(name(&1)), atom(&1.a["alias"])})}
  end

  # --- Output

  # A map comes out sorted with one entry on each line, so two versions of Vulkan can be compared.
  defp lit(m) when is_map(m), do: IO.iodata_to_binary(["%{\n", Enum.map_intersperse(Enum.sort(m), ",\n", fn {k, v} -> ["    ", one_line(k), " => ", one_line(v)] end), "\n  }"])
  defp lit(term), do: one_line(term)
  defp one_line(term), do: inspect(term, limit: :infinity, printable_limit: :infinity, width: :infinity)
  defp write(file, module, body) do
    File.write!(file, ["# Made by gen/gen.exs from Vulkan's registry. Do not edit.\n# The registry is Copyright 2015-2026 The Khronos Group Inc., SPDX-License-Identifier: Apache-2.0 OR MIT\ndefmodule #{module} do\n", body, "end\n"])
  end

  defp coverage(types, commands, structs, calls, call_aliases, patterns, consts, exts) do
    own = fn cat, prefix -> Enum.count(types, &(&1.a["category"] == cat and !&1.a["alias"] and String.starts_with?(name(&1), prefix))) end
    made = fn kind, prefix -> Enum.count(structs, fn {n, l} -> elem(l, 2) == kind and String.starts_with?(to_string(n), prefix) end) end
    bits = for {_, l} <- structs, {_, _, {:bits, _, _, _}} <- elem(l, 4), do: 1
    File.write!("gen/coverage.txt", """
    calls: #{map_size(calls)} of #{Enum.count(commands, &(!&1.a["alias"]))}
    second names of calls: #{map_size(call_aliases)}
    structs: #{made.(:struct, "Vk")} of #{own.("struct", "Vk")}
    unions: #{made.(:union, "Vk")} of #{own.("union", "Vk")}
    video structs: #{made.(:struct, "StdVideo")} of #{own.("struct", "StdVideo")}
    bit fields: #{length(bits)}
    constants: #{map_size(consts.values)}
    extensions: #{Enum.count(exts, &String.starts_with?(&1.a["name"], "VK_"))}
    argument patterns: #{length(patterns)} (#{Enum.join(patterns, " ")})
    """)
  end
end

Gen.main()
