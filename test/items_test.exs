# This file also runs without mix.
Process.whereis(ExUnit.Server) || ExUnit.start()
Code.require_file("support/setup.ex", __DIR__)

defmodule ItemsTest do
  use ExUnit.Case
  alias Vole.{Items, ItemShaders, Png}
  @windows match?({:win32, _}, :os.type())
  @text "The quick brown fox jumps over the lazy dog."
  @size {900, 420}

  # The width of @text for size 1, from another reader of the same file: WPF on Windows, and a Python script on Linux.
  @font if @windows, do: {Path.join(System.fetch_env!("WINDIR"), "Fonts/segoeui.ttf"), 20.04052734375}, else: {Path.join(__DIR__, "fonts/DejaVuSans.ttf"), 46822 / 2048}

  @no_font !File.exists?(elem(@font, 0)) && "there is no #{elem(@font, 0)}"
  if @no_font, do: IO.puts("skipped: some tests, because #{@no_font}")

  @tag skip: @no_font
  test "a line of text is as wide as the font file says" do
    {file, wide} = @font
    st = Items.new(%{reg: file})
    assert_in_delta Items.width(st, 18, @text), wide * 18, 0.001
    # The drawn letters too: the last "g" of two lines, one after the other, is one line further.
    last = fn s ->
      {[{:plain, records, _}], new, _} = Items.build([{:text, 0, 20, 18, "000000", s, []}], st, 0)
      <<x::float-little-32, _::binary>> = binary_part(records, byte_size(records), -Vole.Shader.size(ItemShaders.Item))
      {x, new}
    end
    f = String.slice(@text, 0..-2//1)
    {a, new} = last.(f)
    {b, _} = last.(@text <> f)
    # The font moves some pairs of letters closer.
    assert_in_delta b - a, wide * 18, 2.0
    assert length(new) == length(Enum.uniq_by(new, fn {x, y, _, _, _} -> {x, y} end))
    # The card repeats the edge of the image, so no letter stands there.
    assert Enum.all?(new, fn {x, y, w, _, _} -> x > 0 and y > 0 and x + w < Items.atlas() end)
  end

  test "wrong items raise" do
    st = Items.new(%{})
    for item <- [:rect, {}, {:rect, 0, 0, 1, 1, fill: "red"}, {:rect, 0, 0, 1, 1, fill: "ffffff", round: 1}, {:image, 0, 0, 1, 1, 16, []}, {:line, {0, 0}, {nil, 1}, 1, "000000"},
                 {:text, 0, 0, 18, "000000", "a", font: :title}] do
      assert catch_error(Items.build([item], st, 0))
    end
    # An item of old programs. The error names the new one.
    assert_raise ArgumentError, ~r/is gone.*Write \{:rect,/, fn -> Items.build([sheet: 0], st, 0) end
  end

  @tag skip: @no_font
  test "a huge letter raises, and a motion that ended does not come back" do
    {file, _} = @font
    st = Items.new(%{reg: file})
    assert_raise ArgumentError, ~r/not an item/, fn -> Items.build([{:text, 0, 0, 1001, "000000", "a", []}], st, 0) end
    line = {:line, {0, 0}, {9, 0}, 1, "000000"}
    {still, _, _} = Items.build([line], st, 0)
    # 40 minutes later the difference does not fit into 31 bits.
    for minutes <- [1, 40, 75, 150], do: assert {^still, _, _} = Items.build([{:move, {-60, 0}, 0, 300, [line]}], st, minutes * 60_000_000)
    assert {moves, _, _} = Items.build([{:move, {-60, 0}, 0, 300, [line]}], st, 1000)
    assert moves != still
  end

  @shadow [{{0, 3}, 3, "422c0e29"}, {{0, 1}, 0.5, "422c0e4d"}]
  # A tile of half clear stripes.
  @paper for(y <- 0..511, x <- 0..511, into: <<>>, do: if(rem(x + 2 * y, 9) == 0, do: <<14, 10, 4, 33>>, else: <<0::32>>))
  defp scene(start) do
    paper = Vole.Card.image({512, 512, @paper})
    [
      {:rect, 0, 0, 900, 420, fill: "e8dbc1"},
      {:rect, 40, 40, 560, 210, fill: "f1ece0", radius: 4, shadow: @shadow},
      {:image, 40, 40, 512, 512, paper, []},
      {:text, 64, 80, 18.5, "2b2118", "Hello from Vole", [font: :bold]},
      {:text, 64, 110, 17.5, "2b2118", @text, []},
      {:text, 64, 136, 14, "594e40", "A smaller line under it, 14 pixels", []},
      {:line, {64, 158.5}, {576, 158.5}, 1, "cbbfa8"},
      {:wave, 64, 200, 512, "0a5a61", []},
      {:rect, 640, 40, 220, 210, fill: "ecc983", shadow: @shadow},
      {:text, 660, 100, 40, "2b2118", "Paper", []},
      {:text, 660, 136, 17.5, "0a5a61", "Teal words", [font: :bold]},
      {:rect, 640, 280, 100, 100, fill: "0f767d", shadow: @shadow},
      {:text, 656, 336, 17.5, "fffdf8", "On teal", []},
      {:image, 760, 280, 100, 100, paper, []},
      {:move, {-300, 0}, start, 200, [{:rect, 340, 290, 60, 60, fill: "9a2026"}]}
    ]
  end

  @tag skip: Vole.TestSetup.skip() || @no_font
  test "the card draws the items" do
    {file, _} = @font
    # The wave is at the same place each 2^23 us, so the pictures are those of the motion that starts at 1 s. This one starts in 34 to 43 s.
    second = 1_000_000
    zero = (div(Vole.now(), 0x800000) + 5) * 0x800000
    log = ExUnit.CaptureLog.capture_log(fn ->
      pictures = render(fn -> scene(zero + second) end, %{reg: file, bold: String.replace(file, "segoeui", "segoeuib")}, for(t <- [second, 1_100_000, 1_300_000, 0], do: zero + t))
      send(self(), {:pictures, pictures})
    end)
    refute log =~ "Vulkan's test layer"
    assert_received {:pictures, [start, half, done, still]}
    Png.write(Vole.TestSetup.out("items.png"), elem(@size, 0), still)

    # The middle of the first sheet: its color under the image there.
    {x, y} = {320, 145}
    <<hr, hg, hb, ha>> = binary_part(@paper, ((y - 40) * 512 + x - 40) * 4, 4)
    want = for {c, h} <- [{0xF1, hr}, {0xEC, hg}, {0xE0, hb}], do: c * (255 - ha) / 255 + h
    for {a, b} <- Enum.zip(want, at(still, x, y)), do: assert_in_delta(a, b, 1.01)
    assert at(still, 690, 290) == [0x0F, 0x76, 0x7D]
    # The motion: 300 pixels away at its start, an eighth of that after half its time, then in its place.
    red = [0x9A, 0x20, 0x26]
    assert {at(start, 70, 320), at(start, 370, 320)} |> then(fn {a, b} -> a == red and b != red end)
    assert {at(half, 304, 320), at(half, 300, 320), at(half, 366, 320)} |> then(fn {a, b, c} -> a == red and b != red and c != red end)
    assert {at(done, 341, 320), at(done, 338, 320)} |> then(fn {a, b} -> a == red and b != red end)
    # The wave and the red square are all that a new time changes.
    row = fn picture, y -> binary_part(picture, y * 900 * 4, 900 * 4) end
    changed = for y <- 0..419, row.(start, y) != row.(done, y), do: y
    assert Enum.all?(changed, &(&1 in 191..209 or &1 in 289..351)) and Enum.any?(changed, &(&1 < 210))
  end
  defp at(picture, x, y), do: picture |> binary_part((y * elem(@size, 0) + x) * 4, 3) |> :binary.bin_to_list()

  # What the pictures of Vole show at each time, read back from an image that no window shows.
  defp render(items, fonts, times) do
    Vole.TestSetup.no_demo()
    {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: Demo)
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: @size, layer: System.get_env("VOLE_LAYER") == "1", fonts: fonts)
    :ok = Vole.show(items.())
    %{screen: s, windows: %{main: %{chain: c, orders: orders, id: id}}} = :sys.get_state(Vole)
    pictures = for t <- times, do: s |> Vole.Screen.read(c, elem(orders[id], 0), t) |> elem(2)
    Supervisor.stop(Demo)
    pictures
  end
end
