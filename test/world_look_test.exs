# Three models beside pictures of three.js 0.188, a WebGL renderer in the browser. This file also runs without mix.
#
# How the pictures in images/look/ were made: a page in Chrome with a software driver drew each .glb with `MeshStandardMaterial`, 160 x 120 pixels, 4 samples and the Khronos PBR Neutral tone curve.
# The camera, the sun and the two colors of the sky had the numbers that Vole gives to the card for the scene below, times pi for the sky, because three.js divides that light by pi.
# One thing in the shader of three.js was another: its sky had the soft step from low to high of Vole, because the sky is a part of the scene. The rest is three.js as it is.
Process.whereis(ExUnit.Server) || ExUnit.start()
for file <- ["setup", "gltf"], do: Code.require_file("support/#{file}.ex", __DIR__)

defmodule WorldLookTest do
  use ExUnit.Case
  alias Vole.{Model, Orbit, Png, TestSetup}
  alias Vole.Test.Gltf
  @moduletag skip: TestSetup.skip()

  @images Path.expand("images/look", __DIR__)
  @back "404850"

  setup do
    TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: {160, 120})
    on_exit(&TestSetup.no_demo/0)
  end

  # Each limit has room for a real card, whose edges and textures are a bit different. The numbers with a software driver are 0.36, 1.67 and 4.89.
  test "a model with textures looks as in three.js", do: assert_near("TextureCoordinateTest", 1.5)

  test "a ball that is half metal looks as in three.js" do
    material = %{pbrMetallicRoughness: %{baseColorFactor: [0.9, 0.35, 0.1, 1], metallicFactor: 0.5, roughnessFactor: 0.5}}
    ball = Gltf.ball(48, %{materials: [material], meshes: [%{primitives: [%{attributes: %{POSITION: 0, NORMAL: 1}, indices: 2, material: 0}]}]})
    assert_near("ball", 2.5, Gltf.write(ball, "look-ball.glb"))
  end

  # The table of three.js for the light that a rough surface gives back ends before the roughness 1, which this box has. With the formula of Vole there, the difference is 0.09.
  test "a box of rough metal with colors at its corners looks as in three.js", do: assert_near("BoxVertexColors", 6)

  defp assert_near(name, most, file \\ nil) do
    model = Model.load!(file || Path.join(@images, name <> ".glb"))
    :ok = Vole.World.show([{:model, model}, {:sun, {-1, -2, -2}, shadow: false}], camera: %{Orbit.around(model) | turn: 0.35, tilt: 0.2}, back: @back)
    {160, 120, ours} = Vole.read()
    File.write!(TestSetup.out("look-#{name}.png"), Png.pack(160, ours))
    {160, 120, theirs} = Png.read(Path.join(@images, name <> ".png"))
    {mean, far} = measure(ours, theirs)
    assert mean <= most and far <= 3, "#{name}: the mean difference is #{Float.round(mean, 2)} of 255 (at most #{most}), and #{Float.round(far, 1)}% of its pixels are off by more than 32 (at most 3%)"
  end

  # Over the pixels where one of the two pictures shows the model: the mean difference, and the part in % with a color that is off by more than 32.
  defp measure(ours, theirs) do
    <<back::binary-3>> = Base.decode16!(@back)
    all = for {<<a::binary-3, _>>, <<b::binary-3, _>>} <- Enum.zip(pixels(ours), pixels(theirs)), a != back or b != back, do: Enum.zip_with(:binary.bin_to_list(a), :binary.bin_to_list(b), &abs(&1 - &2))
    # An empty picture is no model.
    assert length(all) > 1000
    {Enum.sum_by(all, &Enum.sum/1) / 3 / length(all), 100 * Enum.count(all, &(Enum.max(&1) > 32)) / length(all)}
  end
  defp pixels(all), do: for(<<p::binary-4 <- all>>, do: p)
end
