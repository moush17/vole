unless Code.ensure_loaded?(Vole.TestSetup), do: Code.require_file("support/setup.ex", __DIR__)
unless Code.ensure_loaded?(Vole.Test.Fonts), do: Code.require_file("support/fonts.ex", __DIR__)
unless Code.ensure_loaded?(Vole.CardShaders), do: Code.require_file("support/card_shaders.ex", __DIR__)
unless Code.ensure_loaded?(Vole.Test.Gltf), do: Code.require_file("support/gltf.ex", __DIR__)

defmodule Vole.WrongShader do
  use Vole.Shader
  alias Vole.Filter
  defshader :fragment, same(at :: Filter.At, values :: push(Filter.Values)), do: Filter.color(at, values, at.p)
end

# Each public function with wrong arguments. `calls/1` has good arguments for each one. The test puts a wrong value in each place of them, also inside of tuples, lists and options.
# Each call must answer within 5 seconds, with a value or with an `ArgumentError` that has a sentence. `Vole` must live on.
# An argument that is wrong as a whole, such as `Vole.Text.size(3)`, can also give a plain error of Elixir. An option and an item cannot.
defmodule Vole.WrongTest do
  use ExUnit.Case, async: false
  alias Vole.{Card, CardShaders, Path, TestSetup}
  @moduletag timeout: if(System.get_env("VOLE_WRONG"), do: 400_000, else: 60_000)
  @moduletag skip: TestSetup.skip()

  @font Elixir.Path.expand("fonts/DejaVuSans.ttf", __DIR__)
  # The modules for a program.
  @public [Vole, Vole.Card, Vole.Clipboard, Vole.Field, Vole.Font, Vole.Jpeg, Vole.Model, Vole.Orbit, Vole.Pad, Vole.Path, Vole.Png, Vole.Shader, Vole.Text, Vole.Webp, Vole.World]
  # They have docs too: lists of items and events, structs, and the raw calls of Vulkan, where a wrong handle ends the BEAM as in C.
  @docs [Vole.Card.Buffer, Vole.Card.Image, Vole.Card.Sampler, Vole.Event, Vole.Filter, Vole.Filter.At, Vole.Filter.Own, Vole.Filter.Values, Vole.Items, Vole.Screen, Vole.Shader.Hit, Vole.Vk, Vole.Vk.Call, Vole.Vk.Door, Vole.Vk.Pack]
  # Not here: what ends `Vole` or starts it, and what a supervisor calls.
  @other [{Vole, :child_spec, 1}, {Vole, :close, 0}, {Vole, :open, 1}, {Vole.Clipboard, :child_spec, 1}, {Vole.Pad, :child_spec, 1}]

  # Good arguments that need a window, or something that the calling process made before. They raise a sentence here.
  @needs [mouse: 2, log: 1, set: 2, window: 2, close: 1, live: 2, memory: 2]
  @plain [FunctionClauseError, BadMapError, MatchError, KeyError, UndefinedFunctionError, ArithmeticError, BadBooleanError, ErlangError, Protocol.UndefinedError]

  @wrong [nil, -1, 0, 0x80000000, 0x10000000000000000, -0x10000000000000001, 1.0e300, -1.5, "", <<255, 254>>, "a\0b", "nothing", :no_such_atom, true, [], [1 | 2], [nil], %{}, {}, {1}, {nil, nil}, {:a, :b, :c}, self(), 1..3]

  setup_all do
    TestSetup.no_demo()
    {:ok, demo} = Supervisor.start_link([], strategy: :one_for_one, name: Demo, max_restarts: 5)
    Process.unlink(demo)
    {:ok, _} = Vole.open(supervisor: Demo, window: false, size: {64, 64}, fonts: %{reg: @font})
    # A wrong name of a file can still be a good one, so these files come into the folder of the tests.
    home = File.cwd!()
    File.cd!(Elixir.Path.dirname(TestSetup.out("wrong.png")))
    on_exit(fn -> File.cd!(home); TestSetup.no_demo() end)
    :ok
  end

  test "only the modules for a program have docs" do
    {:ok, all} = :application.get_key(:vole, :modules)
    assert Enum.sort(@public ++ @docs) == Enum.sort(for m <- all, "#{m}" =~ "Elixir.Vole", {:docs_v1, _, _, _, %{}, _, _} <- [Code.fetch_docs(m)], do: m)
  end

  test "each public function takes wrong arguments with a sentence, and Vole lives" do
    vole = Process.whereis(Vole)
    calls = calls()
    has = for m <- @public, {:docs_v1, _, _, _, _, _, all} = Code.fetch_docs(m), {{:function, name, n}, _, _, doc, _} <- all, doc != :hidden, do: {m, name, n}
    known = Enum.uniq(Enum.map(calls, fn {m, f, args} -> {m, f, length(args)} end) ++ @other)
    assert {has -- known, known -- has} == {[], []}, "a public function without a line in calls/1, or a line without its function: #{inspect({has -- known, known -- has})}"

    failed = Enum.flat_map(calls, fn {m, f, args} = call ->
      from = System.monotonic_time(:millisecond)
      good = with(why when why != nil <- failure(call, {f, length(args)} not in @needs, false), do: [{call, "the good arguments: " <> why}], else: (_ -> []))
      bad = for {args, whole} <- one_wrong(args), not ends_beam?(f, args), why = failure({m, f, args}, false, whole), do: {{m, f, args}, why}
      if System.get_env("VOLE_WRONG"), do: File.write!(System.get_env("VOLE_WRONG") <> ".times", "#{System.monotonic_time(:millisecond) - from} #{length(one_wrong(args))} #{inspect(m)}.#{f} #{inspect(args, limit: 6)}\n", [:append])
      good ++ bad
    end)
    if file = System.get_env("VOLE_WRONG"), do: File.write!(file, Enum.map(failed, fn {{m, f, a}, why} -> "#{inspect(m)}.#{f} | #{why} | #{inspect(a, limit: 30, printable_limit: 60)}\n" end))
    assert failed == [], "#{length(failed)} calls:\n" <> Enum.map_join(Enum.uniq_by(failed, fn {{m, f, _}, why} -> {m, f, String.slice(why, 0, 80)} end) |> Enum.take(60), "\n", fn {{m, f, a}, why} -> "#{inspect(m)}.#{f}: #{why}\n    #{inspect(a, limit: 12, printable_limit: 60)}" end)
    assert Process.whereis(Vole) == vole
    assert {64, 64, _} = Vole.read()
  end

  # The docs of `Vole.scene/2` and `Vole.Shader.memory/2` say that an address that is not the one of the program ends the BEAM.
  defp ends_beam?(:scene, [_, opts]), do: is_list(opts) and not List.improper?(opts) and match?({keep, at, _} when is_reference(keep) and is_integer(at), is_tuple(List.keyfind(opts, :input, 0)) && elem(List.keyfind(opts, :input, 0), 1))
  # A good size, and more memory than the tests have.
  defp ends_beam?(:buffer, [0x80000000 | _]), do: true
  defp ends_beam?(_, _), do: false

  # What is wrong with the answer of a call, or nil.
  defp failure({m, f, args}, good, whole) do
    vole = Process.whereis(Vole)
    {pid, ref} = spawn_monitor(fn ->
      exit({:done, try do
        {:ok, apply(m, f, args)}
      rescue
        e -> {:raised, e, __STACKTRACE__}
      catch
        kind, why -> {kind, why, __STACKTRACE__}
      end})
    end)
    why = receive do
      {:DOWN, ^ref, _, _, {:done, {:ok, value}}} -> if(good and match?({:error, _}, value) and f not in [:accept, :copy, :paste, :typing], do: "it gave #{inspect(value)}")
      # No mistake of the caller, but the sentence says what to do.
      {:DOWN, ^ref, _, _, {:done, {:raised, %RuntimeError{message: "the card has no room" <> _}, _}}} when not good -> nil
      {:DOWN, ^ref, _, _, {:done, {:raised, %ArgumentError{message: text}, trace}}} ->
        cond do
          good -> "it raised #{text}"
          whole or sentence?(text) -> nil
          true -> "no sentence: #{inspect(text)} #{place(trace)}"
        end
      {:DOWN, ^ref, _, _, {:done, {:raised, %File.Error{}, _}}} when not good -> nil
      {:DOWN, ^ref, _, _, {:done, {:raised, %kind{}, _}}} when whole and kind in @plain -> nil
      {:DOWN, ^ref, _, _, {:done, {kind, e, trace}}} -> "#{kind} #{Exception.format_banner(if(kind == :raised, do: :error, else: kind), e, trace) |> String.slice(0, 160) |> inspect()} #{place(trace)}"
      {:DOWN, ^ref, _, _, why} -> "it ended with #{inspect(why, limit: 5)}"
    after
      5000 -> Process.exit(pid, :kill); "no answer in 5 s"
    end
    if Process.whereis(Vole) == vole and Process.alive?(vole), do: why, else: raise("Vole ended after #{inspect({m, f, args}, limit: 30)}: #{why}")
  end
  defp place(trace), do: Enum.find_value(trace, "", fn {m, f, a, at} -> if(at[:file] && String.starts_with?("#{m}", "Elixir.Vole"), do: "at #{at[:file]}:#{at[:line]} #{f}/#{if(is_list(a), do: length(a), else: a)}") end)

  # Not the text that Erlang makes for a function of its own.
  defp sentence?(text), do: String.length(text) > 15 and text =~ " " and not (text =~ "errors were found at" or text =~ "argument error" or text =~ "not a textual representation")

  # The arguments with one wrong value, in each place, and if a whole argument is wrong.
  defp one_wrong(args), do: for({arg, i} <- Enum.with_index(args), v <- wrong(arg), do: {List.replace_at(args, i, v), v in @wrong})
  defp wrong(good), do: Enum.reject(@wrong, &(&1 === good)) ++ inside(good)
  defp inside(t) when is_tuple(t) and tuple_size(t) > 0, do: for(i <- 0..(tuple_size(t) - 1), v <- wrong(elem(t, i)), do: put_elem(t, i, v)) ++ [Tuple.insert_at(t, 0, 1), Tuple.delete_at(t, 0)]
  defp inside([_ | _] = list) do
    options = if(Keyword.keyword?(list), do: [list ++ [no_such_option: 1], list ++ [hd(list)]], else: [])
    options ++ [list ++ :end, [1 | list]] ++ for({one, i} <- Enum.with_index(list), v <- if(options != [], do: Enum.map(wrong(elem(one, 1)), &{elem(one, 0), &1}), else: wrong(one)), do: List.replace_at(list, i, v))
  end
  defp inside(_), do: []

  # `{module, function, good arguments}`, with all options of each function.
  defp calls do
    me = self()
    image = Card.image({2, 2, <<0::128>>}, name: "small")
    levels = Card.image({4, 4}, mipmaps: true)
    buffer = Card.buffer(<<0::256>>, name: "numbers")
    [free, free2] = for _ <- 1..2, do: Card.buffer(16)
    :ok = Card.free(free2)
    font = Vole.Font.load!(@font)
    layout = Vole.Text.layout("ab\ncd", font: @font, size: 12)
    path = Path.new(from: {0, 0}, line: {9, 0}, line: {9, 9})
    other = Path.new(from: {3, 0}, line: {12, 0}, line: {12, 9})
    axes = Elixir.Path.expand("wrong.ttf")
    File.write!(axes, Vole.Test.Fonts.font("Axes", ~c"ab", axes: [{"wght", 100, 400, 900}]))
    [png, png2] = for n <- ["wrong.png", "wrong2.png"], do: TestSetup.out(n)
    Vole.Png.write(png2, 2, <<0::128>>)
    model = Vole.Test.Gltf.write(Vole.Test.Gltf.triangle(), "wrong.glb")
    plays = Vole.Test.Gltf.new([Vole.Test.Gltf.points([{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]), {5126, "SCALAR", for(t <- 0..2, into: <<>>, do: <<t::float-little-32>>)}], %{meshes: [%{primitives: [%{attributes: %{POSITION: 0}}]}],
      animations: [%{name: "Run", samplers: [%{input: 1, output: 0}], channels: [%{sampler: 0, target: %{node: 0, path: "translation"}}]}]}) |> Vole.Test.Gltf.write("wrong-plays.glb")
    jpg = Elixir.Path.expand("images/444.jpg", __DIR__)
    webp = Elixir.Path.expand("images/lossless.webp", __DIR__)
    {:ok, pad} = Vole.Pad.start_link(self())
    place = [at: {1, 1}, turn: 0.5, scale: 1, around: {2, 2}]
    gradient = {:gradient, {:line, {0, 0}, {9, 9}}, [{0, "ff0000"}, {1, "00ff0080"}], [extend: :repeat, mix: :linear] ++ place}
    vector = [
      {:rect, 1, 1, 20, 20, [fill: gradient, stroke: {2, "2b2118", join: :round, cap: :round, miter: 4, dash: [2, 1], offset: 1}, radius: 3] ++ place},
      {:rect, 1, 1, 20, 20, fill: "2b2118", radius: {8, 0, 3, 5}},
      {:circle, 9, 9, 4, fill: {:gradient, {:circle, {9, 9}, 4}, [{0, "ff0000"}, {1, "00ff00"}], []}},
      {:ellipse, 9, 9, 4, 5, fill: {:linear, 0.1, 0.2, 0.3, 1}},
      {:line, {0, 0}, {5, 5}, 2, "2b2118"},
      {:path, path, fill: "2b2118", rule: :even_odd},
      {:path, [from: {0, 0}, line: {9, 0}, curve: {{9, 9}, {4, 4}, {0, 9}}], stroke: {1, {:p3, 1, 0, 0, 1}}},
      {:text, 2, 20, 12, "2b2118", "Hi", font: :reg, align: :center},
      {:layout, 1, 1, layout, "2b2118", rows: 0..1},
      {:many, {:circle, 0, 0, 2, fill: "2b2118"}, [{1, 1}, {2, 2, 0.5, 1}], scale: 1},
      {:group, [opacity: 0.5, blend: :multiply, clip: {:rect, 0, 0, 9, 9, radius: 2}, mask: [{:rect, 0, 0, 9, 9, fill: "ffffff"}]] ++ place, [{:rect, 0, 0, 9, 9, fill: "2b2118"}]},
      {:group, [link: "https://elixir-lang.org"], [{:rect, 0, 0, 9, 9, fill: "2b2118"}]},
      {:group, [link: {"mailto:a@example.org", {0, 0, 9, 9}}], []},
      {:image, 1, 1, 9, 9, image, [part: {0, 0, 1, 1}, filter: :linear, alpha: 0.5] ++ place}
    ]
    items = vector ++ [
      {:rect, 1, 1, 20, 20, fill: "f1ece0", shadow: [{{0, 3}, 3, "422c0e29"}]},
      {:rect, 1, 1, 20, 20, fill: {:image, image, extend: :repeat, filter: :nearest}},
      {:image, 1, 1, 9, 9, image, filter: :cubic},
      {:rect, 1, 1, 20, 20, fill: {:gradient, {:sweep, {9, 9}, 0}, [{0, "ff0000"}, {1, "00ff00"}], []}},
      {:triangles, [{{0, 0}, "ff0000"}, {{9, 0}, "00ff00"}, {{0, 9}, "0000ff"}], place},
      {:move, {0, 0}, Vole.now(), 200, [{:circle, 9, 9, 2, fill: "2b2118"}]},
      {:group, [filter: [{:blur, 1}, {:shadow, {1, 1}, 1, "000000"}, {:colors, List.duplicate(0.1, 20)}]], [{:rect, 0, 0, 9, 9, fill: "2b2118"}]},
      {:group, [behind: {:blur, 1}], [{:rect, 0, 0, 9, 9, fill: "2b2118"}]},
      {:wave, 1, 1, 20, "2b2118", height: 6, length: 26, width: 2},
      {:many, {:image, 0, 0, 2, 2, image, []}, [{1, 1, 0, 1, {0, 0, 1, 1}, "ffffff80"}], own: true},
      {:many, {:circle, 0, 0, 2, fill: "2b2118"}, {buffer, 0, 2}, []},
      {:group, [clip: {:rect, 0, 0, 9, 9, radius: {4, 0, 2, 1}}], [{:rect, 0, 0, 9, 9, fill: "2b2118"}]},
      {:group, [clip: {:path, path, rule: :nonzero}], [{:rect, 0, 0, 9, 9, fill: "2b2118"}]},
      {:group, [filter: [{:shader, Vole.WrongShader.same(), [1, 2]}]], [{:rect, 0, 0, 9, 9, fill: "2b2118"}]},
      {:group, [matrix: {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}], [{:rect, 0, 0, 9, 9, fill: "2b2118"}]},
      {:group, [matrix: {1, 0, 0, 1, 2, 2}], [{:rect, 0, 0, 9, 9, fill: "2b2118"}]}
    ]
    pass = {:render, [{:draw, CardShaders.Triangle.corner(), CardShaders.Triangle.paint(), count: 3, instances: 1, blend: :alpha}], to: image, clear: {0, 0, 0, 1}, name: "one"}
    compute = {:compute, CardShaders.Numbers.double(), groups: {1, 1, 1}, writes: [buffer], push: %CardShaders.Numbers.Push{numbers: buffer, count: 4}, name: "two"}
    [field, second] = for text <- ["ab cd", ""], do: Vole.Field.new(text: text, font: @font)
    box = {1, 1, 60, 24}
    tree = {:window, :root, "notes", [], [{:button, :save, "Save", [box: {1, 1, 8, 8}, disabled: true, help: "saves"]}, {:slider, :loud, "Loud", [value: {1, 0, 2}]}, {:text_field, :page, "Text", [focus: true, lines: true, text: "ab\ncd", rows: [3], selection: {0, 1}]}]}
    {keep, _} = input = Vole.Vk.Door.hold(64)
    # One item at a time, so each call is quick.
    for(item <- items, do: {Vole, :show, [[item], []]}) ++ for(item <- vector, {f, args} <- [pdf: [[{[item], {60, 60}}], []], svg: [[item], {60, 60}, []]], do: {Vole, f, args}) ++ [
      {Vole, :show, [[], [layer: 1, window: :main]]},
      {Vole, :picture, [[{:rect, 0, 0, 9, 9, fill: "2b2118"}], {40, 40}, [clear: "ffffff", format: :rgba16f]]},
      {Vole, :png, [[{:rect, 0, 0, 9, 9, fill: "2b2118"}], {40, 40}, [clear: "ffffff"]]},
      {Vole, :png, [[], {40, 40}, TestSetup.out("wrong-items.png"), [clear: "ffffff"]]},
      {Vole, :pdf, [[{[], {60, 60}}], [title: "T", author: "A", lang: "en-US", date: ~U[2026-01-01 00:00:00Z], fonts: %{reg: @font}]]},
      {Vole, :pdf, [[{[], {60, 60}}], TestSetup.out("wrong.pdf"), [title: "T"]]},
      {Vole, :svg, [[], {60, 60}, [title: "T", lang: "en-US", fonts: %{reg: @font}]]},
      {Vole, :svg, [[], {60, 60}, TestSetup.out("wrong.svg"), [title: "T"]]},
      {Vole, :scene, [[put_elem(pass, 2, clear: {0, 0, 0, 1})], [window: :main]]},
      {Vole, :scene, [fn _ -> [] end, [input: Tuple.insert_at(input, 2, 64), window: :main]]},
      {Vole, :scene, [nil, []]},
      {Vole, :card, [fn s -> s.id end, []]},
      {Vole, :mouse, [keep, [window: :main]]},
      {Vole, :typing, [:main, [caret: {1, 1, 1, 9}, before: "a", after: "b", selected: "c", kind: :text, lines: true]]},
      {Vole, :copy, [[{{:type, "text/html"}, "<b>"}, text: "Hello", image: {1, 1, <<0::32>>}]]},
      {Vole, :paste, [{:type, "text/html"}, [limit: 100]]},
      {Vole, :accept, [:main, {:type, "text/html"}]},
      {Vole, :access, [:main, tree, [always: true]]},
      {Vole, :say, [:main, "Hello"]},
      {Vole, :subscribe, [me, [window: :main]]},
      {Vole, :now, []},
      {Vole, :read, [[window: :main]]},
      {Vole, :log, [[window: :main]]},
      {Vole, :window, [:second, [title: "T", size: {40, 40}, at: {1, 1}, scale: true, focus: true, log: 16, parent: :main]]},
      {Vole, :window, [:menu, [popup: :main, at: {1, 1, 4, 4}, side: :below, size: {40, 40}]]},
      {Vole, :set, [:main, [title: "T", at: {1, 1}, size: {64, 64}, min: {0, 0}, max: {0, 0}, state: :normal, screen: "DP-1", on_top: false, frame: true, attention: false, focus: false, cursor: {1, 1, <<0::32>>, {0, 0}}, icon: [{1, 1, <<0::32>>}]]]},
      {Vole, :grab, [:main, :move]},
      {Vole, :screens, []},
      {Vole, :theme, []},
      {Vole, :close, [:second]},
      {Card, :buffer, [<<0::128>>, [name: "a", owner: me]]},
      {Card, :buffer, [{:file, @font}, []]},
      {Card, :buffer, [fn -> <<0::128>> end, []]},
      {Card, :image, [{2, 2, <<0::128>>}, [format: :rgba8, mipmaps: true, written: true, multiply: true, profile: true, name: "a", owner: me]]},
      {Card, :image, [{2, 2}, [format: :r8]]},
      {Card, :image, [{:screen, 0.5}, []]},
      {Card, :image, [{:file, jpg}, []]},
      {Card, :sampler, [[filter: :linear, wrap: :clamp, compare: :less]]},
      {Card, :sampler, [[wrap: {:repeat, :mirror}, anisotropy: 8]]},
      {Card, :write, [buffer, <<0::128>>, 4]},
      {Card, :write, [image, <<0::32>>, {1, 1, 1, 1}]},
      {Card, :read, [buffer]},
      {Card, :read, [image]},
      {Card, :run, [[pass, compute, {:mipmaps, levels}]]},
      {Card, :address, [buffer]},
      {Card, :stats, []},
      {Card, :times, [[window: :main]]},
      {Card, :live, [%{}, [window: :main]]},
      {Card, :free, [free]},
      {Vole, :beat, [[window: :main]]},
      {Vole.Png, :clear?, [<<1, 2, 3, 4>>]},
      {Vole.Model, :load, [model, [owner: me, max_bytes: 1_000_000]]},
      {Vole.Model, :load!, [model, [owner: me, max_bytes: 1_000_000]]},
      {Vole.Model, :new, [[%{places: [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}], faces: [{0, 1, 2}]}], [owner: me]]},
      {Vole.Model, :free, [Vole.Model.load!(model)]},
      {Vole.Orbit, :around, [Vole.Model.load!(model)]},
      {Vole.Orbit, :event, [%Vole.Orbit{drag: {:left, 1, 1}}, {:mouse, :move, 3, 3}]},
      {Vole.Orbit, :event, [%Vole.Orbit{}, {:mouse, :down, :right, 3, 3}]},
      {Vole.Orbit, :event, [%Vole.Orbit{}, {:wheel, :up_down, 1.0}]},
      {Vole.Orbit, :event, [%Vole.Orbit{}, {:size, 64, 64}]},
      {Vole.World, :show, [[], [camera: Vole.Orbit.around(Vole.Model.load!(model)), window: :main, samples: 1, back: "2b2118", tone: :none]]},
      {Vole.World, :show, [[{:model, Vole.Model.load!(model)}, {:sun, {1, -1, 0}}], []]},
      {Vole.World, :show, [[{:model, Vole.Model.load!(model), at: {1, 1, 1}, turn: {{0, 1, 0}, 0.5}, scale: 2, matrix: {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 3, 3, 3, 1}}], []]},
      {Vole.World, :show, [[{:model, Vole.Model.load!(model)}, {:sun, {1, -1, 0}, light: 1.0, color: "ffffff", shadow: [to: 50, size: 256]}], [camera: %Vole.Orbit{}]]},
      {Vole.World, :show, [[{:model, Vole.Model.load!(model)}, {:lamp, {1, 1, 0}}, {:lamp, {1, 2, 0}, light: 1.0, color: "ffffff", reach: 5, toward: {0, -1, 0}, angle: 0.8}, {:sky, {"1a2238", "0c0a08"}}], []]},
      {Vole.World, :show, [[{:model, Vole.Model.load!(model)}, {:lamp, {1, 1, 0}, shadow: true}, {:lamp, {1, 2, 0}, toward: {0, -1, 0}, shadow: [size: 128]}], [camera: %Vole.Orbit{}]]},
      {Vole.World, :passes, [[{:model, Vole.Model.load!(model)}, {:sky, {"1a2238", "0c0a08"}, light: 2}], [camera: %Vole.Orbit{}]]},
      {Vole.World, :show, [[{:model, Vole.Model.load!(plays), play: [{"Run", 0.5, start: 5, speed: 2}, {"Run", 0.5, at: 1}]}], []]},
      {Vole.World, :show, [[{:many, Vole.Model.load!(plays), [{0, 1, 2}, {0, 1, 2, 0.5, 2}], at: {1, 1, 1}, turn: 0.5, scale: 2, play: "Run"}], []]},
      {Vole.World, :show, [[{:many, Vole.Model.load!(model), Card.buffer(48)}], [camera: %Vole.Orbit{}]]},
      {Vole.World, :passes, [[{:many, Vole.Model.load!(model), [{0, 1, 2}]}, {:many, Vole.Model.load!(model), Card.buffer(48), scale: 2}], [camera: %Vole.Orbit{}]]},
      {Vole.World, :passes, [[{:model, Vole.Model.load!(model), turn: 0.5}, {:sun, {1, -1, 0}, light: 1.0, color: "ffffff"}], [camera: %Vole.Orbit{}, samples: 4, back: "2b2118", tone: :neutral]]},
      {Vole.Field, :new, [[text: "ab", id: :page, max: 9, lines: false, focus: false, font: @font, size: 16, direction: :auto, wrap: true, kind: :text, read_only: false, tab: :insert, pad: 6, scale: 1.0, spans: nil]]},
      {Vole.Field, :text, [field]},
      {Vole.Field, :selection, [field]},
      {Vole.Field, :select, [field, {0, 2}]},
      {Vole.Field, :kind, [field, :password]},
      {Vole.Field, :held, [field]},
      {Vole.Field, :set, [field, [font: @font, size: 18, direction: :auto, wrap: true, max: 9, read_only: false, tab: :leave, pad: 6, scale: 1.0, spans: nil, kind: :text]]},
      {Vole.Field, :lines, [field, box]},
      {Vole.Field, :line, [field, 1]},
      {Vole.Field, :byte, [field, 1]},
      {Vole.Field, :changes, [field]},
      {Vole.Field, :can?, [field, :undo]},
      {Vole.Field, :undo, [field]},
      {Vole.Field, :redo, [field]},
      {Vole.Field, :cut, [field]},
      {Vole.Field, :copy, [field]},
      {Vole.Field, :paste, [field]},
      {Vole.Field, :insert, [field, "x"]},
      {Vole.Field, :replace, [field, {0, 2}, "x"]},
      {Vole.Field, :event, [field, {:key, :down, "A"}, box, 0]},
      {Vole.Field, :focus, [field, true, box, 0]},
      {Vole.Field, :form, [[one: field, two: second], {:mouse, :down, :left, 3, 3}, %{one: box, two: box}, 0]},
      {Vole.Field, :run, [[{:wait, 1, :blink}, {:cursor, :text}], :main]},
      {Vole.Field, :items, [field, box, [theme: :light, hint: "h", colors: [text: "000000"]]]},
      {Vole.Field, :access, [field, box, "Name"]},
      {Vole.Clipboard, :kinds, []},
      {Vole.Font, :load, [@font]},
      {Vole.Font, :load!, [{:file, @font, 0}]},
      {Vole.Font, :faces, [@font]},
      {Vole.Font, :vary, [Vole.Font.load!(axes), %{"wght" => 700}]},
      {Vole.Font, :fit, [font, 12]},
      {Vole.Font, :title, [font]},
      {Vole.Font, :closed, [Vole.Font.outline(font, 40)]},
      {Vole.Font, :gid, [font, ?a]},
      {Vole.Font, :advance, [font, 40]},
      {Vole.Font, :curves, [font, 40]},
      {Vole.Font, :outline, [font, 40]},
      {Vole.Jpeg, :read, [jpg, File.read!(jpg), [profile: true]]},
      {Vole.Webp, :read, [webp, File.read!(webp), [profile: true]]},
      {Vole.Png, :write, [png, 2, <<0::128>>, [alpha: false]]},
      {Vole.Png, :pack, [2, <<0::128>>]},
      {Vole.Png, :read, [png2, nil, [profile: true, turn: true]]},
      {Vole.Png, :multiply, [<<1, 2, 3, 4>>, true]},
      {Vole.Png, :straight, [<<1, 2, 3, 4>>]},
      {Vole.Pad, :start_link, [me, [dead: 0.2]]},
      {Vole.Pad, :state, [pad]},
      {Path, :new, [[from: {0, 0}, line: {9, 0}, curve: {{9, 9}, {4, 4}, {0, 9}}, close: true]]},
      {Path, :points, [[{0, 0}, {9, 0}, {9, 9}]]},
      {Path, :box, [path]},
      {Path, :inside?, [path, {3, 1}, :nonzero]},
      {Path, :at, [path, 5]},
      {Path, :part, [path, 1, 5]},
      {Path, :length, [path]},
      {Path, :simplify, [path, :nonzero]},
      {Path, :union, [path, other, :nonzero]},
      {Path, :intersection, [path, other, :nonzero]},
      {Path, :difference, [path, other, :nonzero]},
      {Path, :xor, [path, other, :nonzero]},
      {Path, :stroke, [path, {2, [join: :round, cap: :round, start_cap: :butt, end_cap: :square, miter: 4, dash: [2, 1], offset: 1]}]},
      {Vole.Shader, :new, [File.read!(Elixir.Path.expand("shaders/sum.comp.spv", __DIR__))]},
      {Vole.Shader, :run, [CardShaders.Triangle, :corner, [], [vertex_index: 1]]},
      {Vole.Shader, :reload, [[CardShaders.Triangle]]},
      {Vole.Shader, :memory, [<<0::32>>]},
      {Vole.Shader, :memory, [Vole.Shader.memory(<<0::32>>), 4]},
      {Vole.Shader, :pack, [%CardShaders.Triangle.Corner{position: {0, 0, 0, 0}, color: {0, 0, 0}}]},
      {Vole.Shader, :unpack, [CardShaders.Triangle.Corner, <<0::256>>]},
      {Vole.Shader, :size, [CardShaders.Triangle.Corner]},
      {Vole.Text, :font, [axes, [weight: 400, width: 100, italic: false, axes: %{"wght" => 700}, index: 0]]},
      {Vole.Text, :font!, [@font, []]},
      {Vole.Text, :families, []},
      {Vole.Text, :layout, ["ab cd", [font: @font, size: 12]]},
      {Vole.Text, :size, [layout]},
      {Vole.Text, :rows, [layout]},
      {Vole.Text, :path, [layout]},
      {Vole.Text, :missing, [layout]},
      {Vole.Text, :direction, ["ab"]},
      {Vole.Text, :caret, [layout, 1, :after]},
      {Vole.Text, :at, [layout, {3, 3}]},
      {Vole.Text, :boxes, [layout, 0, 2]},
      {Vole.Text, :step, [layout, {1, :after}, :right]},
      {Vole.Text, :next, ["ab cd", 1, :grapheme]},
      {Vole.Text, :prev, ["ab cd", 1, :grapheme]}
    ]
  end
end
