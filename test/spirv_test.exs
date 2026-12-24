Code.require_file("support/setup.ex", __DIR__)
Code.require_file("support/shaders.ex", __DIR__)

defmodule SpirvTest do
  use ExUnit.Case, async: true
  alias Vole.{Shaders, Spirv}
  @moduletag skip: !Vole.TestSetup.validator()

  defp check(name, code) do
    file = Path.join(System.tmp_dir!(), "vole-#{name}.spv")
    File.write!(file, code)
    try do
      System.cmd(Vole.TestSetup.validator(), ["--target-env", "vulkan1.4", "--scalar-block-layout", file], stderr_to_stdout: true)
    after
      File.rm(file)
    end
  end

  test "each shader is right" do
    for {f, 0} <- Shaders.__info__(:functions), do: assert({f, check(f, apply(Shaders, f, []))} == {f, {"", 0}})
  end

  test "a wrong type is refused" do
    module = fn type -> Spirv.build([
      {:OpCapability, [:Shader]}, {:OpMemoryModel, [:Logical, :GLSL450]},
      {:OpEntryPoint, [:GLCompute, :main, "main"]}, {:OpExecutionMode, [:main, :LocalSize, 1, 1, 1]},
      {:void, :OpTypeVoid, []}, {:fun, :OpTypeFunction, [:void]}, {:f32, :OpTypeFloat, [32]}, {:u32, :OpTypeInt, [32, 0]},
      {:c, :OpConstant, [:f32, 1.5]}, {:main, :OpFunction, [:void, [], :fun]}, {:l, :OpLabel, []},
      {:sum, :OpFAdd, [type, :c, :c]}, {:OpReturn, []}, {:OpFunctionEnd, []}])
    end
    assert {"", 0} = check("good", module.(:f32))
    assert {text, 1} = check("bad", module.(:u32))
    assert text =~ "FAdd"
  end
end
