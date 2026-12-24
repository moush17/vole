defmodule Vole.Items do
  @moduledoc """
  Turns a picture (a list of items, the last one on top) into records for the card, and draws them. Places and sizes are in
  pixels from the top left of the window. A color is `"rrggbb"` or `"rrggbbaa"`.

  - `{:sheet, x, y, w, h, color, opts}`: `radius: 0`, `shadow: true`, `paper: true` (the hairs of the paper)
  - `{:text, x, y, size, color, string, opts}`: `y` is the line that the letters stand on, `size` is at most 1000. `font: :reg`, `:bold`, or a name of `fonts:` in `Vole.open/1`
  - `{:line, {x, y}, {x, y}, width, color}`: round ends
  - `{:wave, x, y, w, color, opts}`: `y` is its middle. `height: 6`, `length: 26` (of one wave), `width: 2.4` (of the line).
    It moves with the clock only.
  - `{:image, x, y, w, h, n, opts}`: only for a program that calls `draw/6` itself. `n` is the place of the image in the list of `draw/6`, from 2. `alpha: 1.0`
  - `{:move, {dx, dy}, start, ms, items}`: these items start `dx, dy` away and go to their place in `ms`.
    `start` is a time in microseconds from `Vole.now/0`. `build/3` compares it with `now`, so both are on one clock that does
    not start again at 0 after 32 bits.

  A wrong item raises in the process that calls `Vole.show/2` or `build/3`.
  """
  import Bitwise
  alias Vole.{Font, ItemShaders, Raster, Vk}

  defstruct fonts: %{}, letters: %{}, shelf: {1, 1, 0}

  @atlas 2048
  @tallest 1000
  @full "the image of the letters is full"
  @shadows [{3, 6, "422c0e29"}, {1, 1, "422c0e4d"}]

  @doc "The state to start with. `fonts` is a map from a name to a font file."
  def new(fonts), do: %__MODULE__{fonts: Map.new(fonts, fn {name, path} -> {name, Font.load(path)} end)}

  @doc "The letters are in one image of this width and height."
  def atlas, do: @atlas

  @doc """
  A picture to `{records, letters, state}`. `letters` holds `{x, y, w, h, bytes}` for each letter that is new: copy it into the
  image of the letters before you draw the records. `now` is the time on the clock of the time block.

  When the image has no room for a new letter, this raises an `ArgumentError` for which `full?/1` is true. `state` is still good then. To go on, build
  all your pictures again from `empty(state)`, and copy their letters into a new image. A frame that the card still draws needs the old image.
  `Vole.show/2` does this by itself.
  """
  def build(items, %__MODULE__{} = st, now) do
    {records, {new, st}} = Enum.map_reduce(items, {[], st}, &item(&1, {{0, 0}, 0, 0}, now, &2))
    {IO.iodata_to_binary(records), new, st}
  end

  @doc "The same fonts, and an image with no letter in it."
  def empty(st), do: %{st | letters: %{}, shelf: %__MODULE__{}.shelf}

  @doc "Says if this error of `build/3` means that the image of the letters is full."
  def full?(e), do: match?(%ArgumentError{message: @full}, e)

  defp item({:sheet, x, y, w, h, color, opts}, move, _, acc) do
    o = Keyword.validate!(opts, radius: 0, shadow: true, paper: true)
    # CSS blurs a shadow with a deviation of blur / 2. An edge that is 3.76 deviations wide has the same slope in its middle.
    # A corner of the blurred box is as light as the real one with a radius of 1.58 deviations.
    shadows = for {dy, blur, c} <- @shadows, o[:shadow] do
      soft = 1.88 * blur
      radius = :math.sqrt(o[:radius] ** 2 + (0.79 * blur) ** 2)
      record({x, y + dy, w, h}, color(c), {radius, soft, 0, 0}, move, 0, 1, soft / 2 + 1, 0)
    end
    {[shadows, record({x, y, w, h}, color(color), {o[:radius], 1, if(o[:paper], do: 1, else: 0), 0}, move, 0, 1, 1, 0)], acc}
  end
  # A letter is drawn in Elixir, so a huge one would stop all other processes and take all memory.
  defp item({:text, x, y, size, color, string, opts}, move, _, acc) when size > 0 and size <= @tallest do
    font = Keyword.validate!(opts, font: :reg)[:font]
    # A browser makes the soft edges of dark letters lighter and those of light letters stronger. The two numbers come from the ink of
    # the same words in a browser.
    {r, g, b, a} = color = color(color)
    weight = 1.3 - 0.45 * (r + g + b) / max(3 * a, 0.001)
    {records, {_, acc}} = string |> String.to_charlist() |> Enum.map_reduce({x, acc}, fn ch, {x, {new, st}} ->
      # A letter has a picture for each of four places inside a pixel, so the space between letters stays even.
      quarter = round(x * 4)
      {{advance, picture}, new, st} = letter(st, new, {font, size, ch, quarter &&& 3})
      record = case picture do
        nil -> []
        {left, top, w, h, ax, ay} ->
          uv = {ax / @atlas, ay / @atlas, (ax + w) / @atlas, (ay + h) / @atlas}
          record({(quarter >>> 2) + left, round(y) + top, w, h}, color, uv, move, 1, 0, 1, weight)
      end
      {record, {x + advance, {new, st}}}
    end)
    {records, acc}
  end
  defp item({:line, {x0, y0}, {x1, y1}, width, color}, move, _, acc) do
    {x, y} = {min(x0, x1), min(y0, y1)}
    {record({x, y, abs(x1 - x0), abs(y1 - y0)}, color(color), {x0 - x, y0 - y, x1 - x, y1 - y}, move, 2, 0, width / 2 + 1, width / 2), acc}
  end
  defp item({:wave, x, y, w, color, opts}, move, _, acc) do
    o = Keyword.validate!(opts, height: 6, length: 26, width: 2.4)
    {record({x, y, w, 0}, color(color), {o[:height], 2 * :math.pi() / o[:length], 0, 0}, move, 3, 0, o[:height] + o[:width] / 2 + 1, o[:width] / 2), acc}
  end
  # The card must never get a number past its list of images.
  defp item({:image, x, y, w, h, n, opts}, move, _, acc) when n in 0..15 do
    a = Keyword.validate!(opts, alpha: 1.0)[:alpha]
    {record({x, y, w, h}, {a, a, a, a}, {0, 0, 1, 1}, move, 1, n, 0, 1), acc}
  end
  defp item({:move, {_, _} = from, start, ms, items}, _, now, acc) do
    # The clock of the card has 32 bits, so a motion that ended long ago would come back.
    move = if now - start >= ms * 1000, do: {{0, 0}, 0, 0}, else: {from, start, round(ms * 1000)}
    Enum.map_reduce(items, acc, &item(&1, move, now, &2))
  end
  defp item(other, _, _, _), do: raise(ArgumentError, "not an item: #{inspect(other)}")

  # The layout is `@record` in ItemShaders.
  defp record({x, y, w, h}, {r, g, bl, al}, {a0, a1, a2, a3}, {{dx, dy}, start, length}, kind, image, pad, b) do
    [for(v <- [x, y, w, h, r, g, bl, al, a0, a1, a2, a3, dx, dy], do: <<v::float-little-32>>),
     <<start::little-32, length::little-32, kind::little-32, image::little-32, pad::float-little-32, b::float-little-32>>]
  end

  # The card blends with premultiplied colors: red, green and blue already hold the alpha.
  defp color(<<rgb::binary-6>>), do: color(rgb <> "ff")
  defp color(<<hex::binary-8>>) do
    <<r, g, b, a>> = Base.decode16!(hex, case: :mixed)
    {r * a / 65025, g * a / 65025, b * a / 65025, a / 255}
  end
  defp color(other), do: raise(ArgumentError, "not a color: #{inspect(other)}")

  @doc "The width of a line of text: the sum of the advances in the font file."
  def width(st, size, string, font \\ :reg) do
    f = Map.fetch!(st.fonts, font)
    Enum.sum_by(String.to_charlist(string), &(Font.advance(f, Font.gid(f, &1)) * size))
  end

  # `{{advance, nil or {left, top, w, h, place in the image}}, new, st}`. A letter is drawn once and kept.
  defp letter(st, new, {font, size, ch, quarter} = key) do
    case st.letters do
      %{^key => l} -> {l, new, st}
      _ ->
        f = Map.fetch!(st.fonts, font)
        g = Font.gid(f, ch)
        k = size / f.upm
        {picture, new, st} = case Font.outline(f, g) do
          [] -> {nil, new, st}
          lines ->
            fit = Font.fit(f, size)
            lines = for l <- lines, do: for({x, y} <- l, do: {x * k + quarter / 4, -fit.(y)})
            # Before the pixels, because a font with a wrong size of its square can ask for more of them than the memory holds.
            {l, r, t, b} = Raster.box(lines)
            max(r - l, b - t) + 2 > @atlas && raise ArgumentError, "the letter #{inspect(<<ch::utf8>>)} of the font #{inspect(font)} is too large at the size #{size}"
            {left, top, w, rows} = Raster.fill(lines)
            h = length(rows)
            {{x, y}, st} = shelf(st, w, h)
            {{left, top, w, h, x, y}, [{x, y, w, h, IO.iodata_to_binary(rows)} | new], st}
        end
        l = {Font.advance(f, g) * size, picture}
        {l, new, put_in(st.letters[key], l)}
    end
  end
  # Letters stand in rows in the image, 2 pixels apart, so a letter that moves never shows a part of the next one. They stay 1 pixel
  # away from the edge of the image, because the card repeats the edge for a place outside.
  # About 20,000 letters of 18 pixels fit.
  defp shelf(%{shelf: {x, y, tall}} = st, w, h) do
    cond do
      y + h + 1 > @atlas -> raise ArgumentError, @full
      x + w + 1 > @atlas -> shelf(%{st | shelf: {1, y + tall + 2, 0}}, w, h)
      true -> {{x, y}, %{st | shelf: {x + w + 2, y, max(tall, h)}}}
    end
  end

  @doc """
  `{pipeline, layout, set layout}` for a target of `format`. All three must live as long as the lists that use them.
  The format must not be an sRGB one: letters, hairs and shadows have the right weight only when the card blends the numbers of the
  colors as they are, as a browser does.
  """
  def pipeline(device, format) do
    ok = fn {:VK_SUCCESS, [v]} -> v end
    set = ok.(Vk.vkCreateDescriptorSetLayout(device, %{flags: :VK_DESCRIPTOR_SET_LAYOUT_CREATE_PUSH_DESCRIPTOR_BIT, pBindings: [
      %{binding: 0, descriptorType: :VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, descriptorCount: ItemShaders.images(), stageFlags: :VK_SHADER_STAGE_FRAGMENT_BIT}]}, nil, :out))
    layout = ok.(Vk.vkCreatePipelineLayout(device, %{pSetLayouts: [set], pPushConstantRanges: [%{stageFlags: stages(), offset: 0, size: 24}]}, nil, :out))
    stage = fn bit, code -> %{stage: bit, pName: "main", pNext: [{:VkShaderModuleCreateInfo, %{codeSize: byte_size(code), pCode: code}}]} end
    [pipeline] = ok.(Vk.vkCreateGraphicsPipelines(device, 0, 1, [%{
      pNext: [{:VkPipelineRenderingCreateInfo, %{pColorAttachmentFormats: [format]}}],
      pStages: [stage.(:VK_SHADER_STAGE_VERTEX_BIT, ItemShaders.vertex()), stage.(:VK_SHADER_STAGE_FRAGMENT_BIT, ItemShaders.fragment())],
      pVertexInputState: %{},
      pInputAssemblyState: %{topology: :VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST},
      pViewportState: %{viewportCount: 1, scissorCount: 1},
      pRasterizationState: %{lineWidth: 1.0},
      pMultisampleState: %{rasterizationSamples: :VK_SAMPLE_COUNT_1_BIT},
      pColorBlendState: %{pAttachments: [%{blendEnable: true, colorWriteMask: 15,
        srcColorBlendFactor: :VK_BLEND_FACTOR_ONE, dstColorBlendFactor: :VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
        srcAlphaBlendFactor: :VK_BLEND_FACTOR_ONE, dstAlphaBlendFactor: :VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA}]},
      pDynamicState: %{pDynamicStates: [:VK_DYNAMIC_STATE_VIEWPORT, :VK_DYNAMIC_STATE_SCISSOR]},
      layout: layout}], nil, {:out, 1}))
    {pipeline, layout, set}
  end

  @doc """
  The calls that draw `count` records inside `vkCmdBeginRendering`, for `Vole.Vk.Call.play/1`. `records` and `time` are addresses on
  the card. `images` holds `{view, sampler}`: the letters, the paper, then your own images. All are in the layout GENERAL.
  """
  def draw(list, {pipeline, layout, _}, {w, h}, images, {records, time}, count) do
    images = images ++ List.duplicate(hd(images), ItemShaders.images() - length(images))
    infos = for {view, sampler} <- images, do: %{sampler: sampler, imageView: view, imageLayout: :VK_IMAGE_LAYOUT_GENERAL}
    [
      {:vkCmdBindPipeline, [list, :VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline]},
      {:vkCmdSetViewport, [list, 0, 1, [%{width: w, height: h, maxDepth: 1.0}]]},
      {:vkCmdSetScissor, [list, 0, 1, [%{extent: %{width: w, height: h}}]]},
      {:vkCmdPushDescriptorSet, [list, :VK_PIPELINE_BIND_POINT_GRAPHICS, layout, 0, 1, [
        %{dstBinding: 0, descriptorType: :VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, pImageInfo: infos}]]},
      {:vkCmdPushConstants, [list, layout, stages(), 0, 24, <<records::little-64, time::little-64, w::float-little-32, h::float-little-32>>]},
      {:vkCmdDraw, [list, 6, count, 0, 0]}
    ]
  end
  defp stages, do: [:VK_SHADER_STAGE_VERTEX_BIT, :VK_SHADER_STAGE_FRAGMENT_BIT]
end
