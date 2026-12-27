Code.require_file("support/shader_examples.ex", __DIR__)
Code.require_file("support/shader_groups.ex", __DIR__)

defmodule ShaderReadTest do
  # What `Vole.Shader.new/1` says about shaders of glslang. The answers are written from the GLSL source beside each file.
  use ExUnit.Case, async: true
  alias Vole.Shader
  defp read(name), do: Shader.new(File.read!(Path.join(__DIR__, "shaders/#{name}.spv")))

  test "the stages and the size of the group" do
    for {name, stage, size} <- [{"corner.frag", :fragment, nil}, {"corner.mesh", :mesh, {1, 1, 1}}, {"ray.rchit", :closest_hit, nil}, {"ray.rmiss", :miss, nil}, {"ray.rgen", :raygen, nil}, {"sum.comp", :compute, {1, 1, 1}}] do
      shader = read(name)
      assert {name, shader.stage, shader.entries, shader.bindings, shader.constants} == {name, stage, [%{name: "main", stage: stage, size: size}], [], []}
    end
  end

  test "push constants and the buffers that they point to" do
    assert read("corner.frag").push == nil
    sum = read("sum.comp")
    assert sum.push == %{size: 16, type: {:struct, "Push", [{"numbers", 0, {:address, "Numbers"}}, {"size", 8, :u32}, {"count", 12, :u32}]}}
    assert sum.buffers == %{"Numbers" => {:struct, "Numbers", [{"n", 0, {:array, :u32, nil, 4}}]}}
    assert sum.capabilities == [:Shader, :PhysicalStorageBufferAddresses]
    assert read("ray.rgen").push.type == {:struct, "Push", [{"scene", 0, :u64}, {"answers", 8, {:address, "Answers"}}]}
  end

  test "images, samplers, buffers with a binding, and constants" do
    many = read("many.comp")
    assert many.entries == [%{name: "main", stage: :compute, size: {8, 2, 1}}]
    assert many.push.size == 12
    item = {:struct, "Item", [{"at", 0, {:vec, :f32, 3}}, {"kind", 12, :u32}]}
    assert for(b <- many.bindings, do: {b.set, b.binding, b.name, b.kind, b.count, b.type}) == [
      {0, 0, "photo", :VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 1, {:texture, :"2d", :f32}},
      {0, 1, "layers", :VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, nil, {:texture, :"2d_array", :f32}},
      {0, 2, "edges", :VK_DESCRIPTOR_TYPE_SAMPLER, 2, :sampler},
      {0, 3, "result", :VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, 1, {:image, :"2d", :rgba16f}},
      {1, 0, "camera", :VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, 1, {:struct, "Camera", [{"turn", 0, {:mat, :f32, 3, 3, 16}}, {"place", 48, {:vec, :f32, 3}}, {"far", 60, :f32}]}},
      {1, 1, "Items", :VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1, {:struct, "Items", [{"count", 0, :u32}, {"items", 4, {:array, item, nil, 16}}]}}]
    assert many.constants == [%{id: 3, name: "width", type: :u32, default: 8}, %{id: 4, name: "bright", type: :bool, default: true}, %{id: 5, name: "scale", type: :f32, default: 0.5}]
  end

  test "a shader of the language says the same about itself" do
    for {m, push} <- [{Picture, Picture.Push}, {Particles, Particles.Push}, {Data, Data.Push}, {Numbers, Numbers.Push}], name <- m.__shader__(:shaders), m != Data or name == :run do
      assert {m, apply(m, name, []).push.size} == {m, Shader.size(push)}
    end
    assert for(b <- Picture.paint().bindings, do: {b.binding, b.kind, b.count}) == [{0, :VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, nil}, {1, :VK_DESCRIPTOR_TYPE_SAMPLER, nil}]
    # A list whose items point to the next one.
    assert {:struct, _, [{"", 0, {:array, {:struct, "Node", [{"value", 0, :u32}, {"next", 8, {:address, "Data.Node[]"}}]}, nil, 16}}]} = Data.run().buffers["Data.Node[]"]
    assert Parallel.constants().entries == [%{name: "main", stage: :compute, size: {8, 1, 1}}]
  end

  test "bytes that are no shader" do
    assert_raise ArgumentError, ~r/not SPIR-V/, fn -> Shader.new("a text") end
    code = File.read!(Path.join(__DIR__, "shaders/sum.comp.spv"))
    assert_raise ArgumentError, ~r/cut off/, fn -> Shader.new(binary_part(code, 0, 40)) end
  end
end
