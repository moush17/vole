defmodule Vole.Items do
  @moduledoc """
  All that a picture can have. A picture is a list of items, the last one on top. Places and sizes are in
  pixels from the top left of the window, or in units with `scale: true` of `Vole.open/1`. A color is `"rrggbb"` or `"rrggbbaa"`, also with a `#` before it as on a web page, and `Paints` below has more forms. A list inside of the list is allowed, so `for` needs no `++`.

  - `{:text, x, y, size, color, string, opts}`: `y` is the line that the letters stand on, `size` is at most 1000. `font: :reg`, `:bold`, a name of `fonts:` in `Vole.open/1`, or a font of `Vole.Text.font/2`.
    `align: :center` puts the middle of each row at `x`, and `align: :right` its end. With `:left` each row starts there, and this is so when nothing is given.
    For the width of a text, ask `Vole.Text.size/1`: `{wide, high} = Vole.Text.size(Vole.Text.layout("Save", size: 18))`. With `font:`, give the layout the same font, from `Vole.Text.font/2`. Rows that wrap, or parts with their own look, are a `:layout`.
    A letter that the font does not have comes from another font of the system. A line end in the text begins a new row.
    The first start of Vole makes an index of these fonts, about 0.3 s. The first picture of a process that needs it waits for it, 10 s at most
  - `{:layout, x, y, layout, color, opts}`: a text of `Vole.Text.layout/2` with its top left at `x, y`. A `color:` of its spans wins over `color`, and `back:` and `line:` are drawn too.
    An emoji is in color in both items when its font has a picture for it. U+FE0E behind the character asks for a letter without color, and U+FE0F for the color. The opacity of the text counts for it, and its color only when the font says so.
    The process that calls draws each new emoji of a size one time, before the picture shows: about 5 ms for most, and up to 1 s for a few flags. Many new ones are drawn side by side, and the other pictures go on.
    This is also so for those below the edge of the window, down to 4,096 pixels, so a window that grows has them at once.
    One picture can have about 4,000 of them, or 256 MB, and reads new ones for 10 s at most. Those above that have no color
    `rows: 0..9` draws only these rows, at the places that they have in the whole layout. Only the rows that the picture can show cost time.
    In a `:move` with a turn all rows are made, so give a long layout its `rows:` there
  - `{:line, {x, y}, {x, y}, width, color}`: round ends
  - `{:wave, x, y, w, color, opts}`: `y` is its middle. `height: 6`, `length: 26` (of one wave), `width: 2.4` (of the line).
    It moves with the clock only.
  - `{:image, x, y, w, h, photo, opts}`: an image of `Vole.Card.image/2` in this rectangle, see `Images` below
  - `{:move, {dx, dy}, start, ms, items}`: these items start `dx, dy` away and go to their place in `ms`. They start fast and slow down: after the part `t` of the time, `(1 - t)³` of the way is left.
    With `{dx, dy, turn}`, each item also starts turned by `turn` radians, as with its own `turn:` below. A text, a wave and an image turn around `x, y`, and a line around its first point.
    `start` is a time in microseconds from `Vole.now/0`. `build/3` compares it with `now`, so both are on one clock that does
    not start again at 0 after 32 bits.

  ## Shapes

  | Item | Example |
  |---|---|
  | path | `{:path, heart, fill: "c0392b", at: {200, 80}, turn: 0.2, scale: 1.5}`. `heart` is a `Vole.Path` |
  | rectangle | `{:rect, 20, 20, 300, 80, fill: "f1ece0", radius: 12}`: left, top, width, height |
  | circle | `{:circle, 60, 60, 24, fill: "2b2118"}`: the middle and the radius |
  | ellipse | `{:ellipse, 60, 60, 40, 20, fill: "2b2118"}`: the middle and two radii |
  | triangles | `{:triangles, [{{0, 0}, "ff0000"}, {{90, 0}, "00ff00"}, {{0, 90}, "0000ff"}], at: {20, 20}}`: three points for each triangle, each with its color |

  All but the triangles need `fill:` or `stroke:`. It can have both, and the fill is below the stroke.

  - `stroke: {width, color}` or `{width, color, opts}` draws the line around it, for example `stroke: {3, "2b2118", join: :round, dash: [12, 6]}`. `Vole.Path.stroke/2` has a table of the options.
  - `radius: 12` is for all corners of a rectangle, and `radius: {16, 16, 0, 4}` for each one: top left, top right, bottom right, bottom left. When two have no room on a side, all four get smaller by the same factor, as in CSS.
    With different corners, the shadow has each radius up to half of the shorter side.
  - `scale: 2` or `{2, 1}` and then `turn: 0.3` (radians, with the clock) go around the point `around: {x, y}`, which is `{0, 0}` when nothing is given. Then `at: {x, y}` moves the item.
    These numbers are cheap to change: the path on the card stays the same.
  - `shadow: [{{0, 3}, 3, "422c0e29"}]` for a rectangle and a circle: a list of shadows below the shape. Each one has its place from the shape, its blur (the standard deviation, half of the blur in CSS) and its color.
    The shadow is that of the whole shape, and it turns and grows with it. For a rectangle it looks right while the blur is at most a sixth of its smaller side.
  - The card mixes the colors of a triangle between its points. Many triangles can stand in one item, and an edge that two of them have shows no line. The other edges are soft.
  - A path can also be its list of steps, `{:path, [from: {0, 0}, line: {40, 0}, line: {20, 30}], fill: "c0392b"}`. This is the quick form for a path or a stroke that is new in each picture, because Vole does not look for its crossings. In a `:many` it does, so there a `Vole.Path` is quicker.
    A line that changes in each frame is quickest as a stroke with no `fill:` and no `dash:`, from a list of one `from:` and then 15 or more `line:` steps. The card makes its outline from the points, also for 5,000 of them.
    A number over 65,536, or a width of more than 20,000 pixels (with a miter join, times `miter:`), takes the slower way.
    A path that stays or only turns is quicker as a `Vole.Path`. One picture has at most 1,024 lists (a fill and its stroke count as two) with 1,048,576 curves. A point of such a line counts as 7 of them, and as up to 21 in a very wide line.
    The lists cover at most about 32 times the pixels of the picture. In a `:move`, a list covers its whole way.
  - `rule: :even_odd` for a path: each second layer is a hole. `:nonzero` is the rule when nothing is given, see `Vole.Path`.

  ## Paints

  `fill:`, the color of a stroke, a line, a text and a layout can be a gradient or an image too:

      sky = {:gradient, {:line, {0, 0}, {0, 200}}, [{0, "2f80ed"}, {0.6, "f1c40f"}, {1, "c0392b"}], []}
      Vole.show([{:rect, 0, 0, 300, 200, fill: sky}, {:circle, 150, 100, 60, stroke: {12, {:gradient, {:sweep, {150, 100}, 0}, [{0, "ffffff00"}, {1, "ffffff"}], []}}}])

  | Form | What it is |
  |---|---|
  | `{:line, {x, y}, {x, y}}` | from the first point to the second one |
  | `{:circle, {x, y}, radius}` | from the middle to the radius |
  | `{:circles, {x, y}, radius, {x, y}, radius}` | from the first circle to the second one, as `createRadialGradient` of a browser. Where the circles between them never come, it is clear |
  | `{:sweep, {x, y}, angle}` | one time around the point, with the clock, from this angle in radians. 0 is right |

  The points count as the numbers of the item do, so a gradient turns, grows and moves with its item. The stops are `{place, color}` with places from 0 to 1 in their order, 1 to 256 of them. Two at one place make a sharp border, with `:pad` also at 0 and at 1.

  - `extend: :repeat` or `:mirror` says how it goes on outside of 0 and 1. With `:pad` it has the first color before the start and the last color after the end, and this is so when nothing is given. A sweep has no outside.
  - `at:`, `turn:`, `scale:` and `around:`, or `matrix:`, move the gradient inside of its item, as they do for a shape.
  - `mix: :linear` mixes light and not the numbers of sRGB, so red to green has a bright yellow in its middle.
  - `mix: :oklab` mixes in OKLab, as `in oklab` of CSS, so the steps look even. Vole cuts each gap between two stops into at most 32 pieces, and has at most 256 stops in all, so with more than 7 gaps of far colors the mix can be less exact. A PDF holds 4,096 stops over all repeats of a gradient, so such a one can repeat at least 117 times there with two stops, and 15 times with 256.

  The alpha comes in after the mix, so `"ff800000"` is a clear orange. A gradient with one stop, one with a radius or a length of at most 0.000001, and one that its transform makes flat are the plain color of their last stop.
  `:circles` with one stop colors only where its circles come, and two equal circles are clear.
  In a text, all letters have the weight for the mean color of the gradient.

  A color can say its space: `{:srgb, r, g, b, a}`, `{:linear, r, g, b, a}` (light) and `{:p3, r, g, b, a}` (Display P3), with 1.0 for all of it. This works for each color of a picture.
  A window has 8 bits of sRGB, so each part of a color is cut to 0 to 1 before its alpha comes in. A gradient mixes first and cuts then. A window with `color: :p3` or `:hdr` (`Vole.open/1`) keeps what is outside of sRGB, and so does `Vole.picture/3` with `format: :rgba16f`.

  ## Images

      photo = Vole.Card.image({:file, "photo.png"}, mipmaps: true)
      Vole.show([{:image, 20, 20, 200, 150, photo, part: {0, 0, 400, 300}, alpha: 0.8}, {:circle, 320, 95, 75, fill: {:image, photo, extend: :repeat, scale: 0.2}}])

  | Option | What it does |
  |---|---|
  | `part: {x, y, w, h}` | shows only these pixels of the image. Nothing beside them mixes in |
  | `slice: {l, t, r, b}` | nine parts: the corners keep their size, and the sides and the middle grow. See below |
  | `filter: :linear` or `:nearest` | mixes the pixels, or takes the nearest one. `:linear` is the rule when nothing is given |
  | `filter: :cubic` | smoother than `:linear` when the image is enlarged. Not with `slice:`, and not in a paint. See below |
  | `alpha: 0.8` | from 0 to 1 |
  | `at:`, `turn:`, `scale:`, `around:` | the same as for a shape. The sides stay smooth |

  `slice: {left, top, right, bottom}` is for a button, a speech bubble or a frame that must fit each size. It says how many pixels stand at each side of the image, or of its `part:`, before the middle. The four corners have one unit for each pixel, the sides grow in one direction, and the middle in both:

      Vole.show([{:image, 20, 20, 300, 90, bubble, slice: {24, 24, 24, 40}}, {:group, [scale: 0.5], [{:image, 40, 260, 600, 180, sharp, slice: {48, 48, 48, 80}}]}])

  At least one pixel stays between two sides. A side can have 0. When the item is smaller than two of its corners, these get smaller by the same factor. A group with `scale: 0.5` is the way for an image with two pixels for each unit. In a `:many`, each place takes such an image with its own turn and scale, but not with a part or a color of its own.

  - An image that is drawn small needs `mipmaps: true`, else it flickers. Vole mixes two of its smaller copies.
    When the width or height of the image is no power of two, a pixel of such a copy can have a few percent of the pixel beside it, and then this comes into a `part:` too.
    A `part:` of such an image, and each image with `slice:`, is drawn in another way than text and simple shapes, so each change between them begins a new draw, see "Limits". Many icons with text need fewer draws when all icons come first, or with an image without `mipmaps:`.
  - `filter: :cubic` (Catmull-Rom) reads 16 pixels of the image for each pixel on the screen, so a large image costs more time, most of all on a software driver. At its own size an image keeps its pixels, and one that gets smaller in its width or height is drawn as with `:linear`.
    It is drawn in the same way as a `part:` of an image with smaller copies, see above. A PDF and an SVG say only that the image is smooth, and the program that shows them picks the filter.
  - The color of a pixel has its alpha in it: red at one half is `<<128, 0, 0, 128>>`. `Vole.Card.image({:file, path})` multiplies the alpha of a PNG file into its color, and with `multiply: false` it does not. Bytes from the program must have it in them already.
  - Take the format `:rgba8`, or `:bgra8` for the bytes of `Vole.picture/3`: `Vole.Card.image({w, h, Vole.picture(items, {w, h})}, format: :bgra8)`. So a program can draw its own sprites at its start. The card gives the pixels of `:srgba8` as light, for shaders, and they are too dark in a picture.
  - `{:image, photo, opts}` is a paint: in `fill:`, a stroke, a line and a text. One pixel of the image is one pixel of the item. It takes `at:`, `turn:`, `scale:`, `around:` or `matrix:`, `extend:` as a gradient does, and `filter:` with `:linear` or `:nearest`.
  - An image that a pass of `Vole.scene/2` draws can stand in a picture of the same window. The picture shows what the pass drew in this frame.
  - A picture that shows holds its images until no frame has them. When an image is free or its owner ended, the frames go on with it until Vole makes them again: for the next picture in this window, a new size or `Vole.read/0`. Then its items are left out, a paint with it is clear, and the log says so.
    `Vole.show/2` raises for an image that is free already. After a lost card each image comes back from its source, and the picture with it.

  ## Groups

  `{:group, opts, items}` draws its items together. All of them move, turn and grow as one, and a group can stand in a group.

      face = [{:circle, 40, 40, 38, fill: "f1c40f"}, {:circle, 26, 32, 5, fill: "2b2118"}, {:circle, 54, 32, 5, fill: "2b2118"}]
      Vole.show([{:group, [at: {20, 20}], face}, {:group, [at: {150, 20}, turn: 0.4, scale: 1.5, clip: {:rect, 0, 0, 80, 60, radius: 12}], face}])

  | Option | What it does |
  |---|---|
  | `at:`, `turn:`, `scale:`, `around:` | the same as for a shape. The numbers of the items count from the group |
  | `matrix: {a, b, c, d, e, f}` | in place of these four: x' = a x + c y + e and y' = b x + d y + f |
  | `clip: {:rect, x, y, w, h, radius: 12}` | nothing outside of this rectangle shows. It turns with the group. At most four clips stand inside of each other. `radius:` can have four numbers, and then it costs as much as a clip by a path |
  | `clip: {:path, path, rule: :nonzero}` | nothing outside of this path shows. `path` is a `Vole.Path` or a list of steps, and `rule:` can be `:even_odd`. See below for its cost |
  | `matrix:` with 16 numbers | a depth: the group is a flat sheet that can turn away from the eye. See below |
  | `opacity: 0.5` | 0 is nothing and 1 is all. It counts for the group as one thing, so an item in it does not shine through the one above it |
  | `mask: items` | a list of items that nobody sees. The group shows where they are, and half of it where they are half clear. Only their alpha counts, and not their color. They stand in the numbers of the group |
  | `blend: :add` | adds the light of the group to what is below it, for a glow or a spark |
  | `blend: :screen` | also makes it brighter, but never over white |
  | `blend: :multiply` | darkens what is below it. This is one of the 25 blends that read what is below the group, see `Blends` below |
  | `filter: [blur: 4]` | changes the picture of the group. See `Filters` below |
  | `behind: {:blur, 12}` | what is below the group is blurred there, as behind frosted glass. See `Filters` below |
  | `link: "https://elixir-lang.org"` | in a file of `Vole.pdf/2` and `Vole.svg/3`, a click on the box of the group opens this address, without what its `clip:` cuts away. It begins with `https:`, `http:` or `mailto:`, and has only ASCII characters and no space, see `URI.encode/1`. A window only checks it. No link stands in another link or in a `mask:` |
  | `link: {"https://elixir-lang.org", {x, y, w, h}}` | only this rectangle opens it, and it turns with the group. `items` can be `[]`. For words in a `:layout`, take a group with the same address for each rectangle of `Vole.Text.boxes/3`, such as two for a link over two rows |

  The 16 numbers stand row by row, and `matrix3d` of CSS has the same ones column by column. A point `{x, y}` of the group comes to `{X / W, Y / W}` with
  `X = m0 x + m1 y + m3`, `Y = m4 x + m5 y + m7` and `W = m12 x + m13 y + m15`. The other numbers are for a third direction, and they do nothing here. What is behind the eye (`W` not over 0) does not show.
  This turns a card by `a` around the line `x = 128`, seen from 300 pixels away:

      {c, s} = {:math.cos(a), :math.sin(a) / 300}
      card = {c + 128 * s, 0, 0, 128 - 128 * c - 128 * 128 * s, 128 * s, 1, 0, -128 * 128 * s, 0, 0, 1, 0, s, 0, 0, 1 - 128 * s}
      Vole.show([{:group, [matrix: card], [{:rect, 60, 60, 136, 136, fill: "2f80ed", radius: 12}]}])

  This cuts a group with the form of a drop:

      drop = Vole.Path.new(from: {60, 5}, curve: {{130, 40}, {60, 130}}, curve: {{-10, 40}, {60, 5}}, close: true)
      Vole.show([{:group, [at: {20, 20}, clip: {:path, drop, []}], [{:rect, 0, 0, 120, 120, fill: "2f80ed"}, {:circle, 90, 90, 40, fill: "f2994a"}]}])

  A `Vole.Path` cuts in the shader, so it needs no layer, and it costs each pixel of the group about as much as drawing the path there. A list of steps, a path with very many curves above each other and one that Vole could not clean are the mask of a layer.
  With a `mask:` of its own, such a group with a layer counts as two groups. A blend inside of it mixes with this group only.

  A mask, a filter, `behind:`, an opacity over items that touch, `:add` and `:screen` over items that touch, each of the 25 blends of `Blends` and each depth need a layer: the card draws the group into an image of its own first. A layer costs memory and time, so give one to a card or a page, and not to each row of a list.
  When the card has no memory for the layers, the picture comes without these groups, and the log says so.

  In a `:move` with a turn, a group turns as one item. A `:move` inside of a group goes in the directions of the group. A group that is flat, such as one with `scale: {1, 0}`, draws nothing.
  A letter of at most 40 pixels is a picture that stands on whole pixels. In a group or a `:move` that turns, or in a group with a scale, and at a larger size, a letter is a path, so it stays sharp.

  ## Filters

  `filter:` of a group is a list, and each filter changes the picture that the one before it made. The clip, the mask, the opacity and the blend of the group come after all of them, so a clip cuts a blur with a sharp edge.

  | Filter | What it does |
  |---|---|
  | `{:blur, 4}` | makes the group soft, by the bell curve with this deviation. It reaches 3 times this number |
  | `{:shadow, {0, 6}, 8, "00000066"}` | a shadow of the form that the group has: how far it is away, its blur and its color |
  | `{:colors, numbers}` | 20 numbers, in 4 rows for the new red, green, blue and alpha. Each row has what it takes of the old red, green, blue and alpha, and what to add. All go from 0 to 1, and a color counts without its alpha in it |
  | `{:shader, Wave.wave(), [6, 40]}` | a fragment shader of your program with at most 64 numbers as its values, see `Vole.Filter` for this one |

      gray = List.duplicate([0.2126, 0.7152, 0.0722, 0, 0], 3) |> Enum.concat() |> Kernel.++([0, 0, 0, 1, 0])
      card = [{:rect, 0, 0, 120, 70, fill: "c0392b", radius: 10}, {:circle, 110, 66, 24, fill: "f1c40f"}]
      Vole.show([{:group, [at: {20, 30}, filter: [blur: 5]], card}, {:group, [at: {180, 30}, filter: [{:shadow, {4, 8}, 6, "00000080"}]], card}, {:group, [at: {340, 30}, filter: [colors: gray]], card}])

  The numbers of a blur and of a shadow are those of the group, so both turn and grow with it. A `shadow:` of a rectangle or a circle is a formula, which is quicker than this one.
  Each pixel of the group and of what the filter reaches reads about 12 pixels for each step of the deviation, so a large blur of a large group is dear. All filters of a group and of those around it reach at most 768 pixels on the screen, which is a blur of 256.

  A `:shader` runs for each pixel that shows, up to the clip of the group, also where the group has no item. So give a small group with a costly shader a `clip:`. It can read the whole group, but what stands outside of the picture is not there for it:

      wave = {:shader, Wave.wave(), [6, 40]}
      Vole.show([{:group, [at: {20, 20}, clip: {:rect, 0, 0, 220, 120}, filter: [wave]], [{:rect, 20, 20, 160, 80, fill: "2f80ed"}]}])

  The card needs some time for a new shader, mostly some milliseconds. `Vole.show/2` and `Vole.picture/3` answer after that, the old picture stays until then, and other windows go on. A picture takes a shader that `Vole.Shader.reload/1` changed with the next `Vole.show/2`.
  Each shader stays on the card until `Vole.close/0`. So give what changes as values, and make no new shader for each picture.

  `behind:` blurs all that is below the group, and the group comes over it. The clip, the mask and the opacity of the group cut the glass too, and with none of them the glass is as large as the window:

      stripes = for x <- 0..9, do: {:rect, x * 40, 0, 20, 200, fill: "2f80ed"}
      Vole.show([stripes, {:group, [behind: {:blur, 6}, clip: {:rect, 40, 40, 200, 100, radius: 16}], [{:rect, 40, 40, 200, 100, fill: "ffffff60"}]}])

  It reads what a blend reads (see `Blends`): the items before the group, the pictures below, and a scene that is a list of passes. In a group with a layer it reads this group only. At the edge of the window the last pixel repeats.
  In a group with a depth, the glass goes no further than the items of the sheet. A group with a depth has no `behind:` of its own: put it into a group with `behind:`, and its form into the `mask:` of that group.

  ## Blends

  `blend:` of a group says how its colors mix with what is below it. `:over` is the rule when nothing is given. The card mixes `:over`, `:add` and `:screen` by itself. These 25 read what is below first, and have the names of Skia and the formulas of the W3C:

  | Blend | What is there after it |
  |---|---|
  | `:clear` | nothing |
  | `:src`, `:dst` | only the group, and only what is below |
  | `:dst_over` | the group under what is below |
  | `:src_in`, `:dst_in` | the group where something is below, and what is below where the group is |
  | `:src_out`, `:dst_out` | the group where nothing is below, and what is below where the group is not |
  | `:src_atop` | the group on what is below, and nothing of it beside that |
  | `:dst_atop` | what is below on the group, and nothing of it beside the group |
  | `:xor` | each of both where the other one is not |
  | `:multiply` | the product, so it is darker |
  | `:overlay` | `:multiply` where it is dark below, and `:screen` where it is bright |
  | `:darken`, `:lighten` | the darker and the brighter one, for each of red, green and blue |
  | `:color_dodge`, `:color_burn` | what is below, made brighter or darker by the group |
  | `:hard_light` | `:multiply` where the group is dark, and `:screen` where it is bright |
  | `:soft_light` | the same, but weaker |
  | `:difference` | the distance between both, so a white group inverts the colors |
  | `:exclusion` | the same with less contrast |
  | `:hue` | the hue of the group, with the saturation and the light of what is below |
  | `:saturation` | the saturation of the group, with the hue and the light of what is below |
  | `:color` | the hue and the saturation of the group, with the light of what is below, so it dyes a gray photo |
  | `:luminosity` | the light of the group, with the hue and the saturation of what is below |

  `:hue`, `:saturation`, `:color` and `:luminosity` give colors from 0 to 1 only, also in a window with `color: :p3` or `:hdr`.

  This inverts the colors in a circle, and then cuts a hole into all of it:

      Vole.show([{:rect, 0, 0, 200, 120, fill: "f2994a"},
        {:group, [blend: :difference], [{:circle, 60, 60, 40, fill: "ffffff"}]},
        {:group, [blend: :dst_out], [{:circle, 150, 60, 30, fill: "000000"}]}])

  And this makes a photo gray:

      Vole.show([{:image, 0, 0, 400, 300, photo, []}, {:group, [blend: :saturation], [{:rect, 0, 0, 400, 300, fill: "808080"}]}])

  - What is below is all that the window shows there: the items before the group, the pictures below this one and a scene that is a list of passes. In a group with a layer around it, it is only what stands in that group.
  - `:clear`, `:src`, `:src_in`, `:dst_in`, `:src_out` and `:dst_atop` also change what is below where the group has nothing. So give them a `clip:`, else they change the whole window. All others change only the pixels of the group.
  - A blend changes nothing outside of the clips of its group and of the groups around it. A `mask:` is no clip: it makes the group clear, and these six then also change what is below there.
  - A group with `opacity: 0` or with no items still clears with these six. A flat one, such as `scale: {1, 0}`, does nothing.
  - In a depth, `clip:` belongs to the sheet and cuts only its items. So there these six also change what is beside the sheet. The `clip:` of a group around the depth stops them.
  - A blend cannot read a scene that is a function. `Vole.show/2` raises then. When the function comes after the picture, these groups are drawn with `:over`, and the log says so. In a group with a layer around it, a blend works over each scene.
  - A blend reads the alpha too, so a scene must write the alpha 1 where it covers the window. Where the alpha is 0, nothing is below.
  - Each of these blends costs a layer and two passes over the box of the group. One that is in no other layer also costs two passes over the whole window, one time for all of them.

  ## One shape at many places

  `{:many, item, places, opts}` draws one shape, line, image, `:text` or `:triangles` at each place. It is quicker than an item for each place, because the card has the shape only one time.

      dot = {:circle, 0, 0, 5, fill: "ffffff", stroke: {2, "2f80ed"}}
      Vole.show([{:many, dot, [{20, 60}, {60, 30}, {100, 45}], []}, {:many, {:rect, -9, -3, 18, 6, fill: "c0392b"}, [{20, 90, 0.5, 1}, {60, 90, 1.0, 2}], []}])

  `places` has one of three forms:

  - a list of `{x, y}`, `{x, y, turn, scale}` or `{x, y, turn, scale, part, color}`
  - bytes with the same four numbers for each place, as floats of 32 bits: `<<x::float-little-32, y::float-little-32, turn::float-little-32, scale::float-little-32>>`. This is the quick form for places that change in each frame
  - `{buffer, count}` with a buffer of `Vole.Card.buffer/2` that a compute shader fills with the same bytes. When the buffer is free, the item is left out. `{buffer, first, count}` begins at the place with the number `first`, and the first one of the buffer is 0

  Letters that move are a `:many` for each letter: `for {letter, places} <- letters, do: {:many, {:text, 0, 0, 18, "2b2118", letter, []}, places, scale: 1}`. A letter there is a path, so it can stand between two pixels and turn, and a small one looks a little lighter than in a `:text` of its own.

  The place comes to the point `{0, 0}` of the item. The stroke of one place lies under the fill of the next one. A place with a number that is not a number, or one over 10,000,000, draws nothing.
  `scale: 4` in the options says the largest scale, and a place with a larger one is drawn with this scale. For a buffer it is 1 when you give none. For a list and for bytes it is the largest one in them, and with bytes `scale:` saves the time to look for it.

  ### A part and a color for each place

  With these, sprites of all kinds from one image are one draw, each with its own picture of an animation. In a list, a place has them as `{x, y, turn, scale, part, color}`:

      Vole.show([{:many, {:image, -8, -8, 16, 16, atlas, []}, [{20, 20, 0, 1, {0, 0, 16, 16}, nil}, {60, 20, 0.5, 2, {16, 0, 16, 16}, "ff8080"}], []}])

  - `part` is `{x, y, width, height}` in the pixels of the image, as `part:` of an `:image`. With nil it is the part of the item. Only an image has parts. Each place has the width and the height of the item, so another part changes only what is in it.
  - `color` is multiplied with all colors that the item draws there. White or nil changes nothing, and white with an alpha makes it clear in part.

  For bytes and a buffer, `own: true` says that each place has 48 bytes. These are 12 floats of 32 bits: x, y, turn and scale, then x, y, width and height of the part, then red, green, blue and alpha of the color from 0 to 1.
  The colors are those of `"ff8080"` by 255, and the alpha is not multiplied into them. A part whose width is 0 is the part of the item. A part that is not inside of the image, a color over 100 and an alpha that is not from 0 to 1 draw nothing. In a compute shader, a place is this struct:

      defgpustruct Sprite, place: vec4, part: vec4, color: vec4

  In Elixir, most sprites share a few parts and colors. Make these 32 bytes one time, and add them to the 16 bytes of each place: `<<x::float-little-32, y::float-little-32, turn::float-little-32, scale::float-little-32, look::binary>>`.

  ### A map of tiles

  A map is one such `:many` for all tiles, with a buffer that never changes. A group around it is the camera, so a new picture moves the map with one number, and Elixir does nothing for a tile.

      floats = fn list -> for v <- list, into: <<>>, do: <<v::float-little-32>> end
      tiles = for y <- 0..99, x <- 0..99, into: <<>>, do: floats.([x * 32, y * 32, 0, 1, rem(x + y, 2) * 32, 0, 32, 32, 1, 1, 1, 1])
      map = Vole.Card.buffer(tiles)
      Vole.show([{:group, [at: {-200.4, -80.7}], [{:many, {:image, -0.5, -0.5, 33, 33, atlas, []}, {map, 10_000}, own: true}]}])

  Each tile is one pixel larger than its place, because the edges of all items are smooth: where two of them only touch between two pixels of the screen, a little of what is below shows as a thin line. With a pixel over each other there is no line, at each place of the camera. This makes the picture of a tile 1/32 larger and a little softer, and tiles that are clear in part show a double strip there. For sharp pixel art, use a camera on whole pixels and tiles of their own size. A camera with `scale: 0.5` needs two pixels. Without this, only a camera on whole pixels shows no lines. The same is true for rectangles beside each other.

  ## The paths

  Vole keeps the paths of the last picture of each process, so the next picture with the same paths is quick.

      star = Vole.Path.points(for i <- 0..4, do: {60 + 50 * :math.sin(i * 2.5133), 60 - 50 * :math.cos(i * 2.5133)})
      Vole.show([{:path, star, fill: "f1c40f"}, {:circle, 160, 60, 40, fill: "2f80ed", stroke: {3, "2b2118"}}])

  ## Limits

  Items can come from a stranger. No number is over 1,048,576, a picture has at most 1,048,576 items (a letter, a triangle and each of its outer edges count as one, and each place of a `:many` counts as many as its item), and a motion takes at most 15 minutes and ends at most 15 minutes after the call. At most 64 groups stand inside of each other, and a depth with `clip:` or `mask:` counts as two of them.
  Items beside each other that Vole draws in the same way are one draw, and a picture has at most 16,384 draws.
  A picture has at most 1,024 layers. One of the 25 blends that read what is below counts as three. A group with filters counts one more for each `:colors` and `:shader`, and two more for each `:blur`, `:shadow` and `behind:`. The layers share a few images of the size of the picture, and these have at most 256 MB together (four images are always allowed, and a picture with `format: :rgba16f` and a window with `color:` take two times the memory). Each side of them counts in steps of 256 pixels. One of the 25 blends that read what is below needs one more image for its result, and one more for the picture itself when no other layer is around it. A filter needs one more image, and a shadow and `behind:` two. `behind:` needs one for the picture too, as those blends do. When a filter reads what stands outside of the picture, these images are larger by that. With more of either it raises.
  A window that grows shows no more of a depth or of a group with a filter that was cut at its edge, up to the next picture.
  A picture whose paths have too many curves above each other raises too, because the card would need too long for it.

  A wrong item raises in the process that calls `Vole.show/2` or `build/3`.
  """
  alias Vole.{Drawing, Font}
  alias Vole.Text.Runs

  defstruct fonts: %{}, named: %{}, rows: %{}, places: <<>>, letters: %{}, shelf: {1, 1, 0}

  @atlas 2048
  @full "the image of the letters is full"

  @doc false
  # The state to start with. `fonts` is a map from a name to a source of `Vole.Font.load/1`, or to a font. `named` has them for `Vole.Drawing.make/2`, and `rows` the rows of letters of the last picture that `build/3` made. `places` are those of that picture.
  # A font that can not be read raises. With `again`, after a crash, it is that of the system in its place, because else each new start would fail.
  def new(fonts, again \\ false) do
    (is_map(fonts) and not is_struct(fonts)) or (is_list(fonts) and not List.improper?(fonts) and Enum.all?(fonts, &match?({_, _}, &1))) ||
      raise ArgumentError, "fonts: is a map from a name to the file of a font, such as %{reg: \"DejaVuSans.ttf\"}, and not #{inspect(fonts, limit: 5, printable_limit: 80)}"
    all = for {name, source} <- fonts, do: {name, if(again, do: (try do loaded(source) rescue e in ArgumentError -> e end), else: loaded(source))}
    fonts = case for {name, %ArgumentError{} = e} <- all, do: {name, e.message} do
      [] -> Map.new(all)
      lost ->
        system = Vole.Text.Fonts.default()
        :logger.error("after a crash, Vole draws with the font of the system for some names of fonts:, up to the next Vole.open/1. #{Enum.map_join(lost, ". ", fn {name, why} -> "#{inspect(name)}: #{why}" end)}")
        for {name, f} <- all, f = if(is_exception(f), do: system[name] || system[:reg], else: f), into: %{}, do: {name, f}
    end
    %__MODULE__{fonts: fonts, named: Map.new(fonts, fn {name, f} -> {name, Runs.own(f)} end)}
  end

  defp loaded(source) do
    f = if is_map(source) and is_map_key(source, :kind), do: source, else: Font.load!(source)
    f.kind || raise ArgumentError, "#{f.name} has no outlines that Vole can draw (glyf, CFF or CFF2)"
    f
  end

  @doc false
  # The letters are in one image of this width and height.
  def atlas, do: @atlas

  @doc false
  # A picture, or the drawing of `Vole.Drawing.make/2`, to `{pieces, letters, state}`. A piece is `{way, bytes}` with the records of items beside each other that one shader draws.
  # `{way, bytes, {:row, span}}` is a row of letters, and `seen/2` leaves it out when the picture does not show it. `state.places` has the places of the drawing, and behind them those of the rows that moved.
  # `letters` holds `{x, y, w, h, bytes}` for each letter that is new. Vole copies them into the image of the letters before it draws the records. `now` is the time on the clock of the time block.
  #
  # When the image has no room for a new letter, this raises an `ArgumentError` for which `full?/1` is true. `state` is still good then. `Vole` builds
  # all pictures again from `empty(state)` then, with a new image for the letters. A frame that the card still draws keeps the old image.
  def build(%Drawing{pieces: pieces, letters: letters, places: places}, %__MODULE__{} = st, _) do
    old = st.rows
    # The places of rows start at a number that stays when the picture gets a few more groups.
    first = Enum.find(Stream.iterate(64, &(&1 * 2)), &(&1 * 64 >= byte_size(places)))
    taken = for {_, {_, {:own, ^first, n}, _}} <- old, into: %{}, do: {n, true}
    {pieces, {new, st, own, _}} = Enum.flat_map_reduce(pieces, {[], %{st | rows: %{}}, %{}, first}, fn
      # A row that no window shows yet, see `Vole.Letters.later/4`.
      {:row, _, _, _, _, later, _, _}, acc when is_tuple(later) -> {[], acc}
      {:row, way, {n, paint}, key, {_, y} = shift, bytes, _, {top, bottom}}, {new, st, own, free} ->
        {records, was, done} = with(nil <- old[key], do: {nil, nil, nil})
        {records, new, st} = if(records, do: {records, new, st}, else: placed(bytes, letters, new, st))
        here = {n, paint, shift}
        # A row that moved gets a place of its own, so its records stay the same when it moves again. All others stand where their records say, because the card reads no place for them.
        place = if(was not in [nil, here] and paint == 0 and elem(key, 2) != nil, do: moved(binary_part(places, n * 64, 64), shift))
        {at, own, free} = case was do
          _ when place == nil -> {here, own, free}
          # The same row can stand in the picture two times.
          {:own, ^first, n} when not is_map_key(own, n) -> {was, Map.put(own, n, place), free}
          _ -> (n = free(free, taken); {{:own, first, n}, Map.put(own, n, place), n + 1})
        end
        done = if(at == was, do: done, else: stood(records, at))
        # With no place of a group, its lowest and highest pixel are known.
        {[{way, done, {:row, if(n == 0, do: {y + top, y + bottom})}}], {new, %{st | rows: Map.put_new(st.rows, key, {records, at, done})}, own, free}}
      piece, acc -> {[piece], acc}
    end)
    places = if own == %{}, do: places, else: IO.iodata_to_binary([places, <<0::size(first * 512 - bit_size(places))>> | for(n <- first..Enum.max(Map.keys(own)), do: Map.get(own, n, <<0::512>>))])
    {Drawing.join(pieces), new, %{st | places: places}}
  end
  def build(items, st, now), do: build(Drawing.make(items, now: now, fonts: st.named), st, now)

  @doc false
  # The pieces of `build/3` for a picture of this height. A row above or below the picture is left out, so a larger window shows more of them.
  # All rows go into one draw with the items beside them, because each draw costs time in `Vole` and on the card. Its bytes stay a list, because `Vole.Paint.bytes/6` copies them anyway.
  def seen(pieces, high) do
    pieces |> Enum.flat_map(fn
      {_, _, {:row, {top, bottom}}} when bottom <= 0 or top >= high -> []
      {way, records, {:row, _}} -> [{way, records}]
      piece -> [piece]
    end) |> Drawing.join(& &1)
  end

  defp free(n, taken), do: if(is_map_key(taken, n), do: free(n + 1, taken), else: n)

  # The place of a group for a row that stands so far away in it. Only a place on whole pixels with no scale, turn or motion gives the same pixels as records with the sum, all others are nil.
  defp moved(<<m::binary-16, color::binary-16, x::float-little-32, y::float-little-32, 0::64, time::binary-12, 0::32>>, {u, v}) when m == <<1.0::float-little-32, 0::64, 1.0::float-little-32>> and x == trunc(x) and y == trunc(y),
    do: <<m::binary, color::binary, x + u::float-little-32, y + v::float-little-32, 0::64, time::binary, 0::32>>
  defp moved(_, _), do: nil

  # The records of a row where it stands.
  defp stood(records, {:own, _, place}), do: stood(records, {place, 0, {0, 0}})
  defp stood(records, {place, 0, {u, v}}),
    do: for(<<x::float-little-32, y::float-little-32, a::binary-44, _::32, b::binary-24 <- records>>, into: <<>>, do: <<x + u::float-little-32, y + v::float-little-32, a::binary, place::little-32, b::binary>>)
  # A letter with a color of its own has 0 for its paint.
  defp stood(records, {place, paint, {u, v}}),
    do: for(<<x::float-little-32, y::float-little-32, a::binary-44, _::32, own::little-32, b::binary-20 <- records>>, into: <<>>, do: <<x + u::float-little-32, y + v::float-little-32, a::binary, place::little-32, own * paint::little-32, b::binary>>)

  @doc false
  # The same fonts, and an image with no letter in it.
  def empty(st), do: %{st | letters: %{}, rows: %{}, shelf: %__MODULE__{}.shelf}

  @doc false
  # Says if this error of `build/3` means that the image of the letters is full.
  def full?(e), do: match?(%ArgumentError{message: @full}, e)

  @doc false
  def full!, do: raise(ArgumentError, @full)

  # The records of a row with the place of each letter in the image, where only its name stood.
  # One loop with all it needs as arguments, because a new page has 4,000 letters.
  defp placed(bytes, letters, new, st), do: placed(bytes, letters, new, st, st.letters, <<>>)
  defp placed(<<rect::binary-16, name::binary-16, rest::binary-48, more::binary>> = bytes, letters, new, st, known, done) do
    case known do
      %{^name => uv} -> placed(more, letters, new, st, known, <<done::binary, rect::binary, uv::binary, rest::binary>>)
      _ ->
        {w, h, pixels} = Map.fetch!(letters, name)
        {{x, y}, st} = shelf(st, w, h)
        uv = <<x / @atlas::float-little-32, y / @atlas::float-little-32, (x + w) / @atlas::float-little-32, (y + h) / @atlas::float-little-32>>
        st = put_in(st.letters[:binary.copy(name)], uv)
        placed(bytes, letters, [{x, y, w, h, pixels} | new], st, st.letters, done)
    end
  end
  defp placed(<<>>, _, new, st, _, done), do: {done, new, st}

  @doc false
  # The width of a line of text: the sum of the advances in the font file.
  def width(st, size, string, font \\ :reg) do
    f = font(st, font)
    Enum.sum_by(String.to_charlist(string), &(Font.advance(f, Font.gid(f, &1)) * size))
  end

  defp font(st, name), do: st.fonts[name] || raise(ArgumentError, Vole.Text.Fonts.missing(name, st.fonts))

  # Letters stand in rows in the image, 2 pixels apart, so a letter that moves never shows a part of the next one. They stay 1 pixel
  # away from the edge of the image, because the card repeats the edge for a place outside.
  # About 20,000 letters of 18 pixels fit.
  defp shelf(%{shelf: {x, y, tall}} = st, w, h) do
    cond do
      y + h + 1 > @atlas -> full!()
      x + w + 1 > @atlas -> shelf(%{st | shelf: {1, y + tall + 2, 0}}, w, h)
      true -> {{x, y}, %{st | shelf: {x + w + 2, y, max(tall, h)}}}
    end
  end
end
