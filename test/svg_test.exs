# The SVG files. No card and no other program is needed.
Process.whereis(ExUnit.Server) || ExUnit.start()

defmodule SvgTest do
  use ExUnit.Case, async: true

  @black "000000"
  @font Path.join(__DIR__, "fonts/DejaVuSans.ttf")
  defp page(items, opts \\ []), do: Vole.svg(items, {200, 100}, opts)
  # The XML reader of Erlang. The names of the elements, in their order.
  defp names(bytes) do
    {:ok, names, _} = :xmerl_sax_parser.stream(bytes, event_state: [], event_fun: fn {:startElement, _, name, _, _}, _, all -> [to_string(name) | all]; _, _, all -> all end)
    Enum.reverse(names)
  end

  test "a path keeps its numbers, and the same items give the same bytes" do
    items = [{:group, [at: {10, 20}, opacity: 0.5, blend: :soft_light], [{:path, [from: {0, 0}, line: {5, 0}, line: {0, 5}, close: true], fill: "ff000080", rule: :even_odd, scale: 2}]}]
    bytes = page(items)
    assert bytes =~ ~s(<g opacity="0.5" style="mix-blend-mode:soft-light">)
    assert bytes =~ ~s|<path d="M0 0L5 0L0 5Z" fill-rule="evenodd" fill="#ff0000" fill-opacity="0.501961" transform="matrix(2 0 0 2 10 20)"/>|
    assert names(bytes) == ~w(svg g path)
    assert bytes == page(items)
  end

  test "a rectangle with a radius for each corner is its path, also as a clip" do
    path = [from: {30, 20}, line: {70, 20}, line: {70, 52}, arc: {{62, 52}, 8, 0, :math.pi() / 2}, line: {10, 60}, line: {10, 40}, arc: {{30, 40}, 20, :math.pi(), :math.pi() * 1.5}, close: true]
    assert page([{:rect, 10, 20, 60, 40, fill: @black, radius: {20, 0, 8, 0}}]) == page([{:path, path, fill: @black}])
    all = [{:rect, 0, 0, 200, 100, fill: @black}]
    assert page([{:group, [clip: {:rect, 10, 20, 60, 40, radius: {20, 0, 8, 0}}], all}]) == page([{:group, [clip: {:path, path, []}], all}])
    assert page([{:rect, 10, 20, 60, 40, fill: @black, radius: {9, 9, 9, 9}}]) == page([{:rect, 10, 20, 60, 40, fill: @black, radius: 9}])
  end

  test "no string of a stranger ends its element" do
    bad = "</text></title><script>x</script> \" onload=\"x ]]> &#0; & \0\x0B" <> <<0xFFFE::utf8>>
    font = Vole.Text.font!(@font)
    refute Process.whereis(Vole)
    bytes = page([{:text, 5, 50, 12, @black, bad, font: font}], title: bad, lang: bad)
    refute Process.whereis(Vole)
    assert names(bytes) |> Enum.uniq() == ~w(svg title defs path text g use)
    refute bytes =~ "<script"
    refute bytes =~ ~s(" onload)
    for wrong <- [[title: <<255>>], [lang: 5], [color: 1]], do: assert_raise(ArgumentError, fn -> page([], wrong) end)
    for size <- [{0, 5}, {5, 20_000}, 5], do: assert_raise(ArgumentError, fn -> Vole.svg([], size) end)
  end

  test "a letter is there one time, and its row as words that nobody sees" do
    font = Vole.Text.font!(@font)
    bytes = page([{:text, 5, 50, 12, @black, "abba  a", font: font}, {:text, 5, 80, 30, {:gradient, {:line, {0, 0}, {50, 0}}, [{0, @black}, {1, "ff0000"}], []}, "ab", font: font}])
    assert length(Regex.scan(~r/<path id=/, bytes)) == 2
    assert bytes =~ ~r|fill="none">abba a</text>|
    # A gradient goes over all letters of a text.
    assert bytes =~ ~r/<rect [^>]*clip-path="url\(#/
  end

  test "blur, shadows, a flat triangle, and what an SVG cannot have" do
    rect = {:rect, 0, 0, 9, 9, fill: @black, shadow: [{{1, 2}, 3, "ff0000"}]}
    bytes = page([{:group, [filter: [{:shadow, {4, 5}, 2, "00ff00"}, {:blur, 6}]], [rect]}])
    for part <- [~s(stdDeviation="3"), ~s(stdDeviation="6"), ~s(<feDropShadow dx="4" dy="5" stdDeviation="2" flood-color="#00ff00")], do: assert bytes =~ part
    corner = &{:triangles, [{{0, 0}, "ff0000"}, {{9, 0}, "ff0000"}, {{0, 9}, &1}], []}
    assert page([corner.("ff0000")]) =~ ~s(fill="#ff0000")
    for item <- [corner.(@black), {:wave, 0, 0, 50, @black, []}, {:group, [behind: {:blur, 3}], [rect]}], do: assert_raise(ArgumentError, ~r/cannot go into the file/, fn -> page([item]) end)
  end

  test "the blends that look at three colors together have their names of CSS" do
    rect = {:rect, 0, 0, 9, 9, fill: @black}
    for blend <- [:hue, :saturation, :color, :luminosity], do: assert(page([rect, {:group, [blend: blend], [rect]}]) =~ ~s(style="mix-blend-mode:#{blend}"))
  end

  test "a blend finds what is below its clip, and a group with no blend is a picture of its own" do
    {rect, square} = {{:rect, 0, 0, 90, 90, fill: @black}, &{:rect, 0, 0, &1, &1}}
    blend = &{:group, [blend: :multiply] ++ &1, [rect]}
    # The names stand in the order of the definitions.
    name = fn bytes, n -> ~r/<clipPath id="([^"]+)"/ |> Regex.scan(bytes) |> Enum.at(n) |> Enum.at(1) end
    bytes = page([rect, blend.(clip: square.(50))])
    assert bytes =~ ~s|<g style="mix-blend-mode:multiply" clip-path="url(##{name.(bytes, 0)})">|
    assert length(Regex.scan(~r/<g /, bytes)) == 1
    # A blend in two clips, and beside it a path that has the outer one alone.
    bytes = page([{:group, [clip: square.(50)], [rect, {:group, [clip: square.(40)], [blend.([])]}]}])
    assert bytes =~ ~s|<clipPath id="#{name.(bytes, 1)}" clip-path="url(##{name.(bytes, 0)})">|
    assert bytes =~ ~s|<g clip-path="url(##{name.(bytes, 0)})">\n<path | and bytes =~ ~s|<g style="mix-blend-mode:multiply" clip-path="url(##{name.(bytes, 1)})">|
    # The group around the blend is what it mixes with, so the clip can stay around all.
    assert page([{:group, [clip: square.(50)], [{:group, [opacity: 0.9999999], [rect, blend.([])]}]}]) =~ ~r|<g clip-path="[^"]+">\n<g opacity="1" style="isolation:isolate">|
    # So can a page of HTML around the file keep its colors.
    assert page([]) =~ ~r/<svg [^>]*style="isolation:isolate">/
  end

  test "a link stands around its items, and a blend in it finds what is below its clip" do
    {rect, square} = {{:rect, 0, 0, 90, 90, fill: @black}, &{:rect, 0, 0, &1, &1}}
    bytes = page([{:group, [link: ~s|https://example.org/?a=1&b="><script>|, at: {5, 5}], [rect]}])
    assert bytes =~ ~s|<a xlink:href="https://example.org/?a=1&amp;b=&quot;&gt;&lt;script&gt;"><path d="M5 5L95 5L95 95L5 95Z" fill="none" pointer-events="all"/>\n<path |
    assert names(bytes) == ~w(svg a path path)
    # A rectangle of its own comes over the items, and only this one is the link.
    bytes = page([{:group, [link: {"https://a", {0, 0, 9, 5}}, at: {20, 0}, turn: :math.pi() / 2], [rect]}])
    assert names(bytes) == ~w(svg path a path) and bytes =~ ~s|<path d="M20 0L20 9L15 9L15 0Z" fill="none"|
    for wrong <- ["javascript:alert(1)", "data:text/html,x"], do: assert_raise(ArgumentError, fn -> page([{:group, [link: wrong], [rect]}]) end)
    # Without the link and its place, the file is the same: with a blend in a clip, in two clips, and beside a link that has none.
    bare = &Regex.replace(~r{<a [^>]*><path [^>]*/>\n|</a>\n}, &1, "")
    link = &{:group, [link: "https://a"] ++ &1, &2}
    blend = {:group, [blend: :multiply], [rect]}
    for {with_link, without} <- [{link.([], [rect, blend]), [rect, blend]}, {link.([clip: square.(40)], [blend]), {:group, [clip: square.(40)], [blend]}}, {link.([blend: :multiply], [rect]), blend}, {link.([], [rect]), rect}] do
      clipped = &page([rect, {:group, [clip: square.(50)], [&1]}])
      assert bare.(clipped.(with_link)) == clipped.([without])
      assert clipped.(with_link) =~ "<a "
    end
    # The place of the link has the clip too.
    assert page([{:group, [clip: square.(50)], [link.([], [blend])]}]) =~ ~r|pointer-events="all" clip-path="url|
  end

  test "a text at the places of a :many is there with all of its rows, as letters and as words" do
    [opts, places] = [[font: Vole.Text.font!(@font)], [{20, 100, 0, 1}, {20, 150, 0, 2}]]
    many = page([{:many, {:text, 0, -60, 12, @black, "ab\nba", opts}, places, []}])
    alone = page(for({x, y, _, scale} <- places, do: {:group, [at: {x, y}, scale: scale], [{:text, 0, -60, 12, @black, "ab\nba", opts}]}))
    assert Enum.frequencies(names(many)) == Enum.frequencies(names(alone))
    assert "text" in names(many)
  end

  test "a place of :many with the scale 0 is empty" do
    many = &page([{:many, {:circle, 0, 0, 5, fill: @black, shadow: [{{0, 1}, 2, @black}]}, &1, []}])
    assert names(many.([{9, 9, 0, 0}])) == ["svg"]
    assert many.([{9, 9, 0, 0}, {50, 9, 0, 1}]) == many.([{50, 9, 0, 1}])
  end
end

defmodule SvgLostTest do
  # A process with the name `Vole` answers here as one whose card is lost, so no other test can run beside it.
  use ExUnit.Case

  test "the pixels of an image are read again after a lost card, and then it raises" do
    refute Process.whereis(Vole)
    me = self()
    lost = fn times ->
      start_supervised!({Task, fn ->
        Process.register(self(), Vole)
        :ets.new(Vole, [:named_table, :public])
        :ets.insert(Vole, {{:card, 1}, %{gone: false, size: {1, 1}}})
        send(me, :ready)
        Enum.each(1..99, fn n -> receive do {:"$gen_call", from, _} -> GenServer.reply(from, if(n <= times, do: {:error, :new_card}, else: {:ok, {1, 1, <<1, 2, 3, 255>>}})) end end)
      end}, id: :lost)
      assert_receive :ready
      photo = %Vole.Card.Image{id: 1, slot: 1, format: :rgba8, name: "the photo"}
      try do
        Vole.Pages.pixels(photo)
      after
        stop_supervised!(:lost)
      end
    end
    assert lost.(2) == {1, 1, <<1, 2, 3, 255>>}
    assert_raise ArgumentError, ~r/the photo.*new_card/, fn -> lost.(99) end
  end
end
