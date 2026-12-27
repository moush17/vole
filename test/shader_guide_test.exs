# The guide in the docs of `Vole.Shader` has the code of the examples, and its code works.
ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)
Code.require_file("support/shader_examples.ex", __DIR__)

defmodule ShaderGuideTest do
  use ExUnit.Case

  setup_all do
    {:docs_v1, _, _, _, %{"en" => guide}, _, _} = Code.fetch_docs(Vole.Shader)
    %{guide: guide}
  end

  test "the examples of the guide are those of the tests", %{guide: guide} do
    code = File.read!(Path.join(__DIR__, "support/shader_examples.ex"))
    examples = Regex.scan(~r/^defmodule .*?^end$/ms, code)
    assert length(examples) == 5
    for [example] <- examples, do: assert(guide =~ String.replace(example, ~r/^(?=.)/m, "    "))
  end

  test "the guide has each function of the language", %{guide: guide} do
    assert for({name, _} <- Vole.Shader.Check.functions(), not String.contains?(guide, "`#{name}("), uniq: true, do: name) == []
  end

  @tag skip: Vole.TestSetup.skip()
  test "the code of the guide draws the ball", %{guide: guide} do
    Vole.TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Guide)
    {:ok, _} = Vole.open(supervisor: Guide, window: false, size: {96, 64}, layer: System.get_env("VOLE_LAYER") == "1")
    [code] = Regex.run(~r/^    push = Vole.Shader.size.*?^    end, on: id\)$/ms, guide)
    {:ok, made} = Code.eval_string(code)
    {96, 64, pixels} = Vole.read()
    for {x, y} <- [{0, 0}, {48, 32}, {40, 20}, {95, 63}] do
      <<r, g, b, _>> = binary_part(pixels, (y * 96 + x) * 4, 4)
      right = Vole.Shader.run(Balls, :near, [%Balls.Push{size: {96, 64}}], frag_coord: {x + 0.5, y + 0.5, 0.0, 1.0})
      for {have, want} <- Enum.zip([r, g, b], Tuple.to_list(right)), do: assert_in_delta(have, want * 255, 1)
    end
    # The short way with a pass gives the same picture.
    [pass] = Regex.run(~r/^    Vole.scene\(\[.*$/m, guide)
    assert {:ok, _} = Code.eval_string(pass)
    assert Vole.read() == {96, 64, pixels}
    Vole.scene(nil)
    Vole.card(fn s -> Vole.Vk.vkDestroyPipeline(s.device, made[:pipe], nil); Vole.Vk.vkDestroyPipelineLayout(s.device, made[:layout], nil) end, on: made[:id])
    Supervisor.stop(Guide)
  end
end
