Code.require_file("support/setup.ex", __DIR__)

defmodule ShaderReloadTest do
  # The files of a program change while it runs.
  use ExUnit.Case
  alias Vole.Shader

  test "a changed file gives new shaders, also of the modules that use it" do
    dir = Vole.TestSetup.out("reload")
    File.rm_rf!(dir)
    File.mkdir_p!(dir)
    path = &Path.join(dir, &1)
    a = "defmodule ReloadA do\n  use Vole.Shader\n  defgpustruct Corner, color: vec4\n  defshader :fragment, paint(), do: vec4(ReloadB.middle(1.0))\n  defshader :fragment, plain(), do: vec4(1.0)\nend\n"
    c = &"defmodule ReloadC do\n  use Vole.Shader\n  defgpustruct Pair, x: f32\n  defgpu last(x), do: %Pair{x: x * #{&1}}.x\nend\n"
    File.write!(path.("a.ex"), a)
    File.write!(path.("b.ex"), "defmodule ReloadB do\n  use Vole.Shader\n  import ReloadC\n  defgpu middle(x), do: last(x) + 1\n  defshader :fragment, own(), do: vec4(2.0)\nend\n")
    File.write!(path.("c.ex"), c.(3.25))
    {:ok, _, _} = Kernel.ParallelCompiler.compile_to_path(for(f <- ~w(a b c), do: path.("#{f}.ex")), dir, return_diagnostics: true)
    Code.prepend_path(dir)
    # The compiler of this file does not know the module.
    a_module = Module.concat(["ReloadA"])
    assert Shader.reload(a_module) == :unchanged

    File.write!(path.("c.ex"), c.(7.125))
    {time, answer} = :timer.tc(fn -> Shader.reload(a_module) end)
    IO.puts("a change at the end of a chain of three modules: #{div(time, 1000)} ms")
    assert answer == {:ok, [{a_module, :paint}]}
    assert time < 1_000_000
    assert a_module.paint().code =~ <<7.125::float-little-32>>
    assert Shader.reload([a_module, ReloadB]) == :unchanged

    # A comment changes no shader.
    File.write!(path.("a.ex"), a <> "# the end\n")
    assert Shader.reload(a_module) == {:ok, []}

    # The first file is right alone and the last one does not fit any more. The next call still knows that.
    old = a_module.paint()
    File.write!(path.("c.ex"), String.replace(c.(1.5), "last(x)", "last(x, y)") |> String.replace("x * 1.5", "x * y"))
    for _ <- 1..2 do
      assert {:error, text} = Shader.reload(a_module)
      assert text =~ ~r/b\.ex:4: .*last/
      assert a_module.paint() == old
    end
    File.write!(path.("c.ex"), c.(1.5))
    assert Shader.reload(a_module) == {:ok, [{a_module, :paint}]}

    File.write!(path.("a.ex"), a <> "defmodule ReloadD do\n")
    assert {:error, text} = Shader.reload(a_module)
    assert text =~ ~r/a\.ex:\d+/
    # The struct of the module is new already when the shader has its mistake.
    File.write!(path.("a.ex"), String.replace(a, "color: vec4", "color: vec3") |> String.replace("middle(1.0)", "middle(vec2(1.0), 2)"))
    assert {:error, text} = Shader.reload(a_module)
    assert text =~ ~r/a\.ex:4/
    assert Shader.size(Module.concat(["ReloadA.Corner"])) == 16
    File.write!(path.("a.ex"), String.replace(a, "ReloadA", "ReloadE"))
    assert {:error, text} = Shader.reload(a_module)
    assert text =~ "has no module ReloadA any more"
    File.rm!(path.("a.ex"))
    assert {:error, text} = Shader.reload(a_module)
    assert text =~ "no such file"
  end

  test "a module with no file, a module of a script, and a module with no shaders" do
    file = Vole.TestSetup.out("reload.exs")
    text = "defmodule ReloadG do\n  use Vole.Shader\n  defshader :fragment, paint(), do: vec4(1.0)\nend"
    File.write!(file, text)
    Code.compile_file(file)
    File.write!(file, text <> "\n")
    assert {:error, "ReloadG has no compiled file" <> _} = Shader.reload(ReloadG)
    Code.compile_string("defmodule ReloadF do\n  use Vole.Shader\n  defshader :fragment, paint(), do: vec4(1.0)\nend")
    assert Shader.reload(ReloadF) == {:error, "ReloadF did not come from a file"}
    assert_raise ArgumentError, "Enum has no shaders", fn -> Shader.reload(Enum) end
  end
end
