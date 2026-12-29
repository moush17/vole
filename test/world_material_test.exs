# The textures of a model, its clear parts and the small extensions of glTF. This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
for file <- ["setup", "gltf"], do: Code.require_file("support/#{file}.ex", __DIR__)
Code.require_file("../demo/demo.ex", __DIR__)

defmodule WorldMaterialTest do
  use ExUnit.Case
  alias Vole.{Card, Model, Png, TestSetup, World}
  alias Vole.Test.Gltf
  @moduletag skip: TestSetup.skip()

  # The quad goes from -1 to 1 and looks at the camera, so it has the pixels 48 to 79 across and 16 to 47 down.
  @front %{from: {0, 0, 5}, to: {0, 0, 0}, flat: 4}
  @behind %{@front | from: {0, 0, -5}}
  @mirror {-1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}
  @sin60 :math.sin(:math.pi() / 3)
  # 60 degrees from the right, the left and above.
  @right {:sun, {-@sin60, 0, -0.5}}
  @left {:sun, {@sin60, 0, -0.5}}
  @above {:sun, {0, -@sin60, -0.5}}
  # The whole image on the quad. The corners go counterclockwise from the left below, and v goes down.
  @whole [{0, 1}, {1, 1}, {1, 0}, {0, 0}]
  @plain %{baseColorFactor: [0.5, 0.25, 0.8, 1], metallicFactor: 0}
  # As a metal, because then it gives no light back from the front, and a glow stands alone.
  @black %{baseColorFactor: [0, 0, 0, 1], metallicFactor: 1}
  @jpg File.read!(Path.expand("images/444.jpg", __DIR__))

  setup do
    test = self()
    :ok = :logger.add_handler(:material_test, __MODULE__, %{config: %{to: test}})
    TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    on_exit(fn -> :logger.remove_handler(:material_test); TestSetup.no_demo() end)
    open([])
  end
  defp open(opts), do: with({:ok, _} <- Vole.open([supervisor: Demo, window: false, size: {128, 64}, layer: System.get_env("VOLE_LAYER") == "1"] ++ opts), do: :ok)
  def log(%{msg: {:string, text}}, %{config: %{to: test}}), do: with(text = IO.chardata_to_string(text), true <- text =~ "Vulkan's test layer", do: send(test, {:layer, text}))
  def log(_, _), do: :ok
  defp close do
    Vole.close()
    refute_received {:layer, _}
  end

  # A quad with one material. `images` are bytes of files, and with no `textures:` in `more` the texture i shows the image i. Then the lists 0 to 5 are the places, normals, uv0, uv1, tangents and indices.
  defp quad(images, material, more \\ %{}, opts \\ []) do
    lists = [Gltf.points([{-1, -1, 0}, {1, -1, 0}, {1, 1, 0}, {-1, 1, 0}]), Gltf.points(List.duplicate({0, 0, 1}, 4)), uvs(opts[:uv0] || @whole), uvs(opts[:uv1] || @whole),
      {5126, "VEC4", for({x, y, z, w} <- List.duplicate(opts[:tangent] || {1, 0, 0, 1}, 4), v <- [x, y, z, w], into: <<>>, do: <<v::float-little-32>>)}, Gltf.indices([0, 1, 2, 0, 2, 3])]
    attributes = Map.merge(%{POSITION: 0, NORMAL: 1, TEXCOORD_0: 2, TEXCOORD_1: 3}, if(opts[:tangent], do: %{TANGENT: 4}, else: %{}))
    numbers = Enum.to_list(0..(length(images) - 1)//1)
    json = %{materials: [material], meshes: [%{primitives: [%{attributes: attributes, indices: 5, material: 0}]}], images: for(i <- numbers, do: %{bufferView: 6 + i, mimeType: "image/png"}), textures: for(i <- numbers, do: %{source: i})}
    Gltf.new(lists ++ for(b <- images, do: {5121, "SCALAR", b}), Map.merge(json, more))
  end
  defp uvs({_, _, _} = list), do: list
  defp uvs(all), do: {5126, "VEC2", for({u, v} <- all, into: <<>>, do: <<u::float-little-32, v::float-little-32>>)}
  defp load!(model, name \\ "material.glb"), do: model |> Gltf.write(name) |> Model.load!()
  defp solid(color), do: Png.pack(4, :binary.copy(color, 16))
  # Red, green / blue, white.
  defp four, do: Png.pack(2, <<255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255>>)
  defp glow(images, more \\ %{}, opts \\ [], info \\ %{}), do: quad(images, %{pbrMetallicRoughness: @black, emissiveFactor: [1, 1, 1], emissiveTexture: Map.merge(%{index: 0}, info)}, more, opts)
  defp near_pixels, do: %{samplers: [%{magFilter: 9728}], textures: [%{source: 0, sampler: 0}]}

  defp picture(things, opts \\ []), do: (assert(World.show(things, Keyword.merge([camera: @front, tone: :none], opts)) == :ok); Vole.read())
  defp at({w, _, pixels}, x, y), do: with(<<r, g, b, _>> <- binary_part(pixels, 4 * (y * w + x), 4), do: {r, g, b})
  defp middle(picture), do: at(picture, 64, 32)
  defp near({a, b, c} = color, {d, e, f}, most \\ 3), do: assert(Enum.max([abs(a - d), abs(b - e), abs(c - f)]) <= most, "#{inspect(color)} is not #{inspect({d, e, f})}")
  # What is on the card, and the sources that Vole keeps.
  defp all, do: {Card.stats() |> Map.take([:buffers, :images, :used]), length(:ets.match(Vole, {{:source, :"$1"}, :_}))}
  defp until(check), do: check.() || (Process.sleep(2); until(check))
  defp lose do
    device = :sys.get_state(Vole).screen.id
    send(Vole, {:frame, :stopped, :sys.get_state(Vole).id, :VK_ERROR_DEVICE_LOST})
    until(fn -> with(st <- :sys.get_state(Vole), do: st.card != nil and st.card.making == 0 and st.screen.id != device) end)
  end

  # N = V = {0, 0, 1}, and the light of the sky is {0.15, 0.155, 0.165} there. The formulas are those of test/world_test.exs, and the last step is the sRGB curve.

  test "color: sRGB, times the factor and the color of the corners" do
    # The light of 200, 100 and 50 is 0.57758, 0.127438 and 0.031896, and the factor makes the red 0.28879. With no sun: (0.986806 x + 0.013194) sky = 0.044726, 0.021537, 0.007370 -> 59.7, 40.3, 20.7.
    model = load!(quad([solid(<<200, 100, 50, 128>>)], %{pbrMetallicRoughness: %{metallicFactor: 0, baseColorFactor: [0.5, 1, 1, 1], baseColorTexture: %{index: 0}}}))
    near(middle(picture([{:model, model}])), {60, 40, 21})
    # The alpha stays beside the color.
    assert {4, 4, <<200, 100, 50, 128, _::binary>>} = Card.read(hd(model.images))
    # A JPEG file: each pixel is the one that the reader gives.
    {64, 48, pixels} = Vole.Jpeg.read("", @jpg, profile: false)
    assert {64, 48, ^pixels} = Card.read(hd(load!(glow([@jpg])).images))
    # Up is up and right is right.
    picture = picture([{:model, load!(glow([four()], near_pixels()))}])
    assert for({x, y} <- [{50, 18}, {77, 18}, {50, 45}, {77, 45}], do: at(picture, x, y)) == [{255, 0, 0}, {0, 255, 0}, {0, 0, 255}, {255, 255, 255}]
    close()
  end

  test "metal and roughness: blue and green, as plain numbers" do
    # The metal of test/world_test.exs with the roughness 128 / 255 = 0.501961: a = 0.251965, a2 = 0.063486, pi D = 0.063486 / (0.75 (a2 - 1) + 1)^2 = 0.716755,
    # V = 0.5 / (sqrt(a2 + (1 - a2) 0.25) + 0.5) = 0.478221, e = 0.934463 and 1 / e - 1 = 0.070134. c = 0.716755 x 0.478221 x 0.5 x 2 base (1 + 0.070134 base) + k sky
    # red 1.0: 0.366807 + 0.15 = 0.516807 -> 190.3. green 0.6: 0.214321 + 0.090580 = 0.304901 -> 150.0. blue 0.2: 0.069527 + 0.031326 = 0.100853 -> 89.4
    metal = &load!(quad([&1], %{pbrMetallicRoughness: Map.merge(%{baseColorFactor: [1, 0.6, 0.2, 1], metallicRoughnessTexture: %{index: 0}}, &2)}))
    sun = Tuple.insert_at(@right, 2, light: 2)
    near(middle(picture([{:model, metal.(solid(<<0, 128, 255, 255>>), %{})}, sun])), {190, 150, 89})
    # The factors: 204 / 255 x 0.627451 is the same roughness, and the metal is 102 / 255 x 0.5 = 0.2. The plain surface has F = 0.04, so with NL x light = 1
    # its light is 0.959959 base + 0.342767 x 0.040041 x 1.002805 + (0.962410 base + 0.037590) sky = 1.123722, 0.685069 and 0.243717.
    # 0.8 x plain + 0.2 x metal: 1.002339, 0.609035, 0.215144 -> 255, 204.8, 127.8
    near(middle(picture([{:model, metal.(solid(<<9, 204, 102, 255>>), %{metallicFactor: 0.5, roughnessFactor: 128 / 204})}, sun])), {255, 205, 128})
    close()
  end

  # A turn around the up axis changes NV and leaves N, V and the mirror direction level, so the sky stays {0.15, 0.155, 0.165}.
  defp sheet(base, metal, rough, turn),
    do: middle(picture([{:model, load!(quad([], %{pbrMetallicRoughness: %{baseColorFactor: [base, base, base, 1], metallicFactor: metal, roughnessFactor: rough}})), turn: turn}]))
  test "the clear layer of a black sheet gives light of the sky back" do
    # The sum over all directions with the roughness 0.5 has e = 0.9158 and b = 0 at NV = 1, and 0.8407 and 0.0488 at NV = cos 1.2 = 0.3624. So k = 0.0369 and 0.0816, and k x sky -> 16.8, 17.3, 18.1 and 28.9, 29.5, 30.7.
    near(sheet(0, 0, 0.5, 0), {17, 17, 18})
    near(sheet(0, 0, 0.5, 1.2), {29, 30, 31})
    close()
  end

  test "white metal gives all light of the sky back, smooth and rough" do
    # 0.15, 0.155 and 0.165 -> 108.0, 109.7, 113.0. A byte is 2% of the light here.
    for rough <- [0, 0.5, 1], turn <- [0, 1.2], do: near(sheet(1, 1, rough, turn), {108, 110, 113}, 1)
    close()
  end

  test "shade: red, only on the light of the sky, with its strength" do
    # 1 + 0.5 (100 / 255 - 1) = 0.696078. White with the sky alone: 0.104412, 0.107892, 0.114853 -> 90.9, 92.4, 95.2.
    material = &%{pbrMetallicRoughness: Map.merge(&1, %{metallicFactor: 0}), occlusionTexture: %{index: 0, strength: 0.5}}
    near(middle(picture([{:model, load!(quad([solid(<<100, 9, 9, 255>>)], material.(%{})))}])), {91, 92, 95})
    # The plain color of test/world_test.exs has 0.247256, 0.127262 and 0.391250 from the sun, and 0.696078 of its sky is 0.052895, 0.028041, 0.092185: 0.300151, 0.155302, 0.483436 -> 148.9, 109.8, 184.7.
    near(middle(picture([{:model, load!(quad([solid(<<100, 9, 9, 255>>)], material.(@plain)))}, @right])), {149, 110, 185})
    close()
  end

  test "glow: sRGB, times the factor" do
    # The light of 64 is 0.051269, and half of it 0.025635 -> 44.4.
    model = load!(quad([solid(<<255, 128, 64, 255>>)], %{pbrMetallicRoughness: @black, emissiveFactor: [1, 1, 0.5], emissiveTexture: %{index: 0}}))
    near(middle(picture([{:model, model}])), {255, 128, 44})
    close()
  end

  # The texture says {191, 128, 238} / 255 x 2 - 1 = {0.498, 0.0039, 0.8667}, so its normal is 30 degrees to the right. The other one is 30 degrees up. The roughness is 1 and the metal 0, so
  # c = (0.96 base + 0.04 V (1 + 0.04 (1 / e - 1))) NL + ((1 - k) base + k) sky. V = 1 / (2 (NL + NV)), NV = 0.867, and the sky at N.y = 0 and at 0.498 is {0.15, 0.155, 0.165} and {0.175, 0.187, 0.207}.
  # e = 0.332923, and b = 0.001806 of it comes from (1 - VH)^5, so k = (0.04 (e - b) + b) / (1 - (1 - e) (0.04 + 0.96 / 21)) = 0.015964.
  # The sun from the right on the first one: NL = 0.498 x 0.866 + 0.867 x 0.5 = 0.865. red 0.4260 + 0.0763 = 0.5023 -> 187.9, green 139.2, blue 232.1
  @bright {188, 139, 232}
  # The sun from the left: NL = 0.002, and the sky alone is left: 0.0773 -> 78.6, 57.2, 102.6
  @dark {79, 57, 103}
  # The sun from above on the second one: NL = 0.865 again, with the higher sky: red 0.4260 + 0.0889 = 0.5148 -> 190.0, 141.3, 236.4
  @upper {190, 141, 236}
  @to_right <<191, 128, 238, 255>>
  @up <<128, 191, 238, 255>>
  # The same quad with the tangents of the file and with those that the shader finds.
  defp bent(color, opts \\ [], more \\ %{}, scale \\ 1) do
    for {name, opts} <- [with: Keyword.put_new(opts, :tangent, {1, 0, 0, 1}), without: Keyword.delete(opts, :tangent)],
        do: load!(quad([solid(color)], Map.merge(%{pbrMetallicRoughness: @plain, normalTexture: %{index: 0, scale: scale}}, more), %{}, opts), "material-#{name}.glb")
  end
  defp both(models, thing, sun, opts \\ []) do
    [a, b] = for model <- models, do: middle(picture([{:model, model, thing}, sun], opts))
    near(a, b)
    a
  end

  test "normal: right and up, its scale, and a quad that turns, with tangents of the file and without" do
    {right, up} = {bent(@to_right), bent(@up)}
    assert [%{parts: [%{tangents: t}]}, %{parts: [%{tangents: nil}]}] = right
    assert is_integer(t)
    near(both(right, [], @right), @bright)
    near(both(right, [], @left), @dark)
    near(both(up, [], @above), @upper)
    # Half of it: N = {0.276, 0.002, 0.961}, NL = 0.7197, V = 0.2975: red 0.3548 + 0.0761 = 0.4309 -> 175.4, 129.8, 217.1
    near(both(bent(@to_right, [], %{}, 0.5), [], @right), {175, 130, 217})
    # A quarter around the view: the right of the texture goes up, and its up goes to the left.
    quarter = [turn: {{0, 0, 1}, :math.pi() / 2}]
    near(both(right, quarter, @above), @upper)
    near(both(up, quarter, @left), @bright)
    # The quad turns away from the camera by 30 degrees to the left. Then the normal looks at the camera, and the color is the one of a plain quad: 154, 114, 191.
    near(both(right, [turn: -:math.pi() / 6], @right), {154, 114, 191})
    for angle <- [-1.0, -0.4, 0.7, 1.2], axis <- [{0, 1, 0}, {1, 2, 3}], model <- [right, up], camera <- [@front, %{from: {1, 2, 4}, to: {0, 0, 0}}], do: both(model, [turn: {axis, angle}], @right, camera: camera)
    close()
  end

  test "normal: a mirrored part, a mirrored texture, and the back of a part with two sides" do
    # In a mirror the right of the texture goes to the left, and up stays up.
    near(both(bent(@to_right), [matrix: @mirror], @left), @bright)
    near(both(bent(@to_right), [matrix: @mirror], @right), @dark)
    near(both(bent(@up), [matrix: @mirror], @above), @upper)
    # u goes to the left. The third direction of the file is N x T times w, and with T to the left and w = -1 it goes up.
    turned = [uv0: [{1, 1}, {0, 1}, {0, 0}, {1, 0}], tangent: {-1, 0, 0, -1}]
    near(both(bent(@to_right, turned), [], @left), @bright)
    near(both(bent(@up, turned), [], @above), @upper)
    # From behind, the light on the back is that on the front from the other side of the sheet.
    two = %{doubleSided: true}
    near(both(bent(@to_right, [], two), [], {:sun, {@sin60, 0, 0.5}}, camera: @behind), @bright)
    # The normal of the back is {0, -0.498, -0.867}, so the sky is the lower one, {0.125, 0.123, 0.123}: 0.4260 + 0.0635 = 0.4895 -> 185.7, 137.1, 227.7
    near(both(bent(@up, [], two), [], {:sun, {0, @sin60, 0.5}}, camera: @behind), {186, 137, 228})
    # With the same place for all corners there are no tangents, and the normal stays. {128, 128, 255} is flat.
    flat = middle(picture([{:model, load!(quad([solid(<<128, 128, 255, 255>>)], %{pbrMetallicRoughness: @plain, normalTexture: %{index: 0}}))}, @right]))
    near(flat, {154, 114, 191})
    near(middle(picture([{:model, load!(quad([solid(<<128, 128, 255, 255>>)], %{pbrMetallicRoughness: @plain, normalTexture: %{index: 0}}, %{}, uv0: List.duplicate({0.5, 0.5}, 4)))}, @right])), flat)
    close()
  end

  test "the second set of places, as floats and as whole numbers" do
    # The first set stays in the red pixel, and the second one in the green pixel.
    first = List.duplicate({0.25, 0.25}, 4)
    for second <- [List.duplicate({0.75, 0.25}, 4), {5121, "VEC2", :binary.copy(<<191, 64>>, 4)}, {5123, "VEC2", :binary.copy(<<49151::little-16, 16384::little-16>>, 4)}] do
      assert middle(picture([{:model, load!(glow([four()], near_pixels(), uv0: first, uv1: second))}])) == {255, 0, 0}
      assert middle(picture([{:model, load!(glow([four()], near_pixels(), [uv0: first, uv1: second], %{texCoord: 1}))}])) == {0, 255, 0}
      assert middle(picture([{:model, load!(glow([four()], near_pixels(), [uv0: second, uv1: first]))}])) == {0, 255, 0}
    end
    # Two textures of one material, each with its own set. Black with a red glow, and a white color with the sun.
    material = %{pbrMetallicRoughness: %{metallicFactor: 0, baseColorTexture: %{index: 0, texCoord: 1}}, emissiveFactor: [1, 1, 1], emissiveTexture: %{index: 0}}
    {255, g, b} = middle(picture([{:model, load!(quad([four()], material, near_pixels(), uv0: first, uv1: List.duplicate({0.75, 0.25}, 4)))}, @right]))
    assert g > 180 and b < 40
    close()
  end

  test "the three wraps in each direction, near and soft filters, and mipmaps" do
    # The places go from -1 to 2. The pixels are at -0.77, 0.27 and 1.30 across and down, and the image has two pixels in each direction.
    wide = [{-1, 2}, {2, 2}, {2, -1}, {-1, -1}]
    places = [{50, -0.77}, {61, 0.27}, {72, 1.3}]
    second = fn
      :repeat, u -> u - Float.floor(u) >= 0.5
      :mirror, u -> with(v = u - 2 * Float.floor(u / 2), do: if(v > 1, do: 2 - v, else: v) >= 0.5)
      :clamp, u -> u >= 0.5
    end
    codes = [repeat: 10497, mirror: 33648, clamp: 33071]
    for {x, s} <- codes, {y, t} <- codes do
      picture = picture([{:model, load!(glow([four()], %{samplers: [%{magFilter: 9728, wrapS: s, wrapT: t}], textures: [%{source: 0, sampler: 0}]}, uv0: wide))}])
      for {px, u} <- places, {py, v} <- places do
        color = case {second.(x, u), second.(y, v)} do {false, false} -> {255, 0, 0}; {true, false} -> {0, 255, 0}; {false, true} -> {0, 0, 255}; _ -> {255, 255, 255} end
        assert at(picture, px, 16 + py - 48) == color, "#{x} #{y} at #{u} #{v}"
      end
    end
    # Black beside white: soft in the middle, and near has only the two. The minFilter alone also says it.
    pair = Png.pack(2, <<0, 0, 0, 255, 255, 255, 255, 255>>)
    for {sampler, soft} <- [{%{}, true}, {%{magFilter: 9729}, true}, {%{magFilter: 9728}, false}, {%{minFilter: 9728}, false}, {%{minFilter: 9987}, true}] do
      model = load!(glow([pair], %{samplers: [Map.merge(%{wrapS: 33071}, sampler)], textures: [%{source: 0, sampler: 0}]}))
      {v, _, _} = at(picture([{:model, model}], samples: 1), 63, 32)
      # The place is 31 / 64, so the soft one is 0.46875 of white -> 183.
      if soft, do: assert_in_delta(v, 183, 3), else: assert(v == 0)
    end
    # 128 x 128 pixels, each second one white, on 32: with mipmaps all are the half of the light, 188. Without, a pixel comes from four of them at most.
    fine = Png.pack(128, for(y <- 0..127, x <- 0..127, into: <<>>, do: if(rem(x + y, 2) == 0, do: <<0, 0, 0, 255>>, else: <<255, 255, 255, 255>>)))
    for {min, levels} <- [{9987, 8}, {9984, 8}, {9729, 1}, {9728, 1}] do
      model = load!(glow([fine], %{samplers: [%{minFilter: min}], textures: [%{source: 0, sampler: 0}]}))
      assert [{_, %{levels: ^levels}}] = :ets.lookup(Vole, {:card, hd(model.images).id})
      if levels == 8, do: near(middle(picture([{:model, model}])), {188, 188, 188})
    end
    close()
  end

  test "a sampler with anisotropy, on a card with it and without it" do
    # At a flat angle, stripes that go away from the viewer stay sharp only with it.
    stripes = Png.pack(64, for(_ <- 0..63, x <- 0..63, into: <<>>, do: if(rem(div(x, 8), 2) == 0, do: <<0, 0, 0, 255>>, else: <<255, 255, 255, 255>>)))
    contrast = fn ->
      model = load!(glow([stripes]))
      picture = picture([{:model, model, turn: {{1, 0, 0}, -1.45}}])
      row = for x <- 50..77, do: picture |> at(x, 32) |> elem(0)
      Enum.max(row) - Enum.min(row)
    end
    sharp = contrast.()
    close()
    open(without: [:anisotropy])
    assert :sys.get_state(Vole).screen.anisotropy == false
    dull = contrast.()
    assert sharp > dull + 40, "#{sharp} and #{dull}"
    close()
  end

  test "an image is on the card one time for each way, and free/1 leaves nothing" do
    :ok = Vole.show([])
    before = all()
    {n, images} = {elem(before, 1), elem(before, 0).images}
    file = solid(<<1, 2, 3, 255>>)
    color = fn i, more -> Map.merge(%{pbrMetallicRoughness: %{baseColorTexture: %{index: i}}}, more) end
    parts = for m <- 0..2, do: %{attributes: %{POSITION: 0, NORMAL: 1, TEXCOORD_0: 2}, indices: 5, material: m}
    # Three materials and four textures with the image 0, also with another sampler. The third one reads it as plain numbers too. Nothing uses the image 1, and it is broken.
    more = %{materials: [color.(0, %{}), color.(1, %{emissiveTexture: %{index: 2}}), color.(0, %{occlusionTexture: %{index: 0}})], meshes: [%{primitives: parts}], samplers: [%{wrapS: 33071}], textures: [%{source: 0}, %{source: 0, sampler: 0}, %{source: 0}, %{source: 1}]}
    path = Gltf.write(quad([file, "broken"], %{}, more), "material-shared.glb")
    model = Model.load!(path)
    assert [%{format: :rgba8}, %{format: :srgba8} = light] = Enum.sort_by(model.images, & &1.format)
    [a, b, c] = for part <- model.parts, do: part.material.textures
    assert {a.color.image, b.color.image, b.emissive.image, c.color.image} == {light, light, light, light}
    assert a.color.sampler != b.color.sampler and a.color.sampler == c.color.sampler
    assert {%{images: now}, sources} = all()
    assert {now, sources} == {images + 2, n + 3}
    assert Model.free(model) == :ok
    until(fn -> all() == before end)
    assert_raise ArgumentError, fn -> Model.free(model) end
    assert_raise ArgumentError, ~r/a model is one of/, fn -> Model.free(model.buffer) end
    # The images go with the owner of the model.
    {owner, ref} = spawn_monitor(fn -> receive do :end -> :ok end end)
    {:ok, model} = Model.load(path, owner: owner)
    assert Card.read(hd(model.images)) != nil
    send(owner, :end)
    assert_receive {:DOWN, ^ref, _, _, _}
    until(fn -> all() == before end)
    close()
  end

  test "a broken image, one that is too large, and wrong textures give an error, and nothing stays on the card" do
    :ok = Vole.show([])
    before = all()
    good = solid(<<1, 2, 3, 255>>)
    material = %{pbrMetallicRoughness: %{baseColorTexture: %{index: 0}, metallicRoughnessTexture: %{index: 1}}, normalTexture: %{index: 2}}
    refused = fn model, why, opts ->
      assert {:error, text} = model |> Gltf.write("material-wrong.glb") |> Model.load(opts)
      assert text =~ why, "#{text} has no #{why}"
      until(fn -> all() == before end)
    end
    # The first two are on the card when the third one fails.
    for bad <- [binary_part(good, 0, byte_size(good) - 20), binary_part(good, 0, 30), binary_part(@jpg, 0, 700), binary_part(@jpg, 0, 30), File.read!(Path.expand("images/cmyk.jpg", __DIR__))], do: refused.(quad([good, good, bad], material), "images[2]", [])
    for bad <- ["text", "GIF89a", <<137>>], do: refused.(quad([good, good, bad], material), "something else than a PNG, JPEG, WebP or KTX2 file in images[2]", [])
    # The head says 10,000 x 5,000. Vole stops before it unpacks one pixel, which would say that the file is broken.
    <<head::binary-size(16), _::64, rest::binary>> = good
    refused.(quad([good, good, <<head::binary, 10_000::32, 5_000::32, rest::binary>>], material), "max_bytes", max_bytes: 200_000_000)
    [a, b] = :binary.split(@jpg, <<0xFF, 0xC0, 0, 17, 8, 48::16, 64::16>>)
    refused.(quad([good, good, a <> <<0xFF, 0xC0, 0, 17, 8, 5_000::16, 10_000::16>> <> b], material), "max_bytes", max_bytes: 200_000_000)
    # 100 x 100 pixels are 40,000 bytes, and their smaller copies 13,333.
    path = Gltf.write(quad([Png.pack(100, :binary.copy(<<0>>, 40_000))], %{normalTexture: %{index: 0}}), "material-size.glb")
    least = Enum.find(53_333..80_000//100, &match?({:ok, _}, Vole.Gltf.read(path, &1)))
    assert {:error, _} = Vole.Gltf.read(path, least - 100)
    assert {:ok, _} = Vole.Gltf.read(path, least - 40_000, images: false)
    # The card takes no image of this size.
    long = Png.pack(40_000, :binary.copy(<<0>>, 160_000))
    refused.(quad([good, good, long], material), "images[2]", [])
    # Wrong JSON.
    one = %{normalTexture: %{index: 0}}
    for {material, more, why} <- [
      {%{normalTexture: 3}, %{}, "a texture of materials[0]"}, {%{normalTexture: %{}}, %{}, "no textures[nil]"}, {%{normalTexture: %{index: 1}}, %{}, "no textures[1]"}, {%{normalTexture: %{index: 0, texCoord: 2}}, %{}, "texCoord of 2"},
      {%{normalTexture: %{index: 0, scale: "1"}}, %{}, "scale"}, {%{occlusionTexture: %{index: 0, strength: []}}, %{}, "strength"}, {one, %{textures: [%{source: 1}]}, "no images[1]"}, {one, %{textures: [%{source: 0, sampler: 0}]}, "no samplers[0]"},
      {one, %{samplers: [%{wrapS: 1}], textures: [%{source: 0, sampler: 0}]}, "wrapS of 1"}, {one, %{samplers: [%{minFilter: "a"}], textures: [%{source: 0, sampler: 0}]}, "minFilter"}, {one, %{samplers: [%{magFilter: 9987}], textures: [%{source: 0, sampler: 0}]}, "magFilter"},
      {one, %{images: [%{}]}, "no bytes for images[0]"}, {one, %{images: [%{bufferView: 99}]}, "no bufferViews[99]"}, {one, %{images: [%{uri: 3}]}, "no bytes for images[0]"}, {one, %{images: [%{uri: "data:image/png;base64,?"}]}, "wrong data: address in images[0]"},
      {one, %{images: [%{uri: "../x.png"}]}, "only files below"}, {one, %{images: [%{uri: "http://127.0.0.1/x.png"}]}, "only files below"}, {one, %{images: [%{uri: "no.png"}]}, "no such file"}
    ], do: refused.(quad([good], material, more), why, [])
    for bad <- [<<0, 0, 0xC0, 0x7F>>, <<0, 0, 0x80, 0x7F>>, <<2.0e12::float-little-32>>], do: refused.(quad([good], one, %{}, uv0: {5126, "VEC2", bad <> <<0::224>>}), "a place in a texture that is no number", [])
    # A texture whose image comes from an extension is left out, and a part with no places in the texture reads its first pixel.
    assert %{images: [], parts: [%{material: %{textures: t}}]} = model = load!(quad([good], one, %{textures: [%{extensions: %{}}]}))
    assert t == %{}
    Model.free(model)
    model = load!(glow([solid(<<0, 255, 0, 255>>)], %{meshes: [%{primitives: [%{attributes: %{POSITION: 0}, indices: 5, material: 0}]}]}))
    assert middle(picture([{:model, model}])) == {0, 255, 0}
    close()
  end

  test "images in the file, in a data: address and beside the file come back after a lost card" do
    {red, green} = {solid(<<255, 0, 0, 255>>), solid(<<0, 255, 0, 255>>)}
    File.mkdir_p!(TestSetup.out("material files"))
    File.write!(TestSetup.out("material files/a.jpg"), @jpg)
    images = [%{bufferView: 6}, %{uri: "data:image/png;base64," <> Base.encode64(green)}, %{uri: "material%20files/a.jpg"}]
    material = %{pbrMetallicRoughness: %{baseColorTexture: %{index: 0}, metallicRoughnessTexture: %{index: 1}}, normalTexture: %{index: 2}, emissiveFactor: [0, 0, 1], emissiveTexture: %{index: 2}}
    json = quad([red], material, %{images: images, textures: for(i <- 0..2, do: %{source: i})})
    for {name, uri} <- [{"material.glb", nil}, {"material.gltf", nil}, {"material.gltf", :data}] do
      model = json |> Gltf.write(name, uri) |> Model.load!()
      # The JPEG file is a color and a normal texture.
      assert length(model.images) == 4
      # A small copy of each image too: the camera is far away for some of the pixels.
      before = {picture([{:model, model, turn: 0.5}, @right], camera: %{from: {0, 0, 9}, to: {0, 0, 0}}), Enum.map(model.images, &Card.read/1), Card.read(model.buffer)}
      lose()
      assert {Vole.read(), Enum.map(model.images, &Card.read/1), Card.read(model.buffer)} == before
      assert World.show([{:model, model, turn: 0.4}, @right], camera: %{from: {0, 0, 9}, to: {0, 0, 0}}) == :ok
      :ok = Vole.scene(nil)
      Process.delete({World, :main})
      :ok = Model.free(model)
    end
    close()
  end

  # ---- Clear and cut-out parts

  @blue "0000c8"
  @all ~w(KHR_materials_unlit KHR_materials_emissive_strength KHR_texture_transform KHR_mesh_quantization KHR_texture_basisu EXT_texture_webp)
  defp scene, do: :sys.get_state(Vole).windows.main.scene
  # A black quad that glows, and `alpha` in the color of its corners, as one number for all.
  defp clear(glow, color, alpha, more) do
    {json, bytes} = quad([solid(<<255, 255, 255, 128>>)], Map.merge(%{pbrMetallicRoughness: Map.merge(@black, color), emissiveFactor: glow}, more))
    colors = for _ <- 1..4, v <- [1.0, 1.0, 1.0, alpha], into: <<>>, do: <<v::float-little-32>>
    [part] = hd(json.meshes).primitives
    json = %{json | meshes: [%{primitives: [%{part | attributes: Map.put(part.attributes, :COLOR_0, length(json.accessors))}]}]}
    load!({%{json | accessors: json.accessors ++ [%{bufferView: length(json.bufferViews), componentType: 5126, type: "VEC4", count: 4}],
      bufferViews: json.bufferViews ++ [%{buffer: 0, byteOffset: byte_size(bytes), byteLength: 64}], buffers: [%{byteLength: byte_size(bytes) + 64}]}, bytes <> colors})
  end

  test "alpha: opaque, cut out and mixed, from the material times the texture times the corners" do
    # 0.8 x 128 / 255 x 0.5 = 0.2008. Red over the blue 200: 0.2008 x 255 = 51.2 and 0.7992 x 200 = 159.8.
    all = %{baseColorFactor: [0, 0, 0, 0.8], baseColorTexture: %{index: 0}}
    look = fn color, alpha, more -> middle(picture([{:model, clear([1, 0, 0], color, alpha, more)}], back: @blue)) end
    assert look.(all, 0.5, %{}) == {255, 0, 0}
    assert look.(all, 0.5, %{alphaMode: "OPAQUE", alphaCutoff: 0.9}) == {255, 0, 0}
    for {cutoff, color} <- [{%{}, {0, 0, 200}}, {%{alphaCutoff: 0.21}, {0, 0, 200}}, {%{alphaCutoff: 0.19}, {255, 0, 0}}, {%{alphaCutoff: 0}, {255, 0, 0}}, {%{alphaCutoff: 7}, {0, 0, 200}}], two <- [false, true],
        do: assert(look.(all, 0.5, Map.merge(cutoff, %{alphaMode: "MASK", doubleSided: two})) == color)
    near(look.(all, 0.5, %{alphaMode: "BLEND"}), {51, 0, 160})
    # Each one alone: the material with 0.8 is 204 and 40, the texture 128 and 99.6, and the corners with 0.25 are 63.75 and 150.
    near(look.(%{baseColorFactor: [0, 0, 0, 0.8]}, 1.0, %{alphaMode: "BLEND"}), {204, 0, 40})
    near(look.(%{baseColorTexture: %{index: 0}}, 1.0, %{alphaMode: "BLEND"}), {128, 0, 100})
    near(look.(%{}, 0.25, %{alphaMode: "BLEND"}), {64, 0, 150})
    # The default of the cutoff is 0.5: the texture with 0.50196 stays, and with the corners at 0.99 it goes.
    assert look.(%{baseColorTexture: %{index: 0}}, 1.0, %{alphaMode: "MASK"}) == {255, 0, 0}
    assert look.(%{baseColorTexture: %{index: 0}}, 0.99, %{alphaMode: "MASK"}) == {0, 0, 200}
    # The hole of a cut-out part has no depth: a green quad behind it is there.
    behind = {:model, load!(quad([], %{pbrMetallicRoughness: @black, emissiveFactor: [0, 1, 0]})), at: {0, 0, -1}}
    assert middle(picture([{:model, clear([1, 0, 0], all, 0.5, %{alphaMode: "MASK"})}, behind])) == {0, 255, 0}
    close()
  end

  test "clear parts: from far to near from each side, and only another order makes a new scene" do
    half = &clear(&1, %{}, 0.5, %{alphaMode: "BLEND", doubleSided: true})
    {red, green} = {half.([1, 0, 0]), half.([0, 1, 0])}
    # Over the blue 200, the far green one first: {0, 127.5, 100}, and then the red one: {127.5, 63.75, 50}. From behind, the red one is far.
    {front, behind} = {{128, 64, 50}, {64, 128, 50}}
    things = [{:model, red, at: {0, 0, 1}}, {:model, green, at: {0, 0, -1}}]
    for things <- [things, Enum.reverse(things)] do
      near(middle(picture(things, back: @blue)), front)
      near(middle(picture(things, back: @blue, camera: @behind)), behind)
      near(middle(picture(things, back: @blue, camera: %{from: {0, 0, 5}, to: {0, 0, 0}})), front)
    end
    # Around them in 36 steps, and the order is another one after 90 and after 270 degrees. The camera with perspective goes the same way.
    for lens <- [%{flat: 4}, %{angle: 0.8}] do
      look = fn degrees -> with(a <- degrees * :math.pi() / 180, do: picture(things, back: @blue, camera: Map.merge(%{from: {5 * :math.sin(a), 1, 5 * :math.cos(a)}, to: {0, 0, 0}}, lens))) end
      look.(5)
      {scenes, _} = Enum.map_reduce(1..36, scene(), fn i, last -> look.(5 + 10 * i); {if(scene() !== last, do: 5 + 10 * i), scene()} end)
      assert Enum.reject(scenes, &is_nil/1) == [95, 275]
    end
    # The things move past each other, and that is another order too.
    picture(things, back: @blue)
    last = scene()
    near(middle(picture([{:model, red, at: {0, 0, -0.5}}, {:model, green, at: {0, 0, -1}}], back: @blue)), front)
    assert scene() === last
    near(middle(picture([{:model, red, at: {0, 0, -2}}, {:model, green, at: {0, 0, -1}}], back: @blue)), behind)
    assert scene() !== last
    # At the same place both show, in the order of the list, because a clear part writes no depth.
    near(middle(picture([{:model, red}, {:model, green}], back: @blue)), behind)
    # A solid white quad hides what is behind it, also when it comes last in the list: {127.5 + 127.5, 127.5, 127.5} with the red one alone.
    white = load!(quad([], %{pbrMetallicRoughness: @black, emissiveFactor: [1, 1, 1]}))
    near(middle(picture(things ++ [{:model, white}])), {255, 128, 128})
    # With `passes/2` the order is in the passes.
    {passes, live} = World.passes(things, camera: @behind, back: @blue, tone: :none)
    :ok = Vole.scene(passes, live: live)
    near(middle(Vole.read()), behind)
    close()
  end

  test "a clear part with two sides shows its back sides first, also in a mirror" do
    # A box with a red front side and a green back side, 0.5 of each. The triangles of the front come first in the file.
    {json, bytes} = Gltf.box()
    colors = for color <- [[0, 0, 0], [0, 0, 0], [0, 0, 0], [0, 0, 0], [255, 0, 0], [0, 255, 0]], _ <- 1..4, into: <<>>, do: :binary.list_to_bin(color ++ [128])
    box = fn two ->
      load!({Map.merge(json, %{extensionsUsed: @all, materials: [%{alphaMode: "BLEND", doubleSided: two, extensions: %{KHR_materials_unlit: %{}}}], accessors: json.accessors ++ [%{bufferView: 3, componentType: 5121, normalized: true, type: "VEC4", count: 24}],
        bufferViews: json.bufferViews ++ [%{buffer: 0, byteOffset: byte_size(bytes), byteLength: 96}], buffers: [%{byteLength: byte_size(bytes) + 96}],
        meshes: [%{primitives: [%{attributes: %{POSITION: 0, NORMAL: 1, COLOR_0: 3}, indices: 2, material: 0}]}]}), bytes <> colors})
    end
    {one, two} = {box.(false), box.(true)}
    near(middle(picture([{:model, two}], back: @blue)), {128, 64, 50})
    last = scene()
    near(middle(picture([{:model, two}], back: @blue, camera: @behind)), {64, 128, 50})
    assert scene() === last
    # `scale: -1` puts the green side to the front.
    near(middle(picture([{:model, two, scale: -1}], back: @blue)), {64, 128, 50})
    # With one side only the near one is there: {127.5, 0, 100}.
    near(middle(picture([{:model, one}], back: @blue)), {128, 0, 100})
    near(middle(picture([{:model, one, scale: -1}], back: @blue)), {0, 128, 100})
    close()
  end

  # ---- The extensions

  test "unlit: the color of the file with no light and no tone, and no other texture is read" do
    # 0.5, 0.25 and 0.8 of light are 187.5, 137.0 and 231.1.
    material = %{pbrMetallicRoughness: Map.merge(@plain, %{baseColorTexture: %{index: 0}, metallicRoughnessTexture: %{index: 1}}), normalTexture: %{index: 1}, emissiveFactor: [1, 1, 1], extensions: %{KHR_materials_unlit: %{}}}
    for key <- [:extensionsUsed, :extensionsRequired] do
      model = load!(quad([solid(<<255, 255, 255, 255>>), "broken"], material, %{key => ["KHR_materials_unlit"]}))
      assert length(model.images) == 1
      for sun <- [[], [@right]], tone <- [:neutral, :none], do: near(middle(picture([{:model, model} | sun], tone: tone)), {188, 137, 231}, 1)
    end
    # A file that does not name the extension has a glow over 1.
    assert middle(picture([{:model, load!(quad([solid(<<255, 255, 255, 255>>)], Map.delete(%{material | pbrMetallicRoughness: @plain}, :normalTexture)))}])) == {255, 255, 255}
    close()
  end

  test "a strong glow" do
    # 3 x {0.1, 0.05, 0} = {0.3, 0.15, 0} -> 148.9, 108.0, 0
    strong = &load!(quad([], %{pbrMetallicRoughness: @black, emissiveFactor: [0.1, 0.05, 0], extensions: %{KHR_materials_emissive_strength: &1}}, %{extensionsUsed: @all}))
    near(middle(picture([{:model, strong.(%{emissiveStrength: 3})}])), {149, 108, 0})
    # Without a number it is 1: 0.1 and 0.05 -> 89.0, 63.4
    near(middle(picture([{:model, strong.(%{})}])), {89, 63, 0})
    # Over 1 it is cut: 20 x 0.05 = 1.
    assert middle(picture([{:model, strong.(%{emissiveStrength: 20})}])) == {255, 255, 0}
    assert [%{material: %{emissive: {2.0, 1.0, +0.0}}}] = strong.(%{emissiveStrength: 20}).parts
    close()
  end

  test "a transform of a texture: offset, scale, turn and its own set, for each texture of a material" do
    transform = &%{extensions: %{KHR_texture_transform: &1}}
    {red, green, blue, white} = {{255, 0, 0}, {0, 255, 0}, {0, 0, 255}, {255, 255, 255}}
    # All corners have one place, so all pixels have the color there. The pixels of the image are red, green / blue, white, and it repeats.
    look = fn {_, _} = uv, more -> middle(picture([{:model, load!(glow([four()], Map.put(near_pixels(), :extensionsUsed, @all), [uv0: List.duplicate(uv, 4), uv1: List.duplicate({0.25, 0.75}, 4)], transform.(more)))}])) end
    for {uv, more, color} <- [
      {{0.25, 0.25}, %{}, red}, {{0.25, 0.25}, %{offset: [0.5, 0]}, green}, {{0.25, 0.25}, %{offset: [0, 0.5]}, blue}, {{0.25, 0.25}, %{scale: [3, 1]}, green}, {{0.25, 0.25}, %{scale: [1, 3]}, blue},
      # A quarter counterclockwise: {u, v} goes to {v, -u}, so {0.75, -0.25} here. The other way around it is red.
      {{0.25, 0.75}, %{rotation: :math.pi() / 2}, white},
      # First the scale, {0.75, 0.25}, then the turn, {0.25, -0.75}, then the offset, {0.75, -0.75}. With the turn first it is {0.25, -0.25}, and blue.
      {{0.25, 0.25}, %{scale: [3, 1], rotation: :math.pi() / 2, offset: [0.5, 0]}, green},
      # The second set has {0.25, 0.75}.
      {{0.25, 0.25}, %{texCoord: 1}, blue}, {{0.25, 0.25}, %{texCoord: 1, offset: [0.5, 0]}, white}
    ], do: assert(look.(uv, more) == color, inspect({uv, more}))
    # Each texture has its own transform. The left half of the image is wrong and the right half is right, and the offset leads to it.
    for {place, wrong, right} <- [{[:pbrMetallicRoughness, :baseColorTexture], <<9, 9, 9, 255>>, <<200, 100, 50, 255>>}, {[:pbrMetallicRoughness, :metallicRoughnessTexture], <<0, 255, 0, 255>>, <<0, 128, 255, 255>>},
      {[:normalTexture], <<128, 128, 255, 255>>, @to_right}, {[:occlusionTexture], <<255, 0, 0, 255>>, <<50, 0, 0, 255>>}, {[:emissiveTexture], <<0, 0, 0, 255>>, <<255, 128, 64, 255>>}] do
      material = fn more -> put_in(%{pbrMetallicRoughness: %{baseColorFactor: [0.5, 0.25, 0.8, 1]}, emissiveFactor: [0.2, 0.2, 0.2]}, place, Map.merge(%{index: 0}, more)) end
      [a, b, c] = for {image, more} <- [{Png.pack(2, wrong <> right), %{offset: [0.5, 0]}}, {solid(right), %{}}, {solid(wrong), %{}}],
        do: middle(picture([{:model, load!(quad([image], material.(transform.(more)), Map.put(near_pixels(), :extensionsUsed, @all), uv0: List.duplicate({0.25, 0.25}, 4), tangent: {1, 0, 0, 1}))}, @right]))
      assert a == b and a != c, inspect(place)
    end
    # The up of the image goes to the right after a quarter: v grows downward, and u' = v. So without tangents in the file its up looks to the right.
    model = load!(quad([solid(@up)], %{pbrMetallicRoughness: @plain, normalTexture: Map.merge(%{index: 0}, transform.(%{rotation: :math.pi() / 2}))}, %{extensionsUsed: @all}))
    near(middle(picture([{:model, model}, @right])), @bright)
    # A file that does not name the extension.
    assert middle(picture([{:model, load!(glow([four()], near_pixels(), [uv0: List.duplicate({0.25, 0.25}, 4)], transform.(%{offset: [0.5, 0]})))}])) == red
    # A lost card brings the numbers back.
    close()
    open([])
    before = look.({0.25, 0.25}, %{offset: [0.5, 0]})
    lose()
    assert middle(Vole.read()) == before
    close()
  end

  test "small numbers for places, normals, tangents and places in a texture draw the same picture" do
    {json, _} = quad([@jpg, solid(@to_right)], %{pbrMetallicRoughness: Map.merge(@plain, %{baseColorTexture: %{index: 0}}), normalTexture: %{index: 1}}, %{extensionsRequired: ["KHR_mesh_quantization"]})
    small = fn {type, bits, one}, n ->
      list = fn all -> for(v <- all, into: <<>>, do: <<v::little-signed-size(bits)>>) end
      lists = [{type, "VEC3", list.([-n, -n, 0, n, -n, 0, n, n, 0, -n, n, 0]), %{normalized: n == one}}, {type, "VEC3", list.(List.duplicate([0, 0, one], 4) |> List.flatten()), %{normalized: true}}, {type, "VEC2", list.([0, n, n, n, n, 0, 0, 0]), %{normalized: n == one}},
        {type, "VEC2", <<0::size(bits)-unit(8)>>}, {type, "VEC4", list.(List.duplicate([one, 0, 0, one], 4) |> List.flatten()), %{normalized: true}}, Gltf.indices([0, 1, 2, 0, 2, 3]), {5121, "SCALAR", @jpg}, {5121, "SCALAR", solid(@to_right)}]
      json = Map.drop(json, [:accessors, :bufferViews, :buffers])
      load!(Gltf.new(lists, put_in(json, [:meshes], [%{primitives: [%{attributes: %{POSITION: 0, NORMAL: 1, TEXCOORD_0: 2, TANGENT: 4}, indices: 5, material: 0}]}])))
    end
    floats = load!(quad([@jpg, solid(@to_right)], %{pbrMetallicRoughness: Map.merge(@plain, %{baseColorTexture: %{index: 0}}), normalTexture: %{index: 1}}, %{}, tangent: {1, 0, 0, 1}))
    right = picture([{:model, floats}, @right])
    for kind <- [{5120, 8, 127}, {5122, 16, 32767}], n <- [1, elem(kind, 2)], do: assert(picture([{:model, small.(kind, n)}, @right]) == right)
    close()
  end

  test "a KTX2 image packed with Zstandard, and a PNG for Erlang/OTP 27" do
    # One block of UASTC in a frame of Zstandard that only copies it.
    block = binary_part(File.read!(Path.expand("images/uastc.bin", __DIR__)), 1, 16)
    data = <<0xFD2FB528::little-32, 0x20, 16, 129, 0, 0, block::binary>>
    about = <<44::little-32, 0::32, 2::little-16, 40::little-16, 166, 1, 2, 0, 3, 3, 0, 0, 16, 0::56, 0::16, 127, 3, 0::32, 0::32, 0xFFFFFFFF::32>>
    numbers = for n <- [0, 1, 4, 4, 0, 0, 1, 1, 2, 104, 44, 0, 0], into: <<>>, do: <<n::little-32>>
    ktx2 = <<0xAB, "KTX 20", 0xBB, "\r\n", 0x1A, "\n", numbers::binary, 0::128, 148::little-64, byte_size(data)::little-64, 16::little-64, about::binary, data::binary>>
    both = glow([solid(<<0, 255, 0, 255>>), ktx2], %{textures: [%{source: 0, extensions: %{KHR_texture_basisu: %{source: 1}}}], extensionsUsed: @all})
    assert [%{format: format}] = load!(both).images
    assert format == if(Code.ensure_loaded?(:zstd), do: :bc7_srgb, else: :srgba8)
  end

  test "WebP images" do
    images = Path.expand("images", __DIR__)
    webp = &File.read!("#{images}/#{&1}.webp")
    source = &%{textures: [Map.merge(%{extensions: %{EXT_texture_webp: %{source: &1}}}, &2)], extensionsUsed: @all}
    for name <- ["lossless-alpha", "lossy-alpha", "lossy"], b = webp.(name) do
      pixels = :zlib.gunzip(File.read!("#{images}/#{name}.rgba.gz"))
      assert {61, 45, ^pixels} = Card.read(hd(load!(glow([b], source.(0, %{}))).images))
    end
    # A program that does not know the extension takes the other source, and Vole takes this one. Without the name of the extension it is left out.
    green = solid(<<0, 255, 0, 255>>)
    assert [image] = load!(glow([green, webp.("lossy")], source.(1, %{source: 0}))).images
    assert {61, 45, _} = Card.read(image)
    assert middle(picture([{:model, load!(glow([green, webp.("lossy")], %{source.(1, %{source: 0}) | extensionsUsed: []}))}])) == {0, 255, 0}
    # The size is in the head of the file, and the bytes of the pixels count before one is unpacked. An animation has two heads.
    for name <- ["lossless-alpha", "lossy-alpha", "lossy"], b = webp.(name) do
      path = Gltf.write(glow([b], source.(0, %{})), "material-size.glb")
      least = Enum.find(1..80_000//50, &match?({:ok, _}, Vole.Gltf.read(path, &1)))
      assert least > div(16 * 61 * 45, 3) + byte_size(b)
      assert {:error, text} = b |> binary_part(0, 60) |> List.wrap() |> glow(source.(0, %{})) |> Gltf.write("material-wrong.glb") |> Model.load()
      assert text =~ "images[0]"
    end
    {w, h, _} = Vole.Webp.read("#{images}/moves.webp")
    assert Vole.Webp.size(webp.("moves")) == {w, h}
    for bad <- ["", "RIFF", binary_part(webp.("lossy"), 0, 20)], do: assert(Vole.Webp.size(bad) == nil)
    close()
  end

  test "wrong numbers of the extensions give an error" do
    good = solid(<<1, 2, 3, 255>>)
    refused = fn material, more, why ->
      assert {:error, text} = quad([good], material, Map.merge(%{extensionsUsed: @all}, more)) |> Gltf.write("material-wrong.glb") |> Model.load()
      assert text =~ why, "#{text} has no #{why}"
    end
    extended = &%{emissiveTexture: %{index: 0, extensions: &1}}
    for {material, why} <- [
      {%{alphaMode: "blend"}, "alphaMode"}, {%{alphaMode: 1}, "alphaMode"}, {%{alphaCutoff: "1"}, "alphaCutoff"}, {%{extensions: 3}, "extensions"}, {%{extensions: %{KHR_materials_unlit: 1}}, "KHR_materials_unlit"},
      {%{extensions: %{KHR_materials_emissive_strength: []}}, "KHR_materials_emissive_strength"}, {%{extensions: %{KHR_materials_emissive_strength: %{emissiveStrength: "9"}}}, "emissiveStrength"}, {%{extensions: %{KHR_materials_emissive_strength: %{emissiveStrength: 1.0e13}}}, "emissiveStrength"},
      {%{extensions: %{KHR_materials_unlit: %{}}, normalTexture: 3}, "a texture of materials[0]"},
      {extended.([]), "extensions"}, {extended.(%{KHR_texture_transform: 1}), "KHR_texture_transform"}, {extended.(%{KHR_texture_transform: %{offset: 1}}), "offset"}, {extended.(%{KHR_texture_transform: %{offset: [1, "2"]}}), "offset"},
      {extended.(%{KHR_texture_transform: %{scale: [1]}}), "scale"}, {extended.(%{KHR_texture_transform: %{rotation: [1]}}), "rotation"}, {extended.(%{KHR_texture_transform: %{rotation: 1.0e300}}), "rotation"}, {extended.(%{KHR_texture_transform: %{texCoord: 2}}), "texCoord of 2"}
    ], do: refused.(material, %{}, why)
    one = %{emissiveTexture: %{index: 0}}
    for {texture, why} <- [{%{extensions: 1}, "extensions"}, {%{extensions: %{EXT_texture_webp: 1}}, "EXT_texture_webp"}, {%{extensions: %{EXT_texture_webp: %{source: 1}}}, "no images[1]"}, {%{extensions: %{EXT_texture_webp: %{source: "0"}}}, "no images"}],
        do: refused.(one, %{textures: [texture]}, why)
    close()
  end

  test "500 files with random wrong bytes in the images and their JSON give a model or an error, and Vole lives" do
    :rand.seed(:exsss, {27, 18, 28})
    [a, b, c] = for n <- 1..3, do: Png.pack(16, for(i <- 0..255, into: <<>>, do: <<rem(i * n, 256), i, 255 - i, 255>>))
    move = %{KHR_texture_transform: %{offset: [0.5, 0.25], rotation: 1.5, scale: [2, 3], texCoord: 1}}
    material = %{pbrMetallicRoughness: %{baseColorTexture: %{index: 0, extensions: move}, metallicRoughnessTexture: %{index: 1}}, normalTexture: %{index: 2, scale: 0.5, extensions: move}, occlusionTexture: %{index: 3, strength: 0.5}, emissiveTexture: %{index: 4, texCoord: 1}, emissiveFactor: [1, 1, 1],
      alphaMode: "BLEND", alphaCutoff: 0.25, doubleSided: true, extensions: %{KHR_materials_emissive_strength: %{emissiveStrength: 2.5}}}
    webp = File.read!(Path.expand("images/lossy-alpha.webp", __DIR__))
    # The second set of places has small numbers.
    small = for {u, v} <- @whole, into: <<>>, do: <<u * 127, v * 127>>
    # A second part with no light.
    unlit = %{pbrMetallicRoughness: %{baseColorTexture: %{index: 1}}, alphaMode: "MASK", alphaCutoff: 0.5, extensions: %{KHR_materials_unlit: %{}}}
    parts = for m <- 0..1, do: %{attributes: %{POSITION: 0, NORMAL: 1, TEXCOORD_0: 2, TEXCOORD_1: 3, TANGENT: 4}, indices: 5, material: m}
    {json, bytes} = quad([a, b, c, @jpg, webp], material, %{extensionsUsed: @all, materials: [material, unlit], meshes: [%{primitives: parts}], samplers: [%{magFilter: 9729, minFilter: 9987, wrapS: 10497, wrapT: 33071}],
      textures: [%{source: 0, sampler: 0}, %{source: 1}, %{source: 2, sampler: 0}, %{source: 3}, %{source: 3, extensions: %{EXT_texture_webp: %{source: 4}}}]}, tangent: {1, 0, 0, 1}, uv1: {5120, "VEC2", small})
    # The images stand behind all the numbers of the corners.
    from = Enum.at(json.bufferViews, 6).byteOffset
    <<numbers::binary-size(^from), images::binary>> = bytes
    # The JSON of the images: other digits in it leave it good JSON.
    {mine, rest} = Map.split(json, [:images, :textures, :samplers, :materials, :bufferViews])
    <<"{", mine::binary>> = Gltf.json(mine)
    <<"{", rest::binary>> = Gltf.json(rest)
    digits = for {at, _} <- List.flatten(Regex.scan(~r/\d/, mine, return: :index)), do: at
    path = TestSetup.out("material-random.glb")
    :ok = Vole.show([])
    before = all()
    answers = for i <- 1..500 do
      {mine, images} = case rem(i, 4) do
        0 -> {TestSetup.changed(mine), images}
        1 -> {Enum.reduce(1..:rand.uniform(3), mine, fn _, text -> with(at <- Enum.random(digits), <<a::binary-size(^at), _, b::binary>> = text, do: <<a::binary, Enum.random(~c"0123456789")::8, b::binary>>) end), images}
        _ -> {mine, TestSetup.changed(images)}
      end
      text = "{" <> binary_part(mine, 0, byte_size(mine) - 1) <> "," <> rest
      all = numbers <> images
      File.write!(path, <<"glTF", 2::little-32, 28 + byte_size(text) + byte_size(all)::little-32, byte_size(text)::little-32, "JSON", text::binary, byte_size(all)::little-32, "BIN", 0, all::binary>>)
      case Model.load(path) do
        {:ok, %Model{} = model} ->
          if rem(i, 10) == 0, do: (picture([{:model, model}, Tuple.insert_at(@right, 2, shadow: false)]); Vole.show([]))
          Vole.scene(nil)
          Process.delete({World, :main})
          :ok = Model.free(model)
          {rem(i, 4), :ok}
        {:error, text} when is_binary(text) -> refute text =~ "stopped the reader"; {rem(i, 4), :error}
      end
    end
    counts = Enum.frequencies(answers)
    IO.puts("500 wrong files: #{inspect(counts)}")
    assert map_size(counts) >= 7
    until(fn -> all() == before end)
    close()
  end
end
