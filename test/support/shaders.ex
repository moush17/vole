defmodule Vole.Shaders do
  @moduledoc "Shaders for the tests of `Vole.scene/2`. The push constants are the address of the time block."
  use Vole.Shader

  @doc "One triangle that covers the window, with no vertex data."
  defshader :vertex, full(), do: vec4(vec2(vertex_index() &&& 1, vertex_index() >>> 1) * 4 - 1, 0, 1)

  @doc "One color: red and green are the low bytes of the counts of the mouse in x and y (at 16 and 24), blue is the first number of the program's part (at 64)."
  defshader :fragment, counts(time :: push(address(u32))), do: vec4(vec3(time[4] &&& 255, time[6] &&& 255, time[16] &&& 255) / 255, 1)
end
