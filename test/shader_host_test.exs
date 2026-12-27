Code.require_file("support/shader_examples.ex", __DIR__)
Code.require_file("support/shader_groups.ex", __DIR__)
Code.require_file("support/shader_numbers.ex", __DIR__)
Code.require_file("support/shader_programs.ex", __DIR__)

defmodule Once do
  use Vole.Shader
  defgpustruct Push, out: address(u32)
  defgpu square(x), do: mat2(x + 1)
  defshader :compute, add(p :: push(Push)), size: 1, do: mat2(f32(atomic_add(p.out[0], 1)))
end

defmodule ShaderHostTest do
  # Functions and shaders of the language in Elixir, with answers written by hand.
  use ExUnit.Case, async: true
  import Vole.ShaderNumbers, only: [differences: 2]
  alias Vole.Shader

  test "a function of defgpu gives its value" do
    assert_in_delta Light.fog(1.0, 0.0, 10.0), 0.367879, 1.0e-5
    assert differences({0.36787944, 0.81606028, 1.0}, Light.fog({1.0, 0.5, 0.0}, {0.0, 1.0, 1.58197671}, 10)) == []
    assert_in_delta Light.march({0, 0, -5}, {0, 0, 1}, 1.0), 4.0, 0.001
  end

  # The others need more than one member in the group.
  for {{module, name, _, _, _}, i} <- Enum.with_index(Vole.ShaderNumbers.programs()), {module, name} not in [{Parallel, :atomics}, {Parallel, :subgroups}] do
    test "#{inspect(module)}.#{name} gives its numbers in Elixir" do
      {module, name, push, right, constants} = Enum.at(Vole.ShaderNumbers.programs(), unquote(i))
      push = struct!(push, for({k, v} when is_binary(v) <- Map.from_struct(push), do: {k, Shader.memory(v)}))
      size = Shader.size(right.__struct__)
      out = Shader.memory(<<0::size(size * 8)>>)
      # The shader with constants counts the 5 members of its group.
      for i <- if(constants == [], do: 0..0, else: 0..4), do: Shader.run(module, name, [%{push | out: out} | constants_of(module, constants)], global_id: {i, 0, 0})
      assert differences(right, Shader.unpack(right.__struct__, Shader.memory(out, size))) == []
    end
  end
  defp constants_of(Parallel, _), do: [5, true, nil]
  defp constants_of(_, []), do: []

  # The card runs the same programs with the same rows in `shader_card_test.exs`.
  test "each program gives a value for each row, and its shader writes the same" do
    rows = Programs.rows()
    push = %Programs.Push{rows: Shader.memory(Shader.pack(rows)), out: Shader.memory(<<0::size(16 * 32 * 8)>>)}
    assert length(Programs.__shader__(:shaders)) >= 60
    for name <- Programs.__shader__(:shaders), {row, i} <- Enum.with_index(rows) do
      {x, n} = apply(Programs, :"#{name}_of", [row.a, row.b, row.n])
      Shader.run(Programs, name, [push], global_id: {i, 0, 0})
      assert {name, i, Shader.unpack(Programs.Out, Shader.memory(push.out + i * 32, 32))} == {name, i, %Programs.Out{x: x, n: n}}
    end
  end

  test "names, patterns and powers have the values that Elixir gives" do
    row = Enum.at(Programs.rows(), 1)
    assert Programs.names_of(row.a, row.b, row.n) == {{4.25, 5.0, 1.25, 7.0}, {1, 0, 1, 2}}
    assert Programs.names_of(row.a, row.a, {3, 6, 3, 6}) == {{6.0, 5.0, 3.0, 7.0}, {3, 1, 1, 5}}
    assert differences({{3.25, 0.2, -129140162.0, 1 - 1 / 729}, {2, 5, 10, 17}}, Programs.whole_powers_of(row.a, row.b, row.n)) == []
    assert Programs.long_state_of(row.a, row.b, row.n) == {{10.0, -6.0, 0.0, 0.0}, {10, 10, 0, 1}}
  end

  test "a matrix of one number computes it one time" do
    out = Shader.memory(<<0::32>>)
    Shader.run(Once, :add, [%Once.Push{out: out}], global_id: {0, 0, 0})
    assert Shader.memory(out, 4) == <<1::little-32>>
    # The value stands in the corners of the matrix.
    assert Once.square(3.0) == {{4.0, 0.0}, {0.0, 4.0}}
  end

  test "what the card does not define raises" do
    assert_raise ArithmeticError, ~r/no value: pow\(/, fn -> Programs.power_of_two(-2.0) end
    row = Enum.at(Programs.rows(), 10)
    assert_raise ArithmeticError, ~r/no value: \+\(/, fn -> Programs.plus_of(row.a, row.a, row.n) end
    assert_raise ArgumentError, ~r/there is no memory at the address 0/, fn -> Shader.run(Particles, :move, [%Particles.Push{count: 1}], global_id: {0, 0, 0}) end
    assert_raise ArgumentError, ~r/past the end of a buffer: 16 bytes at 16 of 16/, fn -> Shader.run(Particles, :move, [%Particles.Push{particles: Shader.memory(<<0::128>>), count: 2}], global_id: {1, 0, 0}) end
    assert_raise ArgumentError, ~r/needs the card/, fn -> Shader.run(Picture, :paint, [%Picture.Corner{}, %Picture.Push{sprites: Shader.memory(Shader.pack(%Picture.Sprite{}))}]) end
  end

  test "a vertex, a fragment and a compute shader" do
    assert %Triangle.Corner{position: {0.5, 0.5, +0.0, 1.0}} = Shader.run(Triangle, :corner, [], vertex_index: 1)
    assert {0.25, 0.5, 1.0, 1.0} = Shader.run(Triangle, :paint, [%Triangle.Corner{color: {0.25, 0.5, 1.0}}])
    list = Shader.memory(Shader.pack([%Particles.Particle{place: {0.25, 0.5}, speed: {1.0, -1.0}}, %Particles.Particle{place: {0.75, 0.0}, speed: {1.0, 0.5}}]))
    push = %Particles.Push{particles: list, count: 2, step: 0.5}
    for i <- 0..2, do: Shader.run(Particles, :move, [push], global_id: {i, 0, 0})
    assert Shader.unpack(Particles.Particle, Shader.memory(list + 16, 16)) == %Particles.Particle{place: {1.25, 0.25}, speed: {-1.0, 0.5}}
  end
end
