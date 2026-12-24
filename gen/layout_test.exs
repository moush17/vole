# Compares our reading of the registry with the official C headers. Run after gen.exs: mix run gen/layout_test.exs
# It writes a C program, builds it with gcc, and compares each size, place, constant and call that the program prints.
alias Vole.Vk.{Layout, Const, Commands, Pack}

dir = "registry/include/"
headers = for f <- ~w(vulkan/vulkan_core.h vulkan/vulkan_beta.h vulkan/vulkan_win32.h) ++ Path.wildcard(dir <> "vk_video/*.h", []) , do: File.read!(if File.exists?(f), do: f, else: dir <> f)
text = Enum.join(headers, "\n")
words = Regex.scan(~r/\w+/, text) |> MapSet.new(&hd/1)
in_c = for [_, n] <- Regex.scan(~r/typedef (?:struct|union) (\w+) \{/, text), into: MapSet.new(), do: String.to_atom(n)

structs = for {n, l} <- Layout.structs(), n in in_c, do: {n, l}
consts = for {n, v} <- Const.values(), to_string(n) in words, do: {n, v}

# Each bit field gets another value, Elixir writes the struct, and C reads the fields.
bits = for {n, {_, _, _, _, ms, _}} <- structs, bs = (for {m, _, {:bits, _, w, _}} <- ms, do: {m, w}), bs != [] do
  {n, for({{m, w}, i} <- Enum.with_index(bs, 5), do: {m, rem(i * 2_654_435, Bitwise.bsl(1, w))})}
end
flat = fn n, vs -> {b, _} = Pack.put({:struct, n}, Map.new(vs), 0, %Pack{}); IO.iodata_to_binary(b) end

c = """
#include <stdio.h>
#include <string.h>
#include <stddef.h>
typedef void *HINSTANCE, *HWND, *HMONITOR, *HANDLE;
typedef unsigned int DWORD;
typedef const unsigned short *LPCWSTR;
typedef struct SECURITY_ATTRIBUTES SECURITY_ATTRIBUTES;
#define VK_ENABLE_BETA_EXTENSIONS
#include "vulkan/vulkan_core.h"
#include "vulkan/vulkan_beta.h"
#include "vulkan/vulkan_win32.h"
#{for f <- Path.wildcard(dir <> "vk_video/*.h"), do: "#include \"vk_video/#{Path.basename(f)}\"\n"}
int main(void) {
#{for {n, {_, _, _, _, ms, _}} <- structs do
  [~s|  printf("S #{n} %zu %zu\\n", sizeof(#{n}), _Alignof(#{n}));\n| |
    for {m, _, t} <- ms, !match?({:bits, _, _, _}, t) do
      ~s|  printf("M #{n} #{m} %zu %zu\\n", offsetof(#{n}, #{m}), sizeof(((#{n}*)0)->#{m}));\n|
    end]
end}
#{for {n, v} <- consts do
  cond do
    is_binary(v) -> ~s|  printf("C #{n} %s\\n", #{n});\n|
    is_float(v) -> ~s|  printf("C #{n} %f\\n", (double)#{n});\n|
    v > 0x7FFFFFFFFFFFFFFF -> ~s|  printf("C #{n} %llu\\n", (unsigned long long)#{n});\n|
    true -> ~s|  printf("C #{n} %lld\\n", (long long)#{n});\n|
  end
end}
#{for {n, vs} <- bits do
  ["  { static const unsigned char b[] = {#{flat.(n, vs) |> :binary.bin_to_list() |> Enum.join(",")}}; #{n} s; memcpy(&s, b, sizeof s);\n" |
    for({m, _} <- vs, do: ~s|    printf("B #{n} #{m} %u\\n", (unsigned)s.#{m});\n|)] ++ ["  }\n"]
end}
  return 0;
}
"""
File.mkdir_p!("gen/out")
File.write!("gen/out/layout.c", c)
{"", 0} = System.cmd("gcc", ~w(-w -O0 -I #{dir} -o gen/out/layout gen/out/layout.c), stderr_to_stdout: true)
{out, 0} = System.cmd(Path.expand("gen/out/layout"), [])
theirs = out |> String.split("\n", trim: true) |> Enum.sort()

ours =
  (for {n, {s, a, _, _, ms, _}} <- structs, l <- ["S #{n} #{s} #{a}" | for({m, p, t} <- ms, !match?({:bits, _, _, _}, t), do: "M #{n} #{m} #{p} #{Pack.size(t)}")], do: l) ++
  (for {n, v} <- consts, do: "C #{n} #{if is_float(v), do: :erlang.float_to_binary(v, decimals: 6), else: v}") ++
  (for {n, vs} <- bits, {m, v} <- vs, do: "B #{n} #{m} #{v}")
wrong = Enum.sort(ours) -- theirs
extra = theirs -- ours

# The headers' own text of each call: the number of arguments and which ones are a float.
protos = for [_, n, args] <- Regex.scan(~r/\(VKAPI_PTR \*PFN_(vk\w+)\)\((.*?)\);/s, text), c = (Commands.calls()[String.to_atom(n)] || Commands.calls()[Commands.aliases()[String.to_atom(n)]]) do
  {n, args |> String.split(",") |> Enum.map_join(&if(&1 =~ ~r/^\s*float\s+\w+\s*$/, do: "f", else: "i")), c.pattern}
end
bad_calls = for {n, a, b} <- protos, a != b, do: {n, a, b}
round = for {n, vs} <- bits, got = Pack.get({:struct, n}, flat.(n, vs), 0, %{}), {m, v} <- vs, got[m] != v, do: {n, m}

not_compared = for {n, _} <- Layout.structs(), n not in in_c, do: n
count = fn tag -> Enum.count(theirs, &String.starts_with?(&1, tag <> " ")) end
report = """

compared with the C headers by gen/layout_test.exs
structs and unions: #{length(structs)}, places: #{count.("M")}, bit fields: #{count.("B")}, constants: #{length(consts)}, call patterns: #{length(protos)}
wrong: #{length(wrong) + length(extra) + length(bad_calls) + length(round)}
not compared, because only other systems or Vulkan SC declare them (#{length(not_compared)}):
#{not_compared |> Enum.sort() |> Enum.map_join("\n", &"  #{&1}")}
"""
[made | _] = String.split(File.read!("gen/coverage.txt"), "\ncompared with")
File.write!("gen/coverage.txt", made <> report)
IO.puts(report)
missing = MapSet.difference(in_c, MapSet.new(Map.keys(Layout.structs())))
if wrong != [] or extra != [] or bad_calls != [] or round != [] or MapSet.size(missing) > 0 do
  IO.inspect({wrong, extra, bad_calls, round, missing}, limit: 40)
  System.halt(1)
end
