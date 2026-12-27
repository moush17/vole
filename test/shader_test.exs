Code.require_file("support/setup.ex", __DIR__)
Code.require_file("support/shader_examples.ex", __DIR__)
Code.require_file("support/shader_groups.ex", __DIR__)
Code.require_file("support/shaders.ex", __DIR__)

defmodule ShaderTest do
  use ExUnit.Case, async: true

  @examples [Triangle, Picture, Particles, Light, Balls]
  @groups [Images, Loops, Data, Numbers, Maths, Parallel, Stages, Meshes, Rays]
  # The shaders of Vole itself, and those of its window tests.
  @own [Vole.ItemShaders, Vole.Shaders]

  test "each example is a constant of its module, and nothing compiles when the program runs" do
    for m <- @examples, name <- m.__shader__(:shaders) do
      shader = apply(m, name, [])
      assert <<0x07230203::little-32, _::binary>> = shader.code
      assert :erts_debug.same(shader.code, apply(m, name, []).code)
    end
    # The function only gives the constant.
    assert Triangle.__shader__(:shaders) == [:corner, :paint]
    assert Particles.move().capabilities == [:Shader, :PhysicalStorageBufferAddresses]
  end

  @tag skip: !Vole.TestSetup.validator()
  test "spirv-val takes each shader" do
    modules = if Vole.TestSetup.checks_meshes?(), do: @groups, else: @groups -- [Meshes]
    for m <- @examples ++ @own ++ modules, name <- m.__shader__(:shaders) do
      file = Vole.TestSetup.out("#{inspect(m)}.#{name}.spv")
      File.write!(file, apply(m, name, []).code)
      said = System.cmd(Vole.TestSetup.validator(), ["--target-env", "vulkan1.4", "--scalar-block-layout", file], stderr_to_stdout: true)
      assert {m, name, said} == {m, name, {"", 0}}
    end
  end

  test "a shader of the tests uses each function of the language" do
    code = for f <- ~w(shader_examples shader_groups), do: File.read!(Path.join(__DIR__, "support/#{f}.ex"))
    used = for [name] <- Regex.scan(~r/[a-z_0-9]+\??(?=\()/, Enum.join(code)), into: MapSet.new(), do: name
    assert for({name, _} <- Vole.Shader.Check.functions(), to_string(name) not in used, uniq: true, do: name) == []
  end

  # The first module uses the second one, and the second one the third.
  test "a change at the end of a chain of modules reaches the shader at its start" do
    dir = Vole.TestSetup.out("chain")
    File.rm_rf!(dir)
    File.mkdir_p!(Path.join(dir, "lib"))
    write = fn name, text -> File.write!(Path.join(dir, name), text) end
    write.("mix.exs", "defmodule Chain.MixProject do\n  use Mix.Project\n  def project, do: [app: :chain, version: \"1.0.0\", prune_code_paths: false]\nend\n")
    write.("show.exs", "IO.puts(Base.encode16(ChainA.paint().code))")
    write.("lib/a.ex", "defmodule ChainA do\n  use Vole.Shader\n  defshader :fragment, paint(), do: vec4(ChainB.middle(1.0))\nend\n")
    write.("lib/b.ex", "defmodule ChainB do\n  use Vole.Shader\n  import ChainC\n  defgpu middle(x), do: last(x) + 1\nend\n")
    code = fn last ->
      write.("lib/c.ex", "defmodule ChainC do\n  use Vole.Shader\n  defgpu last(x), do: x * #{last}\nend\n")
      env = [{"ERL_LIBS", Path.expand("..", Mix.Project.app_path())}, {"MIX_ENV", "prod"}, {"MIX_BUILD_PATH", nil}]
      {said, 0} = System.cmd(System.find_executable("mix"), ["run", "show.exs"], cd: dir, env: env, stderr_to_stdout: true)
      said |> String.split("\n", trim: true) |> List.last() |> Base.decode16!()
    end
    # The number stands in the shader as a constant. The two files differ in size, because Mix does not see a change within one second.
    assert code.("3.25") =~ <<3.25::float-little-32>>
    assert code.("7.125") =~ <<7.125::float-little-32>>
  end

  test "a struct has the bytes that the card reads" do
    assert Vole.Shader.size(Picture.Sprite) == 36
    push = %Picture.Push{sprites: 0x1122334455667788, size: {800, 600}, smooth: 3}
    assert Vole.Shader.pack(push) == <<0x1122334455667788::little-64, 800.0::float-little-32, 600.0::float-little-32, 3::little-32, 0::32>>
    assert Vole.Shader.unpack(Picture.Push, Vole.Shader.pack(push)) == %{push | size: {800.0, 600.0}}
  end

  # The code, and a part of the error that it gives.
  @wrong [
    {"vec2(1, 2) + vec3(1, 2, 3)", "+ does not take vec2 and vec3"}, {"p.count + p.step", "Use u32(x) or f32(x)"}, {"p.count + -1", "-1 does not fit into u32"},
    {"sqrt(p.count)", "sqrt does not take u32"}, {"p.nothing", "has no field nothing"}, {"p.list[1].w.x", "f32 has no field x"}, {"missing(1)", "there is no function missing/1"},
    {"smoothstp(1.0, 2.0, 3.0)", "Is it smoothstep?"}, {"vertex_index()", "is not in a fragment shader"}, {"if p.count, do: 1, else: 2", "the condition of an if is a bool, not u32"},
    {"case p.count do 1 -> 2 end", "the last branch of a case takes all"}, {"p.count / p.count", "Use div(a, b)"}, {"store(p.count, 1)", "can only read this place"},
    {"[1.0, vec2(1.0)]", "do not have one type"}, {"f(1)", "the card has no recursion"}, {"y", "there is no variable y"},
    {"sin(f64(p.step))", "sin does not take f64, only numbers of 16 or 32 bits. Use f32(x)"}, {"f64(p.step) ** 0.5", "pow does not take f64"}, {"bit_count(u64(p.count))", "bit_count does not take u64"},
    {"ddx(f16(p.step))", "ddx does not take f16"},
    # An = that is not a line of its own
    {"vec4(x = 1.0)", "write x = ... on a line of its own"}, {"if (x = p.step) > 1.0, do: x, else: 1.0", "on a line of its own"},
    # Patterns, ranges, images and rays
    {"for i <- 3..0, reduce: 0 do s -> s + i end", "3..0 goes down. Write 3..0//-1"}, {"p.count in 3..0", "3..0 goes down"},
    {"p.many[ivec2(0)]", "a texture2d_ms needs sample:"}, {"atomic_add(p.small[ivec2(0)], 1)", "image2d(rgba8ui)"}, {"atomic_load(p.any[ivec2(0)])", "needs an image with the format r32ui, r32i or r32f"},
    {"ray_query(p.scene, from: vec3(0), toward: vec3(1), accept: fn %Vole.Shader.Hit{front: true} -> true end)", "the pattern of accept: takes each value"},
    {"ray_query(p.scene, p.count)", "the last argument is a list of options"}, {"ray_query(p.scene, 5)", "the last argument is a list of options"},
    {"case p.count do end", "a case needs clauses"}, {"cond do end", "a cond needs clauses"},
    {"if(p.step > 0.5, 1.0, 0.0)", "if needs do:"}, {"if(p.step > 0.5, 1.0)", "if and unless need do:"}, {"if(p.step > 0.5, else: 1.0)", "if and unless need do:"}, {"unless(p.step > 0.5, 1.0, 0.0)", "unless needs do:"},
    {"unless(p.step > 0.5, 1.0)", "if and unless need do:"}, {"case p.count", "case needs do:"}, {"case(p.count, 1, 2)", "case needs do:"},
    # The item and the state of one fn are one pattern
    {"Enum.reduce(0..3, 0, fn x, x -> x + 1 end)", "the pattern of the state takes each value"}, {"Enum.reduce_while(0..3, 0, fn x, x -> {:cont, x + 1} end)", "the pattern of the state takes each value"},
    # Numbers
    {"p.step * 1.0e39", "1.0e39 does not fit into f32"}, {"vec4(2 ** 1000)", "does not fit into f32"}, {"f16(100000.0)", "1.0e5 does not fit into f16"}, {"1.0e300 * 1.0e300", "1.0e300 * 1.0e300 has no value"},
    {"10.0 ** 400", "10.0 ** 400 has no value"}, {"2 ** 1000000000", "2 ** 1000000000 is too large"}, {"1 <<< 100000000000000", "1 <<< 100000000000000 is too large"}, {"0.0 ** -1", "0.0 ** -1 has no value"},
    {"sqrt(1#{String.duplicate("0", 400)})", "does not fit into f64"}, {"@big[0]", "1.0e300 does not fit into f32"}, {"@long[p.count]", "the attribute @long has a list of 70000 items"},
    # Types
    {"address(Sprit, u64(0)).x", "Sprit is not a struct for the card"}
  ]
  @wrong_modules [
    {"defshader :fragment, t(x :: f32) when x > 1.0, do: vec4(x)", "a shader has no guard"},
    {"defshader :fragment, t(x :: f32), early_tests: 1, do: vec4(x)", "early_tests: is true or false"},
    {"defshader :fragment, t(n :: constant(f32, 0, sqrt(2.0))), do: vec4(n)", "the default of a constant is a written number"},
    {"defshader :fragment, t(p :: push(address(Sprit))), do: vec4(p[0].x)", "Sprit is not a struct for the card"},
    {"defshader :fragment,\n  t(p ::\n    push(address(Sprit))), do: vec4(p[0].x)", "Sprit is not a struct for the card", 4},
    {"defgpu f(x :: Missing), do: x.a", "Missing is not a struct for the card"},
    {"defgpustruct Q, a: f32,\n  b: Missing", "Missing is not a struct for the card", 3}, {"defgpustruct Q, a: Q", "Q is not a struct for the card"},
    {"defgpustruct Q, a: f32,\n  b: {f32, f32}", "a field cannot be {f32, f32}", 3}, {"defgpustruct Q, a: array({f32, f32}, 2)", "a field cannot be"},
    {"defgpu f(m :: mat(u32, 2, 2)), do: m[0].x", "a matrix has floats, not u32"}, {"defgpu f(m :: vec(vec2, 2)), do: m[0].x", "a vector has numbers, not vec2"},
    {"defgpustruct C, position: vec4, kind: u8\ndefshader :fragment, t(c :: C), do: vec4(c.position)", "the field kind is u8, and that cannot go from one stage to the next", 3},
    {"defgpustruct C, kind: u8\ndefshader :vertex, t(c :: C), do: vec4(c.kind)", "the field kind is u8", 3},
    {"defgpustruct C, position: vec4, point_size: f32\ndefshader :fragment, t(c :: C), do: vec4(c.point_size)", "a fragment shader cannot read point_size", 3},
    {"defgpustruct C, position: vec4, point_size: f32\ndefshader :fragment, t(c :: C), do: vec4(hd2({c, 1.0}))\ndefgpu hd2({c, _}), do: c.position.x", "a fragment shader cannot read point_size", 3},
    {"defgpustruct F, tint: vec3, cull: bool\ndefshader :fragment, t(f :: primitive(F)), do: vec4(f32(f.cull))", "a fragment shader cannot read cull", 3},
    {"defgpustruct C, position: vec4\ndefshader :mesh, t(v :: vertices(C, 3)), size: 1 do\n  store(v, [%C{}, %C{}, %C{}])\nend", "goes one by one: store(v[i], value)", 4},
    {"defshader :mesh, t(v :: vertices(vec4, 1)), size: 1 do\n  store(v, [vec4(0)])\nend", "goes one by one", 3},
    {"defgpustruct C, position: vec4\ndefshader :mesh, t(v :: vertices(C, 3)), size: 1 do\n  for c <- v, do: store(v[0], c)\nend", "goes one by one", 4},
    {"defgpustruct C, position: vec4\ndefshader :mesh, t(v :: vertices(C, 3)), size: 1 do\n  x = {v, 1}\n  store(v[0], elem2(x))\nend\ndefgpu elem2({_, x}), do: %C{position: vec4(x)}", "goes one by one", 4},
    {"defgpustruct Part, place: vec2\ndefshader :fragment, t(p :: push(address(address(Part)))), do: vec4(%{p | place: vec2(0)}.place, 0, 0)", "the value before | is an address of an address", 3},
    {"defshader :fragment, t(p :: push(address(vec4, align: 12))), do: p[0]", "align: is a power of two from 4 to 256 for vec4, not 12"},
    {"defshader :fragment, t(p :: push(address(vec4, align: 512))), do: p[0]", "align: is a power of two from 4 to 256 for vec4, not 512"},
    {"defshader :fragment, t(p :: push(address(vec4, align: x))), do: p[0]", "align: is a power of two from 4 to 256 for vec4, not x"},
    {"defgpustruct P, a: u32, next: address(P, align: 4)", "align: is a power of two from 8 to 256"},
    {"defgpu f(p :: address(vec4, align: 16)), do: p[0]\ndefshader :fragment, t(p :: push(address(vec4))), do: f(p)", "address(vec4, align: 16)", 3},
    # The line of the outer call, and not of its last part
    {"defgpu f(x) do\n  sqrt(\n    x +\n      1.0,\n    2.0\n  )\nend\ndefshader :fragment, t(), do: vec4(f(1.0))", "sqrt takes 1 arguments", 3},
    {"defgpustruct S, a: u32, b: f32\ndefgpu f(x :: f32) do\n  %S{\n    a: x,\n    b:\n      x + 1\n  }\nend", "the field a needs u32", 5},
    {"defgpu f(x :: f32) do\n  case x > 1 do\n    true -> 1.0\n    _ ->\n      vec2(x)\n  end\nend", "the branches do not have one type", 3}
  ]
  @push """
        @big [1.0e300]
        @long List.duplicate(1.0, 70000)
        defgpustruct Push, list: address(vec4), count: u32, step: f32, many: texture2d_ms, small: image2d(rgba8ui), any: image2d, scene: scene
  """ |> String.replace("\n", ";")
  for {{code, text}, i} <- Enum.with_index(@wrong) do
    test "a mistake has its line: #{String.slice(code, 0, 80)} (#{i})" do
      source = """
      defmodule Wrong#{unquote(i)} do
        use Vole.Shader
        #{@push}
        defgpu f(a), do: f(a)
        defshader :fragment, t(p :: push(Push)) do
          #{unquote(code)}
        end
      end
      """
      wrong(source, unquote(text), if(unquote(code) == "f(1)", do: 4, else: 6))
    end
  end
  for {row, i} <- Enum.with_index(@wrong_modules) do
    test "a mistake of a definition has its line: #{elem(row, 0) |> String.replace("\n", "; ") |> String.slice(0, 80)} (#{i})" do
      {code, text, line} = case unquote(Macro.escape(row)) do {c, t} -> {c, t, 2}; r -> r end
      wrong("defmodule WrongModule#{unquote(i)} do use Vole.Shader\n#{code}\nend\n", text, line)
    end
  end
  defp wrong(source, text, line) do
    e = assert_raise CompileError, fn -> ExUnit.CaptureIO.capture_io(:stderr, fn -> Code.compile_string(source, "wrong.ex") end) end
    assert Exception.message(e) =~ text
    assert Exception.message(e) =~ "wrong.ex:#{line}:"
  end

  # The module, and its shader `t` when it has one. A compile that does not end is an error too.
  defp right(source) do
    source = "defmodule Right#{System.unique_integer([:positive])} do\nuse Vole.Shader\n#{source}\nend\n"
    task = Task.async(fn -> Code.compile_string(source, "right.ex") |> List.last() |> elem(0) end)
    {:ok, m} = Task.yield(task, 20_000) || Task.shutdown(task, :brutal_kill)
    m
  end
  defp marks(shader, name) do
    head = Vole.Spirv.head(shader.code)
    for {:OpDecorate, [id, name2 | rest]} <- head, name2 == name, {:OpName, [^id, text]} <- head, into: %{}, do: {text, rest}
  end

  test "a mistake in loops is told at once, and types that do not matter are not tried" do
    fast = fn body, text ->
      task = Task.async(fn -> wrong("defmodule Slow do use Vole.Shader\n#{body}\nend\n", text, 3) end)
      assert Task.yield(task, 10_000) || Task.shutdown(task, :brutal_kill), "it does not end"
    end
    fast.("defgpu f(n), do:\n (for _ <- 0..1, reduce: 0 do s -> s + f(n + 1) end)\ndefshader :fragment, t(), do: vec4(f(1))", "calls itself")
    four = "{0, 0, 0}"
    fast.("defgpu f(x :: f32, n :: u32), do:\n (for _ <- 0..1, reduce: #{four} do {a, b, c} -> for _ <- 0..1, reduce: {a, b, c} do _ -> for _ <- 0..1, reduce: #{four} do {d, e, g} -> for _ <- 0..1, reduce: #{four} do _ -> {d, e, g + x + n} end end end end)", "Use f32(x) or u32(x)")
    fast.("defgpu f(x :: f32), do:\n (for _ <- 0..1, reduce: 0 do s -> s + y + x end)", "there is no variable y")
  end

  test "nested powers and matrices grow in a straight line" do
    line = fn n -> right("defgpu f(x :: f32), do: #{Enum.reduce(1..n, "x", fn _, x -> "((#{x} ** 8 + 1) * 0.5)" end)}\ndefshader :fragment, t(x :: f32), do: vec4(f(x))") end
    [four, eight] = for n <- [4, 8], do: line.(n)
    valid(eight.t())
    assert byte_size(eight.t().code) < 2 * byte_size(four.t().code)
    assert eight.f(1.0) == 1.0
    m = right("defgpu f(m :: mat4), do: #{Enum.reduce(1..8, "m", fn _, x -> "mat4(#{x})" end)}\ndefshader :fragment, t(x :: f32), do: f(mat4(x))[0]")
    valid(m.t())
  end

  test "functions that call each other in loops with a written start find their types" do
    next = for i <- 1..7, do: "defgpu f#{i}(x), do: (for _ <- 0..1, reduce: 0 do s -> s + #{if i == 7, do: "x", else: "f#{i + 1}(x)"} end)\n"
    m = right("#{next}defshader :fragment, t(x :: f32), do: vec4(f1(x))")
    valid(m.t())
    assert m.f1(0.5) == 64.0
    # A try with another type leaves no function behind.
    assert m.__shader__({:program, :t}).functions |> Map.keys() |> length() == 7
  end

  test "types that need too many tries tell what helps" do
    loops = fn start -> "defgpu f(x :: f32), do:\n #{String.duplicate("(for _ <- 0..1, reduce: #{start} do s -> s + ", 8)}x#{String.duplicate(" end)", 8)}" end
    wrong("defmodule Many do use Vole.Shader\n#{loops.("0")}\nend\n", "Give the start its type, for example 0.0", 3)
    assert right(loops.("0.0")).f(0.5) == 128.0
  end

  test "a function takes the vertices and primitives of a mesh shader" do
    m = right("""
    defgpustruct Corner, position: vec4
    defgpustruct Face, tint: vec3
    defgpu put(v, i), do: store(v[i], %Corner{position: vec4(i)})
    defgpu paint(f), do: store(f[0], %Face{tint: vec3(1)})
    defshader :mesh, t(v :: vertices(Corner, 3), i :: triangles(1), f :: primitives(Face, 1)), size: 1 do
      mesh_size(3, 1)
      for k <- 0..2, do: put(v, k)
      put(v, 0)
      store(i[0], uvec3(0, 1, 2))
      paint(f)
    end
    """)
    valid(m.t())
  end

  test "each part of the state of a loop finds its type" do
    m = right("""
    defgpu linked(n :: u32) do
      {d, a, _, _} = for i <- 0..2, reduce: {0, 0, 0, 0} do
        {d, a, b, c} -> {d - i, max(a + b + c, n), a, b}
      end
      {d, a}
    end
    defgpu nested(n :: u32, x :: f32) do
      for _ <- 0..1, reduce: {0, 0} do
        {a, b} -> {(for _ <- 0..1, reduce: a do s -> s + n end), (for _ <- 0..1, reduce: b do s -> s + x end)}
      end
    end
    defgpu early(n :: u32), do: Enum.reduce_while(0..9, {0, 0.0}, fn _, {a, b} -> if a > 2, do: {:halt, {a, b}}, else: {:cont, {a + n, b + 0.5}} end)
    """)
    assert m.linked(2) == {-3, 4}
    assert m.nested(3, 0.5) == {12, 2.0}
    assert m.early(1) == {3, 1.5}
  end

  test "whole numbers stay a u32: the start of loops in loops, bit_count and a written number that is shifted" do
    m = right("""
    defgpu bits(mask :: u32, level :: u32) do
      for _ <- 0..1, reduce: {0, 0, 0, 0, 0} do
        {a, b, c, d, e} ->
          inner = for _ <- 0..1, reduce: {0, 0, 0} do {x, y, z} -> {x + bit_count(mask), y + (1 <<< level), z + mask} end
          {x, y, z} = inner
          {a + x, b + y, c + z, d + bit_count(mask &&& (1 <<< level) - 1), e + level}
      end
    end
    defgpu signed(n :: u32, i :: i32), do: {-16 >>> n, 1 <<< i, bit_count(i)}
    defgpu turns(x :: u32) do
      for _ <- 0..(i32(bit_count(x)) - 2), reduce: 0 do n -> n + 1 end
    end
    """)
    assert {m.turns(0), m.turns(1), m.turns(0b1011)} == {0, 0, 2}
    assert m.bits(0xF0F0, 6) == {32, 256, 4 * 0xF0F0, 4, 12}
    assert m.signed(2, 3) == {-4, 8, 2}
    # The types of the results, and not only their values.
    wrong("defmodule Signs do use Vole.Shader\ndefgpu f(n :: u32), do: bit_count(n) + i32(1)\nend\n", "+ ", 2)
  end

  test "the fields of primitives have the same places in both stages" do
    m = right("""
    defgpustruct Corner, position: vec4
    defgpustruct Face, layer: u32, tint: vec3, cull: bool, more: f32
    defshader :mesh, t(v :: vertices(Corner, 3), i :: triangles(1), f :: primitives(Face, 1)), size: 1 do
      mesh_size(3, 1)
      for k <- 0..2, do: store(v[k], %Corner{position: vec4(0)})
      store(i[0], uvec3(0, 1, 2))
      store(f[0], %Face{layer: 1, tint: vec3(1), more: 2.0})
    end
    defshader :fragment, u(f :: primitive(Face), next :: f32), do: vec4(f.tint * f32(f.layer), f.more + next)
    """)
    assert %{"tint" => [0], "more" => [1]} = marks(m.t(), :Location)
    assert marks(m.u(), :Location) |> Map.take(["tint", "more"]) == %{"tint" => [0], "more" => [1]}
    assert marks(m.u(), :BuiltIn) == %{"Layer" => [:Layer]}
    if Vole.TestSetup.checks_meshes?(), do: valid(m.t())
    valid(m.u())
  end

  test "a matrix of f64 takes two places for each long column" do
    m = right("defgpustruct C, m: mat(f64, 3, 3), z: f32\ndefshader :fragment, t(c :: C), do: vec4(c.z)")
    assert marks(m.t(), :Location)["z"] == [6]
    valid(m.t())
  end

  test "code that is right: a new struct from an address, numbers that nobody uses, and an attribute as an option" do
    m = right("""
    @early true
    defgpustruct Part, place: vec2, speed: f32
    defgpustruct Push, parts: address(Part), n: u32
    defshader :fragment, t(p :: push(Push)), early_tests: @early do
      if p.n > 1, do: 1, else: 2
      if p.n > 1, do: {1, 2}
      {1, 2}
      for _ <- 0..1, do: 1
      for _ <- 0..1, do: {1, 2.5}
      case p.n do
        0 -> 1
        1 -> 2
        2 -> 3
        _ -> 4
      end
      vec4(%{p.parts | place: vec2(0.5)}.place, %Part{p.parts | speed: 1.0}.place)
    end
    defshader :compute, u(p :: push(Push)), size: 1 do
      if p.n > 1, do: 1, else: 2
    end
    """)
    valid(m.t())
    valid(m.u())
    part = Module.concat(m, Part)
    push = struct(Module.concat(m, Push), parts: Vole.Shader.memory(Vole.Shader.pack(struct(part, place: {3.0, 4.0}))), n: 5)
    assert Vole.Shader.run(m, :t, [push]) == {0.5, 0.5, 3.0, 4.0}
    assert m.__shader__({:program, :t}).options.early_tests
  end

  test "an address with align: gives each place the largest power of two that is sure" do
    m = right("""
    @mark 16
    defgpustruct Part, a: vec4, b: vec2, c: f32, d: f32
    defgpustruct Odd, x: vec3
    defgpustruct Node, value: u32, next: address(Node, align: 16)
    defgpustruct Push, parts: address(Part, align: @mark), odd: address(Odd, align: 16), plain: address(Part), node: address(Node, align: 16), i: u32
    defshader :compute, whole(p :: push(Push)), size: 1, do: store(p.plain[p.i], p.parts[p.i])
    defshader :compute, fields(p :: push(Push)), size: 1, do: store(p.parts[p.i].a, vec4(p.parts[p.i].b, p.parts[p.i].c, p.parts[p.i].d))
    defshader :compute, part(p :: push(Push)), size: 1, do: store(p.plain[0].a.x, p.parts[0].a.z + p.parts[1].a[p.i])
    defshader :compute, odd(p :: push(Push)), size: 1, do: store(p.odd[p.i].x, p.odd[0].x + p.odd[2].x)
    defshader :compute, node(p :: push(Push)), size: 1 do
      store(p.node.next, address(Node, u64(p.node.next.next) + 16, align: 16))
    end
    """)
    for {name, loads, stores} <- [{:whole, [16], [4]}, {:fields, [16, 8, 4], [16]}, {:part, [8, 4], [4]}, {:odd, [16, 8], [4]}, {:node, [8, 8], [8]}] do
      shader = apply(m, name, [])
      valid(shader)
      <<_::binary-20, code::binary>> = shader.code
      assert {name, aligned(code, 61), aligned(code, 62)} == {name, loads, stores}
    end
  end
  # The alignment is the last word of OpLoad (61) and OpStore (62), after the mask 2.
  defp aligned(<<op::little-16, n::little-16, _::binary>> = code, wanted) do
    <<i::binary-size(^n * 4), rest::binary>> = code
    own = if op == wanted and n >= 5, do: (<<2::little-32, align::little-32>> = binary_part(i, byte_size(i), -8); [align]), else: []
    own ++ aligned(rest, wanted)
  end
  defp aligned("", _), do: []

  test "a struct with a bool in it has no bytes, and works in a function" do
    m = right("""
    defgpustruct Q, a: bvec3, b: array(bool, 2), hit: Vole.Shader.Hit
    defgpu f(x :: f32), do: %Q{a: vec3(x) > 1, b: [x > 2, x > 0]}
    defshader :fragment, t(x :: f32), do: vec4(f32(any(f(x).a)))
    """)
    valid(m.t())
    assert %{a: {true, true, true}, b: [false, true]} = m.f(1.5)
    assert_raise ArgumentError, ~r/has a bool, so it has no layout/, fn -> Vole.Shader.pack(m.f(1.5)) end
  end

  # Without spirv-val it says nothing. The test of all shaders tells that it is skipped.
  defp valid(shader) do
    file = Vole.TestSetup.out("right.spv")
    File.write!(file, shader.code)
    if tool = System.get_env("VOLE_SPIRV_VAL"), do: assert {"", 0} == System.cmd(tool, ["--target-env", "vulkan1.4", "--scalar-block-layout", file], stderr_to_stdout: true)
  end
end
